#!/usr/bin/env bash
# issue-loop.sh — slice the plan and work log of an in-flight issue.
#
# The /work-issue loop keeps two files per issue under plans/issues/:
#   <id>-<slug>.md       the plan (lean: header, context, decisions, steps)
#   <id>-<slug>.log.md   the append-only work log (snapshot, reports, verdicts)
#
# <id> is always the issue's FULL id (36 characters), in file names and arguments
# alike — never a prefix. Every <id> argument below may also be "-" (or empty) for
# the issue the marker .claude/.work-issue-active names. Plans written before this
# rule carry only eight characters in their name; they are found by the full id in
# their header.
#
# Every skill reads those files through THIS script, never whole, so that a
# session cleared between two loop commands still finds everything it needs, and
# a plan that grew over eight steps costs the same to read as a fresh one. The
# heading grammar the script parses is the contract:
#
#   plan:  ### Step N — <goal> — <marker>          N = 1, 2, … or 4b; marker ⬜ todo | 🔨 in progress | ✅ done
#   log:   ## Step N — <kind> (<date>)              kind = started | implemented | reviewed | reworked | approved
#          ## Issue snapshot (<date>) | ## Decision (<date>) | ## Carry forward (<date>) | ## Triage (<date>)
#          ## Browser test (<date>)                     with a '- **Result:** PASSED|FAILED|BLOCKED|SKIPPED' line
#          ## Mode (<date>)                             with a '- **Mode:** auto|manual' line (the last one wins)
#          ### Carry forward | ### Fixed alongside       (subsections of an implemented/reworked/reviewed section or a browser test)
#
# Em dashes are part of the grammar. A hyphen matches nothing, on purpose: it is
# the mistake a model makes most, and a silent match on it would make every
# extractor lie.
#
# Usage: bash .claude/scripts/issue-loop.sh <command> [args]   (run from the project root)
#
#   slug <title>                 kebab-case ascii slug (umlauts transliterated)
#   init <id> [title]            create the log for a new issue (needs the title once); prints the log path
#   plan <id>                    path of the plan; exit 1 when it is not written yet
#   plan-path <id>               the plan's path even before it exists (derived from the log)
#   log <id>                     path of the log (created if missing)
#   uuid <id>                    the issue's full id ("-" resolves to the marker's)
#   index <id>                   one line per step: N<TAB>marker<TAB>goal
#   header <id>                  the plan up to '## Steps' (context, decisions, acceptance criteria)
#   current <id>                 N of the 🔨 step, else the first non-✅ step, else "none"
#   marker <id> <N>              todo | progress | done | unknown
#   step <id> [N]                exactly one step block (default: current)
#   section <id> <N> <kind>      the LAST '## Step N — <kind>' log section
#   last <id> <N>                kind of the last log section for step N, or "none"
#   base-sha <id> <N>            the base_sha recorded for step N
#   verdict <id> <N>             approve | rework | none
#   reviews <id> <N>             how many reviewed sections step N has
#   phase <id>                   plan | implement | review | approve | done  (+ reason on stderr)
#   snapshot <id>                the last '## Issue snapshot' section
#   snapshot-fresh <id>          exit 0 when the snapshot is from today or yesterday
#   append <id> <heading>        append "## <heading> (<today>)" + stdin to the log
#   stamp <id>                   write .claude/.work-issue-active as "<id> <session id>"
#   review-context <id>          everything a fresh reviewer needs, framed by sentinels
#   carry-forwards <id>          every carry-forward item in the log: <source><TAB><item>, "none" entries skipped
#   triaged <id>                 exit 0 when the log already holds a '## Triage' section
#   browser-test <id>            "none", or the last browser test's result + fresh|stale: "failed fresh"
#   mode <id>                    auto | manual — the last '## Mode' section; manual when there is none
#   board-steps <id>             the plan as a checklist for `snagio plan-steps --steps-file=-` ("[x] goal" / "[ ] goal")
#   conv <heading>               one '## <heading>' section of .claude/issue-conventions.md (heading prefix)
#   warm                         start the '## Static analysis' command detached, so its result cache is warm
#                                when the first implement runs it (prints started | running | skipped)
#   warm-wait                    wait for a running warm-up to finish (max 10 min); prints its last line
#   surface [pattern]            surface-map rows matching pattern (from .claude/ui-surfaces.md, else the
#                                conventions' UI walkthrough section); no pattern → the surface names
#   tree                         hash of the working tree as a commit would see it, minus plans/issues and markers
#   tree-logged <id> <N>         the tree hash the implementer logged with step N's verification
#   tree-diff <hash>             files that changed between that tree hash and the working tree now
#   attach <id> <N> <text>       add "- **Also:** <text>" to the block of step N (⬜ todo steps only)
#   probe-ok <tool>              remember a passed browser-tooling probe for 12 h (per worktree)
#   probe-fresh <tool>           exit 0 when <tool> passed the probe in the last 12 h
#   approve <id> [--subject "<type>(<scope>): <goal>"] [--anyway]
#                                close the current step: verdict + UI evidence check, ✅ marker, board tick,
#                                commit (exit 3 rework · 4 no review · 5 no UI evidence · 6 board · 7 commit)
#   stage-files <id> <N>         the files a by-name approve stages for step N (Files line + report), one per line

set -euo pipefail

root="${CLAUDE_PROJECT_DIR:-$PWD}"
dir="$root/plans/issues"
marker="$root/.claude/.work-issue-active"

uuid_re='[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'

die() { printf 'issue-loop: %s\n' "$*" >&2; exit 1; }

today() { date +%F; }

marker_uuid() {
  [ -f "$marker" ] || return 0
  head -n1 "$marker" | awk '{print $1}'
}

# Turn a title into the file-name slug both the log (written first) and the plan
# (written later) share, so the two can never drift apart.
slugify() {
  printf '%s' "$1" \
    | sed -e 's/ä/ae/g; s/ö/oe/g; s/ü/ue/g; s/Ä/ae/g; s/Ö/oe/g; s/Ü/ue/g; s/ß/ss/g' \
    | LC_ALL=C tr '[:upper:]' '[:lower:]' \
    | LC_ALL=C tr -c 'a-z0-9\n' '-' \
    | sed -e 's/-\{2,\}/-/g; s/^-//; s/-$//' \
    | awk '{ if (length($0) > 60) { $0 = substr($0, 1, 60); sub(/-[^-]*$/, "", $0) } print }'
}

# The issue id an argument names. Only the FULL id is accepted, never a prefix:
# UUIDv7 prefixes change only every ~65 s and imports batch, so eight characters
# name several issues, and a guess between them works on the wrong plan. Empty or
# "-" means the issue the marker names.
issue_id() {
  local id
  id=$(printf '%s' "${1:-}" | LC_ALL=C tr '[:upper:]' '[:lower:]')
  if [ -z "$id" ] || [ "$id" = "-" ]; then
    id=$(marker_uuid)
    [ -n "$id" ] || die "no issue id given and no .claude/.work-issue-active marker"
    printf '%s' "$id" | command grep -qE "^$uuid_re$" \
      || die "the marker holds '$id', not a full issue id — run /work-issue <full id> to re-arm it"
  fi
  printf '%s' "$id" | command grep -qE "^$uuid_re$" \
    || die "'$id' is not a full issue id — pass all 36 characters (copy it from the board), never a prefix"
  printf '%s\n' "$id"
}

# The base path (no extension) of the issue's file pair. Files are named
# <full id>-<slug>; files from before that carry only the first eight characters,
# so among those the one whose header names the full id wins.
find_base() {
  local id f base
  id=$(issue_id "$1") || exit 1
  for f in "$dir"/"$id"*.md; do
    [ -e "$f" ] || continue
    base="${f%.log.md}"; base="${base%.md}"
    printf '%s\n' "$base"; return 0
  done
  for f in "$dir"/"${id:0:8}"-*.md; do
    [ -e "$f" ] || continue
    # A file named with another issue's full id is not legacy, and only the
    # header line counts: a sibling's log may mention this id in its body.
    basename "$f" | command grep -qE "^$uuid_re" && continue
    head -n 5 "$f" | command grep -qF -- "$id" || continue
    base="${f%.log.md}"; base="${base%.md}"
    printf '%s\n' "$base"; return 0
  done
  die "no plan or log for issue $id under plans/issues/ (run /work-issue $id)"
}

plan_of() { local b; b=$(find_base "$1") || return 1; printf '%s.md\n' "$b"; }
log_of() { local b; b=$(find_base "$1") || return 1; printf '%s.log.md\n' "$b"; }

require_plan() {
  local plan
  plan=$(plan_of "$1") || exit 1
  [ -f "$plan" ] || die "plan not written yet: ${plan#"$root"/} (run /plan-issue)"
  printf '%s\n' "$plan"
}

ensure_log() {
  local base log
  base=$(find_base "$1") || exit 1
  log="$base.log.md"
  if [ ! -f "$log" ]; then
    printf '# Work log — %s\n' "$(basename "$base")" > "$log"
  fi
  printf '%s\n' "$log"
}

uuid_of() {
  find_base "$1" >/dev/null || exit 1
  issue_id "$1"
}

# One step heading → "N<TAB>marker<TAB>goal". The goal may itself contain an em
# dash, so the marker is the LAST segment and the goal everything in between.
index_of() {
  local plan
  plan=$(require_plan "$1") || exit 1
  awk '
    /^### Step [0-9]+[a-z]? — / {
      n = split($0, a, " — ")
      id = a[1]; sub(/^### Step /, "", id)
      m = a[n]
      goal = a[2]; for (i = 3; i < n; i++) goal = goal " — " a[i]
      if (n < 3) { goal = a[2]; m = "" }
      status = "unknown"
      if (index(m, "✅")) status = "done"
      else if (index(m, "🔨")) status = "progress"
      else if (index(m, "⬜")) status = "todo"
      printf "%s\t%s\t%s\n", id, status, goal
    }' "$plan"
}

current_of() {
  local idx
  idx=$(index_of "$1") || exit 1
  awk -F'\t' '$2 == "progress" {print $1; found = 1; exit}
              END { if (!found) exit 1 }' <<<"$idx" && return 0
  awk -F'\t' '$2 != "done" {print $1; found = 1; exit}
              END { if (!found) print "none" }' <<<"$idx"
}

marker_of() {
  awk -F'\t' -v n="$2" '$1 == n {print $2; found = 1; exit} END { if (!found) print "unknown" }' <<<"$(index_of "$1")"
}

step_of() {
  local plan n
  plan=$(require_plan "$1") || exit 1
  n="${2:-}"
  if [ -z "$n" ]; then
    n=$(current_of "$1") || exit 1
    [ "$n" != "none" ] || die "every step is done"
  fi
  awk -v n="$n" '
    $0 ~ "^### Step " n " — " { f = 1; print; next }
    f && /^(### |## )/ { exit }
    f' "$plan"
}

header_of() {
  local plan
  plan=$(require_plan "$1") || exit 1
  command grep -q '^## Steps' "$plan" || die "plan has no '## Steps' heading: ${plan#"$root"/}"
  awk '/^## Steps/ { exit } { print }' "$plan"
}

# The LAST "## Step N — <kind>" section, up to the next "## " heading. Last, not
# first: a reworked step is implemented twice and the reviewer wants the recent one.
section_of() {
  local log n kind
  log=$(log_of "$1") || exit 1; n="$2"; kind="$3"
  [ -f "$log" ] || return 0
  awk -v n="$n" -v k="$kind" '
    $0 ~ "^## Step " n " — " k "( |$)" { f = 1; buf = ""; }
    f && /^## / && $0 !~ "^## Step " n " — " k "( |$)" { f = 0 }
    f { buf = buf $0 "\n" }
    END { printf "%s", buf }' "$log"
}

last_kind_of() {
  local log n
  log=$(log_of "$1") || exit 1; n="$2"
  [ -f "$log" ] || { echo none; return 0; }
  awk -v n="$n" '
    $0 ~ "^## Step " n " — (started|implemented|reviewed|reworked|approved)( |$)" {
      k = $0; sub("^## Step " n " — ", "", k); sub(/[ (].*$/, "", k); last = k
    }
    END { print (last == "" ? "none" : last) }' "$log"
}

base_sha_of() {
  local log n
  log=$(log_of "$1") || exit 1; n="$2"
  [ -f "$log" ] || return 0
  awk -v n="$n" '
    $0 ~ "^## Step " n " — (started|implemented|reworked)( |$)" { f = 1; next }
    /^## / { f = 0 }
    f && /^base_sha: / { s = $2 }
    END { print s }' "$log"
}

verdict_of() {
  local v
  v=$(section_of "$1" "$2" reviewed \
      | command grep -oE '^[*_ ]*Verdict[*_]*:[*_ ]*(approve|rework)' \
      | command grep -oE '(approve|rework)$' | tail -n1 || true)
  printf '%s\n' "${v:-none}"
}

reviews_of() {
  local log
  log=$(log_of "$1") || exit 1
  [ -f "$log" ] || { echo 0; return 0; }
  command grep -c -E "^## Step $2 — reviewed( |$)" "$log" || true
}

# The state machine every skill agrees on. The reason goes to stderr so a
# caller can show it without parsing it.
phase_of() {
  local base plan n st last v
  base=$(find_base "$1") || exit 1; plan="$base.md"
  if [ ! -f "$plan" ]; then
    echo "no plan file yet" >&2; echo plan; return 0
  fi
  n=$(current_of "$1") || exit 1
  if [ "$n" = "none" ]; then
    echo "every step is ✅ done" >&2; echo done; return 0
  fi
  st=$(marker_of "$1" "$n") || exit 1
  last=$(last_kind_of "$1" "$n") || exit 1
  case "$st:$last" in
    todo:*)            echo "step $n is ⬜ todo" >&2; echo implement ;;
    progress:none)     echo "step $n is 🔨 but has no log section — implement or resume it" >&2; echo implement ;;
    progress:started)  echo "step $n was started (base_sha recorded) but not reported — resume it" >&2; echo implement ;;
    progress:implemented|progress:reworked)
                       echo "step $n is $last and awaits review" >&2; echo review ;;
    progress:reviewed) v=$(verdict_of "$1" "$n")
                       case "$v" in
                         approve) echo "step $n was reviewed: approve" >&2; echo approve ;;
                         rework)  echo "step $n was reviewed: rework — address the 🔴 findings" >&2; echo implement ;;
                         *)       echo "step $n has a review without a verdict line — review again" >&2; echo review ;;
                       esac ;;
    progress:approved) echo "step $n is logged as approved but still 🔨 — finish /approve-step" >&2; echo approve ;;
    *)                 echo "step $n: marker $st, last log section $last" >&2; echo implement ;;
  esac
}

snapshot_of() {
  local log
  log=$(log_of "$1") || exit 1
  [ -f "$log" ] || return 0
  awk '
    /^## Issue snapshot( |$)/ { f = 1; buf = "" }
    f && /^## / && !/^## Issue snapshot( |$)/ { f = 0 }
    f { buf = buf $0 "\n" }
    END { printf "%s", buf }' "$log"
}

snapshot_fresh() {
  local d
  d=$(snapshot_of "$1" | head -n1 | command grep -oE '[0-9]{4}-[0-9]{2}-[0-9]{2}' | head -n1 || true)
  [ -n "$d" ] || return 1
  [ "$d" = "$(date +%F)" ] || [ "$d" = "$(date -v-1d +%F 2>/dev/null || date -d yesterday +%F)" ]
}

append_to_log() {
  local log heading body
  log=$(ensure_log "$1") || exit 1; heading="$2"
  body=$(cat)
  {
    printf '\n## %s (%s)\n\n' "$heading" "$(today)"
    printf '%s\n' "$body"
  } >> "$log"
  printf '%s\n' "$log"
}

stamp_marker() {
  local u
  u=$(issue_id "$1") || exit 1
  mkdir -p "$(dirname "$marker")"
  printf '%s %s\n' "$u" "${CLAUDE_CODE_SESSION_ID:-}" > "$marker"
  printf '%s\n' "$u"
}

init_issue() {
  local u="$1" title="${2:-}" base log
  printf '%s' "$u" | command grep -qE "^$uuid_re$" || die "init needs the full issue id, got '$u'"
  if base=$(find_base "$u" 2>/dev/null); then
    log="$base.log.md"
    [ -f "$log" ] || printf '# Work log — %s\n\n- **Issue:** `%s`\n' "$(basename "$base")" "$u" > "$log"
    printf '%s\n' "$log"
    return 0
  fi
  [ -n "$title" ] || die "no files for $u yet — pass the issue title so the slug can be derived"
  mkdir -p "$dir"
  base="$dir/$u-$(slugify "$title")"
  log="$base.log.md"
  printf '# Work log — %s\n\n- **Issue:** `%s`\n' "$(basename "$base")" "$u" > "$log"
  printf '%s\n' "$log"
}

review_context() {
  local id="$1" plan log n last sha logged now
  plan=$(require_plan "$id") || exit 1; log=$(log_of "$id") || exit 1
  n=$(current_of "$id") || exit 1
  [ "$n" != "none" ] || die "every step is done — nothing to review"
  last=$(last_kind_of "$id" "$n") || exit 1
  sha=$(base_sha_of "$id" "$n") || exit 1

  echo "<<<PLAN>>> ${plan#"$root"/}"
  echo "<<<LOG>>> ${log#"$root"/}"
  echo "<<<STEP>>> $n (last log section: $last, reviews so far: $(reviews_of "$id" "$n"), base_sha: ${sha:-missing})"
  echo "<<<INDEX>>>"; index_of "$id"
  echo "<<<STEP BLOCK>>>"; step_of "$id" "$n"
  echo "<<<IMPLEMENTED>>>"
  # A reworked section always follows the implemented one, so when it exists it
  # is the report the reviewer wants; the previous review carries the 🔴 list.
  rework=$(section_of "$id" "$n" reworked) || exit 1
  [ -n "$rework" ] || rework=$(section_of "$id" "$n" implemented) || exit 1
  printf '%s\n' "$rework"
  if [ "$(reviews_of "$id" "$n")" -gt 0 ]; then
    echo "<<<PREVIOUS REVIEW>>>"; section_of "$id" "$n" reviewed
  fi
  logged=$(tree_logged_of "$id" "$n") || exit 1
  now=$(tree_of) || exit 1
  if [ -z "$logged" ]; then
    echo "<<<TREE>>> logged: none · current: $now · re-run every Verify command"
  elif [ "$logged" = "$now" ]; then
    echo "<<<TREE>>> logged: $logged · current: $now · MATCH — the logged Verify results describe exactly this code"
  else
    echo "<<<TREE>>> logged: $logged · current: $now · DIFFERS — re-run the fast Verify commands; a slow one as <<<SLOW>>> shows"
  fi
  slow=$(slow_results_of "$rework")
  if [ -n "$slow" ]; then echo "<<<SLOW>>>"; printf '%s\n' "$slow"; fi
  echo "<<<CHANGES>>>"
  if [ -n "$sha" ]; then
    git -C "$root" diff --stat "$sha" -- 2>/dev/null || echo "(git diff --stat $sha failed)"
    git -C "$root" ls-files --others --exclude-standard | sed 's/^/untracked: /'
  else
    echo "(no base_sha recorded — the implementer skipped the started section; diff against HEAD is the fallback)"
  fi
  echo "<<<END>>>"
}

# Every carry-forward the loop logged, one item per line, prefixed with where it
# came from. Two shapes exist: a top-level '## Carry forward' section (the planner
# cutting scope) and a '### Carry forward' subsection inside a step's report or
# review. A wrapped item (indented continuation lines) is joined onto one line, and
# "- none" placeholders are dropped, so the reconcile triage reads a list, not a log.
carry_forwards_of() {
  local log
  log=$(log_of "$1") || exit 1
  [ -f "$log" ] || return 0
  awk '
    function flush() { if (item != "") print src "\t" item; item = "" }
    /^## / {
      flush(); cf = 0
      src = $0; sub(/^## /, "", src); sub(/ \([0-9-]+\)$/, "", src)
      if (src ~ /^Carry forward/) cf = 1
      next
    }
    /^### / { flush(); cf = ($0 ~ /^### Carry forward/); next }
    !cf { next }
    /^[-*] / {
      flush()
      line = $0; sub(/^[-*] +/, "", line)
      if (tolower(line) ~ /^none([^a-z]|$)/) next
      if (line ~ /→ attached to Step [0-9]+[a-z]?/) next
      item = line; next
    }
    /^[ \t]+[^ \t]/ && item != "" { line = $0; sub(/^[ \t]+/, "", line); item = item " " line; next }
    /^[ \t]*$/ { flush(); next }
    END { flush() }' "$log"
}

triaged() {
  local log
  log=$(log_of "$1") || exit 1
  [ -f "$log" ] && command grep -q -E '^## Triage( |$)' "$log"
}

# The last browser test, and whether it still describes the code. A test is stale
# once a step is approved after it — the fix steps the triage added for its failures,
# typically — because that step changed what was tested. A skip is the user's
# answer for the whole issue and never goes stale.
browser_test_of() {
  local log
  log=$(log_of "$1") || exit 1
  [ -f "$log" ] || { echo none; return 0; }
  awk '
    /^## Browser test( |$)/ { t = NR; r = "unknown"; inb = 1; next }
    /^## Step [0-9]+[a-z]? — approved( |$)/ { a = NR }
    /^## / { inb = 0; next }
    inb && /^[-*] +\*\*Result:\*\*/ {
      line = $0; sub(/^[-*] +\*\*Result:\*\* */, "", line); sub(/[^A-Za-z].*$/, "", line)
      r = tolower(line)
    }
    END {
      if (!t) { print "none"; exit }
      print r " " ((a > t && r != "skipped") ? "stale" : "fresh")
    }' "$log"
}

# How /work-issue drives this issue. `/work-issue <id> --auto` records "auto" once, so
# every later entry point (a bare /work-issue after /clear, the browser test, a loop
# skill run by hand) keeps going in the same mode instead of falling back to manual.
mode_of() {
  local log
  log=$(log_of "$1") || exit 1
  [ -f "$log" ] || { echo manual; return 0; }
  awk '
    /^## Mode( |$)/ { inm = 1; next }
    /^## / { inm = 0; next }
    inm && /^[-*] +\*\*Mode:\*\*/ {
      line = $0; sub(/^[-*] +\*\*Mode:\*\* */, "", line); sub(/[^A-Za-z].*$/, "", line)
      m = tolower(line)
    }
    END { print (m == "auto" ? "auto" : "manual") }' "$log"
}

# The plan as the board should show it: every step goal in plan order, ticked
# when ✅. Re-sending this replaces the board's list WITHOUT losing progress,
# which is what lets a step inserted mid-run (4b) or the reconciliation step
# appear on the card while the bar keeps the steps already approved.
board_steps_of() {
  local idx
  idx=$(index_of "$1") || exit 1
  awk -F'\t' '{ printf "[%s] %s\n", ($2 == "done" ? "x" : " "), $3 }' <<<"$idx"
}

# ---------------------------------------------------------------------------
# Conventions and surface map, read by heading — never the whole file.

conventions="$root/.claude/issue-conventions.md"
surfaces="$root/.claude/ui-surfaces.md"

# One '## <heading>' section of the conventions. The heading is matched as a
# fixed-string prefix, so 'Reconciliation steps' finds
# '## Reconciliation steps (run when resolving an issue)'.
conv_of() {
  local h="${1:?heading}"
  [ -f "$conventions" ] || die "no .claude/issue-conventions.md"
  awk -v h="## $h" '
    /^## / { if (f) exit; if (index($0, h) == 1) f = 1 }
    f' "$conventions"
}

# Static analysis with a cold result cache costs minutes (2:41 against 2.7 s warm, measured
# on a 2300-file Larastan project), and a new worktree always starts cold. `warm` runs the
# conventions' command once in the background while the issue is still being planned.
# Pid and log live in this worktree's git dir, so they never show up in the tree hash.
analyse_cmd() {
  conv_of "Static analysis" 2>/dev/null | sed -n 's/^- Command: *`\([^`]*\)`.*/\1/p' | head -n1
}
warm_files() {
  local gd
  gd=$(git -C "$root" rev-parse --absolute-git-dir 2>/dev/null) || return 1
  printf '%s/snagio-analyse-warm.pid\n%s/snagio-analyse-warm.log\n' "$gd" "$gd"
}
warm_start() {
  local cmd files pidf logf pid
  cmd=$(analyse_cmd)
  [ -n "$cmd" ] || { echo skipped; return 0; }
  files=$(warm_files) || { echo skipped; return 0; }
  pidf=$(sed -n 1p <<<"$files"); logf=$(sed -n 2p <<<"$files")
  if [ -f "$pidf" ] && kill -0 "$(cat "$pidf")" 2>/dev/null; then echo running; return 0; fi
  (cd "$root" && nohup bash -c "$cmd" >"$logf" 2>&1 </dev/null & echo $! >"$pidf")
  echo "started"
}
warm_wait() {
  local files pidf logf i=0
  files=$(warm_files) || return 0
  pidf=$(sed -n 1p <<<"$files"); logf=$(sed -n 2p <<<"$files")
  [ -f "$pidf" ] || return 0
  while kill -0 "$(cat "$pidf")" 2>/dev/null && [ "$i" -lt 300 ]; do sleep 2; i=$((i + 1)); done
  rm -f "$pidf"
  [ -f "$logf" ] && grep -v '^[[:space:]]*$' "$logf" | tail -n1
  return 0
}

# The surface map: the table rows whose text contains <pattern> (case-insensitive,
# fixed string), with the table header. No pattern → the surface names only.
# Reads .claude/ui-surfaces.md when the host moved its map there, else the
# '## UI walkthrough' section of the conventions.
surface_of() {
  local pat="${1:-}" src
  if [ -f "$surfaces" ]; then src=$(cat "$surfaces"); else src=$(conv_of "UI walkthrough"); fi
  awk -v p="$pat" '
    BEGIN { p = tolower(p) }
    { l = $0; sub(/^[ \t]+/, "", l); sub(/[ \t]+$/, "", l) }
    l ~ /^\| *surface *\|/ { inmap = 1; head = l; next }
    inmap && l ~ /^\|[- |:]+\|$/ { sep = l; next }
    inmap && l ~ /^\|/ {
      if (p == "") { n = split(l, c, "|"); name = c[2]; gsub(/^ +| +$/, "", name); print name; next }
      if (index(tolower(l), p)) { if (!shown) { print head; print sep; shown = 1 }; print l; hit = 1 }
      next
    }
    inmap { inmap = 0 }
    END { if (p != "" && !hit) { print "no surface row matches \x27" p "\x27 — run without a pattern for the list" > "/dev/stderr"; exit 1 } }
  ' <<<"$src"
}

# ---------------------------------------------------------------------------
# The hash of the working tree as a commit would see it — tracked and untracked,
# .gitignore honoured — minus the loop's own files (plans/issues, the markers)
# and Finder litter. Computed in a throw-away index, so the real index (and any
# `git add -N`) is untouched. Same code, same hash: the reviewer compares it with
# the one the implementer logged and skips re-running what already ran on it.
#
# The loop files are taken back out after the add, not excluded from it: git add
# refuses an exclude pathspec that names an ignored path (a host whose .gitignore
# has plans/ or /.claude/), and add -A skips ignored paths anyway. A failing add
# changes the hash, so it fails the command instead of being swallowed.
tree_of() {
  local idx real rc=0
  idx=$(mktemp "${TMPDIR:-/tmp}/issue-loop-index.XXXXXX")
  real=$(git -C "$root" rev-parse --git-path index)
  case "$real" in /*) ;; *) real="$root/$real" ;; esac
  if [ -f "$real" ]; then cp "$real" "$idx"; else rm -f "$idx"; fi
  (
    export GIT_INDEX_FILE="$idx"
    git -C "$root" add -A -- . ':(exclude,glob)**/.DS_Store' >/dev/null \
      || die "tree: git add of the working tree failed (see above)"
    if git -C "$root" rev-parse -q --verify HEAD >/dev/null; then
      git -C "$root" reset -q HEAD -- plans/issues .claude/.work-issue-active >/dev/null \
        || die "tree: could not take the loop files out of the tree"
    else
      git -C "$root" rm -r -q --cached --ignore-unmatch -- plans/issues .claude/.work-issue-active >/dev/null \
        || die "tree: could not take the loop files out of the tree"
    fi
    git -C "$root" write-tree
  ) || rc=$?
  rm -f "$idx"
  return "$rc"
}

# The tree hash the implementer logged with its verification ('tree: <hash>'),
# from the step's latest reworked section, else its implemented section.
tree_logged_of() {
  local s
  s=$(section_of "$1" "$2" reworked) || exit 1
  [ -n "$s" ] || s=$(section_of "$1" "$2" implemented) || exit 1
  awk '/^tree: [0-9a-f]+/ { t = $2 } END { print t }' <<<"$s"
}

# Which files changed since a logged tree hash — what decides whether a slow Verify
# result (an e2e spec logged as '… · tree <hash>') still describes the code.
tree_diff_of() {
  local h="${1:?tree hash}"
  git -C "$root" cat-file -e "$h^{tree}" 2>/dev/null || die "unknown tree hash: $h"
  local now
  now=$(tree_of) || exit 1
  git -C "$root" diff --name-only "$h" "$now"
}

# Every logged Verify line that carries its own tree ('… · tree <hash>'), with the files
# changed since: the reviewer keeps such a slow result when nothing it loads changed.
slow_results_of() {
  local line h changed
  { grep -E '· tree [0-9a-f]{7,40}' <<<"$1" || true; } | while IFS= read -r line; do
    h=$(sed -E 's/.*· tree ([0-9a-f]{7,40}).*/\1/' <<<"$line")
    if changed=$(tree_diff_of "$h" 2>/dev/null); then
      if [ -z "$changed" ]; then echo "$line ⇒ unchanged since"
      else echo "$line ⇒ changed since: $(tr '\n' ' ' <<<"$changed" | sed 's/ *$//')"; fi
    else
      echo "$line ⇒ tree unknown — re-run"
    fi
  done
}

# ---------------------------------------------------------------------------
# Attach a carry-forward to a later, not yet started step, so it is fixed where
# that step works anyway — instead of in a fix step after the triage.

attach_to_step() {
  local plan n text st tmp
  plan=$(require_plan "$1") || exit 1
  n="${2:?step number}"; text="${3:?text}"
  st=$(marker_of "$1" "$n") || exit 1
  [ "$st" = "todo" ] || die "step $n is '$st' — only a ⬜ todo step takes an attachment"
  tmp=$(mktemp "${TMPDIR:-/tmp}/issue-loop-plan.XXXXXX")
  awk -v n="$n" -v t="$text" '
    { line[NR] = $0 }
    $0 ~ "^### Step " n " — " { s = NR; next }
    s && !e && /^(### |## )/ { e = NR }
    END {
      if (!s) exit 2
      if (!e) e = NR + 1
      last = e - 1
      while (last > s && line[last] ~ /^[[:space:]]*$/) last--
      for (i = 1; i <= NR; i++) {
        print line[i]
        if (i == last) print "- **Also:** " t
      }
    }' "$plan" > "$tmp" || { rm -f "$tmp"; die "no step $n in ${plan#"$root"/}"; }
  cat "$tmp" > "$plan"; rm -f "$tmp"
  printf 'attached to step %s: %s\n' "$n" "$text"
}

# ---------------------------------------------------------------------------
# A passed browser-tooling probe, remembered per worktree for 12 hours, so a
# walkthrough after /clear (or in a new subagent) does not probe from scratch.
# Lives in the git dir: never committed, never shared between worktrees.

probe_file() {
  local p
  p=$(git -C "$root" rev-parse --git-path snagio-ui-probe)
  case "$p" in /*) ;; *) p="$root/$p" ;; esac
  printf '%s\n' "$p"
}

probe_ok() {
  printf '%s %s\n' "${1:?tool}" "$(date +%s)" > "$(probe_file)"
  echo "probe recorded for ${1}"
}

probe_fresh() {
  local f tool ts
  f=$(probe_file)
  [ -f "$f" ] || return 1
  read -r tool ts < "$f" || return 1
  [ "$tool" = "${1:?tool}" ] || return 1
  [ $(( $(date +%s) - ts )) -lt 43200 ]
}

# ---------------------------------------------------------------------------
# Close the current step without a model session: verdict, UI evidence, marker,
# board, commit. Every part is idempotent, so a re-run after a failure picks up
# where it stopped.
#
# Exit codes: 0 approved · 3 verdict is rework (pass --anyway after asking) ·
# 4 no review yet · 5 UI evidence missing · 6 board call failed · 7 commit failed

ui_evidence_of() {
  local log n
  log=$(log_of "$1") || exit 1; n="$2"
  [ -f "$log" ] || return 1
  awk -v n="$n" '
    $0 ~ "^## Step " n " — (implemented|reworked|reviewed)( |$)" { f = 1; next }
    /^## / { f = 0 }
    f && /^#{2,4} UI walkthrough/ { h = 1; next }
    f && h && /^[[:space:]]*\|/ { ok = 1 }
    f && h && /^#{2,4} / { h = 0 }
    END { exit ok ? 0 : 1 }' "$log"
}

# UI paths: the first line of .claude/.ui-paths is the include pattern; every later
# line "!<regex>" excludes matching paths again (e.g. PDF templates under
# resources/views/, which have no controls to operate). Same rule as the gate hook.
ui_changes() {
  local re='(^resources/views/|\.blade\.php$|\.vue$|\.jsx$|\.tsx$|\.svelte$|^resources/js/|^resources/css/)' skip=""
  if [ -f "$root/.claude/.ui-paths" ]; then
    re=$(head -n1 "$root/.claude/.ui-paths")
    skip=$(sed -n '2,$ s/^!\(..*\)$/\1/p' "$root/.claude/.ui-paths" | paste -sd'|' -)
  fi
  git -C "$root" status --porcelain -uall 2>/dev/null | awk '{print $NF}' | command grep -E "$re" \
    | { if [ -n "$skip" ]; then command grep -vE "$skip"; else cat; fi; } | head -5 || true
}

stage_mode() {
  local m
  m=$(conv_of "Commit" 2>/dev/null | command grep -oE '^- \*{0,2}Stage:?\*{0,2}:? *`?[a-z-]+' | command grep -oE '[a-z-]+$' | head -n1 || true)
  printf '%s\n' "${m:-all}"
}

# Every backticked token in the path part of a line, with ':line' stripped. The
# path part is the text before the first " — ", and after its " → " when a
# rework bullet maps a finding to its fix ("- 🔴 finding → `path` — what").
# Tokens with a space are prose, not paths.
backticked_paths() {
  awk '{
    s = $0; i = index(s, " — "); if (i) s = substr(s, 1, i - 1)
    i = index(s, " → "); if (i) s = substr(s, i + length(" → "))
    while (match(s, /`[^`]+`/)) {
      t = substr(s, RSTART + 1, RLENGTH - 2); s = substr(s, RSTART + RLENGTH)
      sub(/:[0-9].*$/, "", t)
      if (t != "" && t !~ / /) print t
    }
  }'
}

# The files a step's log names in its Changed / Fixed lists: every backticked
# path of each bullet ("- `a`, `b` — why" names both, and so does a rework's
# "- 🔴 finding → `a` — why").
step_files_of() {
  local log n
  log=$(log_of "$1") || exit 1; n="$2"
  awk -v n="$n" '
    $0 ~ "^## Step " n " — (implemented|reworked|reviewed)( |$)" { f = 1; next }
    /^## / { f = 0 }
    f && /^### / { l = ($0 ~ /^### (Changed|Fixed alongside|Fixed in review)/); next }
    f && l && /^[-*] /' "$log" | backticked_paths | sort -u
}

# The files the plan's **Files** line of step N names: every backticked path of
# each ';'-separated entry, before that entry's " — " description.
plan_files_of() {
  step_of "$1" "$2" | awk '
    /^- \*\*Files:\*\*/ { f = 1; sub(/^- \*\*Files:\*\* */, "") }
    f && (/^- \*\*/ && !/^- \*\*Files:/ || /^[[:space:]]*$/) { exit }
    f { print }' | tr ';' '\n' | backticked_paths | sort -u
}

# What `approve` stages in by-name mode: the plan's Files line and the step's
# report, kept only where the token is a regular file or a tracked path that was
# deleted — never a directory, which would sweep in unrelated untracked work.
stage_files_of() {
  local f
  { plan_files_of "$1" "$2"; step_files_of "$1" "$2"; } | sort -u | while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [ -f "$root/$f" ] || { [ ! -e "$root/$f" ] && git -C "$root" ls-files --error-unmatch -- "$f" >/dev/null 2>&1; }; then
      printf '%s\n' "$f"
    fi
  done
}

approve_step() {
  local id="" anyway="" subject="" u plan log n st v goal type body sha mode
  while [ $# -gt 0 ]; do
    case "$1" in
      --anyway)    anyway=1 ;;
      --subject)   subject="${2:?--subject needs a value}"; shift ;;
      --subject=*) subject="${1#--subject=}" ;;
      *)           id="$1" ;;
    esac
    shift
  done
  u=$(issue_id "$id") || exit 1
  plan=$(require_plan "$u") || exit 1; log=$(ensure_log "$u") || exit 1
  stamp_marker "$u" >/dev/null

  # The step to close: the 🔨 one, or a ✅ one whose commit never happened.
  n=$(current_of "$u") || exit 1
  if [ "$n" = "none" ] || [ "$(marker_of "$u" "$n")" = "todo" ]; then
    n=$(awk -F'\t' '$2 == "done" { l = $1 } END { print l }' <<<"$(index_of "$u")")
    if [ -z "$n" ] || section_of "$u" "$n" approved | command grep -qE '^commit: ([0-9a-f]{7,}( |$)|none)'; then
      die "no step awaits approval (phase: $(phase_of "$u" 2>/dev/null))"
    fi
  fi
  st=$(marker_of "$u" "$n")
  goal=$(awk -F'\t' -v n="$n" '$1 == n { print $3 }' <<<"$(index_of "$u")")

  if [ "$st" = "progress" ]; then
    v=$(verdict_of "$u" "$n")
    case "$v" in
      approve) ;;
      rework)  [ -n "$anyway" ] || { echo "step $n: verdict is rework — show the 🔴 list, ask, and re-run with --anyway to approve regardless" >&2; exit 3; } ;;
      *)       echo "step $n has no review yet — run /review-step $u" >&2; exit 4 ;;
    esac
    if [ -n "$(ui_changes)" ] && ! ui_evidence_of "$u" "$n"; then
      {
        echo "Blocked: step $n changed UI and its log sections hold no walkthrough table."
        echo "  changed: $(ui_changes | tr '\n' ' ')"
        echo "Follow .claude/ui-walkthrough.md and append '#### UI walkthrough — <surface>' with its"
        echo "table to the step's implemented/reviewed section, then approve again."
        echo "No UI in this project, or a misclassified path → .claude/.ui-paths (UI regex on line 1, '!<regex>' lines exclude)."
      } >&2
      exit 5
    fi
    awk -v n="$n" '
      $0 ~ "^### Step " n " — " && !d { sub(/🔨 in progress/, "✅ done"); d = 1 }
      { print }' "$plan" > "$plan.tmp" && cat "$plan.tmp" > "$plan" && rm -f "$plan.tmp"
    [ "$(marker_of "$u" "$n")" = "done" ] || die "could not mark step $n done in ${plan#"$root"/}"
    echo "✅ step $n marked done"
  fi

  # Board: once per step. A re-run skips it — the server refuses a repeated title.
  if ! section_of "$u" "$n" approved | command grep -q '^snagio: ticked'; then
    if ! bash "$root/.claude/scripts/snagio" complete-step "$u" --title="$goal"; then
      echo "snagio complete-step failed for step $n — fix the cause and run approve again" >&2
      exit 6
    fi
    printf 'snagio: ticked\n' | append_to_log "$u" "Step $n — approved" >/dev/null
    echo "☑ ticked off on the board"
  fi

  # Commit: once per step.
  if section_of "$u" "$n" approved | command grep -qE '^commit: ([0-9a-f]{7,}( |$)|none)'; then
    echo "step $n was already committed"
  else
    mode=$(stage_mode)
    if [ "$mode" = "by-name" ]; then
      local files=() f
      while IFS= read -r f; do
        [ -n "$f" ] && files+=("$f")
      done <<<"$(stage_files_of "$u" "$n")"
      files+=("${plan#"$root"/}" "${log#"$root"/}")
      git -C "$root" add -- "${files[@]}" 2>/dev/null || true
    else
      git -C "$root" add -A
    fi
    if git -C "$root" diff --cached --quiet; then
      printf 'commit: none (nothing to commit)\n' >> "$log"
      echo "nothing to commit for step $n"
    else
      if [ -z "$subject" ]; then
        type=$(awk '/^- \*\*Type:\*\*/ { print tolower($3); exit }' "$plan")
        case "$type" in bug|fix) type=fix ;; feature|feat|improvement|enhancement) type=feat ;; *) type=chore ;; esac
        subject="$type: $goal"
      fi
      body=$( { section_of "$u" "$n" implemented; section_of "$u" "$n" reworked; section_of "$u" "$n" reviewed; } | awk '
        /^### / { f = ($0 ~ /^### Fixed alongside/); next }
        /^## / { f = 0 }
        f && /^[-*] / && tolower($0) !~ /^[-*] +none/ { s = $0; sub(/^[-*] +/, "", s); print "- " s }')
      local out
      if [ -n "$body" ]; then
        out=$(git -C "$root" commit -q -m "$subject" -m "Also fixes:
$body" 2>&1) || { printf 'commit: failed (%s)\n' "$(head -n1 <<<"$out")" >> "$log"; printf '%s\n' "$out" >&2; exit 7; }
      else
        out=$(git -C "$root" commit -q -m "$subject" 2>&1) || { printf 'commit: failed (%s)\n' "$(head -n1 <<<"$out")" >> "$log"; printf '%s\n' "$out" >&2; exit 7; }
      fi
      sha=$(git -C "$root" rev-parse --short HEAD)
      printf 'commit: %s\n' "$sha" >> "$log"
      echo "● committed $sha — $subject"
      [ "$mode" = "by-name" ] && [ -n "$(git -C "$root" status --short)" ] && {
        echo "left unstaged (work that predates the step?):"; git -C "$root" status --short | sed 's/^/  /'
      }
    fi
  fi

  printf 'next: %s\n' "$(phase_of "$u" 2>/dev/null)"
}

cmd="${1:-}"
[ -n "$cmd" ] || { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 1; }
shift

case "$cmd" in
  -h|--help|help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac

case "$cmd" in
  slug)           slugify "${1:-}" ;;
  init)           init_issue "${1:-}" "${2:-}" ;;
  plan)           require_plan "${1:-}" ;;
  plan-path)      plan_of "${1:-}" ;;
  log)            ensure_log "${1:-}" ;;
  uuid)           uuid_of "${1:-}" ;;
  index)          index_of "${1:-}" ;;
  header)         header_of "${1:-}" ;;
  current)        current_of "${1:-}" ;;
  marker)         marker_of "${1:-}" "${2:?step number}" ;;
  step)           step_of "${1:-}" "${2:-}" ;;
  section)        section_of "${1:-}" "${2:?step number}" "${3:?kind}" ;;
  last)           last_kind_of "${1:-}" "${2:?step number}" ;;
  base-sha)       base_sha_of "${1:-}" "${2:?step number}" ;;
  verdict)        verdict_of "${1:-}" "${2:?step number}" ;;
  reviews)        reviews_of "${1:-}" "${2:?step number}" ;;
  phase)          phase_of "${1:-}" ;;
  snapshot)       snapshot_of "${1:-}" ;;
  snapshot-fresh) snapshot_fresh "${1:-}" ;;
  append)         append_to_log "${1:-}" "${2:?heading}" ;;
  stamp)          stamp_marker "${1:-}" ;;
  review-context) review_context "${1:-}" ;;
  carry-forwards) carry_forwards_of "${1:-}" ;;
  triaged)        triaged "${1:-}" ;;
  browser-test)   browser_test_of "${1:-}" ;;
  mode)           mode_of "${1:-}" ;;
  board-steps)    board_steps_of "${1:-}" ;;
  conv)           conv_of "${1:-}" ;;
  warm)           warm_start ;;
  warm-wait)      warm_wait ;;
  surface)        surface_of "${1:-}" ;;
  tree)           tree_of ;;
  tree-logged)    tree_logged_of "${1:-}" "${2:?step number}" ;;
  tree-diff)      tree_diff_of "${1:-}" ;;
  attach)         attach_to_step "${1:-}" "${2:?step number}" "${3:?text}" ;;
  probe-ok)       probe_ok "${1:-}" ;;
  probe-fresh)    probe_fresh "${1:-}" ;;
  approve)        approve_step "$@" ;;
  stage-files)    stage_files_of "$(issue_id "${1:-}")" "${2:?step number}" ;;
  *)              die "unknown command '$cmd'" ;;
esac
