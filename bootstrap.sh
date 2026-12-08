#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SKIP_NODE=0
SKIP_SYNC=0
SYNC_ARGS=()

usage() {
  cat <<'EOF'
Usage: ./bootstrap.sh [options]

Installs cross-agent CLI prerequisites on macOS (Homebrew) or Debian/Ubuntu
Linux (including Spark), then runs ./sync.sh.

Prerequisites installed:
  - ripgrep (rg)
  - ast-grep
  - gh (GitHub CLI)
  - jq
  - uv / uvx (runs mcp-server-fetch)
  - node / npx (optional; skip with --skip-node)

Options:
  --skip-node              Skip installing Node.js/npm
  --skip-sync              Only install prerequisites; do not run ./sync.sh
  --with-claude-fetch-mcp  Forward --with-claude-fetch-mcp to ./sync.sh
  -h, --help               Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --skip-node)
      SKIP_NODE=1
      ;;
    --skip-sync)
      SKIP_SYNC=1
      ;;
    --with-claude-fetch-mcp)
      SYNC_ARGS+=("--with-claude-fetch-mcp")
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
  shift
done

log() {
  printf '%s\n' "$*"
}

warn() {
  printf 'WARN: %s\n' "$*" >&2
}

install_macos() {
  if ! command -v brew >/dev/null 2>&1; then
    if [ -x /opt/homebrew/bin/brew ]; then
      eval "$(/opt/homebrew/bin/brew shellenv)"
    elif [ -x /usr/local/bin/brew ]; then
      eval "$(/usr/local/bin/brew shellenv)"
    else
      echo "Error: Homebrew is required on macOS. Install it from https://brew.sh and re-run ./bootstrap.sh." >&2
      exit 1
    fi
  fi

  local packages=()
  command -v rg >/dev/null 2>&1 || packages+=(ripgrep)
  command -v ast-grep >/dev/null 2>&1 || packages+=(ast-grep)
  command -v gh >/dev/null 2>&1 || packages+=(gh)
  command -v jq >/dev/null 2>&1 || packages+=(jq)
  command -v uv >/dev/null 2>&1 || command -v uvx >/dev/null 2>&1 || packages+=(uv)
  if [ "$SKIP_NODE" -eq 0 ] && ! command -v node >/dev/null 2>&1; then
    packages+=(node)
  fi

  if [ "${#packages[@]}" -gt 0 ]; then
    log "Installing macOS packages via Homebrew: ${packages[*]}"
    brew install "${packages[@]}"
  else
    log "All macOS prerequisites are already installed."
  fi
}

ensure_gh_apt_repo() {
  local sudo_cmd="$1"
  if apt-cache show gh >/dev/null 2>&1; then
    return 0
  fi

  log "Adding GitHub CLI apt repository..."
  $sudo_cmd mkdir -p -m 755 /etc/apt/keyrings
  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
    | $sudo_cmd tee /etc/apt/keyrings/githubcli-archive-keyring.gpg >/dev/null
  $sudo_cmd chmod go+r /etc/apt/keyrings/githubcli-archive-keyring.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
    | $sudo_cmd tee /etc/apt/sources.list.d/github-cli.list >/dev/null
  $sudo_cmd apt-get update
}

load_nvm_if_present() {
  local nvm_dir="${NVM_DIR:-$HOME/.nvm}"
  if ! command -v node >/dev/null 2>&1 && [ -s "$nvm_dir/nvm.sh" ]; then
    set +eu
    # shellcheck source=/dev/null
    . "$nvm_dir/nvm.sh" >/dev/null 2>&1
    set -eu
  fi
}

install_ast_grep_linux() {
  local sudo_cmd="$1"
  if command -v ast-grep >/dev/null 2>&1; then
    return 0
  fi

  if command -v uv >/dev/null 2>&1; then
    log "Installing ast-grep via uv (ast-grep-cli)..."
    if uv tool install ast-grep-cli; then
      export PATH="$HOME/.local/bin:$PATH"
      return 0
    fi
    warn "uv tool install ast-grep-cli failed; trying fallback installers..."
  fi

  if command -v npm >/dev/null 2>&1; then
    log "Installing ast-grep via npm (@ast-grep/cli)..."
    if [ -w "$(npm prefix -g)/lib/node_modules" ] 2>/dev/null; then
      npm install -g @ast-grep/cli
    else
      $sudo_cmd npm install -g @ast-grep/cli
    fi
    return 0
  fi

  if command -v cargo >/dev/null 2>&1; then
    log "Installing ast-grep via cargo..."
    cargo install ast-grep --locked
    return 0
  fi

  warn "Could not install ast-grep automatically (uv, npm, and cargo all unavailable or failed). Download a release binary from https://github.com/ast-grep/ast-grep/releases."
}

install_linux() {
  if ! command -v apt-get >/dev/null 2>&1; then
    echo "Error: unsupported Linux distribution (apt-get not found). Install rg, ast-grep, gh, jq, uv, and node manually, then run ./sync.sh." >&2
    exit 1
  fi

  if [ -d "$HOME/.local/bin" ]; then
    export PATH="$HOME/.local/bin:$PATH"
  fi
  load_nvm_if_present

  local sudo_cmd=""
  if [ "$(id -u)" -ne 0 ]; then
    sudo_cmd="sudo"
  fi

  local apt_packages=()
  command -v curl >/dev/null 2>&1 || apt_packages+=(curl)
  command -v rg >/dev/null 2>&1 || apt_packages+=(ripgrep)
  command -v jq >/dev/null 2>&1 || apt_packages+=(jq)
  if [ "$SKIP_NODE" -eq 0 ] && ! command -v node >/dev/null 2>&1; then
    apt_packages+=(nodejs npm)
  fi

  local need_gh=0
  if ! command -v gh >/dev/null 2>&1; then
    need_gh=1
  fi

  if [ "${#apt_packages[@]}" -gt 0 ] || [ "$need_gh" -eq 1 ]; then
    log "Updating apt package index..."
    $sudo_cmd apt-get update
  fi

  if [ "${#apt_packages[@]}" -gt 0 ]; then
    log "Installing Linux packages via apt: ${apt_packages[*]}"
    $sudo_cmd apt-get install -y "${apt_packages[@]}"
  fi

  if [ "$need_gh" -eq 1 ]; then
    ensure_gh_apt_repo "$sudo_cmd"
    log "Installing GitHub CLI (gh)..."
    $sudo_cmd apt-get install -y gh
  fi

  if ! command -v uv >/dev/null 2>&1 || ! command -v uvx >/dev/null 2>&1; then
    log "Installing uv / uvx..."
    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$PATH"
  fi

  install_ast_grep_linux "$sudo_cmd"

  # Ensure user-local tools are discoverable in non-login shells and MCP host processes
  local bin_name
  for bin_name in uv uvx ast-grep; do
    if [ -x "$HOME/.local/bin/$bin_name" ] && [ ! -e "/usr/local/bin/$bin_name" ]; then
      log "Symlinking $HOME/.local/bin/$bin_name -> /usr/local/bin/$bin_name"
      $sudo_cmd ln -sf "$HOME/.local/bin/$bin_name" "/usr/local/bin/$bin_name"
    fi
  done
}

OS="$(uname -s)"
case "$OS" in
  Darwin)
    install_macos
    ;;
  Linux)
    install_linux
    ;;
  *)
    echo "Error: unsupported OS: $OS" >&2
    exit 1
    ;;
esac

if [ "$SKIP_SYNC" -eq 0 ]; then
  log ""
  log "Running sync.sh..."
  if [ "${#SYNC_ARGS[@]}" -gt 0 ]; then
    "$REPO_DIR/sync.sh" "${SYNC_ARGS[@]}"
  else
    "$REPO_DIR/sync.sh"
  fi
fi

log ""
log "Bootstrap complete. Run ./doctor.sh to verify your setup."
