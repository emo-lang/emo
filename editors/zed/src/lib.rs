use zed_extension_api::{self as zed, LanguageServerId, Result, Worktree};

const DEFAULT_SERVER_PATH: &str =
    "/Users/daqing/mzevo/open-source/emo-lang/emo/editors/vscode/server/emo-lsp";

const REGISTRY_ENV: &str = "EMO_REGISTRY";

struct EmoExtension;

fn configured_registry(settings: &zed::settings::LspSettings) -> Option<String> {
    let settings = settings.settings.as_ref()?;
    let registry = settings
        .get("emo")
        .and_then(|emo| emo.get("registry"))
        .or_else(|| settings.get("registry"))?;
    let registry = registry.as_str()?.trim();
    if registry.is_empty() {
        None
    } else {
        Some(registry.to_string())
    }
}

impl zed::Extension for EmoExtension {
    fn new() -> Self {
        Self
    }

    fn language_server_command(
        &mut self,
        language_server_id: &LanguageServerId,
        worktree: &Worktree,
    ) -> Result<zed::Command> {
        let settings =
            zed::settings::LspSettings::for_worktree(language_server_id.as_ref(), worktree)?;

        let registry = configured_registry(&settings);
        let (path, args, mut env) = match settings.binary {
            Some(binary) => (
                binary.path,
                binary.arguments,
                binary.env.unwrap_or_default(),
            ),
            None => (None, None, Default::default()),
        };

        if !env.contains_key(REGISTRY_ENV) {
            if let Some(registry) = registry {
                env.insert(REGISTRY_ENV.to_string(), registry);
            }
        }

        Ok(zed::Command {
            command: path.unwrap_or_else(|| DEFAULT_SERVER_PATH.to_string()),
            args: args.unwrap_or_default(),
            env: env.into_iter().collect(),
        })
    }
}

zed::register_extension!(EmoExtension);
