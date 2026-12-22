# quick-aiharness-setup

One-shot setup of a developer coding harness built on the OpenAI Codex CLI.

| Component | What it does | How it is wired |
| --- | --- | --- |
| [Codex CLI](https://github.com/openai/codex) | Terminal coding agent | `npm install -g @openai/codex@latest` |
| [Caveman](https://github.com/JuliusBrussee/caveman) | Terse agent replies, fewer output tokens | `npx github:JuliusBrussee/caveman -- --only codex` plus an always-on rule in `~/.codex/AGENTS.md` |
| [RTK](https://github.com/rtk-ai/rtk) (optional) | Compresses shell output the agent reads | brew / install script / winget, then `rtk init -g --codex` |
| [Boundless](https://boundless.network) profile | Run Codex on Boundless-hosted models (Kimi, GLM, DeepSeek, Claude, GPT…), listed in `/model` | `[model_providers.boundless]` in `config.toml`, `~/.codex/boundless.config.toml`, model catalog from `boundless-models.mjs` |

Node.js 22+ is installed when missing (Homebrew on macOS, nvm on Linux, winget on Windows).

## Run

macOS / Linux:

```bash
chmod +x setup.sh
./setup.sh
```

Windows (PowerShell):

```powershell
powershell -ExecutionPolicy Bypass -File .\setup.ps1
```

### Options

| bash | PowerShell | Effect |
| --- | --- | --- |
| `--yes` | `-Yes` | No prompts (installs RTK, skips the key prompt) |
| `--force` | `-Force` | Reinstall Codex and Caveman even when already up to date |
| `--skip-rtk` | `-SkipRtk` | Do not install RTK |
| `--skip-caveman` | `-SkipCaveman` | Do not install Caveman |
| `--skip-boundless` | `-SkipBoundless` | Do not create the Boundless profile |
| `--dry-run` | `-DryRun` | Print what would happen, change nothing |

Environment overrides: `BOUNDLESS_API_KEY`, `BOUNDLESS_MODEL` (default `moonshotai/kimi-k3.1-pro`), `CODEX_HOME` (default `~/.codex`).

Non-interactive example:

```bash
BOUNDLESS_API_KEY=sk-... BOUNDLESS_MODEL=z-ai/glm-5.3 ./setup.sh --yes
```

## After setup

```bash
codex login                                   # default OpenAI / ChatGPT account
codex                                         # default profile, OpenAI models
codex-boundless                               # same as: codex --profile boundless
rtk gain                                      # token savings from RTK
```

Create a Boundless API key at <https://inference.boundless.network/settings/api-keys>.

## Choosing a Boundless model

Setup reads Boundless' public model list (`https://inference.boundless.network/api/catalog`) and writes
`~/.codex/boundless-models.json`. The profile points `model_catalog_json` at that file, so inside
`codex-boundless` the model picker shows Boundless models: Kimi, GLM, DeepSeek, Qwen, Inkling, MiMo, Ergo, and the Claude and GPT models Boundless serves.
It lists only models with tool calling. Abliterated models that need an approved application are left out; pass
`--include-restricted` to the generator to list them.

| How | Command |
| --- | --- |
| Pick in the TUI | `/model` inside `codex-boundless`, then choose a model and reasoning level |
| Pick at start | `codex-boundless -m deepseek/deepseek-v4.1-flash-1214` |
| Change the default | edit `model = "..."` in `~/.codex/boundless.config.toml`, or re-run setup with `BOUNDLESS_MODEL=<id>` |
| Refresh the list (new models, prices) | `codex-boundless-models` |

When a key is present, the generator also reads `/v1/models` to get each model's exact reasoning levels.
Each entry carries a model-neutral system prompt, because Codex's built-in prompts are written for GPT models.
The plain `codex` command (no profile) is unchanged and still shows OpenAI models.

## What gets written

| File | Content |
| --- | --- |
| `~/.codex/config.toml` | `boundless-provider` block: base URL `https://api.inference.boundless.network/v1`, `wire_api = "responses"`, and an `auth` command that reads `boundless.key` |
| `~/.codex/boundless.key` | The Boundless API key, readable only by the user (mode 600, or an owner-only ACL on Windows) |
| `~/.codex/boundless.config.toml` | Profile layer: model, reasoning effort `high`, `approval_policy = "on-request"`, `sandbox_mode = "workspace-write"`, `model_catalog_json` |
| `~/.codex/boundless-models.json` | Boundless models for the `/model` picker |
| `~/.codex/boundless-models.mjs` | Generator copy, used by `codex-boundless-models` to refresh the list |
| `~/.codex/AGENTS.md` | `caveman` block (always-on terse style); RTK adds its own `@RTK.md` reference |
| Shell rc (`~/.zshrc`, `~/.bashrc`, …) | `codex-boundless` and `codex-boundless-models` aliases; exports `BOUNDLESS_API_KEY` from the key file for other tools |
| Windows | User env var `BOUNDLESS_API_KEY` (for other tools), both shortcuts as functions in `$PROFILE` and `.cmd` shims in `%APPDATA%\npm` |

Every block sits between `>>> name >>>` / `<<< name <<<` markers, so re-running the script updates it in place instead of duplicating it. To undo, delete those blocks and the `~/.codex/boundless*` files.

## Notes

- Re-runs are fast: Codex is skipped when it is already the latest npm version, Caveman when `~/.codex/.caveman-installed` exists, and RTK when `rtk gain` works. Each step prints how long it took. A first run takes longest, mostly downloading Codex and Caveman with npm.

- Codex gets the Boundless key from `~/.codex/boundless.key` through the provider `auth` command, not from an environment variable. GUI apps such as the Codex desktop app don't load shell rc files, and on Windows they only see new user env vars after a restart, so the env var alone gives `Missing environment variable: BOUNDLESS_API_KEY`. To change the key, re-run setup with `BOUNDLESS_API_KEY=<new key>`, or overwrite the file.

- Profiles as separate `<name>.config.toml` files need Codex 0.134 or later. The script installs the latest version.
- If the catalog step fails (offline, for example), the profile still works with `-m <model-id>`. Codex then warns `Model metadata ... not found`; run `codex-boundless-models` later to fix that.
- `codex exec` (non-interactive) cannot answer approval prompts. For scripted runs, pass `-s workspace-write -c 'approval_policy="never"'`.
- RTK on native Windows: the hook works best under Git Bash or WSL. If `rtk init` fails, run it there.
- Boundless serves only the subset of the Responses API that Codex uses. Hosted OpenAI tools, such as OpenAI-side web search, are not available on that profile.
