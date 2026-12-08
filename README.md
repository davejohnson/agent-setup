# agent-setup

Portable dotfiles-style repository for managing shared rules, engineering guidance, skills, MCP servers, read-only permissions, and CLI prerequisites across **Antigravity (`agy`)**, **Codex (`codex`)**, and **Claude Code (`claude`)** on macOS and Linux (including Spark).

## Layout

```text
agent-setup/
├── README.md                 # Fresh-machine, migration, & update instructions
├── bootstrap.sh              # Installs prerequisites (macOS / Linux) + runs sync.sh
├── sync.sh                   # Idempotent: symlinks rules/skills, registers MCPs, merges permissions
├── doctor.sh                 # Verifies tools on PATH, symlinks, MCPs, permissions, and gh auth
├── shared/
│   ├── AGENTS.md             # Single global rules file (tool-agnostic)
│   ├── guidance/             # Shared engineering references -> ~/.agents/guidance
│   └── skills/               # Shared Agent Skills (SKILL.md folders)
├── agy/
│   ├── mcp_config.json       # -> ~/.gemini/config/mcp_config.json
│   └── permissions.json      # jq-merged into ~/.gemini/antigravity-cli/settings.json
├── codex/
│   └── agent-setup.rules     # -> ~/.codex/rules/agent-setup.rules
└── claude/
    └── permissions.json      # jq-merged into ~/.claude/settings.json
```

## How one repo maps onto all three agents

| Layer | Source in repo | `agy` | `codex` | `claude` |
| --- | --- | --- | --- | --- |
| Global rules | `shared/AGENTS.md` | `~/.gemini/config/AGENTS.md` | `~/.codex/AGENTS.md` | `~/.claude/CLAUDE.md` |
| Shared guidance | `shared/guidance/` | `~/.agents/guidance` | `~/.agents/guidance` (+ `~/.codex/guidance/bug-fixes.md`) | `~/.agents/guidance` |
| Shared skills | `shared/skills/<name>` | `~/.gemini/config/skills/<name>` | `~/.agents/skills/<name>` | `~/.claude/skills/<name>` |
| Web fetch MCP | `uvx mcp-server-fetch` | `~/.gemini/config/mcp_config.json` | `codex mcp add fetch -- uvx mcp-server-fetch` | Built-in `WebSearch` + `WebFetch` (optional `--with-claude-fetch-mcp`) |
| Read-only `gh`, routine `git`, & web policies | Per-tool policy file | `jq`-merged into `~/.gemini/antigravity-cli/settings.json` (`.permissions.allow`/`ask`) | Symlinked to `~/.codex/rules/agent-setup.rules` (preserves `default.rules`) | `jq`-merged into `~/.claude/settings.json` (`.permissions.allow`/`ask`) |

### Safety guarantees

- **No secrets in git**: Machine-local settings and auth files (`~/.gemini/antigravity-cli/settings.json`, `~/.claude/settings.json`, `~/.claude.json`, `~/.codex/config.toml`, `~/.codex/rules/default.rules`) are never committed or replaced wholesale.
- **Non-destructive backups**: Before replacing any existing non-symlink file or directory, `sync.sh` moves it to `~/.agent-setup-backups/<timestamp>/...` (outside `skills/` and `rules/` directories so agents never load backup copies).
- **Graceful per-machine setup**: `sync.sh` only configures CLIs that are installed (or already have a home config directory).
- **External skills preserved**: Shared skills are symlinked per-skill into `~/.agents/skills/`, `~/.gemini/config/skills/`, and `~/.claude/skills/`, so external CLIs (such as `hypervibe install codex`) can still install their own skills alongside yours.

## Prerequisites (`bootstrap.sh`)

| Tool | Purpose | macOS (Homebrew) | Debian/Ubuntu Linux (Spark) |
| --- | --- | --- | --- |
| `rg` (ripgrep) | Fast, low-token text search | `brew install ripgrep` | `apt-get install ripgrep` |
| `ast-grep` | Structural AST code lookups | `brew install ast-grep` | `uv tool install ast-grep-cli` + `/usr/local/bin/ast-grep` symlink (or `npm`/`cargo`) |
| `gh` | Standalone GitHub queries | `brew install gh` | `apt-get install gh` (adds GitHub apt repo if needed) |
| `jq` | Idempotent JSON permission merging | `brew install jq` | `apt-get install jq` |
| `uv` / `uvx` | Runs `mcp-server-fetch` in an isolated env | `brew install uv` | Official installer + `/usr/local/bin/uvx` symlink |
| `node` / `npx` | Optional JS MCPs (skip with `--skip-node`) | `brew install node` | `apt-get install nodejs npm` |

## Usage

### Fresh machine / new user

```bash
git clone git@github.com:davejohnson/agent-setup.git ~/projects/agent-setup
cd ~/projects/agent-setup
./bootstrap.sh   # installs prerequisites + runs ./sync.sh
./doctor.sh      # verifies PATH, symlinks, MCPs, permissions, and gh auth
```

If `gh` is not authenticated yet:

```bash
gh auth login
```

### Existing machine update (macOS or Spark)

```bash
cd ~/projects/agent-setup && git pull && ./sync.sh && ./doctor.sh
```

### Useful flags

```bash
./sync.sh --dry-run                 # Preview changes without modifying $HOME
./sync.sh --with-claude-fetch-mcp   # Also register uvx fetch MCP in Claude Code
./bootstrap.sh --skip-node          # Skip installing Node.js if managed via nvm/fnm
./bootstrap.sh --skip-sync          # Only install CLI prerequisites
```

### Migrating from an existing `~/.agents` git checkout

If a machine previously cloned `davejohnson/agents` directly into `~/.agents`:

1. Ensure any local changes in `~/.agents` are committed or copied into `agent-setup/shared/`.
2. Remove the old `~/.agents` checkout (or move it aside, e.g. `mv ~/.agents ~/.agents.legacy`), preserving any externally installed skills like `hypervibe` if needed.
3. Run `./bootstrap.sh` (or `./sync.sh`) from `~/projects/agent-setup`, then `./doctor.sh`.
