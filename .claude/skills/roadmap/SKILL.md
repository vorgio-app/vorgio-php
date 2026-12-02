---
name: roadmap
description: "Bundle issues — from this and other Snagio projects of the team — into a roadmap that says in which order, stage by stage, they should be done; or show, extend, reorder and finish an existing one, via `bash .claude/scripts/snagio roadmap`. Triggered when the user types /roadmap or asks to 'put these issues on a roadmap', 'plan the order of these issues', 'what is next on the roadmap', or 'add this issue to the roadmap'."
license: MIT
metadata:
    author: snagio
---

# Roadmaps: issues across projects, in order

A roadmap is a titled, described list of issues in the order they should be done.
The order is a **stage** per issue: lower stages first, and issues that share a stage
can be worked on in parallel. A roadmap may mix issues of every project of the team,
so it can span several repos. An issue is on at most one roadmap.

The board shows roadmaps on its **Roadmaps** page (read-only). Everything is written
through this skill:

```bash
bash .claude/scripts/snagio roadmap list [--json]
bash .claude/scripts/snagio roadmap show <roadmap> [--json]
bash .claude/scripts/snagio roadmap create --title="…" --description-file=<file> [--json]
bash .claude/scripts/snagio roadmap update <roadmap> [--title="…"] [--description-file=<file>]
bash .claude/scripts/snagio roadmap add <roadmap> <issue>[:<stage>] … [--json]
bash .claude/scripts/snagio roadmap remove <roadmap> <issue>
bash .claude/scripts/snagio roadmap delete <roadmap>
```

This project's token works for every roadmap and every issue of the team, not only
for this project's. Always pass **full** ids (36 characters), never the short form.

## Prerequisites

`SNAGIO_TOKEN` (and `SNAGIO_BASE_URL` if self-hosting) must be set in the host's
`.env`. Verify with `bash .claude/scripts/snagio doctor` if a call fails. Match the
host's language (`bash .claude/scripts/issue-loop.sh conv "Non-negotiables"`) when you
write the title and description.

## Pick the mode from the arguments

- **No arguments, or "which roadmaps"** → *List*.
- **A roadmap id** (or a title that `roadmap list` resolves) → *Show*.
- **Issues to bundle** (ids, a group of this project, "the collaboration issues of X
  and Y") without a roadmap → *Create*.
- **A roadmap plus issues**, or "add / move / remove" → *Change*.

### List

Run `roadmap list` and show the table (id, title, done/total). If it is empty, say so
and offer to create one.

### Show — and what is next

1. Run `roadmap show <roadmap> --json`.
2. Show the open issues stage by stage (stage, short id, project, status, title),
   then how many are done. The **lowest stage with open issues is next**; several
   issues there can run in parallel.
3. For each next issue, say where it is worked:
   - in **this** project (its `project.slug`/`name` is this one): *"Type
     `/work-issue <full id>`."*
   - in **another** project: name that project and say it is worked in its own repo
     with `/work-issue <full id>`. Do not start it here.

Do not start implementing anything — `/work-issue` owns that.

### Create

1. **Collect the issues.**
   - This project's issues: `bash .claude/scripts/snagio pull --json` (add
     `--group=<name>` for a group, `--status=open --status=in_progress` is the
     default) gives titles and descriptions.
   - Other projects' issues: the token cannot list them. Take their full ids from the
     user (or from what the user pasted). Their titles and descriptions come back
     once they are on the roadmap (`roadmap show --json`).
   - Leave out issues that are already done unless the user wants them recorded.
   - An issue already on another roadmap is refused by the server; tell the user
     which and ask whether to `remove` it there first.
2. **Work out the stages.** Read the descriptions and decide what depends on what:
   published packages before their consumers, a shared API before its clients, the
   data model before the UI, docs and rollouts last. Put independent issues in the
   same stage. Number stages 1, 2, 3 … without gaps. When a dependency is unclear,
   ask rather than guess.
3. **Draft the title and description.** Title: the outcome in a few words. The
   description is Markdown and should let a session with no context understand the
   roadmap:

   ```markdown
   ## Goal
   What is true once every issue is done, in one or two sentences.

   ## Order
   Why the stages are in this order: which issue unblocks which.

   ## Notes
   Prerequisites outside the issues (e.g. "create the repo first"), versions to
   publish, anything that crosses repos.
   ```

4. **Confirm before writing.** Show the title, the description and a table
   `Stage | ID | Project | Issue | After` and wait for the user's OK or corrections.
5. **Write it.** Put the description in a temporary file, then:

   ```bash
   bash .claude/scripts/snagio roadmap create --title="…" --description-file=<file> --json
   bash .claude/scripts/snagio roadmap add <roadmap> <issue>:1 <issue>:1 <issue>:2 … --json
   ```

   Delete the temporary file. If `add` is refused for some issues, nothing was added;
   fix or drop those and run it again.
6. **Report** the roadmap id and the stage table from the `add` output, and what is
   next (as in *Show*).

### Change

- **Add** issues: `roadmap add <roadmap> <issue>:<stage> …`. Without `:<stage>`, a
  new issue goes after the last stage. Pick the stage the same way as in *Create*,
  and update the description's *Order* section if the reasoning changes.
- **Reorder**: `roadmap add` with new stages for issues already on it moves them.
  Show the resulting order and keep stage numbers gap-free.
- **Remove** an issue: `roadmap remove <roadmap> <issue>`. The issue itself stays.
- **Rename / redescribe**: `roadmap update`.
- **Delete** the roadmap only when the user asks explicitly; its issues stay.

Confirm any change that removes or reorders more than one issue before running it.
