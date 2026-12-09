#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0

pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '[PASS] %s\n' "$*"
}

warn() {
  WARN_COUNT=$((WARN_COUNT + 1))
  printf '[WARN] %s\n' "$*"
}

fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf '[FAIL] %s\n' "$*"
}

skip() {
  printf '[SKIP] %s\n' "$*"
}

check_cmd() {
  local cmd="$1"
  local required="${2:-required}"
  local resolved
  if resolved="$(command -v "$cmd" 2>/dev/null)"; then
    pass "$cmd -> $resolved"
  elif [ "$required" = "optional" ]; then
    local nvm_dir="${NVM_DIR:-$HOME/.nvm}"
    if { [ "$cmd" = "node" ] || [ "$cmd" = "npx" ]; } && [ -s "$nvm_dir/nvm.sh" ]; then
      warn "$cmd not found on current PATH (optional; nvm detected at $nvm_dir — likely available in interactive shells)"
    else
      warn "$cmd not found on PATH (optional)"
    fi
  else
    fail "$cmd not found on PATH (run ./bootstrap.sh)"
  fi
}

check_symlink() {
  local dst="$1"
  local expected_src="$2"
  if [ -L "$dst" ]; then
    local actual
    actual="$(readlink "$dst")"
    if [ "$actual" = "$expected_src" ]; then
      pass "$dst -> $expected_src"
    else
      fail "$dst points to $actual (expected $expected_src)"
    fi
  elif [ -e "$dst" ]; then
    fail "$dst exists as a regular file/directory, not a symlink to $expected_src (run ./sync.sh)"
  else
    fail "$dst is missing (expected symlink to $expected_src; run ./sync.sh)"
  fi
}

check_copied_file() {
  local dst="$1"
  local expected_src="$2"
  if [ -L "$dst" ]; then
    fail "$dst is a symlink (Codex ignores symlinked .rules files; run ./sync.sh)"
  elif [ ! -f "$dst" ]; then
    fail "$dst is missing (run ./sync.sh)"
  elif cmp -s "$expected_src" "$dst"; then
    pass "$dst matches $expected_src (regular file)"
  else
    fail "$dst differs from $expected_src (run ./sync.sh)"
  fi
}

check_skills_dir() {
  local target_skills_dir="$1"
  local skill_dir
  for skill_dir in "$REPO_DIR"/shared/skills/*; do
    [ -d "$skill_dir" ] || continue
    [ -f "$skill_dir/SKILL.md" ] || continue
    local skill_name
    skill_name="$(basename "$skill_dir")"
    case "$skill_name" in
      hypervibe|hypervibe-architecture) continue ;;
    esac
    check_symlink "$target_skills_dir/$skill_name" "$skill_dir"
  done
}

check_permissions_merged() {
  local src_json="$1"
  local dst_settings="$2"
  local label="$3"

  if ! command -v jq >/dev/null 2>&1; then
    warn "Cannot inspect $label permissions without jq"
    return 0
  fi

  if [ ! -f "$dst_settings" ]; then
    fail "$dst_settings does not exist (run ./sync.sh)"
    return 0
  fi

  if [ ! -r "$dst_settings" ]; then
    warn "$dst_settings is not readable from this environment; verify manually"
    return 0
  fi

  if ! jq empty "$dst_settings" >/dev/null 2>&1; then
    fail "$dst_settings contains invalid JSON"
    return 0
  fi

  local missing
  missing="$(
    jq -r --slurpfile src "$src_json" '
      . as $doc
      | (
          ["allow", "ask", "deny"][]
          | . as $k
          | ($doc.permissions[$k] // []) as $cur
          | ($src[0][$k] // [])[]
          | . as $item
          | select(($cur | index($item)) == null)
          | "\($k): \($item)"
        ),
        (
          select($src[0].defaultMode != null and ($doc.permissions.defaultMode == null or $doc.permissions.defaultMode == "" or $doc.permissions.defaultMode == "default" or ($src[0].defaultMode == "auto" and $doc.permissions.defaultMode == "acceptEdits")))
          | "defaultMode: \($src[0].defaultMode)"
        ),
        (
          select($src[0].agentMode != null and ($doc.agentMode == null or $doc.agentMode == "" or $doc.agentMode == "default" or ($src[0].agentMode == "auto" and $doc.agentMode == "accept-edits")))
          | "agentMode: \($src[0].agentMode)"
        )
    ' "$dst_settings"
  )"

  local obsolete
  obsolete="$(
    jq -r --slurpfile src "$src_json" '
      . as $doc
      | ["allow", "ask", "deny"][]
      | . as $k
      | ($doc.permissions[$k] // []) as $cur
      | ($src[0].remove[$k] // []) as $rem
      | $cur[]
      | . as $item
      | select(($rem | index($item)) != null)
      | "\($k): \($item)"
    ' "$dst_settings"
  )"

  if [ -z "$missing" ] && [ -z "$obsolete" ]; then
    pass "$label permissions merged in $dst_settings"
  else
    if [ -n "$missing" ]; then
      local count
      count="$(printf '%s\n' "$missing" | wc -l | tr -d ' ')"
      fail "$label is missing $count permission setting(s) in $dst_settings (run ./sync.sh)"
    fi
    if [ -n "$obsolete" ]; then
      local obsolete_count
      obsolete_count="$(printf '%s\n' "$obsolete" | wc -l | tr -d ' ')"
      fail "$label still has $obsolete_count obsolete permission rule(s) in $dst_settings (run ./sync.sh)"
    fi
  fi
}

printf '=== Prerequisites ===\n'
check_cmd rg required
check_cmd ast-grep required
check_cmd gh required
check_cmd jq required
check_cmd uv required
check_cmd uvx required
check_cmd node optional
check_cmd npx optional

# Verify uvx is visible to non-login shells / MCP hosts
if command -v uvx >/dev/null 2>&1; then
  if env PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin" command -v uvx >/dev/null 2>&1; then
    pass "uvx is on standard non-login PATH"
  else
    warn "uvx is not in /usr/local/bin or /opt/homebrew/bin; non-login MCP hosts may not find it"
  fi
fi

printf '\n=== GitHub Auth ===\n'
if command -v gh >/dev/null 2>&1; then
  if gh auth status >/dev/null 2>&1; then
    pass "gh auth status succeeded"
  else
    warn "gh is not authenticated (run: gh auth login)"
  fi
else
  warn "Skipping gh auth check (gh not installed)"
fi

printf '\n=== Shared (~/.agents) ===\n'
if [ -d "$HOME/.agents/.git" ]; then
  warn "$HOME/.agents/.git still exists (legacy agents repo checkout)"
fi
check_symlink "$HOME/.agents/guidance" "$REPO_DIR/shared/guidance"
check_skills_dir "$HOME/.agents/skills"

printf '\n=== Antigravity (agy) ===\n'
if command -v agy >/dev/null 2>&1 || [ -d "$HOME/.gemini" ]; then
  check_symlink "$HOME/.gemini/config/AGENTS.md" "$REPO_DIR/shared/AGENTS.md"
  check_skills_dir "$HOME/.gemini/config/skills"
  check_symlink "$HOME/.gemini/config/mcp_config.json" "$REPO_DIR/agy/mcp_config.json"
  check_permissions_merged "$REPO_DIR/agy/permissions.json" "$HOME/.gemini/antigravity-cli/settings.json" "agy"
  if [ "$(uname -s)" = "Linux" ] && command -v unshare >/dev/null 2>&1; then
    if unshare --user true >/dev/null 2>&1; then
      pass "Linux unprivileged user namespaces available (supports agy auto mode)"
    else
      warn "Linux unprivileged user namespaces are blocked; agy auto mode requires them (check kernel.apparmor_restrict_unprivileged_userns)"
    fi
  fi
else
  skip "agy not installed"
fi

printf '\n=== Codex ===\n'
if command -v codex >/dev/null 2>&1 || [ -d "$HOME/.codex" ]; then
  check_symlink "$HOME/.codex/AGENTS.md" "$REPO_DIR/shared/AGENTS.md"
  if [ -f "$REPO_DIR/shared/guidance/bug-fixes.md" ]; then
    check_symlink "$HOME/.codex/guidance/bug-fixes.md" "$REPO_DIR/shared/guidance/bug-fixes.md"
  fi
  check_copied_file "$HOME/.codex/rules/agent-setup.rules" "$REPO_DIR/codex/agent-setup.rules"
  if command -v codex >/dev/null 2>&1; then
    if codex mcp get fetch >/dev/null 2>&1; then
      pass "codex fetch MCP server registered"
    else
      fail "codex fetch MCP server not registered (run ./sync.sh)"
    fi
  else
    warn "codex binary not on PATH; skipped MCP check"
  fi
else
  skip "codex not installed"
fi

printf '\n=== Claude Code ===\n'
if command -v claude >/dev/null 2>&1 || [ -d "$HOME/.claude" ]; then
  check_symlink "$HOME/.claude/CLAUDE.md" "$REPO_DIR/shared/AGENTS.md"
  check_skills_dir "$HOME/.claude/skills"
  check_permissions_merged "$REPO_DIR/claude/permissions.json" "$HOME/.claude/settings.json" "claude"
else
  skip "claude not installed"
fi

printf '\n=== Cross-review models ===\n'
peer_review="$REPO_DIR/shared/skills/cross-review/scripts/peer-review.sh"
if model_report="$("$peer_review" --check-models 2>&1)"; then
  pass "review level models are all offered by the installed CLIs"
else
  while IFS= read -r model_line; do
    case "$model_line" in
      outdated:*|aging:*) warn "${model_line} (update shared/skills/cross-review/tiers.conf; see: peer-review.sh --list-models)" ;;
    esac
  done <<MODELS
$model_report
MODELS
fi

printf '\nSummary: %d passed, %d warning(s), %d failed\n' "$PASS_COUNT" "$WARN_COUNT" "$FAIL_COUNT"
if [ "$FAIL_COUNT" -gt 0 ]; then
  exit 1
fi
