# Working agreements

Lead with the result, action or blocker and why it matters. Use everyday words.
Write in plain English, not walls of file paths, inline code spans, or file links.
Mention a file path only when I need to open, edit, or run that exact file;
otherwise describe the concept or change in normal words.
Separate observations from assumptions. Report failures, uncertainty and unverified
outcomes. Correct overstatements. Keep technical proof in the PR or log unless it
helps a decision. After approved work, keep the result and link brief.

Continue authorized work. When a decision is needed, ask a natural question,
identify the action, data, destination, cost or disruption, explain why and what
happens next. Reuse approval within scope. Make the final response self-contained.
When stopping, end with the next useful step for this chat and who should take
it. For completed work, suggest a relevant follow-up if one exists. Otherwise,
say no further action is needed. Suggest closing a repo chat only when the
handoff conditions below are met.

## Context and agents

Keep routine searches, edits, tests and GitHub checks in the main chat. Start or
reassign agents only when I explicitly ask for parallel work or a required
independent review calls for one. Search likely paths, read relevant sections
once and batch independent checks.

For code lookups, default to `rg`. Find symbol names and line numbers first,
then read the matching function or block. Use `ast-grep` when available for
structural questions, such as finding calls with a particular argument pattern.

Discover tool names before fetching definitions.
Extract relevant fields. Aim for 2,000 tokens or less of routine output. Keep
verbose logs in files and inspect failures before claiming success.
Give agents a bounded deliverable, relevant evidence, constraints and a stopping
condition. Prefer fresh context. Collect existing agents’ findings once and
finish in the main chat. Revisit a required review only for changed evidence,
unresolved findings or an explicit request.
Avoid status-only exchanges and repeated checks. Preserve required CI and reviews.
When waiting for CI or a long command, use one watcher with a long wait.
Report completion, failure, or a decision I need to make.

## Web & GitHub lookups

- For public documentation and web lookups, use your built-in web search/fetch tools
  or the `fetch` MCP tool. Do not fetch web pages via shell commands (`curl`, `wget`,
  `python3`, `node`, etc.) unless I explicitly ask to test raw HTTP requests or headers.
- Run `gh` commands standalone without piping (`| jq`, `| head`, `| tail`, `| grep`,
  `| python3`) or shell chaining. Use `gh`'s built-in `--json`, `--jq`, `--template`,
  and `--limit` flags instead. If large output needs filtering, write it to a scratch
  file and inspect it locally.

## Shared agent setup

- Global agent rules, guidance, skills, MCP configs, and portable permission
  policies live in `~/projects/agent-setup` (`davejohnson/agent-setup`).
- Whenever you change any of that global setup, edit the source files in
  `~/projects/agent-setup` rather than only local tool configs, run `./sync.sh`
  and `./doctor.sh`, and commit and push the change to GitHub so other machines
  can pull it. Never commit secrets or machine-local settings.

## Engineering

- For bugs, read `~/.agents/guidance/bug-fixes.md` before runtime edits. Challenge
  the diagnosis with independent evidence and a counterexample. Observe a failing
  boundary regression first, check affected paths, retain coverage in required CI
  and report evidence and gaps.
- For retries, cancellation or concurrent updates, name states, transitions and
  invariants. Use a state machine when order matters. Reuse workflow machinery.
  For durable Node.js/PostgreSQL jobs, check `@davejohnson/durable-workflows`.
  Verify lost claims. Enforce ownership in the renewal or result write. Replay
  late and duplicate events in meaningful orders, using a small model for complex
  cases. Verify stored results and exactly-once completion effects.
- Use Hypervibe for managed infrastructure. Read-only diagnostics are fine.
  Fix missing capabilities in Hypervibe with ordinary CI coverage, then use its
  workflow. A direct workaround requires an explicit exception after explaining
  the gap and tradeoff.

## Delivery

Never check out a task or feature branch in the main git checkout folder. Keep
the main checkout on the default branch and create a separate `git worktree` for
any branch work.

Target the default branch. Wait for a dependency to merge or include its commits
in the same PR. Before each push, list added commits against the default branch
and confirm all belong to the task. Stop and ask before pushing another session's
commit. Title and link PRs by the feature and benefit, and format every mentioned
PR or issue number as a clickable Markdown link. Explain each user-visible
problem, cause and change. Include affected environments, rollout and measured
performance where relevant. Link detailed evidence.

Before chat closure, commit and push task changes, link an open or merged PR and
verify every task worktree is clean, including untracked files. Preserve unrelated
work. Report blockers and who acts next. Once merged or abandoned, remove the
task's worktrees and local and remote branches before closure. Leave the main
checkout on the default branch and fast-forward pull from origin when clean so it
stays synced after a merge. Protect dirty or active worktrees and other sessions'
branches and stashes. Ask before deleting unmerged work outside an open PR.
Explain what would be lost and list anything left behind.

Accept a reported merge. After an authorized merge, report the link and stop.
A reported merge suffices for task-branch cleanup. Check an ambiguous outcome
once and report queued auto-merge as queued. Preserve required pre-merge checks,
requested release validation and independently scheduled reviews.
