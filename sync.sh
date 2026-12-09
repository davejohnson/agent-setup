#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
BACKUP_ROOT="$HOME/.agent-setup-backups/$(date +%Y%m%d-%H%M%S)"
BACKUP_USED=0
DRY_RUN=0
WITH_CLAUDE_FETCH_MCP=0

usage() {
  cat <<'EOF'
Usage: ./sync.sh [options]

Idempotently syncs shared rules, guidance, skills, MCP configs, and read-only
permission policies from this repository into installed agent CLIs (agy, codex,
claude).

Options:
  --dry-run                Show what would change without modifying $HOME
  --with-claude-fetch-mcp  Also register the uvx fetch MCP server in Claude Code
  -h, --help               Show this help message
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)
      DRY_RUN=1
      ;;
    --with-claude-fetch-mcp)
      WITH_CLAUDE_FETCH_MCP=1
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

backup_existing() {
  local dst="$1"
  local rel="${dst#"$HOME"/}"
  if [ "$rel" = "$dst" ]; then
    rel="${dst#/}"
  fi
  local backup_dst="$BACKUP_ROOT/$rel"

  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] backup $dst -> $backup_dst"
    return 0
  fi

  mkdir -p "$(dirname "$backup_dst")"
  mv "$dst" "$backup_dst"
  BACKUP_USED=1
  log "Backed up $dst -> $backup_dst"
}

link_path() {
  local src="$1"
  local dst="$2"

  if [ ! -e "$src" ]; then
    warn "Source path does not exist, skipping: $src"
    return 0
  fi

  if [ -L "$dst" ]; then
    local current_target
    current_target="$(readlink "$dst")"
    if [ "$current_target" = "$src" ]; then
      return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
      log "[dry-run] relink $dst -> $src (was $current_target)"
      return 0
    fi
    mkdir -p "$(dirname "$dst")"
    ln -sfn "$src" "$dst"
    log "Updated symlink $dst -> $src"
    return 0
  fi

  if [ -e "$dst" ]; then
    backup_existing "$dst"
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] link $dst -> $src"
    return 0
  fi

  mkdir -p "$(dirname "$dst")"
  ln -s "$src" "$dst"
  log "Linked $dst -> $src"
}

merge_permissions() {
  local src_json="$1"
  local dst_settings="$2"
  local default_mode="${3:-644}"

  if ! command -v jq >/dev/null 2>&1; then
    warn "jq is not installed; skipping permission merge into $dst_settings (run ./bootstrap.sh)"
    return 0
  fi

  if [ ! -f "$src_json" ]; then
    warn "Permissions file not found: $src_json"
    return 0
  fi

  local src_policy
  src_policy="$(jq -c '{
    agentMode: (.agentMode // null),
    defaultMode: (.defaultMode // null),
    allow: (.allow // []),
    ask: (.ask // []),
    deny: (.deny // []),
    remove: {
      allow: (.remove.allow // []),
      ask: (.remove.ask // []),
      deny: (.remove.deny // [])
    }
  }' "$src_json")"

  local existed=0
  local existing_json="{}"
  if [ -f "$dst_settings" ]; then
    existed=1
    if ! jq empty "$dst_settings" >/dev/null 2>&1; then
      warn "Invalid JSON in $dst_settings; refusing to overwrite"
      return 1
    fi
    existing_json="$(cat "$dst_settings")"
  fi

  local change_counts
  change_counts="$(
    printf '%s\n' "$existing_json" | jq -r --argjson src "$src_policy" '
      . as $doc
      | (
          ["allow", "ask", "deny"]
          | map(
              . as $k
              | ($doc.permissions[$k] // []) as $cur
              | ($src[$k] // [])
              | map(. as $item | select(($cur | index($item)) == null))
              | length
            )
          | add
        )
        + (if ($src.defaultMode != null and ($doc.permissions.defaultMode == null or $doc.permissions.defaultMode == "" or $doc.permissions.defaultMode == "default" or ($src.defaultMode == "auto" and $doc.permissions.defaultMode == "acceptEdits"))) then 1 else 0 end)
        + (if ($src.agentMode != null and ($doc.agentMode == null or $doc.agentMode == "" or $doc.agentMode == "default" or ($src.agentMode == "auto" and $doc.agentMode == "accept-edits"))) then 1 else 0 end)
      | . as $add_count
      | (
          ["allow", "ask", "deny"]
          | map(
              . as $k
              | ($doc.permissions[$k] // []) as $cur
              | ($src.remove[$k] // []) as $rem
              | $cur
              | map(. as $item | select(($rem | index($item)) != null))
              | length
            )
          | add
        )
      | "\($add_count) \(.)"
    '
  )"
  local missing_count remove_count
  read -r missing_count remove_count <<< "$change_counts"

  if [ "$existed" -eq 1 ] && [ "$missing_count" -eq 0 ] && [ "$remove_count" -eq 0 ]; then
    return 0
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] update $dst_settings from $src_json (add $missing_count, remove $remove_count)"
    return 0
  fi

  mkdir -p "$(dirname "$dst_settings")"
  local tmp_file
  tmp_file="$(mktemp "$(dirname "$dst_settings")/.agent-setup.XXXXXX")"

  printf '%s\n' "$existing_json" | jq --argjson src "$src_policy" '
    (if ($src.agentMode != null and (.agentMode == null or .agentMode == "" or .agentMode == "default" or ($src.agentMode == "auto" and .agentMode == "accept-edits"))) then
       .agentMode = $src.agentMode
     else
       .
     end)
    | .permissions = (.permissions // {})
    | if ($src.defaultMode != null and (.permissions.defaultMode == null or .permissions.defaultMode == "" or .permissions.defaultMode == "default" or ($src.defaultMode == "auto" and .permissions.defaultMode == "acceptEdits"))) then
        .permissions.defaultMode = $src.defaultMode
      else
        .
      end
    | reduce ["allow", "ask", "deny"][] as $k (.;
        ($src.remove[$k] // []) as $rem
        | ($src[$k] // []) as $add
        | if (.permissions[$k] != null and ($rem | length) > 0) then
            .permissions[$k] = (.permissions[$k] | map(. as $item | select(($rem | index($item)) == null)))
          else
            .
          end
        | if ($add | length) > 0 then
            .permissions[$k] = (
              ((.permissions[$k] // []) + $add)
              | reduce .[] as $item ([]; if (index($item) != null) then . else . + [$item] end)
            )
          else
            .
          end
      )
  ' > "$tmp_file"

  if [ "$existed" -eq 1 ]; then
    local mode=""
    if stat -f '%Lp' "$dst_settings" >/dev/null 2>&1; then
      mode="$(stat -f '%Lp' "$dst_settings")"
    elif stat -c '%a' "$dst_settings" >/dev/null 2>&1; then
      mode="$(stat -c '%a' "$dst_settings")"
    fi
    if [ -n "$mode" ]; then
      chmod "$mode" "$tmp_file"
    fi
  else
    chmod "$default_mode" "$tmp_file"
  fi

  mv "$tmp_file" "$dst_settings"
  if [ "$missing_count" -gt 0 ] && [ "$remove_count" -gt 0 ]; then
    log "Merged $missing_count and removed $remove_count obsolete permission rule(s) in $dst_settings"
  elif [ "$remove_count" -gt 0 ]; then
    log "Removed $remove_count obsolete permission rule(s) from $dst_settings"
  else
    log "Merged $missing_count permission rule(s) into $dst_settings"
  fi
}

sync_skills_into() {
  local target_skills_dir="$1"

  if [ "$DRY_RUN" -eq 0 ]; then
    mkdir -p "$target_skills_dir"
  fi

  local skill_dir
  for skill_dir in "$REPO_DIR"/shared/skills/*; do
    [ -d "$skill_dir" ] || continue
    [ -f "$skill_dir/SKILL.md" ] || continue
    local skill_name
    skill_name="$(basename "$skill_dir")"
    case "$skill_name" in
      hypervibe|hypervibe-architecture) continue ;;
    esac
    link_path "$skill_dir" "$target_skills_dir/$skill_name"
  done
}

copy_file() {
  local src="$1"
  local dst="$2"

  if [ ! -f "$src" ]; then
    warn "Source file does not exist, skipping: $src"
    return 0
  fi

  if [ -f "$dst" ] && [ ! -L "$dst" ] && cmp -s "$src" "$dst"; then
    return 0
  fi

  if [ "$DRY_RUN" -eq 1 ]; then
    if [ -L "$dst" ]; then
      log "[dry-run] replace symlink $dst with regular file copied from $src"
    else
      log "[dry-run] copy $src -> $dst"
    fi
    return 0
  fi

  mkdir -p "$(dirname "$dst")"
  local tmp_file
  tmp_file="$(mktemp "$(dirname "$dst")/.agent-setup.XXXXXX")"
  cp "$src" "$tmp_file"
  chmod 644 "$tmp_file"
  mv -f "$tmp_file" "$dst"
  log "Synced regular file $dst from $src"
}

# 1. Shared ~/.agents layer (guidance + Codex-native skill directory)
if [ -d "$HOME/.agents/.git" ]; then
  warn "$HOME/.agents is still a git repo (legacy agents checkout); replaced entries will be backed up under $HOME/.agent-setup-backups/"
fi

if [ "$DRY_RUN" -eq 0 ]; then
  mkdir -p "$HOME/.agents"
fi
link_path "$REPO_DIR/shared/guidance" "$HOME/.agents/guidance"
sync_skills_into "$HOME/.agents/skills"

# 2. Antigravity (agy)
if command -v agy >/dev/null 2>&1 || [ -d "$HOME/.gemini" ]; then
  log "Configuring agy..."
  link_path "$REPO_DIR/shared/AGENTS.md" "$HOME/.gemini/config/AGENTS.md"
  sync_skills_into "$HOME/.gemini/config/skills"
  link_path "$REPO_DIR/agy/mcp_config.json" "$HOME/.gemini/config/mcp_config.json"
  merge_permissions "$REPO_DIR/agy/permissions.json" "$HOME/.gemini/antigravity-cli/settings.json" 600
else
  log "Skipping agy (not installed)"
fi

# 3. Codex CLI
if command -v codex >/dev/null 2>&1 || [ -d "$HOME/.codex" ]; then
  log "Configuring codex..."
  link_path "$REPO_DIR/shared/AGENTS.md" "$HOME/.codex/AGENTS.md"
  if [ -f "$REPO_DIR/shared/guidance/bug-fixes.md" ]; then
    link_path "$REPO_DIR/shared/guidance/bug-fixes.md" "$HOME/.codex/guidance/bug-fixes.md"
  fi
  # Codex ignores symlinked .rules files inside a real ~/.codex/rules directory,
  # so copy agent-setup.rules as a regular file.
  copy_file "$REPO_DIR/codex/agent-setup.rules" "$HOME/.codex/rules/agent-setup.rules"

  if command -v codex >/dev/null 2>&1; then
    if ! command -v uvx >/dev/null 2>&1; then
      warn "uvx not found on PATH; skipping codex fetch MCP registration (run ./bootstrap.sh first)"
    elif codex mcp get fetch >/dev/null 2>&1; then
      : # already configured
    elif [ "$DRY_RUN" -eq 1 ]; then
      log "[dry-run] codex mcp add fetch -- uvx mcp-server-fetch"
    else
      codex mcp add fetch -- uvx mcp-server-fetch
      log "Registered fetch MCP server in codex"
    fi
  fi
else
  log "Skipping codex (not installed)"
fi

# 4. Claude Code
if command -v claude >/dev/null 2>&1 || [ -d "$HOME/.claude" ]; then
  log "Configuring claude..."
  link_path "$REPO_DIR/shared/AGENTS.md" "$HOME/.claude/CLAUDE.md"
  sync_skills_into "$HOME/.claude/skills"
  merge_permissions "$REPO_DIR/claude/permissions.json" "$HOME/.claude/settings.json" 600

  if [ "$WITH_CLAUDE_FETCH_MCP" -eq 1 ]; then
    if ! command -v claude >/dev/null 2>&1; then
      warn "claude CLI not on PATH; skipping optional claude fetch MCP registration"
    elif ! command -v uvx >/dev/null 2>&1; then
      warn "uvx not found on PATH; skipping optional claude fetch MCP registration"
    elif claude mcp get fetch >/dev/null 2>&1; then
      : # already configured
    elif [ "$DRY_RUN" -eq 1 ]; then
      log "[dry-run] claude mcp add --scope user fetch -- uvx mcp-server-fetch"
    else
      claude mcp add --scope user fetch -- uvx mcp-server-fetch
      log "Registered fetch MCP server in claude"
    fi
  fi
else
  log "Skipping claude (not installed)"
fi

if [ "$BACKUP_USED" -eq 1 ]; then
  log "Backups saved under $BACKUP_ROOT"
fi
log "Sync complete."
