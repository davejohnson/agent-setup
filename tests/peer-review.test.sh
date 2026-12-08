#!/usr/bin/env bash
# Tests for shared/skills/cross-review/scripts/peer-review.sh using stand-in
# agent CLIs, so no real agent or network is used. Run: ./tests/peer-review.test.sh

set -uo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$REPO_DIR/shared/skills/cross-review/scripts/peer-review.sh"

sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
stubs="$sandbox/bin"
project="$sandbox/project"
mkdir -p "$stubs" "$sandbox/home" "$project"

# A stand-in agent. STUB_<NAME>_MODE picks its behavior: ok (default),
# noverdict, midverdict, fail, sleep or stubborn (ignores a polite stop).
# Codex writes its answer to the -o file; the others print it. Each call's
# arguments are appended to $STUB_ARGS_LOG.
write_stub() {
  cat > "$stubs/$1" <<'EOF'
#!/usr/bin/env bash
name="$(basename "$0")"
upper="$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')"
mode_var="STUB_${upper}_MODE"
mode="${!mode_var:-ok}"
printf '%s: %s\n' "$name" "$*" >> "$STUB_ARGS_LOG"
if [ "$name" = "codex" ] && [ "${1:-}" = "mcp" ]; then
  printf '%s\n' "${STUB_CODEX_MCP_JSON:-[]}"
  exit 0
fi
if [ "$name" = "codex" ] && [ "${1:-}" = "debug" ]; then
  printf '%s\n' '{"models":[{"slug":"gpt-6.2-sol","visibility":"list","description":"Fast model."},{"slug":"gpt-6.2-astra","visibility":"list","description":"Most capable."},{"slug":"gpt-6.1-sol","visibility":"list","description":"Previous generation model."},{"slug":"hidden-one","visibility":"hide","description":"Hidden."}]}'
  exit 0
fi
if [ "$name" = "agy" ] && [ "${1:-}" = "models" ]; then
  printf 'Fetching available models...\n'
  printf 'gemini-4-neon-medium\tGemini 4 Neon (Medium)\ngemini-4-neon-xhigh\tGemini 4 Neon (XHigh)\ngemini-4-hydrogen-medium\tGemini 4 Hydrogen (Medium)\n'
  exit 0
fi
out=""
previous=""
for argument in "$@"; do
  [ "$previous" = "-o" ] && out="$argument"
  previous="$argument"
done
[ -n "${CROSS_REVIEW_ACTIVE:-}" ] || { echo "guard variable missing" >&2; exit 9; }
case "$mode" in
  fail) echo "stub failure" >&2; exit 3 ;;
  sleep) sleep 30 ;;
  stubborn) trap '' TERM; while :; do sleep 1; done ;;
esac
body="Finding from $name."
case "$mode" in
  noverdict) ;;
  blank) body="   " ;;
  midverdict) body="$body
I cannot say VERDICT: approve until I see more." ;;
  *) body="$body
VERDICT: approve" ;;
esac
if [ -n "$out" ]; then printf '%s\n' "$body" > "$out"; else printf '%s\n' "$body"; fi
EOF
  chmod +x "$stubs/$1"
}
for agent in claude codex agy; do write_stub "$agent"; done

# A stand-in gh: reports $STUB_GH_HEAD as the pull request's head, returns a
# fixed diff, and saves each posted comment under $STUB_GH_COMMENTS.
cat > "$stubs/gh" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
  "pr view") printf '%s\n' "$STUB_GH_HEAD" ;;
  "pr diff") printf 'diff --git a/file.txt b/file.txt\n+change\n' ;;
  "pr comment")
    [ -z "${STUB_GH_COMMENT_FAIL:-}" ] || exit 1
    shift 3
    [ "$1" = "--body-file" ] || exit 2
    mkdir -p "$STUB_GH_COMMENTS"
    cp "$2" "$STUB_GH_COMMENTS/$(basename "$2")"
    ;;
  *) exit 2 ;;
esac
EOF
chmod +x "$stubs/gh"

git -C "$project" init -q
git -C "$project" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m base
git -C "$project" update-ref refs/remotes/origin/main HEAD
printf 'change\n' > "$project/file.txt"
git -C "$project" add file.txt
git -C "$project" -c user.name=t -c user.email=t@example.com commit -q -m change

failures=0
output=""
status=0

# Runs the script in the test project with only the stand-ins on PATH.
run() {
  output="$(cd "$project" && env -u CROSS_REVIEW_ACTIVE HOME="$sandbox/home" \
    PATH="$stubs:/usr/bin:/bin" STUB_ARGS_LOG="$sandbox/args.log" \
    STUB_GH_HEAD="$(git -C "$project" rev-parse HEAD)" \
    STUB_GH_COMMENTS="$sandbox/comments" "$@" 2>&1)"
  status=$?
}

check() {
  local label="$1" condition="$2"
  if eval "$condition"; then
    printf 'ok   %s\n' "$label"
  else
    printf 'FAIL %s\n     status=%s\n' "$label" "$status"
    printf '%s\n' "$output" | sed 's/^/     | /'
    failures=$((failures + 1))
  fi
}

has() { printf '%s' "$output" | grep -qF -- "$1"; }
count() { printf '%s' "$output" | grep -cF -- "$1"; }

run "$SCRIPT" --self claude
check "asks the other two agents and succeeds" \
  '[ "$status" -eq 0 ] && has "Peer review by codex" && has "Finding from agy." && ! has "Peer review by claude"'

run "$SCRIPT" --reviewer codex --reviewer codex
check "a repeated reviewer is asked once" '[ "$status" -eq 0 ] && [ "$(count "Peer review by codex")" -eq 1 ]'

: > "$sandbox/args.log"
run env CROSS_REVIEW_AGY_MODEL=neon-env "$SCRIPT" --reviewer claude --reviewer codex --reviewer agy \
  --model claude=opus-x --model codex=sol-x
check "each reviewer gets the model chosen for it" \
  '[ "$status" -eq 0 ] && grep -q -- "--model opus-x" "$sandbox/args.log" && grep -q "^codex: exec .* -m sol-x " "$sandbox/args.log" && grep -q "^agy: --mode plan .*--model neon-env -p" "$sandbox/args.log" && has "Peer review by codex (sol-x)"'

: > "$sandbox/args.log"
run "$SCRIPT" --reviewer claude --reviewer codex --reviewer agy
check "with no level, reviewers use the standard models" \
  '[ "$status" -eq 0 ] && has "Level: standard" && grep -q -- "--model sonnet" "$sandbox/args.log" && grep -q "^codex: exec .* -m gpt-6.2-sol -c model_reasoning_effort=high " "$sandbox/args.log" && grep -q "^agy: .*--model gemini-4-neon-medium -p" "$sandbox/args.log"'

: > "$sandbox/args.log"
run "$SCRIPT" --reviewer claude --reviewer codex --level light
check "a light review uses the light models" \
  '[ "$status" -eq 0 ] && grep -q -- "--model haiku" "$sandbox/args.log" && grep -q "model_reasoning_effort=low" "$sandbox/args.log" && has "Peer review by codex (gpt-6.2-sol, low effort)"'

: > "$sandbox/args.log"
printf '# risky places\nfile.*\n' > "$project/.cross-review-sensitive"
git -C "$project" add .cross-review-sensitive
git -C "$project" -c user.name=t -c user.email=t@example.com commit -q -m sensitive
run "$SCRIPT" --reviewer claude --reviewer codex --level light
check "a sensitive path raises a light review to deep" \
  '[ "$status" -eq 0 ] && has "Level: deep (raised from light: file.txt matches sensitive path" && grep -q -- "--model fable" "$sandbox/args.log" && grep -q -- "-m gpt-6.2-astra -c model_reasoning_effort=max" "$sandbox/args.log"'

: > "$sandbox/args.log"
run "$SCRIPT" --reviewer codex --level light --model codex=chosen-by-user
check "a named model wins over the level" '[ "$status" -eq 0 ] && grep -q -- "-m chosen-by-user " "$sandbox/args.log"'
git -C "$project" rm -q .cross-review-sensitive
git -C "$project" -c user.name=t -c user.email=t@example.com commit -q -m "drop sensitive list"

for n in $(seq 1 450); do printf 'line %s\n' "$n"; done > "$project/big.txt"
run "$SCRIPT" --reviewer codex --level light
check "a large change raises a light review to standard" '[ "$status" -eq 0 ] && has "Level: standard (raised from light: 4"'
rm "$project/big.txt"

run "$SCRIPT" --check-models
check "the shipped tiers match the stand-in catalogs" '[ "$status" -eq 0 ] && has "matches what the installed CLIs offer"'

printf 'deep codex gpt-9-gone max\nlight codex gpt-6.1-sol low\n' > "$sandbox/old-tiers.conf"
run env CROSS_REVIEW_TIERS="$sandbox/old-tiers.conf" "$SCRIPT" --check-models
check "a removed or aging model in the tiers is reported" \
  '[ "$status" -ne 0 ] && has "outdated: deep codex uses gpt-9-gone" && has "aging: light codex uses gpt-6.1-sol"'

run "$SCRIPT" --list-models
check "the live model list hides models a CLI does not list" '[ "$status" -eq 0 ] && has "gpt-6.2-astra" && has "gemini-4-neon-xhigh" && ! has "hidden-one"'

run "$SCRIPT" --self claude --model nobody=x
check "a model for an unknown reviewer is refused" '[ "$status" -ne 0 ] && has "unknown reviewer: nobody"'

run env STUB_CODEX_MODE=fail "$SCRIPT" --self claude
check "a failing reviewer makes the run fail" '[ "$status" -ne 0 ] && has "no review: codex" && has "Finding from agy."'

run env STUB_AGY_MODE=noverdict "$SCRIPT" --self claude
check "a reply without a verdict is not a review" '[ "$status" -ne 0 ] && has "incomplete: agy"'

run env STUB_CODEX_MODE=blank "$SCRIPT" --self claude
check "a blank reply is incomplete and the other review is still shown" \
  '[ "$status" -ne 0 ] && has "incomplete: codex" && has "Finding from agy."'

run env STUB_AGY_MODE=midverdict "$SCRIPT" --self claude
check "a verdict mentioned mid-reply is not a verdict" '[ "$status" -ne 0 ] && has "incomplete: agy"'

: > "$sandbox/args.log"
run env STUB_CODEX_MCP_JSON='[{"name":"deploy-tool","enabled":false},{"name":"fetch","enabled":false}]' "$SCRIPT" --reviewer codex
check "Codex reviews with every MCP server switched off" \
  '[ "$status" -eq 0 ] && grep -q "^codex: exec -s read-only .*mcp_servers.deploy-tool.enabled=false .*mcp_servers.fetch.enabled=false" "$sandbox/args.log"'

run env STUB_CODEX_MCP_JSON='[{"name":"deploy-tool","enabled":true}]' "$SCRIPT" --reviewer codex
check "Codex does not review if an MCP server stays enabled" '[ "$status" -ne 0 ] && has "still enabled"'

: > "$sandbox/args.log"
run "$SCRIPT" --reviewer claude --reviewer agy
check "Claude gets only reading tools and agy runs in plan mode" \
  '[ "$status" -eq 0 ] && grep -q "^claude: -p " "$sandbox/args.log" && grep -q -- "--tools Read,Grep,Glob --strict-mcp-config" "$sandbox/args.log" && grep -q "^agy: --mode plan" "$sandbox/args.log"'

mv "$stubs/agy" "$sandbox/agy.off"
run "$SCRIPT" --self claude
check "a missing reviewer makes the run fail" '[ "$status" -ne 0 ] && has "skipped: agy" && has "Finding from codex."'
mv "$sandbox/agy.off" "$stubs/agy"

run env CROSS_REVIEW_ACTIVE=1 "$SCRIPT" --self claude
check "a reviewer cannot request reviews" '[ "$status" -ne 0 ] && has "must not request reviews"'

started_at=$(date +%s)
run env STUB_CODEX_MODE=sleep CROSS_REVIEW_TIMEOUT=2 "$SCRIPT" --reviewer codex
elapsed=$(( $(date +%s) - started_at ))
check "a stalled reviewer is stopped at the time limit" '[ "$status" -ne 0 ] && [ "$elapsed" -lt 20 ]'

started_at=$(date +%s)
run env STUB_AGY_MODE=stubborn CROSS_REVIEW_TIMEOUT=2 "$SCRIPT" --reviewer agy
elapsed=$(( $(date +%s) - started_at ))
check "a reviewer that ignores a polite stop is still stopped" '[ "$status" -ne 0 ] && [ "$elapsed" -lt 20 ]'

mkdir -p "$project/.cross-review"
printf 'mine\n' > "$project/.cross-review/keep.txt"
run "$SCRIPT" --self claude
check "other files in .cross-review survive and run files are removed" \
  '[ "$status" -eq 0 ] && [ -f "$project/.cross-review/keep.txt" ] && [ -z "$(find "$project/.cross-review" -name "run.*")" ]'
rm -rf "$project/.cross-review"

run git -C "$project" status --porcelain
check "the working tree stays clean" '[ -z "$output" ]'

run "$SCRIPT" --self claude --post
check "--post needs a pull request" '[ "$status" -ne 0 ] && has "--post needs --pr"'

exclude_file="$project/.git/info/exclude"
printf '*.local' > "$exclude_file"
run "$SCRIPT" --self claude
check "the Git exclude file keeps its existing rule" \
  '[ "$status" -eq 0 ] && grep -qxF "*.local" "$exclude_file" && grep -qxF "/.cross-review/" "$exclude_file"'

head_commit="$(git -C "$project" rev-parse HEAD)"
rm -rf "$sandbox/comments"
run "$SCRIPT" --self claude --pr 7 --post
check "reviews are posted to the pull request with reviewer and commit" \
  '[ "$status" -eq 0 ] && [ "$(ls "$sandbox/comments" | wc -l)" -eq 2 ] && grep -q "Peer review by codex" "$sandbox/comments/codex.comment.md" && grep -q "$head_commit" "$sandbox/comments/agy.comment.md"'

rm -rf "$sandbox/comments"
run env STUB_AGY_MODE=noverdict "$SCRIPT" --self claude --pr 7 --post
check "an incomplete review is never posted" \
  '[ "$status" -ne 0 ] && [ -f "$sandbox/comments/codex.comment.md" ] && [ ! -f "$sandbox/comments/agy.comment.md" ]'

run env STUB_GH_COMMENT_FAIL=1 "$SCRIPT" --reviewer codex --pr 7 --post
check "a failed post makes the run fail" '[ "$status" -ne 0 ] && has "could not post"'

run env STUB_GH_HEAD=0000000000000000000000000000000000000000 "$SCRIPT" --self claude --pr 7
check "a pull request that is not checked out is refused" '[ "$status" -ne 0 ] && has "check out pull request #7 first"'

printf 'stray\n' > "$project/stray.txt"
run "$SCRIPT" --self claude --pr 7
check "a pull request review needs a clean working tree" '[ "$status" -ne 0 ] && has "uncommitted or untracked"'
rm "$project/stray.txt"

git -C "$project" update-ref refs/remotes/origin/main HEAD
run "$SCRIPT" --self claude
check "nothing to review is an error" '[ "$status" -ne 0 ] && has "nothing to review"'

if [ "$failures" -gt 0 ]; then
  printf '\n%s test(s) failed\n' "$failures"
  exit 1
fi
printf '\nAll tests passed\n'
