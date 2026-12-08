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
# noverdict, fail or sleep. Codex writes its answer to the -o file; the others
# print it.
write_stub() {
  cat > "$stubs/$1" <<'EOF'
#!/usr/bin/env bash
name="$(basename "$0")"
upper="$(printf '%s' "$name" | tr '[:lower:]' '[:upper:]')"
mode_var="STUB_${upper}_MODE"
mode="${!mode_var:-ok}"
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
esac
body="Finding from $name."
[ "$mode" = "noverdict" ] || body="$body
VERDICT: approve"
if [ -n "$out" ]; then printf '%s\n' "$body" > "$out"; else printf '%s\n' "$body"; fi
EOF
  chmod +x "$stubs/$1"
}
for agent in claude codex agy; do write_stub "$agent"; done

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
    PATH="$stubs:/usr/bin:/bin" "$@" 2>&1)"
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

run env STUB_CODEX_MODE=fail "$SCRIPT" --self claude
check "a failing reviewer makes the run fail" '[ "$status" -ne 0 ] && has "no review: codex" && has "Finding from agy."'

run env STUB_AGY_MODE=noverdict "$SCRIPT" --self claude
check "a reply without a verdict is not a review" '[ "$status" -ne 0 ] && has "incomplete: agy"'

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

git -C "$project" update-ref refs/remotes/origin/main HEAD
run "$SCRIPT" --self claude
check "nothing to review is an error" '[ "$status" -ne 0 ] && has "nothing to review"'

if [ "$failures" -gt 0 ]; then
  printf '\n%s test(s) failed\n' "$failures"
  exit 1
fi
printf '\nAll tests passed\n'
