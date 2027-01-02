import { spawn, type ChildProcessWithoutNullStreams } from 'child_process';
import * as fs from 'fs';
import * as path from 'path';
import * as vscode from 'vscode';
import {
  LanguageClient,
  LanguageClientOptions,
  Middleware,
  RevealOutputChannelOn,
  ServerOptions,
  State,
} from 'vscode-languageclient/node';

let client: LanguageClient | undefined;
let output: vscode.OutputChannel;
let packageProvider: PackageProvider;

// ---------------------------------------------------------------------------
// Server discovery
// ---------------------------------------------------------------------------

function serverExecutableName(): string {
  return process.platform === 'win32' ? 'emo-lsp.exe' : 'emo-lsp';
}

/** Locate `emo-lsp`: the configured path, the bundled copy, then PATH. */
function resolveServerPath(context: vscode.ExtensionContext): string {
  const configured = vscode.workspace.getConfiguration('emo').get<string>('serverPath');
  if (configured && configured.trim() !== '') {
    return configured.trim();
  }
  const bundled = context.asAbsolutePath(path.join('server', serverExecutableName()));
  if (fs.existsSync(bundled)) {
    return bundled;
  }
  return serverExecutableName();
}

function registryEndpoint(context: vscode.ExtensionContext): string | undefined {
  const configured = vscode.workspace.getConfiguration('emo').get<string>('registry');
  if (configured && configured.trim() !== '') {
    return configured.trim();
  }
  if (process.env.EMO_REGISTRY && process.env.EMO_REGISTRY.trim() !== '') {
    return process.env.EMO_REGISTRY.trim();
  }
  const bundled = context.asAbsolutePath(path.join('server', 'registry'));
  return fs.existsSync(bundled) ? bundled : undefined;
}

// ---------------------------------------------------------------------------
// Formatting with emo-fmt
// ---------------------------------------------------------------------------

function fmtExecutableName(): string {
  return process.platform === 'win32' ? 'emo-fmt.exe' : 'emo-fmt';
}

/** Locate `emo-fmt`: the configured path, the bundled copy, then PATH. */
function resolveFmtPath(context: vscode.ExtensionContext): string {
  const configured = vscode.workspace.getConfiguration('emo').get<string>('fmtPath');
  if (configured && configured.trim() !== '') {
    return configured.trim();
  }
  const bundled = context.asAbsolutePath(path.join('server', fmtExecutableName()));
  if (fs.existsSync(bundled)) {
    return bundled;
  }
  return fmtExecutableName();
}

// The document's text rides standard input — the formatter reads the buffer,
// not the file, so unsaved changes format too. A file named `package.emo`
// formats in the manifest profile, the one the compiler reads manifests in.
// `emo-fmt` prints the formatted source on stdout (exit 0) or a diagnostic
// naming the file, line, and column on stderr (exit 2), leaving the file
// untouched either way.

type FmtResult =
  | { kind: 'ok'; text: string }
  | { kind: 'parse'; message: string }
  | { kind: 'missing' };

function runFmt(
  fmtPath: string,
  name: string,
  text: string,
  isManifest: boolean,
  token?: vscode.CancellationToken,
): Promise<FmtResult> {
  return new Promise((resolve) => {
    // `--name` gives the diagnostics the document's own name; without it the
    // formatter reports standard input.
    const args = ['--name', name];
    if (isManifest) {
      args.push('--manifest');
    }
    let child: ChildProcessWithoutNullStreams;
    try {
      // The default stdio is three pipes, so stdout/stderr/stdin are non-null.
      child = spawn(fmtPath, args);
    } catch (e) {
      output.appendLine(`[fmt] failed to start ${fmtPath}: ${String(e)}`);
      resolve({ kind: 'missing' });
      return;
    }
    let out = '';
    let err = '';
    child.stdout.on('data', (chunk: Buffer) => {
      out += chunk.toString('utf8');
    });
    child.stderr.on('data', (chunk: Buffer) => {
      err += chunk.toString('utf8');
    });
    child.on('error', (e) => {
      output.appendLine(`[fmt] failed to start ${fmtPath}: ${String(e)}`);
      resolve({ kind: 'missing' });
    });
    child.on('close', (code) => {
      if (code === 0) {
        resolve({ kind: 'ok', text: out });
        return;
      }
      // The diagnostic names the file, line, and column, the compiler's own
      // wording; nothing is written for the file either way.
      output.appendLine(`[fmt] ${fmtPath} exited with ${code}: ${err.trim()}`);
      resolve({ kind: 'parse', message: err.trim() });
    });
    token?.onCancellationRequested(() => child.kill());
    child.stdin.end(text, 'utf8');
  });
}

class EmoDocumentFormattingProvider implements vscode.DocumentFormattingEditProvider {
  constructor(private readonly context: vscode.ExtensionContext) {}

  async provideDocumentFormattingEdits(
    document: vscode.TextDocument,
    _options: vscode.FormattingOptions,
    token: vscode.CancellationToken,
  ): Promise<vscode.TextEdit[]> {
    const fmtPath = resolveFmtPath(this.context);
    const name = path.basename(document.fileName);
    const result = await runFmt(fmtPath, name, document.getText(), name === 'package.emo', token);
    if (result.kind === 'missing') {
      void vscode.window.showErrorMessage(
        'Emo: the emo-fmt formatter was not found. Build it ' +
          '(`emo build -t c projects/emo-fmt/main.emo`), stage it into the ' +
          'extension (`editors/vscode/scripts/install-server.sh`), install it ' +
          'on your PATH, or set "emo.fmtPath".',
      );
      return [];
    }
    if (result.kind === 'parse') {
      void vscode.window.showErrorMessage(`Emo: emo-fmt could not format this file — ${result.message}`);
      return [];
    }
    const current = document.getText();
    if (result.text === current) {
      return [];
    }
    const full = new vscode.Range(document.positionAt(0), document.positionAt(current.length));
    return [vscode.TextEdit.replace(full, result.text)];
  }
}

// ---------------------------------------------------------------------------
// Client lifecycle
// ---------------------------------------------------------------------------

/** The file of the active Emo editor, if any. */
function activeFilePath(): string | undefined {
  const editor = vscode.window.activeTextEditor;
  if (editor && editor.document.languageId === 'emo') {
    return editor.document.uri.fsPath;
  }
  return undefined;
}

// The server advertises its package commands through
// `executeCommandProvider`, so the language client registers them with VS
// Code on that basis. The extension must not register the same ids again —
// a second `registerCommand` throws and breaks server initialization. This
// middleware supplies the editor-side behaviour (tree refresh, quick picks,
// the active file) and then lets the request reach the server.
const commandMiddleware: Middleware = {
  executeCommand: async (command, args, next) => {
    switch (command) {
      case 'emo.deps.resolve':
        await runAndReport(command);
        packageProvider.refresh();
        return undefined;
      case 'emo.deps.list':
        await runAndReport(command);
        return undefined;
      case 'emo.package.init':
        await runAndReport(command, args);
        packageProvider.refresh();
        return undefined;
      case 'emo.deps.update':
        await updateDependency(args[0], args[1]);
        return undefined;
      case 'emo.check':
      case 'emo.build':
      case 'emo.run': {
        const file = activeFilePath();
        if (file) {
          await runAndReport(command, [file]);
        }
        return undefined;
      }
      default:
        return next(command, args);
    }
  },
};

async function startClient(context: vscode.ExtensionContext): Promise<void> {
  const serverPath = resolveServerPath(context);
  if (path.isAbsolute(serverPath) && !fs.existsSync(serverPath)) {
    void vscode.window.showErrorMessage(
      `Emo: the language server was not found at ${serverPath}. ` +
        `Build it with \`dune build\` and set "emo.serverPath", or install \`emo-lsp\` on your PATH.`,
    );
    return;
  }

  const emoPath = vscode.workspace.getConfiguration('emo').get<string>('emoPath') || 'emo';
  const serverOptions: ServerOptions = {
    command: serverPath,
    args: [],
    options: {
      env: { ...process.env, EMO_BIN: emoPath },
    },
  };

  const clientOptions: LanguageClientOptions = {
    documentSelector: [{ scheme: 'file', language: 'emo' }],
    initializationOptions: { registry: registryEndpoint(context) },
    outputChannel: output,
    revealOutputChannelOn: RevealOutputChannelOn.Never,
    middleware: commandMiddleware,
    synchronize: {
      fileEvents: vscode.workspace.createFileSystemWatcher('**/{package.emo,package.lock,.emo}'),
    },
  };

  client = new LanguageClient('emo', 'Emo Language Server', serverOptions, clientOptions);

  client.onDidChangeState((e) => {
    if (e.newState === State.Running) {
      output.appendLine('[client] connected to emo-lsp');
    }
  });

  await client.start();
}

// ---------------------------------------------------------------------------
// Package management
// ---------------------------------------------------------------------------

interface LockedInfo {
  version: string;
  checksum: string;
}

interface DepInfo {
  name: string;
  required: string;
  locked: LockedInfo | null;
  available: string[];
}

interface ManifestInfo {
  path: string;
  name: string;
  version: string;
  targets: string[];
  deps: DepInfo[];
}

interface PackageInfo {
  root: string;
  manifest: ManifestInfo | null;
  registry: string | null;
}

interface CommandResult {
  ok: boolean;
  code: number;
  output: string;
}

/** The directory the package commands should run in. */
function workspaceRoot(): string | undefined {
  const active = vscode.window.activeTextEditor?.document.uri;
  if (active && active.scheme === 'file') {
    return path.dirname(active.fsPath);
  }
  const folder = vscode.workspace.workspaceFolders?.[0];
  return folder ? folder.uri.fsPath : undefined;
}

async function packageInfo(): Promise<PackageInfo | undefined> {
  if (!client) {
    return undefined;
  }
  const root = workspaceRoot();
  try {
    return await client.sendRequest<PackageInfo>('emo/packageInfo', { root: root ?? '' });
  } catch {
    return undefined;
  }
}

async function runCommand(command: string, args: string[] = []): Promise<CommandResult | undefined> {
  if (!client) {
    void vscode.window.showWarningMessage('Emo: the language server is not running.');
    return undefined;
  }
  try {
    const result = await client.sendRequest<CommandResult>('workspace/executeCommand', {
      command,
      arguments: args,
    });
    output.append(`\n$ ${command}${args.length ? ' ' + args.join(' ') : ''}\n${result.output}`);
    return result;
  } catch (e) {
    output.appendLine(`[client] command failed: ${String(e)}`);
    void vscode.window.showErrorMessage(`Emo: ${String(e)}`);
    return undefined;
  }
}

async function runAndReport(command: string, args: string[] = []): Promise<void> {
  const result = await runCommand(command, args);
  if (!result) {
    return;
  }
  if (result.ok) {
    void vscode.window.showInformationMessage(`Emo: \`${command}\` succeeded.`);
  } else {
    const choice = await vscode.window.showErrorMessage(
      `Emo: \`${command}\` failed (exit ${result.code}).`,
      'Show Output',
    );
    if (choice === 'Show Output') {
      output.show(true);
    }
  }
}

class PackageProvider implements vscode.TreeDataProvider<PackageNode> {
  private readonly onDidChange = new vscode.EventEmitter<PackageNode | undefined>();
  readonly onDidChangeTreeData = this.onDidChange.event;

  refresh(): void {
    this.onDidChange.fire(undefined);
  }

  async getChildren(element?: PackageNode): Promise<PackageNode[]> {
    if (element) {
      return element.children ?? [];
    }
    const info = await packageInfo();
    if (!info || !info.manifest) {
      return [];
    }
    const manifest = info.manifest;
    const nodes: PackageNode[] = [
      {
        kind: 'manifest',
        label: `package.emo`,
        description: `${manifest.name} ${manifest.version}`,
        tooltip: `targets: ${manifest.targets.join(', ') || '(none)'}`,
        manifest,
      },
    ];
    for (const dep of manifest.deps) {
      const versions: PackageNode[] = [...dep.available]
        .reverse()
        .map((v) => ({
          kind: 'version' as const,
          label: v,
          description: v === dep.locked?.version ? 'locked' : v === dep.required ? 'required' : '',
          dep,
          version: v,
        }));
      nodes.push({
        kind: 'dep',
        label: dep.name,
        description: dep.locked ? `${dep.required} (locked ${dep.locked.version})` : `${dep.required} (unresolved)`,
        tooltip: `required ${dep.required}${dep.locked ? `, locked ${dep.locked.version}` : ''}`,
        dep,
        children: versions,
      });
    }
    return nodes;
  }

  getTreeItem(element: PackageNode): vscode.TreeItem {
    const collapsible =
      element.children && element.children.length > 0
        ? vscode.TreeItemCollapsibleState.Collapsed
        : vscode.TreeItemCollapsibleState.None;

    if (element.kind === 'version') {
      const item = new vscode.TreeItem(element.label, vscode.TreeItemCollapsibleState.None);
      item.description = element.description;
      item.contextValue = 'emo.packageVersion';
      item.command = {
        command: 'emo.deps.update',
        title: 'Update dependency',
        arguments: [element.dep?.name, element.version],
      };
      return item;
    }

    const item = new vscode.TreeItem(element.label, collapsible);
    item.description = element.description;
    item.tooltip = element.tooltip;
    if (element.kind === 'manifest') {
      item.contextValue = 'emo.manifest';
      item.iconPath = new vscode.ThemeIcon('package');
      if (element.manifest) {
        item.command = {
          command: 'vscode.open',
          title: 'Open manifest',
          arguments: [vscode.Uri.file(element.manifest.path)],
        };
      }
    } else {
      item.contextValue = 'emo.dependency';
      item.iconPath = new vscode.ThemeIcon(
        element.dep?.locked ? 'lock' : 'warning',
        element.dep?.locked ? undefined : new vscode.ThemeColor('problemsWarningIcon.foreground'),
      );
    }
    return item;
  }
}

interface PackageNode {
  kind: 'manifest' | 'dep' | 'version';
  label: string;
  description?: string;
  tooltip?: string;
  manifest?: ManifestInfo;
  dep?: DepInfo;
  version?: string;
  children?: PackageNode[];
}

async function updateDependency(name?: string, version?: string): Promise<void> {
  if (!name) {
    const info = await packageInfo();
    if (!info?.manifest || info.manifest.deps.length === 0) {
      void vscode.window.showInformationMessage('Emo: no dependencies in package.emo.');
      return;
    }
    const picked = await vscode.window.showQuickPick(
      info.manifest.deps.map((d) => ({
        label: d.name,
        description: `required ${d.required}`,
        detail: d.available.length ? `available: ${d.available.join(', ')}` : undefined,
      })),
    );
    if (!picked) {
      return;
    }
    name = picked.label;
  }
  if (!version) {
    const info = await packageInfo();
    const dep = info?.manifest?.deps.find((d) => d.name === name);
    if (dep && dep.available.length > 0) {
      const picked = await vscode.window.showQuickPick([...dep.available].reverse(), {
        placeHolder: `Pick a version for ${name}`,
      });
      if (!picked) {
        return;
      }
      version = picked;
    }
  }
  if (version) {
    // Re-pin in the manifest, then re-resolve: resolution stays explicit.
    const info = await packageInfo();
    if (info?.manifest) {
      const doc = await vscode.workspace.openTextDocument(info.manifest.path);
      const text = doc.getText();
      const pattern = new RegExp(`(\\b${escapeRegExp(name)}\\s*=\\s*)"[^"]*"`);
      const next = text.replace(pattern, `$1"${version}"`);
      if (next !== text) {
        const edit = new vscode.WorkspaceEdit();
        edit.replace(
          doc.uri,
          new vscode.Range(doc.positionAt(0), doc.positionAt(text.length)),
          next,
        );
        await vscode.workspace.applyEdit(edit);
        await doc.save();
      }
    }
  }
  await runAndReport('emo.deps.update', [name]);
  packageProvider.refresh();
}

function escapeRegExp(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

// ---------------------------------------------------------------------------
// Activation
// ---------------------------------------------------------------------------

export async function activate(context: vscode.ExtensionContext): Promise<void> {
  output = vscode.window.createOutputChannel('Emo');
  context.subscriptions.push(output);

  packageProvider = new PackageProvider();
  const tree = vscode.window.createTreeView('emoPackages', {
    treeDataProvider: packageProvider,
    showCollapseAll: true,
  });
  context.subscriptions.push(tree);

  // The package commands are advertised by the server and registered by the
  // language client; only the extension-local commands are registered here.
  const registrations: Array<[string, (...args: any[]) => unknown]> = [
    [
      'emo.restartServer',
      async () => {
        if (client) {
          await client.stop();
        }
        await startClient(context);
        packageProvider.refresh();
      },
    ],
    ['emo.packages.refresh', () => packageProvider.refresh()],
  ];
  for (const [command, handler] of registrations) {
    context.subscriptions.push(vscode.commands.registerCommand(command, handler));
  }

  // Formatting rides emo-fmt, not the server: the server advertises no
  // formatting capability, and the whole document is the unit the formatter
  // works on. "Format Document" and editor.formatOnSave both reach it.
  context.subscriptions.push(
    vscode.languages.registerDocumentFormattingEditProvider(
      { language: 'emo' },
      new EmoDocumentFormattingProvider(context),
    ),
  );

  context.subscriptions.push(
    vscode.workspace.onDidSaveTextDocument((doc) => {
      const base = path.basename(doc.uri.fsPath);
      if (base === 'package.emo' || base === 'package.lock') {
        packageProvider.refresh();
      }
    }),
  );

  await startClient(context);
  packageProvider.refresh();
}

export async function deactivate(): Promise<void> {
  if (client) {
    await client.stop();
    client = undefined;
  }
}
