# quick-aiharness-setup

One-shot setup of a developer coding harness built on the OpenAI Codex CLI.

| Component | What it does | How it is wired |
| --- | --- | --- |
| [Codex CLI](https://github.com/openai/codex) | Terminal coding agent | `npm install -g @openai/codex@latest` |
| [Caveman](https://github.com/JuliusBrussee/caveman) | Terse agent replies, fewer output tokens | `npx github:JuliusBrussee/caveman -- --only codex` plus an always-on rule in `~/.codex/AGENTS.md` |
| [RTK](https://github.com/rtk-ai/rtk) (optional) | Compresses shell output the agent reads | brew / install script / winget, then `rtk init -g --codex` |
| [Boundless](https://boundless.network) profile | Run Codex on Boundless-hosted models (Kimi, GLM, DeepSeek, Claude, GPT…) | `[model_providers.boundless]` in `config.toml` + `~/.codex/boundless.config.toml` |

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
codex                                         # default profile
codex-boundless                               # same as: codex --profile boundless
codex --profile boundless -m deepseek/deepseek-v4.1-flash-1214
rtk gain                                      # token savings from RTK
```

Model IDs come from the Boundless [rate card](https://boundless.network/models). Create an API key at
<https://inference.boundless.network/settings/api-keys>.

## What gets written

| File | Content |
| --- | --- |
| `~/.codex/config.toml` | `boundless-provider` block (base URL `https://api.inference.boundless.network/v1`, `wire_api = "responses"`, key from `BOUNDLESS_API_KEY`) |
| `~/.codex/boundless.config.toml` | Profile layer: model, reasoning effort `high`, `approval_policy = "on-request"`, `sandbox_mode = "workspace-write"` |
| `~/.codex/AGENTS.md` | `caveman` block (always-on terse style); RTK adds its own `@RTK.md` reference |
| `~/.codex/boundless.env` (macOS/Linux, mode 600) | `export BOUNDLESS_API_KEY=...` |
| Shell rc (`~/.zshrc`, `~/.bashrc`, …) | `codex-boundless` alias and the key loader |
| Windows | User env var `BOUNDLESS_API_KEY`, `codex-boundless` function in `$PROFILE`, `codex-boundless.cmd` shim in `%APPDATA%\npm` |

Every block sits between `>>> name >>>` / `<<< name <<<` markers, so re-running the script updates it in place instead of duplicating it. To undo, delete those blocks and `~/.codex/boundless.config.toml`.

## Notes

- Profiles as separate `<name>.config.toml` files need Codex 0.134 or later. The script installs the latest version.
- Codex warns `Model metadata for ... not found` for Boundless models. The warning is expected for a custom provider and harmless.
- RTK on native Windows: the hook works best under Git Bash or WSL. If `rtk init` fails, run it there.
- Boundless serves only the subset of the Responses API that Codex uses. Hosted OpenAI tools, such as OpenAI-side web search, are not available on that profile.
