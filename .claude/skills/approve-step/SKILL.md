---
name: approve-step
description: "Close one reviewed step of an issue's plan: require an approve verdict in the work log, mark the step ✅ done, tick it off on the Snagio board and commit it — all in one helper call (`issue-loop.sh approve`). Triggered ONLY when the user explicitly types /approve-step, /approve-step <id>, or says 'approve this step' / 'looks good, mark it done'. Fourth gate of the controlled loop; follows /review-step."
license: MIT
disable-model-invocation: true
metadata:
    author: snagio
---

# Approve one reviewed step

The forked reviewer cannot wait for a human to say "looks good", so approval is its own
command. It writes no production code. Everything it changes — the plan's marker, the
board's progress bar, one commit — is done by **one helper call**, so this command
costs seconds, not a session.

Issue id: `$ARGUMENTS` — the issue's **full** id, all 36 characters, exactly as
copied from the board (empty → use `-`; the marker then names the issue). Below,
`<id>` means that value. Never shorten it to a prefix: UUIDv7 ids share their first
characters for a minute at a time, and the helper refuses anything shorter.

## Step 1 — Show what nobody else has looked at

```bash
bash .claude/scripts/issue-loop.sh current <id>              # → N
bash .claude/scripts/issue-loop.sh section <id> N reviewed   # verdict + review lists
```

Name each entry of the review's **Fixed in review** and **Fixed alongside** lists, and
of the implementer's **Fixed alongside** list (`section <id> N implemented`, or
`reworked`), in one line each. Fixed-alongside entries change behaviour outside the
step's goal; they are there on purpose, but only the reviewer has looked at them.
Skip this step when all three lists say `none`.

## Step 2 — Approve

Pick the commit subject: `<type>(<scope>): <the step's goal>`, `<type>` following the
repo's own convention (`feat`/`fix`/`chore`, or whatever `git log --oneline -5` shows),
`<scope>` the module the step touched.

```bash
bash .claude/scripts/issue-loop.sh approve <id> --subject "<type>(<scope>): <goal>"
```

The helper checks the verdict and — when the working tree carries UI changes — that
the step's log sections hold a `#### UI walkthrough` table; then it flips the marker
to `✅ done`, calls `bash .claude/scripts/snagio complete-step` once (never twice — the
server refuses a repeated title), commits (staging as `## Commit` in
`.claude/issue-conventions.md` says: `all` by default, `by-name` = only the files the
step's log names, plus plan and log), lists the fixed-alongside entries in the commit
body and records `commit: <sha>`. Every part is idempotent: after a failure, fix the
cause and run the same command again.

| exit | meaning | do |
|---|---|---|
| 0 | approved | Step 3 |
| 3 | verdict is `rework` | show the 🔴 list and ask **once** (`AskUserQuestion`) whether to approve anyway; yes → re-run with `--anyway`, no → point at `/implement-step <id>` and stop |
| 4 | no review for this step | point at `/review-step <id>` and stop |
| 5 | UI changed, no walkthrough table | do what the message says (follow `.claude/ui-walkthrough.md`), then run again — never work around it |
| 6 | `snagio complete-step` failed | show the error; fix the connection (`snagio doctor`) and run again |
| 7 | commit failed (e.g. a pre-commit hook) | show the hook output, fix what it names, run again — the step is approved only once its commit exists |

## Step 3 — Hand off

The helper's last line is `next: <phase>`.

First `bash .claude/scripts/issue-loop.sh mode <id>`. **`auto`** → for every phase the
line is "Type `/work-issue <id>` — auto mode runs the rest (`/clear` first is fine)."
Otherwise:

`implement` → "Type `/implement-step <id>` (`/clear` first is fine)."
`done` → "Every step is done — type `/work-issue <id>` to triage the carry-forwards,
reconcile and resolve."
