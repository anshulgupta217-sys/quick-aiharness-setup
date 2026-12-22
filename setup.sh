#!/usr/bin/env bash
# Developer AI harness setup for macOS and Linux.
#
# Installs and configures:
#   - Codex CLI            (npm: @openai/codex)
#   - Caveman              (terse-output skill + always-on rule for Codex)
#   - RTK (Rust Token Killer), optional, hooked into Codex
#   - A "boundless" Codex profile (https://boundless.network)
#
# Usage:
#   ./setup.sh [--yes] [--skip-rtk] [--skip-caveman] [--skip-boundless] [--dry-run]
#
# Environment overrides:
#   BOUNDLESS_API_KEY   key to store for the boundless profile (otherwise prompted;
#                       saved to ~/.codex/boundless.key)
#   BOUNDLESS_MODEL     default model for the profile (default: moonshotai/kimi-k3.1-pro)
#   CODEX_HOME          Codex config dir (default: ~/.codex)

set -euo pipefail

ASSUME_YES=0
SKIP_RTK=0
SKIP_CAVEMAN=0
SKIP_BOUNDLESS=0
DRY_RUN=0

for arg in "$@"; do
  case "$arg" in
    -y|--yes) ASSUME_YES=1 ;;
    --skip-rtk) SKIP_RTK=1 ;;
    --skip-caveman) SKIP_CAVEMAN=1 ;;
    --skip-boundless) SKIP_BOUNDLESS=1 ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "Unknown option: $arg" >&2; exit 1 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CODEX_HOME="${CODEX_HOME:-$HOME/.codex}"
BOUNDLESS_BASE_URL="https://api.inference.boundless.network/v1"
BOUNDLESS_MODEL="${BOUNDLESS_MODEL:-moonshotai/kimi-k3.1-pro}"
OS="$(uname -s)"

# ---------- helpers ----------
c_blue=$'\033[34m'; c_green=$'\033[32m'; c_yellow=$'\033[33m'; c_red=$'\033[31m'; c_off=$'\033[0m'
step() { printf '\n%s==>%s %s\n' "$c_blue" "$c_off" "$*"; }
ok()   { printf '%s  ok%s %s\n' "$c_green" "$c_off" "$*"; }
warn() { printf '%s  warn%s %s\n' "$c_yellow" "$c_off" "$*"; }
die()  { printf '%s  error%s %s\n' "$c_red" "$c_off" "$*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }

run() {
  if [ "$DRY_RUN" -eq 1 ]; then echo "  [dry-run] $*"; else "$@"; fi
}

confirm() { # confirm "question" default(y|n)
  local q="$1" def="${2:-y}" ans
  if [ "$ASSUME_YES" -eq 1 ] || [ ! -t 0 ]; then [ "$def" = "y" ]; return; fi
  read -r -p "  $q [$( [ "$def" = y ] && echo Y/n || echo y/N )] " ans || true
  ans="${ans:-$def}"
  [[ "$ans" =~ ^[Yy] ]]
}

shell_rc() {
  case "${SHELL:-}" in
    */zsh) echo "$HOME/.zshrc" ;;
    */bash) if [ "$OS" = "Darwin" ]; then echo "$HOME/.bash_profile"; else echo "$HOME/.bashrc"; fi ;;
    *) echo "$HOME/.profile" ;;
  esac
}
RC_FILE="$(shell_rc)"

# Replace (or add) a block between markers in a file. Content is read from stdin.
upsert_block() { # upsert_block file marker
  local file="$1" marker="$2" tmp content
  content="$(cat)"
  if [ "$DRY_RUN" -eq 1 ]; then echo "  [dry-run] update block '$marker' in $file"; return; fi
  mkdir -p "$(dirname "$file")"
  touch "$file"
  tmp="$(mktemp)"
  awk -v s="# >>> $marker >>>" -v e="# <<< $marker <<<" '
    $0==s {skip=1; next} $0==e {skip=0; next} !skip {print}
  ' "$file" > "$tmp"
  # trim trailing blank lines, then append block
  sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$tmp" > "$file"
  rm -f "$tmp"
  { [ -s "$file" ] && echo; echo "# >>> $marker >>>"; echo "$content"; echo "# <<< $marker <<<"; } >> "$file"
}

# Same idea for markdown files (HTML comment markers).
upsert_md_block() { # upsert_md_block file marker
  local file="$1" marker="$2" tmp content
  content="$(cat)"
  if [ "$DRY_RUN" -eq 1 ]; then echo "  [dry-run] update block '$marker' in $file"; return; fi
  mkdir -p "$(dirname "$file")"
  touch "$file"
  tmp="$(mktemp)"
  awk -v s="<!-- >>> $marker >>> -->" -v e="<!-- <<< $marker <<< -->" '
    $0==s {skip=1; next} $0==e {skip=0; next} !skip {print}
  ' "$file" > "$tmp"
  sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' "$tmp" > "$file"
  rm -f "$tmp"
  { [ -s "$file" ] && echo; echo "<!-- >>> $marker >>> -->"; echo "$content"; echo "<!-- <<< $marker <<< -->"; } >> "$file"
}

node_major() { local v; v="$(node -v 2>/dev/null || true)"; v="${v#v}"; echo "${v%%.*}" | grep -E "^[0-9]+$" || echo 0; }

# ---------- 1. Node.js ----------
install_node() {
  step "Node.js (need >= 22)"
  if have node && [ "$(node_major)" -ge 22 ]; then ok "node $(node -v)"; return; fi

  if [ "$OS" = "Darwin" ] && have brew; then
    run brew install node
  else
    warn "Installing Node 22 LTS via nvm"
    export NVM_DIR="$HOME/.nvm"
    if [ ! -s "$NVM_DIR/nvm.sh" ]; then
      run bash -c "curl -fsSL https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh | bash"
    fi
    if [ "$DRY_RUN" -eq 0 ]; then
      # shellcheck disable=SC1091
      . "$NVM_DIR/nvm.sh"
      nvm install 22
      nvm alias default 22
    fi
  fi
  [ "$DRY_RUN" -eq 1 ] || { have node && [ "$(node_major)" -ge 22 ]; } || die "Node >= 22 not available after install"
  ok "node $(node -v 2>/dev/null || echo '?')"
}

# npm global install that falls back to a user prefix when the global dir is not writable.
npm_global() {
  local prefix
  prefix="$(npm config get prefix 2>/dev/null || echo /usr/local)"
  if [ -w "$prefix/lib" ] || [ -w "$prefix" ]; then
    run npm install -g "$@"
  else
    warn "npm global dir $prefix not writable; using ~/.npm-global"
    run npm config set prefix "$HOME/.npm-global"
    export PATH="$HOME/.npm-global/bin:$PATH"
    echo 'export PATH="$HOME/.npm-global/bin:$PATH"' | upsert_block "$RC_FILE" "npm-global"
    run npm install -g "$@"
  fi
}

# ---------- 2. Codex CLI ----------
install_codex() {
  step "Codex CLI"
  if [ "$OS" = "Darwin" ] && have brew && ! have npm; then
    run brew install codex
  else
    npm_global @openai/codex@latest
  fi
  hash -r 2>/dev/null || true
  if have codex; then ok "$(codex --version 2>/dev/null || echo codex)"; else warn "codex not on PATH yet; open a new shell"; fi
  run mkdir -p "$CODEX_HOME"
}

# ---------- 3. Caveman ----------
install_caveman() {
  step "Caveman (terse responses for Codex)"
  if run npx -y github:JuliusBrussee/caveman -- --only codex; then
    ok "caveman installer finished"
  else
    warn "caveman installer failed; falling back to skills CLI"
    run npx -y skills add JuliusBrussee/caveman -g -a codex -y || warn "skills fallback failed too"
  fi

  # Always-on rule. Codex plugin/skill installs do not auto-activate the mode,
  # so add it to the global AGENTS.md that Codex loads every session.
  upsert_md_block "$CODEX_HOME/AGENTS.md" "caveman" <<'EOF'
## Response style: caveman (always on)

Respond terse like a smart caveman. Keep all technical substance; cut only fluff.
- Drop articles, filler, pleasantries and hedging. Fragments are fine.
- Keep code, commands, paths, API names and exact error strings verbatim.
- Never drop negations (not/never/no/only/except).
- Code, comments, commit messages and docs stay in normal prose.
- Switch off when the user says "stop caveman" or "normal mode". Use the `caveman` skill for levels.
EOF
  ok "caveman rule in $CODEX_HOME/AGENTS.md"
}

# ---------- 4. RTK ----------
install_rtk() {
  step "RTK (Rust Token Killer)"
  if [ "$SKIP_RTK" -eq 1 ]; then warn "skipped (--skip-rtk)"; return; fi
  if ! confirm "Install RTK to compress shell output Codex reads (saves tokens)?" y; then
    warn "skipped"; return
  fi

  if have rtk && rtk gain >/dev/null 2>&1; then
    ok "rtk already installed ($(rtk --version))"
  else
    if have rtk; then warn "an 'rtk' exists but is not Rust Token Killer (rtk gain failed); installing the right one"; fi
    if have brew; then
      run brew install rtk-ai/tap/rtk
    else
      run sh -c "curl -fsSL https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh | sh"
      export PATH="$HOME/.local/bin:$PATH"
      echo 'export PATH="$HOME/.local/bin:$PATH"' | upsert_block "$RC_FILE" "local-bin"
    fi
  fi

  if [ "$DRY_RUN" -eq 1 ] || have rtk; then
    run rtk init -g --codex && ok "rtk hooked into Codex" || warn "rtk init -g --codex failed; run it manually"
  else
    warn "rtk not on PATH; open a new shell and run: rtk init -g --codex"
  fi
}

# ---------- 5. Boundless profile ----------
setup_boundless() {
  step "Boundless profile (codex --profile boundless)"
  if [ "$SKIP_BOUNDLESS" -eq 1 ]; then warn "skipped (--skip-boundless)"; return; fi

  # API key -> $CODEX_HOME/boundless.key (mode 600). Codex reads it through a provider
  # auth command, so it works in the Codex app too (GUI apps do not load ~/.zshrc / ~/.bashrc).
  local key_file="$CODEX_HOME/boundless.key" key="${BOUNDLESS_API_KEY:-}"
  if [ -z "$key" ] && [ -s "$key_file" ]; then
    key="$(tr -d '[:space:]' < "$key_file")"
    ok "using key already in $key_file"
  fi
  if [ -z "$key" ] && [ -t 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
    echo "  Boundless API key (create one at https://inference.boundless.network/settings/api-keys)"
    read -r -s -p "  Paste key, or Enter to skip: " key || true; echo
    key="$(printf '%s' "$key" | tr -d '[:space:]')"
  fi
  if [ -n "$key" ] && [ "$DRY_RUN" -eq 0 ]; then
    mkdir -p "$CODEX_HOME"
    ( umask 077; printf '%s\n' "$key" > "$key_file" )
    chmod 600 "$key_file"
    rm -f "$CODEX_HOME/boundless.env"   # older setup versions
    export BOUNDLESS_API_KEY="$key"
    ok "key saved to $key_file"
  elif [ -z "$key" ]; then
    warn "no key stored; later: printf '%s\n' '<key>' > $key_file && chmod 600 $key_file"
  fi

  local cfg="$CODEX_HOME/config.toml"
  if [ -f "$cfg" ] && grep -q '^\[model_providers\.boundless\]' "$cfg" \
     && ! grep -q '^# >>> boundless-provider >>>' "$cfg"; then
    warn "[model_providers.boundless] already defined by you in $cfg; leaving it"
  else
    upsert_block "$cfg" "boundless-provider" <<EOF
[model_providers.boundless]
name = "Boundless"
base_url = "$BOUNDLESS_BASE_URL"
wire_api = "responses"

[model_providers.boundless.auth]
command = "/bin/cat"
args = ['$key_file']
refresh_interval_ms = 0
EOF
    ok "provider in $cfg (key read from $key_file)"
  fi

  # Model catalog: makes /model and -m list Boundless models in this profile.
  local catalog="$CODEX_HOME/boundless-models.json" catalog_line=""
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] node boundless-models.mjs --out $catalog --default $BOUNDLESS_MODEL"
    catalog_line="model_catalog_json = '$catalog'"
  else
    cp "$SCRIPT_DIR/boundless-models.mjs" "$CODEX_HOME/boundless-models.mjs"
    if node "$CODEX_HOME/boundless-models.mjs" --out "$catalog" --default "$BOUNDLESS_MODEL"; then
      catalog_line="model_catalog_json = '$catalog'"
      ok "model catalog $catalog"
    else
      warn "model catalog not built; /model will not list Boundless models (use -m <model-id>)"
    fi
  fi

  # Codex >= 0.134 loads ~/.codex/<profile>.config.toml on --profile <profile>.
  if [ "$DRY_RUN" -eq 1 ]; then
    echo "  [dry-run] write $CODEX_HOME/boundless.config.toml"
  else
    cat > "$CODEX_HOME/boundless.config.toml" <<EOF
# Boundless profile: codex --profile boundless   (alias: codex-boundless)
# Models: https://boundless.network/models   Docs: https://inference.boundless.network/docs
# Switch model inside Codex with /model, or start with: codex-boundless -m <model-id>
model_provider = "boundless"
model = "$BOUNDLESS_MODEL"
model_reasoning_effort = "high"
approval_policy = "on-request"
sandbox_mode = "workspace-write"
$catalog_line
EOF
  fi
  ok "profile $CODEX_HOME/boundless.config.toml (model: $BOUNDLESS_MODEL)"

  upsert_block "$RC_FILE" "codex-boundless" <<EOF
[ -f "$key_file" ] && export BOUNDLESS_API_KEY="\$(cat "$key_file")"
alias codex-boundless='codex --profile boundless'
alias codex-boundless-models='node "$CODEX_HOME/boundless-models.mjs" --out "$catalog"'
EOF
  ok "aliases codex-boundless, codex-boundless-models in $RC_FILE"
}

# ---------- main ----------
echo "AI harness setup ($OS) - Codex CLI + Caveman + RTK + Boundless"
[ "$DRY_RUN" -eq 1 ] && warn "dry run: nothing will change"
have curl || die "curl is required"

install_node
install_codex
[ "$SKIP_CAVEMAN" -eq 1 ] && warn "caveman skipped (--skip-caveman)" || install_caveman
install_rtk
setup_boundless

step "Done"
cat <<EOF
  Reload shell:      source $RC_FILE
  Sign in (OpenAI):  codex login
  Default Codex:     codex
  Boundless models:  codex-boundless        (or: codex --profile boundless)
  Pick model:        /model inside codex-boundless, or codex-boundless -m z-ai/glm-5.3
  Refresh models:    codex-boundless-models
  RTK savings:       rtk gain
EOF
