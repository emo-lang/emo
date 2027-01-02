# Emo for Visual Studio Code

Language support for the [Emo programming language](https://github.com/emo-lang/emo):
syntax highlighting, code completion, live diagnostics, hover, go-to-definition,
document symbols, semantic tokens, and package management.

## Features

- **Syntax highlighting** — a TextMate grammar for `.emo` files, with string
  interpolation, `predicate?` names, and the language's case conventions.
- **Semantic tokens** — the language server refines the grammar's colours for
  user-defined structs, enums, interfaces, functions, and parameters.
- **Code completion** — keywords, built-in types and functions, declarations
  from the current file and the project, members after `.` (struct methods and
  fields, group members, module members), and package names inside
  `import "..."`.
- **Diagnostics** — lex, parse, and type errors from the compiler across the
  project's modules and its dependencies, plus manifest/`import` pairing
  errors for scoped packages, published as you type. An unscoped
  `import "sync"` resolves the standard library with no manifest entry,
  and `package.emo` is validated as a manifest rather than checked as Emo
  source.
- **Hover and go-to-definition** — signatures and jump-to-declaration across
  the project's module tree, dependencies included.
- **Document and workspace symbols** — an outline for the current file and
  fuzzy project-wide symbol search.
- **Package management** — an *Emo Packages* view, quick fixes that add a
  missing dependency to `package.emo`, and commands for
  `emo deps resolve` / `update` / `list`, `emo check`, `emo build`, and
  `emo run`.
- **Formatting** — document formatting through `emo-fmt`, the gofmt-style
  formatter for Emo: the author's line breaks stay where they were put, and
  the indentation, spacing, and blank lines around them are settled. Reach
  it through *Format Document* or `editor.formatOnSave`; the buffer is what
  formats, so unsaved changes do too, a file the formatter cannot parse is
  reported and left untouched, and `package.emo` formats in the manifest
  profile.

## Requirements

The extension drives the `emo-lsp` language server. The server is written in
OCaml and ships with the Emo compiler. To build it:

```sh
dune build bin/emo_lsp_bin.exe
```

Then either stage it into the extension:

```sh
cd editors/vscode
bash scripts/install-server.sh   # copies the binaries and stdlib registry
```

The same script stages `emo-fmt`, the formatter *Format Document* uses
(see `emo.fmtPath` below).

or tell the extension where it is:

```jsonc
{
  "emo.serverPath": "/path/to/emo-lsp",
  "emo.fmtPath": "/path/to/emo-fmt",
  "emo.registry": "/path/to/emo/stdlib/registry"
}
```

If neither is set, the extension looks for `emo-lsp` on your `PATH`. The
`emo.registry` setting is for registry packages and development against a
local `stdlib/registry` tree; the standard library itself is bundled in the
server binary, so `import "json"` and friends resolve — completion, hover,
go-to-definition, diagnostics — with nothing else configured.

## Commands

| Command | Description |
| --- | --- |
| `Emo: Restart Language Server` | Restart the server |
| `Emo: Resolve Dependencies` | Run `emo deps resolve` |
| `Emo: Update Dependency` | Re-pin a dependency and regenerate `package.lock` |
| `Emo: List Dependencies` | Run `emo deps list` |
| `Emo: Initialize Package Manifest` | Create a `package.emo` |
| `Emo: Check File` | Run `emo check` |
| `Emo: Build` | Run `emo build -t c` |
| `Emo: Run` | Run `emo run` |

## Settings

| Setting | Default | Description |
| --- | --- | --- |
| `emo.serverPath` | `""` | Path to the `emo-lsp` executable |
| `emo.emoPath` | `"emo"` | Path to the `emo` CLI |
| `emo.fmtPath` | `""` | Path to the `emo-fmt` formatter (bundled copy or `PATH` when empty) |
| `emo.registry` | `""` | Registry endpoint (defaults to `EMO_REGISTRY`) |
| `emo.trace.server` | `"off"` | LSP trace level |

## Packaging

```sh
cd editors/vscode
bash scripts/build-vsix.sh            # → emo-tools-lsp-<version>.vsix
bash scripts/build-vsix.sh --out /tmp/emo.vsix
```

The script builds and stages `emo-lsp` with the standard-library registry,
bundles the extension, and packages it with `vsce`. Install the result with
`code --install-extension emo-tools-lsp-<version>.vsix`.

## Development

```sh
cd editors/vscode
npm install
npm run build          # bundles src/extension.ts into out/extension.js
bash scripts/install-server.sh
```

Press <kbd>F5</kbd> in VS Code to launch an Extension Development Host.

See [REGISTRY_SYNC.md](REGISTRY_SYNC.md) for how `server/registry` is staged
from `stdlib/registry` and when to restage it.

## License

MIT — see the repository's [LICENSE](https://github.com/emo-lang/emo/blob/main/LICENSE)
