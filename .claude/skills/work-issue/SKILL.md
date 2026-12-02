---
name: work-issue
description: "Pick up an issue from the connected Snagio project, mark it in progress, and drive it through the /plan-issue → (/implement-step → /review-step → /approve-step)* loop, offer an optional browser test (/test-issue-in-chrome), then triage what the loop carried forward, reconcile project chores and resolve it — all via `bash .claude/scripts/snagio`. Resumable: run it again at any point (also after /clear) and it names the next command. With --auto it runs the step loop and the browser test itself (each in a fresh subagent), stops only for decisions, and remembers the mode for the whole issue (--manual switches back). Triggered when the user types /work-issue, /work-issue <id> [--auto | --manual], or asks to 'work on this issue' / 'resolve issue X' / 'what is next on this issue'."
license: MIT
metadata:
    author: snagio
---

# Work an issue end to end

Orchestrates one issue from `open` to `resolved`. This skill writes **no production
code** — the implementation happens inside the gated loop below, one step at a time,
and a PreToolUse hook (`.claude/hooks/enforce-issue-step-gate.sh`) enforces that.

Every handoff inside the loop lives in two files under `plans/issues/`, never in the
conversation:

- `<id>-<slug>.md` — the **plan** (context, decisions, steps with a status marker)
- `<id>-<slug>.log.md` — the **work log** (issue snapshot, one section per report,
  verdict and approval)

(Plans from before the full-id rule carry only eight characters in their name; the
helper finds them by the full id in their header, so they need no renaming.)

That is what makes **`/clear` between commands safe and recommended**: the next
command re-reads what it needs from the files. Run `/work-issue <id>` again after
any break and it tells you where the issue stands.

All file reads go through `bash .claude/scripts/issue-loop.sh <command> [args]` (run it
without arguments for the list). Never open a plan or log whole.

## Step 1 — Identify the issue

The arguments are `<id>`, optionally followed by `--auto` or `--manual` (see
**Autopilot** at the end). `<id>` is always the issue's **full** id — all 36 characters, as the board's copy
button and `snagio pull` give it. Never shorten it, not in a command you run and not in
a command you tell the user to type: UUIDv7 ids share their first characters for a
minute at a time, so a prefix can name several issues. `issue-loop.sh` refuses one.

If given a full id, use it. If given something shorter, do not guess — ask the user to
paste the full id from the board. Otherwise list and let the user choose:

```bash
bash .claude/scripts/snagio pull --status=open --status=in_progress --json \
  | jq '.issues[] | select(.id == "<id>") | {id, type, title, status, group, description}'
```

`--json` prints `{"issues": [...]}` — filter it with `jq` exactly like this, never a
hand-written Python parser. Without an id, drop the `jq` filter and list
`.issues[] | {id, type, status, title}`. Note the issue's `id`, `type`, `title`,
`status`, `group` and `description`.

## Step 2 — Mark it in progress (only if it is still open)

```bash
bash .claude/scripts/snagio push <id> --status=in_progress
```

Skip this when the pull already shows `in_progress` — a resumed issue must not be
pushed again.

## Step 3 — Create the work log and snapshot the issue

```bash
bash .claude/scripts/issue-loop.sh init <id> "<title>"      # prints the log path; creates it once
bash .claude/scripts/issue-loop.sh snapshot-fresh <id>   # exit 0 = snapshot from today/yesterday
```

If `snapshot-fresh` fails, append the issue as the loop will read it (≤ ~3 KB; trim a
very long description to its headings and acceptance criteria):

```bash
bash .claude/scripts/issue-loop.sh append <id> "Issue snapshot" <<'MD'
- **Id:** `<id>`
- **Type:** <type>
- **Group:** <group or —>
- **Status:** <status>
- **Title:** <title>

<description as pulled, Markdown kept>
MD
```

`/plan-issue` reads this snapshot instead of calling Snagio again.

## Step 4 — Arm the gate

```bash
bash .claude/scripts/issue-loop.sh stamp <id>
```

This writes `.claude/.work-issue-active` as `<id> <session id>`. Every loop skill
re-stamps it, and the `SessionStart` hook re-binds it after `/clear`, so the gate
follows the work.

Warm the static analysis while the issue is planned — a new worktree starts with a cold
result cache, and the first implement would otherwise wait minutes for it:

```bash
bash .claude/scripts/issue-loop.sh warm      # started | running | skipped — say nothing about it
```

Then settle the mode. A flag is recorded once, so it survives `/clear`, the browser
test and a loop command typed by hand; without a flag the recorded mode applies:

```bash
bash .claude/scripts/issue-loop.sh mode <id>          # auto | manual (manual when never set)
# only when the flag differs from what that printed:
printf -- '- **Mode:** auto\n' | bash .claude/scripts/issue-loop.sh append <id> "Mode"     # --auto
printf -- '- **Mode:** manual\n' | bash .claude/scripts/issue-loop.sh append <id> "Mode"   # --manual
```

**Auto mode** below means: the recorded mode is `auto` (a fresh `--auto` included).

## Step 5 — Tell the user the next command, then STOP

```bash
bash .claude/scripts/issue-loop.sh phase <id>
```

In **auto mode** and a phase of `implement`, `review` or `approve`: do not stop — run
the **Autopilot** loop at the end of this skill instead of the table below.

| `phase` prints | say |
|---|---|
| `plan` | "Type `/plan-issue <id>`." |
| `implement` | "Type `/implement-step <id>` — or `/work-issue <id> --auto` to run the remaining steps automatically." (the reason on stderr says whether it is a fresh step, a resume or a rework) |
| `review` | "Type `/review-step <id>`." |
| `approve` | "Type `/approve-step <id>`." |
| `done` | continue with Step 6 |

Show the step index (`bash .claude/scripts/issue-loop.sh index <id>`) so the user
sees the progress, mention that `/clear` is safe now, and stop. The loop commands are
user-typed (`disable-model-invocation: true`) — you cannot invoke them.

`/plan-issue` reports the step titles to Snagio and `/approve-step` ticks each one
off, so the issue's card grows a progress bar as the loop runs. You do not report
progress yourself.

## Step 6 — Offer the browser test (only when `phase` is `done`)

Every step is approved — the one moment the finished issue can be tested against its
acceptance criteria in a real browser before it is resolved. The test is optional.

```bash
bash .claude/scripts/issue-loop.sh browser-test <id>
```

| prints | do |
|---|---|
| `none` | offer it (below) |
| `<result> stale` | a step was approved after the last test — typically the triage's fix steps. Offer a re-run (below); the skill re-tests only the failed and blocked cases and those on changed surfaces that no later review walkthrough already covered, so a re-run is short and often touches no browser at all. |
| `blocked fresh` | the last run could not finish. Offer a re-run (below). |
| `passed fresh` · `failed fresh` · `skipped fresh` | continue with Step 7 |

**Auto mode:** do not offer, run it — Agent tool, `subagent_type: general-purpose`,
`run_in_background: false`, description `Browser test`, prompt (C) under **Autopilot**.
Its return is the skill's report: a `NEEDS DECISION:` goes to the user exactly as in the
autopilot's stop rules, then run the subagent again; any result (`PASSED`, `FAILED`,
`BLOCKED`, `SKIPPED`) → continue with Step 7. A `BLOCKED` run is not retried: show its
reason in one line and let the triage carry it.

**Manual mode:** the offer is **one** `AskUserQuestion`:

- **Test in Chrome (Recommended)** → "Type `/test-issue-in-chrome <id>` (`/clear`
  first is fine). Add `--manual` to click through the guide yourself." Then stop — the
  skill is user-typed (`disable-model-invocation: true`); you cannot invoke it.
- **Skip** → record the answer, so the offer is not repeated, and continue with Step 7:

  ```bash
  bash .claude/scripts/issue-loop.sh append <id> "Browser test" <<'MD'
  - **Result:** SKIPPED — <the user's reason, or "declined when offered">
  MD
  ```

  A skip is the answer for the whole issue: it never goes stale.

A failed test needs nothing from you here: its failing cases are carry-forwards with
`Browser test` as their source, and Step 7 triages them like every other item.

## Step 7 — Triage the carry-forwards (only when `phase` is `done`)

This is the one moment the whole issue is in view with the branch still open. The
carry-forwards were logged step by step, repeat each other, and most are small fixes
in or beside files this issue already changed. **The default is to fix them here.**
Whoever works an issue expects it to come back finished — not with a list of new
issues for defects the work itself surfaced. A follow-up issue is the exception and
has to earn its place.

If `bash .claude/scripts/issue-loop.sh triaged <id>` exits 0, the triage already
ran — and `phase` printing `done` means its fix steps are approved too. Go to Step 8;
it says what happens to a carry-forward that is not in the triage table (a browser
test re-run after the fix steps included). There is never a second triage round.

Otherwise collect the list — every item, from the plan's cut scope and every report
and review, one per line with its source (items logged `→ attached to Step <M>` are
not listed: the step they were attached to owned and fixed them):

```bash
bash .claude/scripts/issue-loop.sh carry-forwards <id>
bash .claude/scripts/snagio pull --status=open --status=in_progress --json \
  | jq '.issues[] | {id, status, title, description}'
```

1. **Clean the list before anyone sees it.** Merge duplicates (two reviews of one
   step logging the same finding is one item; three findings in one file are one fix)
   and **check each against the code on the branch now and against the board you
   just pulled** — never from memory. Whatever a later step already fixed, whatever
   is a duplicate, is already filed, or is owned by another open issue **leaves the
   list** — it never becomes a table row. An item is owned when an open issue's title
   or description covers it, and that includes **behaviour a planned issue will
   build**: in a young app most of what a walkthrough misses is a later task's
   feature, not a defect of this one. It gets one summary line under the table, ids
   or `file:line` only:
   `Already done / elsewhere: 5 fixed by later steps (…), 1 filed as <id>, 2 owned by <id>.`
   The table holds only what still needs work.
2. **Classify** what is left. There are two dispositions:
   - `fix` — the default, for every item this issue surfaced: a defect, a security
     gap, a failed browser-test case, a pre-existing bug found on a surface the issue
     touched, debt or a typo in a touched or neighbouring file, an infra or
     convention note. "Pre-existing", "not in the plan's goal" and "a file no step
     changed" are **not** reasons to file it — the walkthroughs found it because this
     issue works there.
     An item that needs a decision is still `fix`: pick the sensible default, write
     it in the `why` column (`default: refuse delete while plots exist`) and let the
     user overrule it in the one question below.
   - `file` — the exception, and only for one of two reasons, named in `why`:
     **size** — the fix is a piece of work of its own (roughly: more than one plan
     step on its own, a migration of shared data, a redesign of a flow), or
     **separate feature** — it adds behaviour nobody asked for here, on a surface this
     issue does not touch. "Unrelated" alone is not a reason; say which of the two it
     is. Expect zero or one, rarely more than two.
   An item worth no line of code is not dropped in a row of its own: it goes into the
   summary line with a three-word reason.
3. **Planning signal.** If the `fix` items need more than one step, the plan drew
   its frame too small. Name the frame it missed in one line — it is a lesson for
   the next plan, not a reason to file anything.
4. **Price it.** Give every row a cost as a fix step — `S` (≤ ~15 min: a few lines
   and a test, no new surface), `M` (~30 min: several files, or a `short` walkthrough),
   `L` (≥ ~45 min: a new surface, a new permission or a `full` walkthrough) — and write
   it into the `why` column (`… · S`). A `file` row priced `L` is what a "fix
   everything" turns into a whole extra step with its own implement, review and
   walkthrough; the user should see that before choosing.
5. **Log** it, then show the table and ask **once** (`AskUserQuestion`) whether to go
   ahead — options: as classified (Recommended) · file nothing, fix everything ·
   let me change items. Put the price of the choice into each option's description:
   the summed cost of the `fix` rows for "as classified" (`2 × S, 1 × M ≈ 1 step`),
   and for "fix everything" that sum plus every `file` row (`+ 1 × L: a new page as
   its own step ≈ +45 min`). Log any change, and every default the user overrules, as a
   `Decision`.

```bash
bash .claude/scripts/issue-loop.sh append <id> "Triage" <<'MD'
| # | item | from | disposition | why |
|---|---|---|---|---|
| 1 | <bug · `file:line` — what> | Step 3 — reviewed | fix | file changed in step 4; 1 token + test · S |
| 2 | <design · `file:line` — what> | Step 2 — reviewed | fix | default: <the decision taken> · M |
| 3 | <design · where — what> | Plan cut scope | file | size: <why it is its own piece of work> · L |

Already done / elsewhere: <n> fixed by later steps (<refs>), <n> filed as <id>  |  none
Planning signal: none  |  the plan missed <frame>
MD
```

6. **`fix` items become one fix step, not a sweep.** This skill writes no production
   code, so append a step block after the last one with the Edit tool, in the plan
   grammar (`### Step <next> — <goal naming the fixes> — ⬜ todo`, with Goal, Files,
   Verify, Review hardest, Risks, Walkthrough), one bullet per item with the test that
   pins it. **All `fix` items go into one step** — every step costs a full implement
   and review run, whatever its size. Split only when one step cannot hold them: more
   than ~6 files, two surfaces that each need a `full` walkthrough, or a security item
   big enough to deserve its own review. Then add a second step — rarely a third.
   Running out of budget is **never** a reason to turn a `fix` into `file`. Security
   items and failed browser-test cases go first. `Walkthrough: full (<surface>)` only
   when the fix step changes a control's behaviour; a label, a style or a server-side
   fix behind an unchanged control is `short` or `none`. Put them on the board without losing the
   ticked steps:

   ```bash
   bash .claude/scripts/issue-loop.sh board-steps <id> | bash .claude/scripts/snagio plan-steps <id> --steps-file=-
   ```

   Then go back to Step 5 — `phase` now prints `implement`; in auto mode the autopilot
   picks the fix steps up without a stop. A few more
   implement → review → approve rounds are the whole cost of what would otherwise
   have been several issues. Once they are approved, Step 6 comes back for a browser
   test re-run, since the fix steps changed what was tested.

No `fix` items → continue with Step 8.

## Step 8 — Reconcile

Perform the reconciliation steps listed under `## Reconciliation steps` in
`.claude/issue-conventions.md` (e.g. version bump, changelog entry, docs reindex) —
`bash .claude/scripts/issue-loop.sh conv "Reconciliation steps"`. If that section is
empty, skip this.

Then run the command under `## Static analysis` (`issue-loop.sh conv "Static analysis"`)
over the whole project, after the
reconciliation edits, and quote its result line. The issue is resolved only when it is
green: fix every error at its cause (no baseline entry, no ignore comment, no widened
type), commit the fix with the reconciliation edits, and run it again. A command of
`none — <reason>` is skipped with that reason quoted. If the section is missing or still
reads `- Command: …`, do not resolve: ask the user for the command and add the section
to `.claude/issue-conventions.md` first.

### Deploy tasks — written now, read at the next deploy

The user may deploy this issue days later, in a batch with others, and will not
remember what it needs then. So anything that has to happen **when this code reaches
production** goes into the issue's deploy-task file now, in the reconciliation commit
— never only into your closing message. Rules and kinds: `issue-loop.sh conv "Deploy
tasks"`; the file grammar: `bash .claude/scripts/deploy-tasks.sh --help`.

```bash
bash .claude/scripts/deploy-tasks.sh suspects           # changes that usually need one; "none" otherwise
bash .claude/scripts/deploy-tasks.sh path <id>          # exit 0 = this issue already has a file
```

Decide from the issue's work, not from the list alone: a one-off command (a backfill,
a correction with `--dry-run`), a new env value or config key, a scheduler, queue or
daemon change, a step on the server, a known gap someone must check by hand, a person
to tell. Migrations and what the deploy script already runs need no file. Each signal
`suspects` prints is either covered by the file or dismissed in one line of your
closing message.

When one is needed:

```bash
bash .claude/scripts/deploy-tasks.sh new <id> "<what to do, as a title>" <auto|check|manual>
# fill the file with the Edit tool: numbered steps, the literal command, what to look
# at in its output, what the task does not cover; set **Since:** to the new version
bash .claude/scripts/deploy-tasks.sh lint
```

The file ships in the reconciliation commit. In the closing message (Step 9) it gets
**one** line — `Deploy task: <path> (<kind>)` — and its content stays in the file:
whoever deploys reads it with `deploy-tasks.sh list`.

Offer the `file` items — usually none — to the user as candidates for `/issue`, one
line each with its reason (size or separate feature). Do not implement any of them.

A carry-forward the fix steps logged after the triage gets no second triage and no
question. Check it against a fresh `snagio pull` (as in Step 7, point 1): what an open
issue owns or will build is dropped. Offer one as an `/issue` candidate only if it is
a defect in what this issue's acceptance criteria promise and no open issue covers
it. Everything else is named in **one** summary line (`Noted, not filed: 8 — …`) and
the issue is resolved.

### The complete suite — once, by the user

Nobody runs a complete suite inside the loop (the scoped-tests hook refuses it), so the
resolve is the one place it runs — **by the user**, never by you, not even when asked
to "just run it" from this session's shell:

```bash
bash .claude/scripts/issue-loop.sh conv "Full suite"
```

- `- Command: none — <reason>` → quote the reason, go on.
- Section missing or still `- Command: …` → ask the user for the command of the
  complete backend / unit suite and add the section to `.claude/issue-conventions.md`
  first.
- Otherwise ask (`AskUserQuestion`): "Please run `<command>` in a terminal and tell me
  the result line." Options: green · red (paste the failures) · skip (give a reason).
  Log the answer: `issue-loop.sh append <id> "Full suite"` with `- **Result:** GREEN |
  RED | SKIPPED — <result line or reason>`.
- **Red** blocks the resolve. Failures in what this issue touched become one fix step
  (Step 7, point 6, with the failing tests as its Verify) and the loop runs it; then ask
  again. Failures this issue provably did not cause (they fail on `main` too) are the
  user's call: file them (`/issue`) and resolve, or stop.

The complete **e2e** suite is never part of this: it never gates an issue. The surfaces'
specs already ran, one per surface, inside the loop.

## Step 9 — Resolve and disarm

Push the terminal status (the API stamps `resolved_at` automatically) and remove the
marker:

```bash
bash .claude/scripts/snagio push <id> --status=resolved --target-version=<version>
rm -f .claude/.work-issue-active
```

Use `--status=closed` or `--status=wontfix` instead of `resolved` when appropriate.
Each approved step was already committed by `/approve-step`; suggest
`/commit-changes` for the reconciliation edits, then confirm the result to the user.
A deploy task is named by its path and kind only (Step 8) — never restate its steps
as advice "before production": the user reads them at deploy time, from the file.

Resolving is independent of the step count — a finished plan does not resolve the
issue by itself, and an issue can be closed or marked wontfix with steps still
outstanding.

## Autopilot — `/work-issue <id> --auto`

Opt-in, and recorded for the issue (Step 4): after one `--auto`, a bare
`/work-issue <id>` resumes in auto mode; `--manual` switches back. The same loop, the
same gates, the same files, the same one-step-per-run rule —
but this session starts the loop commands itself instead of naming them and waiting
for the user to type them. What `/clear` gives the manual loop, a subagent gives here:
every implement and every review runs in a **fresh context** that reads only the plan,
the log and the code. This session reads nothing but their short returns, so it stays
small however many steps run.

**Needs a plan.** `phase` printing `plan` → tell the user to type `/plan-issue <id>`
(planning asks questions, and a plan deserves a look before it runs), then
`/work-issue <id>` again — the mode is recorded. Stop.

**The loop** — read `phase`, act, repeat:

| `phase` | do |
|---|---|
| `implement` | Agent tool, `subagent_type: general-purpose`, `run_in_background: false`, description `Implement step <N>`, prompt below (A) |
| `review` | Agent tool, `subagent_type: general-purpose`, `run_in_background: false`, description `Review step <N>`, prompt below (B) |
| `approve` | yourself: one line per non-`none` Fixed-alongside entry of the step (from its review's return), then `bash .claude/scripts/issue-loop.sh approve <id> --subject "<type>(<scope>): <goal>"` — the subject as `/approve-step` Step 2 describes |
| `done` | leave the loop; continue with Step 6 (in auto mode: the browser test runs as subagent C), then Step 7 |

Run the subagents in the foreground: the next action always depends on the result,
and a backgrounded agent leaves the loop waiting on a notification.

(A) — implement:

> You are running `/implement-step` for issue `<id>` as a subagent of `/work-issue --auto`.
> Read `.claude/skills/implement-step/SKILL.md` and follow it exactly, with `<id>` as its
> argument. You cannot ask the user anything: wherever the skill says to ask, stop
> before touching code and return `NEEDS DECISION:` followed by the question and its
> options. Your final answer is the skill's Step 8 summary, nothing else.

(B) — review:

> You are running `/review-step` for issue `<id>` as a subagent of `/work-issue --auto`.
> Read `.claude/skills/review-step/SKILL.md` and follow it exactly, with `<id>` as its
> argument. Its input block was not pre-loaded: run
> `bash .claude/scripts/issue-loop.sh review-context <id>` first. You have no memory of
> the implementation, and that is the point — read only what the skill names. Your final
> answer is the skill's Step 6 summary, nothing else.

(C) — browser test:

> You are running `/test-issue-in-chrome` for issue `<id>` as a subagent of
> `/work-issue --auto`. Read `.claude/skills/test-issue-in-chrome/SKILL.md` and follow it
> exactly, with `<id> --auto` as its arguments. You cannot ask the user anything:
> wherever the skill says to ask, stop and return `NEEDS DECISION:` followed by the
> question and its options — except the boot of the app, which the skill allows without
> asking when the conventions declare the recipe. Close the browser and stop any server
> you started before you return. Your final answer is the skill's step 11 report,
> without its `Next:` line, nothing else.

After each approved step print **one** line: `✅ Step <N> — <goal> · <sha>`, plus the
fixed-alongside lines. No other narration between steps.

**Stop and ask** (`AskUserQuestion`) — then continue the loop with the answer, or stop:

- a subagent returns `NEEDS DECISION:` → ask exactly that question; log the answer
  (`issue-loop.sh append <id> "Decision"`), then run the implement subagent again —
  it resumes the step from its `started` section;
- a step's **second** review returns `rework` (`issue-loop.sh reviews <id> <N>` ≥ 2) →
  show the 🔴 list; options: one more rework round · approve anyway (`approve --anyway`)
  · stop here;
- `approve` exits non-zero → show its message. Exit 7 (a commit hook) and exit 5 (no
  walkthrough evidence) need work on the step: run the implement subagent once more with
  the message appended to prompt (A) as "Fix this before anything else:", then the
  review again. Exit 6 (board) → stop and name `snagio doctor`;
- a subagent returns anything that is not its summary (an error, a crash, an empty
  answer) → show it and stop; the files hold the state, so `/work-issue <id>` resumes
  in auto mode.

You still write no production code yourself, and you never skip a review: the hook's
gate applies to the subagents (they carry this session's id), and an `approve` without
an `approve` verdict refuses. The triage (Step 7) and the resolve (Step 9) keep their
questions, and so does the complete suite before the resolve (the user runs it, never a
subagent). After the triage appended fix steps, go straight back into the loop — no
stop, no "type /implement-step"; after they are approved, Step 6 runs the browser test
re-run as subagent C, then Step 8.

**Never hand the user a loop command in auto mode.** Whenever this session stops (a
question it cannot answer, an error, the user interrupting), the line to type is
`/work-issue <id>` — never `/implement-step`, `/review-step`, `/approve-step` or
`/test-issue-in-chrome`.

