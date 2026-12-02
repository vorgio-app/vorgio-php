---
name: implement-step
description: "Implement exactly ONE step of an issue's plan (plans/issues/<id>-<slug>.md), self-review the diff, write the handoff report into the work log, then STOP. May write production code, tests and ordinary migrations. Triggered ONLY when the user explicitly types /implement-step, /implement-step <id>, or asks to 'implement the next step' / 'address the review findings'. Second gate of the controlled loop; follows /plan-issue or a rework verdict, precedes /review-step."
license: MIT
disable-model-invocation: true
metadata:
    author: snagio
---

# Implement one plan step

Implement a single step, review your own diff as the reviewer will, write the report
into the work log, stop. Never sweep multiple steps. The report in the log — not what
you print — is what `/review-step` reads, possibly in a fresh session.

Issue id: `$ARGUMENTS` — the issue's **full** id, all 36 characters, exactly as
copied from the board (empty → use `-`; the marker then names the issue). Below,
`<id>` means that value. Never shorten it to a prefix: UUIDv7 ids share their first
characters for a minute at a time, and the helper refuses anything shorter.
File reads go through
`bash .claude/scripts/issue-loop.sh`; never open the plan or the log whole.

## Step 1 — Bind the session and find the step

```bash
bash .claude/scripts/issue-loop.sh stamp <id>            # re-arms the gate for this session
bash .claude/scripts/issue-loop.sh phase <id>            # must print "implement"
bash .claude/scripts/issue-loop.sh index <id>
bash .claude/scripts/issue-loop.sh current <id>          # → N
bash .claude/scripts/issue-loop.sh last <id> N           # none | started | reviewed
```

If `phase` prints anything but `implement`, say so and name the command it printed.
Then pick the mode:

| `last` | mode |
|---|---|
| `none` | **fresh** — a step nobody has started |
| `started` | **resume** — a step begun in an earlier session and never reported; reuse its `base_sha`, show `git diff --stat <base_sha>` and continue from there |
| `reviewed` (verdict `rework`) | **rework** — address only the 🔴 findings of the last review |

**Dirty tree check (fresh mode only).** If `git status --porcelain` is not empty and
the previous step's `approved` section carries no `commit:` line, stop and tell the
user: the previous step was never committed, so this step's diff would include it.

## Step 2 — Read exactly what you need

```bash
bash .claude/scripts/issue-loop.sh header <id>           # context, decisions, acceptance criteria
bash .claude/scripts/issue-loop.sh step <id> N           # the one step block
bash .claude/scripts/issue-loop.sh section <id> N reviewed   # rework mode: the 🔴 list
```

Plus the conventions sections, by heading (`Non-negotiables`, `Framework correctness`,
`Tests & hygiene`, `Static analysis`; `UI / template rules` when the step touches UI) —
one call per heading, never the whole file:

```bash
bash .claude/scripts/issue-loop.sh conv "Non-negotiables"
```

For a UI step, only the surface-map rows of the surfaces it names (the plan's
`Walkthrough:` line and control inventory say which):

```bash
bash .claude/scripts/issue-loop.sh surface "<surface>"
```

Every `- **Also:**` line in the step block is part of this step's scope: a
carry-forward an earlier step attached here because this step works in that file
anyway. Fix it like the rest of the step, with its test, and list it under
`### Changed`.

## Step 3 — Mark the step started, before the first edit

Fresh mode: flip the step's marker `⬜ todo` → `🔨 in progress` **with the Edit tool**
(never sed — the gate hook watches Edit), then record the base commit:

```bash
bash .claude/scripts/issue-loop.sh append <id> "Step N — started" <<MD
base_sha: $(git rev-parse HEAD)
mode: fresh
MD
```

Rework and resume modes reuse the existing `base_sha`
(`bash .claude/scripts/issue-loop.sh base-sha <id> N`) — the review diff must
cover the whole step, not just the latest fix.

## Step 4 — Implement

Write the code and tests for **this step only**, honouring every non-negotiable. In
rework mode, address each 🔴 finding and nothing else. A 🔴 that lists options is the
user's call: ask with `AskUserQuestion` before touching code. **Running as a subagent**
(`/work-issue --auto`), you cannot ask: stop before touching code and return
`NEEDS DECISION:` with the question and its options as your whole answer — the
orchestrator asks the user, logs the `Decision` and starts you again. Decisions the
user makes on the way are logged the moment they are made:

```bash
bash .claude/scripts/issue-loop.sh append <id> "Decision" <<'MD'
<question> → <answer> (<why>)
MD
```

**Inserting a step** (the user chose it for a 🔴, e.g. a security finding too big to
fix alongside): add a `### Step Nb — <goal> — ⬜ todo` block right after this step
with the Edit tool, in the plan grammar, log the `Decision`, and re-sync the board so
the new step appears without losing the ticked ones:

```bash
bash .claude/scripts/issue-loop.sh board-steps <id> | bash .claude/scripts/snagio plan-steps <id> --steps-file=-
```

The rework of this step then records the finding as "moved to Step Nb". That is the
only way scope enters a running plan mid-loop — by the user's decision, never on
your own.

Do not touch the issue's status (`/work-issue`) and do not report progress to Snagio
(`/approve-step` ticks a step off once it is verified).

## Step 5 — Verify

Run the step's **Verify** commands exactly as written, plus the formatter/linter on the
changed files (from `## Tests & hygiene`). Keep the output lines you will quote.

**Only the tests of the change, never a complete suite** — not PHP, not JS, not e2e,
not "to be sure", not in the background, not when a Verify line, a convention or a
pressure-test question asks for it. The touched and new test files, a `--filter`, the
one e2e spec of the surface. A Verify line that names a complete suite: run this
step's tests instead and write `Verify narrowed: <what ran instead>` in the report.
Spell test paths out as arguments, several files in **one** call — never a loop or a
shell variable: the hook reads the command text and refuses a path it cannot see.
The scoped-tests hook refuses a complete suite anyway; the complete backend / unit suite
runs once, by the user, before the resolve.

The reviewer re-runs only the fast checks when the code it reviews is **exactly** the
code your Verify commands ran on — so the last thing before the report is the tree hash
of that state:

```bash
bash .claude/scripts/issue-loop.sh tree      # → quote it as `tree: <hash>` under ### Verification
```

Take it after the **last** Verify run. Changed a single line afterwards (self-review,
walkthrough finding, formatter)? Run the Verify commands again first, then take the
hash. A hash that does not describe the verified code makes the reviewer skip a check
that was never run on it.

**Slow commands carry their own hash.** An end-to-end spec, or anything that boots a
browser or a server, is logged with the tree it ran on — run `issue-loop.sh tree`
right after it and append it: `<command> → <result line> · tree <hash>`. After a later
change, re-run every fast command (test filters cost seconds), but a slow one only when
`bash .claude/scripts/issue-loop.sh tree-diff <its hash>` lists a file it can load.
It cannot load, and its result therefore still holds for:
- a test file of **another** runner — a Pest / PHPUnit test for an e2e spec, an e2e
  spec for a Pest run — but never a shared helper, fixture, factory, seeder or the
  runner's config, which both sides load;
- Markdown the app does not serve — `CHANGELOG.md`, `README*`, `.claude/` — but never
  a docs folder the app renders (a help or docs page reads it).
Keep its line and tree, and add why: `· tree <hash> (unaffected: only
tests/Feature/FooTest.php changed)`. Anything else in the list → run it again and log
the new tree.

Then run the command under `## Static analysis` over the **whole project** and quote its
result line under `### Verification`. First `bash .claude/scripts/issue-loop.sh warm-wait`:
it returns at once, or waits for the background warm-up `/work-issue` started so the two
runs do not fight over the result cache. The step goes to review only when it is green.
Fix every error at its cause — also one in a file this step never touched, since a type
you changed is how it got there. Never add a baseline entry or an ignore comment, and
never widen a type to make an error go away. An error that already existed before this
step and that you cannot fix within the step: stop and ask the user. A command of
`none — <reason>` is skipped with that reason quoted. If the section is missing or still
reads `- Command: …`, stop: tell the user to fill in `## Static analysis` in
`.claude/issue-conventions.md` (the installer appends the stub with examples) and do not
hand the step to review.

## Step 6 — Self-review, as the reviewer will

This is the step that removes review rounds. Mark new files so the diff shows them,
then read your own diff with the conventions open:

```bash
git add -N .
git diff <base_sha>
```

Fix **now** everything you would flag in someone else's diff: names, duplicated
literals, missing docblocks, a test that asserts too little, dead code, an unguarded
edge, a message that lies about what the code does. Re-run the Verify commands after
fixing. What remains is either fine or a genuine question for the reviewer — write it
down in the self-critique, do not leave it for the review to find.

A defect you notice **outside the step's goal** follows the reviewer's rules (Step 3
of `/review-step`), so it is decided the same way on both sides:

- in a file this step touches (or the same fix on a sibling surface), ≤ ~30 lines of
  production code in ≤ 2 files, with a test that fails without it, no decision
  needed, at most 5 → **fix it alongside** and list it under `### Fixed alongside`;
- a security finding is never carried forward — fix it alongside if it fits,
  otherwise stop and ask the user: fix it in this step, or insert a step `Nb`;
- it lives in a file a **later, still ⬜ todo** step lists under **Files**, and needs no
  decision → attach it there instead of carrying it to the end of the issue:

  ```bash
  bash .claude/scripts/issue-loop.sh attach <id> <M> '<bug|design|infra|debt> · <S|M|L> · `file:line` — what'
  ```

  (single quotes — in double quotes the shell would run the backticks), and log it
  under `### Carry forward` with the suffix `→ attached to Step <M>` (the triage
  skips those lines — step M owns them now);
- anything else → one line under `### Carry forward`.

## Step 7 — Short UI walkthrough (only if the step says `short`)

A test suite cannot prove a control is wired: calling a method directly passes whether
or not any button reaches it. Follow `.claude/ui-walkthrough.md` in **short-pass** mode
(~6 browser calls): open the surface, operate the control you added or changed, read
the console, reload and read the value back. The tooling probe (Step 0 of the
protocol) is skipped when `issue-loop.sh probe-fresh <tool>` exits 0. Close the browser
when you are done (Step 7 of the protocol).

A step that says `full (<surface>)` gets **no** short pass here: the reviewer's full
pass on the same surface follows directly and covers every control, yours included.
Write `UI walkthrough: deferred to the review's full pass` under `### Verification`
instead. When the step's e2e spec drives controls of that surface, add a
`### Spec coverage` list to the report — one line per control of the plan's inventory:
`<control> → <spec file> › <test title>`, or `<control> → none`. The reviewer reads each
named test and clicks only what is not covered, so an honest `none` costs a click and a
wrong mapping costs a review round.

If the host has no `## UI walkthrough` section, say so and follow the STOP
instructions in `.claude/ui-walkthrough.md` rather than skipping silently.

## Step 8 — Write the report into the log, then print a summary

Append the full report **before** you print anything (heading `Step N — implemented`,
or `Step N — reworked` in rework mode):

````bash
bash .claude/scripts/issue-loop.sh append <id> "Step N — implemented" <<'MD'
base_sha: <sha>

### Changed
- `path` — what and why (one line each)

### Fixed alongside
- none  |  `file:line` — the defect — +N/−M lines — `<test>` → result

### Carry forward
- none  |  <bug|design|infra|debt> · <S|M|L> · `file:line` — what — why not now (decision | over budget | unrelated)

### Verification
```
<command> → <result line, verbatim>
```
<slow command> → <result line, verbatim> · tree <hash taken right after it>
tree: <hash from `issue-loop.sh tree`, taken after the last Verify run>

### Self-critique
- <what you considered and rejected, and why>
- <what you are least sure about>

### Pressure-test questions for the reviewer
1. <the check that would hurt most if it failed>
2. …

#### UI walkthrough — <surface> (short pass)          ← only for `short` steps
| control | label promises | nonce | observed after | resulting URL | verdict |
|---|---|---|---|---|---|
| … | … | … | … | … | … |

Console: <verbatim>
MD
````

In rework mode the `### Changed` list maps each 🔴 finding to its fix.

Then print **at most 15 lines**: step number and goal, files touched, the verification
result, the open questions, and the closing line "Type `/review-step <id>` —
`/clear` first is fine." — or, when `bash .claude/scripts/issue-loop.sh mode <id>`
prints `auto`, "Type `/work-issue <id>` — auto mode runs the rest." (as a subagent of
`/work-issue --auto`: leave out the closing line — the orchestrator goes on by itself). Leave the marker at `🔨 in progress` and
STOP.
