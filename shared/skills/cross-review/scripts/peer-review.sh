#!/usr/bin/env bash
# Ask the other agent CLIs (claude, codex, agy) for a read-only review of the
# current change, and optionally post each review to the pull request.

set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  peer-review.sh --self <claude|codex|agy> [--pr <number> [--post]] [--base <ref>]
  peer-review.sh --reviewer <name> [--reviewer <name>...] [--pr <number> [--post]] [--base <ref>]

  --self <name>      The agent asking. Every other installed agent reviews.
  --reviewer <name>  Ask only this agent. Repeatable. Overrides --self.
  --pr <number>      Review this pull request's diff instead of local changes.
  --post             With --pr: post each review as a pull request comment.
  --base <ref>       Local mode: compare against this ref (default: the
                     remote's default branch).
  --model <name>=<model>
                     Model for one reviewer, for example codex=gpt-6.1-sol or
                     agy=gemini-4-neon-high. Repeatable. Without it each
                     reviewer uses its CLI's own default model.

Run it from inside the repository. Without --pr it reviews everything on the
current branch since it left the base, including uncommitted changes.

Reviewers run headless and read-only, in parallel. Their reviews are printed
to stdout. A reviewer cannot itself request reviews.

Environment:
  CROSS_REVIEW_TIMEOUT       Seconds allowed per reviewer (default 1200).
  CROSS_REVIEW_CLAUDE_MODEL  Default model for the claude reviewer.
  CROSS_REVIEW_CODEX_MODEL   Default model for the codex reviewer.
  CROSS_REVIEW_AGY_MODEL     Default model for the agy reviewer.
EOF
}

die() {
  printf 'peer-review: %s\n' "$*" >&2
  exit 1
}

is_agent() {
  case "$1" in
    claude|codex|agy) return 0 ;;
    *) return 1 ;;
  esac
}

find_bin() {
  local found
  found="$(command -v "$1" 2>/dev/null || true)"
  if [ -z "$found" ] && [ -x "$HOME/.local/bin/$1" ]; then
    found="$HOME/.local/bin/$1"
  fi
  [ -n "$found" ] || return 1
  printf '%s\n' "$found"
}

if [ -n "${CROSS_REVIEW_ACTIVE:-}" ]; then
  die "this agent is already acting as a peer reviewer; reviewers must not request reviews"
fi

model_claude="${CROSS_REVIEW_CLAUDE_MODEL:-}"
model_codex="${CROSS_REVIEW_CODEX_MODEL:-}"
model_agy="${CROSS_REVIEW_AGY_MODEL:-}"

model_for() {
  case "$1" in
    claude) printf '%s' "$model_claude" ;;
    codex) printf '%s' "$model_codex" ;;
    agy) printf '%s' "$model_agy" ;;
  esac
}

self=""
reviewers=""
pr=""
base=""
post=0

while [ $# -gt 0 ]; do
  case "$1" in
    --self)
      [ $# -ge 2 ] || die "--self needs a name"
      self="$2"
      shift 2
      ;;
    --reviewer)
      [ $# -ge 2 ] || die "--reviewer needs a name"
      reviewers="$reviewers $2"
      shift 2
      ;;
    --pr)
      [ $# -ge 2 ] || die "--pr needs a number"
      pr="$2"
      shift 2
      ;;
    --base)
      [ $# -ge 2 ] || die "--base needs a ref"
      base="$2"
      shift 2
      ;;
    --model)
      [ $# -ge 2 ] || die "--model needs <name>=<model>"
      model_name="${2%%=*}"
      model_value="${2#*=}"
      case "$2" in
        *=*) ;;
        *) die "--model needs <name>=<model>, for example codex=gpt-6.1-sol" ;;
      esac
      is_agent "$model_name" || die "--model names an unknown reviewer: $model_name"
      case "$model_value" in
        ""|-*) die "--model needs a model name after $model_name=" ;;
      esac
      case "$model_name" in
        claude) model_claude="$model_value" ;;
        codex) model_codex="$model_value" ;;
        agy) model_agy="$model_value" ;;
      esac
      shift 2
      ;;
    --post)
      post=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown argument: $1 (see --help)"
      ;;
  esac
done

if [ -n "$pr" ]; then
  case "$pr" in
    *[!0-9]*|"") die "--pr must be a pull request number" ;;
  esac
  [ -z "$base" ] || die "--base only applies without --pr"
fi
if [ "$post" -eq 1 ] && [ -z "$pr" ]; then
  die "--post needs --pr"
fi

if [ -z "$reviewers" ]; then
  [ -n "$self" ] || die "say who is asking with --self, or name reviewers with --reviewer"
  is_agent "$self" || die "--self must be claude, codex or agy"
  for candidate in claude codex agy; do
    [ "$candidate" = "$self" ] || reviewers="$reviewers $candidate"
  done
fi
unique_reviewers=""
for reviewer in $reviewers; do
  is_agent "$reviewer" || die "unknown reviewer: $reviewer"
  case " $unique_reviewers " in
    *" $reviewer "*) ;;
    *) unique_reviewers="$unique_reviewers $reviewer" ;;
  esac
done
reviewers="$unique_reviewers"

root="$(git rev-parse --show-toplevel 2>/dev/null)" || die "run this from inside a Git repository"
cd "$root"

# Scratch files live inside the worktree so every reviewer can read them
# without extra permissions, and are hidden from git status.
exclude_file="$(git rev-parse --git-path info/exclude)"
mkdir -p "$(dirname "$exclude_file")"
if ! grep -qxF '/.cross-review/' "$exclude_file" 2>/dev/null; then
  # Start on a new line even when the file does not end with one.
  if [ -s "$exclude_file" ] && [ -n "$(tail -c 1 "$exclude_file")" ]; then
    printf '\n' >> "$exclude_file"
  fi
  printf '/.cross-review/\n' >> "$exclude_file"
fi
mkdir -p "$root/.cross-review"
# One directory per run, so overlapping runs and anything else kept in
# .cross-review are left alone.
work="$(mktemp -d "$root/.cross-review/run.XXXXXX")"
work_rel=".cross-review/$(basename "$work")"

reviewer_pids=""
cleanup() {
  local pid
  for pid in $reviewer_pids; do
    stop_tree "$pid"
  done
  rm -rf "$work"
  rmdir "$root/.cross-review" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

head_sha="$(git rev-parse HEAD)"
context_note=""
if [ -n "$pr" ]; then
  command -v gh >/dev/null 2>&1 || die "gh is required for --pr"
  pr_head="$(gh pr view "$pr" --json headRefOid --jq .headRefOid)" \
    || die "could not read pull request #$pr"
  gh pr diff "$pr" > "$work/diff.patch" || die "could not read the diff of pull request #$pr"
  # The comment names the reviewed commit, so the diff must belong to it.
  [ "$(gh pr view "$pr" --json headRefOid --jq .headRefOid)" = "$pr_head" ] \
    || die "pull request #$pr changed while its diff was being read; run again"
  # Reviewers read the files on disk for context, so those must be exactly
  # the pull request's content or a verdict could rest on code that is not in it.
  [ "$pr_head" = "$head_sha" ] \
    || die "check out pull request #$pr first: it is at $pr_head but this working tree is at $head_sha"
  [ -z "$(git status --porcelain)" ] \
    || die "this working tree has uncommitted or untracked files that are not in pull request #$pr; commit, stash or remove them first"
  scope="pull request #$pr at commit $pr_head"
else
  if [ -z "$base" ]; then
    base="$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>/dev/null || true)"
    [ -n "$base" ] || base="origin/main"
  fi
  merge_base="$(git merge-base "$base" HEAD 2>/dev/null)" || die "cannot find a common ancestor with $base"
  git diff "$merge_base" > "$work/diff.patch"
  scope="local changes on $(git rev-parse --abbrev-ref HEAD) since $base, including uncommitted edits"
  untracked="$(git ls-files --others --exclude-standard)"
  if [ -n "$untracked" ]; then
    context_note="These new files are not in the diff because they are untracked; read them directly:
$untracked"
  fi
fi
[ -s "$work/diff.patch" ] || [ -n "${untracked:-}" ] || die "there is nothing to review"

cat > "$work/prompt.txt" <<EOF
You are a peer reviewer for another engineer's change. Review: $scope.

The diff is in the file $work_rel/diff.patch in this directory. Read it
first, then read the surrounding code as needed to judge it.
$context_note

Rules:
- This is read-only. Do not edit, create, delete, stage or commit anything.
- Do not ask any other agent or tool for a review.
- Look for real defects: wrong behavior, broken edge cases, security or data
  loss risks, missing or misleading tests, and broken project rules. Skip
  style preferences.
- Check a suspicion against the code before reporting it.

Reply in Markdown, under 500 words:
1. Findings, most severe first. For each: file and line, what goes wrong and
   the concrete situation that triggers it, and whether you confirmed it in
   the code or only suspect it.
2. If there are no findings, say "No blocking findings" and name what you
   checked.
3. End with exactly one line: "VERDICT: approve" or "VERDICT: changes-requested".
EOF
prompt="$(cat "$work/prompt.txt")"

timeout_seconds="${CROSS_REVIEW_TIMEOUT:-1200}"
case "$timeout_seconds" in
  *[!0-9]*|"") die "CROSS_REVIEW_TIMEOUT must be a number of seconds" ;;
esac
timeout_bin="$(command -v timeout 2>/dev/null || command -v gtimeout 2>/dev/null || true)"
kill_grace_seconds=5

# Stops a process and everything it started, insisting if it ignores the
# first request.
stop_tree() {
  local pid="$1" child
  for child in $(pgrep -P "$pid" 2>/dev/null || true); do
    stop_tree "$child"
  done
  kill -TERM "$pid" 2>/dev/null || return 0
  (
    sleep "$kill_grace_seconds"
    kill -KILL "$pid" 2>/dev/null
  ) > /dev/null 2>&1 &
}

with_timeout() {
  if [ -n "$timeout_bin" ]; then
    "$timeout_bin" -k "$kill_grace_seconds" "$timeout_seconds" "$@"
    return
  fi
  # No timeout program (stock macOS): watch the command ourselves.
  local command_pid watcher_pid status=0
  "$@" &
  command_pid=$!
  (
    sleep_pid=""
    trap '[ -z "$sleep_pid" ] || kill "$sleep_pid" 2>/dev/null; exit 0' TERM
    sleep "$timeout_seconds" &
    sleep_pid=$!
    wait "$sleep_pid" && stop_tree "$command_pid"
  ) > /dev/null 2>&1 &
  watcher_pid=$!
  wait "$command_pid" || status=$?
  kill "$watcher_pid" 2>/dev/null || true
  return "$status"
}

run_reviewer() {
  local name="$1" bin="$2"
  local out="$work/$name.md" log="$work/$name.log"
  local model
  model="$(model_for "$name")"
  local -a model_args=()
  case "$name" in
    claude)
      # Only file reading tools, and none of the user's MCP servers.
      [ -z "$model" ] || model_args=(--model "$model")
      with_timeout "$bin" -p "$prompt" --tools "Read,Grep,Glob" --strict-mcp-config \
        ${model_args[@]+"${model_args[@]}"} \
        > "$out" 2> "$log" < /dev/null
      ;;
    codex)
      # The sandbox stops file writes, but not what an MCP server can do, so
      # every configured server is switched off for this run.
      local server servers
      local -a overrides=()
      if ! servers="$("$bin" mcp list --json 2>> "$log" | jq -r '.[].name' 2>> "$log")"; then
        printf 'could not list Codex MCP servers to switch them off\n' >> "$log"
        return 1
      fi
      for server in $servers; do
        case "$server" in
          *[!A-Za-z0-9_-]*)
            printf 'cannot switch off Codex MCP server with an unusual name: %s\n' "$server" >> "$log"
            return 1
            ;;
        esac
        # A server from config.toml takes a plain off switch. One that comes
        # from a plugin has no entry there, so it needs a whole disabled entry.
        # Use whichever form Codex accepts for this server.
        local form accepted=""
        for form in "mcp_servers.$server.enabled=false" \
          "mcp_servers.$server={command=\"/usr/bin/false\",enabled=false}"; do
          if "$bin" mcp list --json -c "$form" > /dev/null 2>&1; then
            accepted="$form"
            break
          fi
        done
        if [ -z "$accepted" ]; then
          printf 'could not switch off Codex MCP server %s\n' "$server" >> "$log"
          return 1
        fi
        overrides+=(-c "$accepted")
      done
      # Confirm the switches took effect before trusting them.
      if ! "$bin" mcp list --json ${overrides[@]+"${overrides[@]}"} 2>> "$log" \
        | jq -e 'all(.[]; .enabled == false)' > /dev/null 2>> "$log"; then
        printf 'a Codex MCP server is still enabled, so no review was run\n' >> "$log"
        return 1
      fi
      [ -z "$model" ] || model_args=(-m "$model")
      with_timeout "$bin" exec -s read-only --ephemeral --color never --disable apps \
        ${model_args[@]+"${model_args[@]}"} \
        ${overrides[@]+"${overrides[@]}"} -o "$out" "$prompt" \
        >> "$log" 2>&1 < /dev/null
      ;;
    agy)
      # A refused tool ends agy's headless run with no output, so steer it
      # away from the shell. Codex is not told this: it reads files through
      # its sandboxed shell. agy's -p takes the prompt as its value, so it
      # must come last.
      local agy_prompt="$prompt

Use only your file reading and searching tools. Do not run shell commands: nobody is present to approve one, and a refused command ends the review with no output."
      [ -z "$model" ] || model_args=(--model "$model")
      with_timeout "$bin" --mode plan --print-timeout "${timeout_seconds}s" \
        ${model_args[@]+"${model_args[@]}"} -p "$agy_prompt" \
        > "$out" 2> "$log" < /dev/null
      ;;
  esac
}

export CROSS_REVIEW_ACTIVE=1

started=""
skipped=""
for reviewer in $reviewers; do
  if bin="$(find_bin "$reviewer")"; then
    run_reviewer "$reviewer" "$bin" &
    printf '%s\n' "$!" > "$work/$reviewer.pid"
    reviewer_pids="$reviewer_pids $!"
    started="$started $reviewer"
  else
    skipped="$skipped $reviewer"
  fi
done
[ -n "$started" ] || die "none of the requested reviewers are installed:$skipped"

printf 'Reviewing %s\n' "$scope" >&2
printf 'Waiting for:%s\n' "$started" >&2

failed=""
for reviewer in $started; do
  status=0
  reviewer_pid="$(cat "$work/$reviewer.pid")"
  wait "$reviewer_pid" || status=$?
  # It has finished, so cleanup must not signal that process ID again.
  remaining_pids=""
  for pid in $reviewer_pids; do
    [ "$pid" = "$reviewer_pid" ] || remaining_pids="$remaining_pids $pid"
  done
  reviewer_pids="$remaining_pids"
  reviewer_label="$reviewer"
  [ -z "$(model_for "$reviewer")" ] || reviewer_label="$reviewer ($(model_for "$reviewer"))"
  printf '\n===== Peer review by %s =====\n' "$reviewer_label"
  if [ "$status" -ne 0 ] || [ ! -s "$work/$reviewer.md" ]; then
    failed="$failed $reviewer"
    printf '(no review: %s exited with status %s)\n' "$reviewer" "$status"
    tail -n 5 "$work/$reviewer.log" 2>/dev/null | sed 's/^/  /' || true
    continue
  fi
  cat "$work/$reviewer.md"
  printf '\n'
  # The last non-blank line must be the verdict itself; mentioning one
  # mid-reply does not count. Markdown emphasis around it is tolerated.
  last_line="$({ grep -v '^[[:space:]]*$' "$work/$reviewer.md" || true; } | tail -n 1 \
    | tr -d '*_`' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
  if [ "$last_line" != "VERDICT: approve" ] && [ "$last_line" != "VERDICT: changes-requested" ]; then
    failed="$failed $reviewer"
    printf '(incomplete: %s gave no verdict, so this is not a finished review)\n' "$reviewer"
    continue
  fi
  if [ "$post" -eq 1 ]; then
    {
      printf '### Peer review by %s\n\n' "$reviewer_label"
      printf 'Reviewed commit `%s`. Automated read-only review requested through the cross-review skill.\n\n' "$head_sha"
      cat "$work/$reviewer.md"
    } > "$work/$reviewer.comment.md"
    if gh pr comment "$pr" --body-file "$work/$reviewer.comment.md" >/dev/null; then
      printf '(posted to pull request #%s)\n' "$pr"
    else
      failed="$failed $reviewer"
      printf '(could not post to pull request #%s)\n' "$pr"
    fi
  fi
done

for reviewer in $skipped; do
  printf '\n===== Peer review by %s =====\n(skipped: %s is not installed here)\n' "$reviewer" "$reviewer"
done

if [ -n "$failed" ] || [ -n "$skipped" ]; then
  printf '\npeer-review: no usable review from:%s%s\n' "$failed" "$skipped" >&2
  exit 1
fi
