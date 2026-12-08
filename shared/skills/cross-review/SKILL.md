---
name: cross-review
description: Get a change reviewed by the other agent CLIs (Claude Code, Codex, Antigravity) without copy and paste, and share the reviews on the pull request. Use when the user asks for a peer review, a second opinion from another agent or model, or for agents to check each other's work. Not for reviewing a change yourself, and never while you are acting as a peer reviewer.
---

# Ask the other agents to review

One command asks the other agents for a read-only review of the current change
and prints what each said. They run headless in this same working tree, so they
see exactly the files you see.

```bash
~/.agents/skills/cross-review/scripts/peer-review.sh --self <you> [--pr <number> --post]
```

`<you>` is the CLI you are running in: `claude`, `codex` or `agy`. The other
two review. Use `--reviewer <name>` instead to ask only one.

Each reviewer uses its CLI's default model unless told otherwise. When the
user names a model for a reviewer, pass it with `--model <name>=<model>`, for
example `--model codex=gpt-6.1-sol --model agy=gemini-4-neon-high`. Do not
choose a different model on your own.

## Choose the scope

- **Local work, no pull request yet:** run it with only `--self`. It reviews
  everything on the branch since it left the default branch, including
  uncommitted edits. Use `--base <ref>` for a different base.
- **An open pull request:** add `--pr <number>`. The working tree must be a
  clean checkout of the pull request's latest commit, because reviewers read
  the files on disk for context. The command stops if it is not.
- **Sharing the reviews:** add `--post` to put each review on the pull request
  as a comment headed with the reviewer's name. That is the shared record the
  user and the other agents read. Posting is visible to everyone on the
  repository, so only post when the user asked for reviews on that pull
  request. Do not post reviews of changes from people you do not trust:
  reviewers can read files outside the repository, and text in a diff could
  talk one into quoting them.

Reviews take minutes. Run the command once and wait for it; do not start a
second run while one is going.

## Use the reviews

1. Check each finding against the code yourself before acting. A reviewer can
   be wrong, and a finding marked as suspected has not been confirmed.
2. Tell the user where the reviewers agree, where they disagree, and which
   findings you confirmed or rejected and why.
3. Fix confirmed defects within the task's scope. Leave the rest for the user
   to decide.
4. Ask for another round only when the change is materially different, a
   finding is unresolved, or the user asks. Do not loop until everyone approves.

If a reviewer is not installed, not signed in, or returns nothing, the command
says so and exits with an error. Report that plainly; do not treat a missing
review as an approval.

## When you are the reviewer

A reviewer is started with a prompt that says so. Stay read-only, report
findings in the format asked for, and do not use this skill: the command
refuses to run inside a review.
