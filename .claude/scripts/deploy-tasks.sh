#!/usr/bin/env bash
# deploy-tasks.sh — what has to happen when the code of an issue reaches production.
#
# A host often resolves many issues in parallel worktrees and deploys them as one
# batch, days later. By then nobody remembers that one of them needs a command run
# after the deploy. So the task travels with the code: one file per issue under
# deploy/pending/, written in the issue's reconciliation commit. Unmerged, it is
# not due and nobody sees it; merged, it is due with the next deploy, whichever
# batch that is. Worktrees never conflict on it, because every issue writes its
# own file.
#
# File grammar (deploy/pending/<full issue id>-<slug>.md; older files carry only the
# first 8 characters — the Issue line, never the file name, says whose task it is):
#
#   # <title: what to do, in the host's language>
#
#   - **Issue:** `<full issue id>`
#   - **Kind:** auto | check | manual
#   - **Since:** <app version that ships it, or ->
#
#   <free text: numbered steps, the command, what to look at, known gaps>
#
# Kind:  auto   — the deploy script runs it (say where); listed for the record
#        check  — run a command and look at its result before going on (dry runs)
#        manual — only a person can do it (tell a customer, fix data by hand)
#
# Usage: bash .claude/scripts/deploy-tasks.sh <command> [args]   (from the project root)
#
#   list                    every pending task, grouped by kind (manual, check, auto), with its text
#   check                   exit 0 when nothing is pending; else exit 1 and one line per task
#   new <id> <title> [kind] create the issue's pending file from the template; prints its path
#   path <id>               the issue's pending file; exit 1 when it has none
#   done <version> [file…]  move the pending files (all, or the named ones) to deploy/done/<version>/
#   lint                    every pending file follows the grammar and no two claim the same issue;
#                           exit 1 naming the defects
#   suspects [base]         changes on this branch that usually need a deploy task (base: merge-base with main)
#
# DEPLOY_TASKS_DIR overrides the folder (default: deploy).

set -euo pipefail

DIR="${DEPLOY_TASKS_DIR:-deploy}"
PENDING="$DIR/pending"
DONE="$DIR/done"
KINDS="manual check auto"
ID_RE='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

die() {
    printf '%s\n' "$*" >&2
    exit 2
}

full_id() {
    local id="$1"
    if [[ ! "$id" =~ $ID_RE ]]; then
        die "deploy-tasks: '$id' is not a full issue id (36 characters)."
    fi
    printf '%s' "$id"
}

slug() {
    # kebab-case ascii, at most 60 characters, cut at a word boundary
    local full
    full="$(printf '%s' "$1" \
        | sed -e 's/ä/ae/g; s/ö/oe/g; s/ü/ue/g; s/Ä/ae/g; s/Ö/oe/g; s/Ü/ue/g; s/ß/ss/g' \
        | tr '[:upper:]' '[:lower:]' \
        | sed -e 's/[^a-z0-9]\{1,\}/-/g; s/^-//; s/-$//')"
    if [[ ${#full} -le 60 ]]; then
        printf '%s' "$full"
        return
    fi
    full="${full:0:61}"
    printf '%s' "${full%-*}"
}

pending_files() {
    [[ -d "$PENDING" ]] || return 0
    find "$PENDING" -maxdepth 1 -type f -name '*.md' | LC_ALL=C sort
}

field() {
    # field <file> <name> — the value of '- **<name>:** …', backticks stripped
    sed -n "s/^- \*\*$2:\*\* *//p" "$1" | head -n1 | tr -d '`' | sed -e 's/[[:space:]]*$//'
}

title_of() {
    sed -n 's/^# //p' "$1" | head -n1
}

body_of() {
    # everything after the header fields
    awk 'f { print; next } /^- \*\*Since:\*\*/ { f = 1 }' "$1" | sed -e '/./,$!d'
}

lint_file() {
    local file="$1" kind id
    [[ -n "$(title_of "$file")" ]] || { printf '%s: no "# <title>" line\n' "$file"; return 1; }
    id="$(field "$file" Issue)"
    [[ "$id" =~ $ID_RE ]] \
        || { printf '%s: "- **Issue:**" is not a full issue id\n' "$file"; return 1; }
    kind="$(field "$file" Kind)"
    [[ " $KINDS " == *" $kind "* ]] \
        || { printf '%s: "- **Kind:**" must be one of: %s (is "%s")\n' "$file" "$KINDS" "$kind"; return 1; }
    [[ -n "$(field "$file" Since)" ]] \
        || { printf '%s: no "- **Since:**" line (a version, or -)\n' "$file"; return 1; }
    [[ -n "$(body_of "$file" | tr -d '[:space:]')" ]] \
        || { printf '%s: no text below the header — say what to do\n' "$file"; return 1; }
    if grep -q '…' <<<"$(body_of "$file")"; then
        printf '%s: the template placeholder "…" is still in the text\n' "$file"
        return 1
    fi
}

cmd_list() {
    local files count kind file
    files="$(pending_files)"
    if [[ -z "$files" ]]; then
        printf 'No deploy tasks pending (%s/ is empty).\n' "$PENDING"
        return 0
    fi
    count="$(wc -l <<<"$files" | tr -d ' ')"
    printf '%s deploy task(s) pending in %s/\n' "$count" "$PENDING"
    for kind in $KINDS; do
        while IFS= read -r file; do
            [[ "$(field "$file" Kind)" == "$kind" ]] || continue
            printf '\n━━ [%s] %s\n' "$kind" "$(title_of "$file")"
            printf '   %s · issue %s · since %s\n\n' "$file" "$(field "$file" Issue)" "$(field "$file" Since)"
            body_of "$file" | sed -e 's/^/   /'
        done <<<"$files"
    done
    while IFS= read -r file; do
        kind="$(field "$file" Kind)"
        [[ " $KINDS " == *" $kind "* ]] && continue
        printf '\n━━ [?] %s — unknown kind "%s"; run lint\n   %s\n' "$(title_of "$file")" "$kind" "$file"
    done <<<"$files"
    printf '\nAfter the deploy: bash .claude/scripts/deploy-tasks.sh done <version>\n'
}

cmd_check() {
    local files file
    files="$(pending_files)"
    [[ -z "$files" ]] && { printf 'No deploy tasks pending.\n'; return 0; }
    while IFS= read -r file; do
        printf '[%s] %s  (%s)\n' "$(field "$file" Kind)" "$(title_of "$file")" "$file"
    done <<<"$files"
    printf 'Pending deploy tasks — read them: bash .claude/scripts/deploy-tasks.sh list\n' >&2
    return 1
}

cmd_path() {
    # matches on the full id in the Issue line: UUIDv7 ids share their first
    # characters for a minute, so a file-name prefix can name another issue
    local id file
    id="$(full_id "${1:-}")"
    while IFS= read -r file; do
        [[ -n "$file" ]] || continue
        if [[ "$(field "$file" Issue)" == "$id" ]]; then
            printf '%s\n' "$file"
            return 0
        fi
    done < <(pending_files)
    return 1
}

cmd_new() {
    local id title kind file existing
    id="$(full_id "${1:-}")"
    title="${2:-}"
    kind="${3:-check}"
    [[ -n "$title" ]] || die "deploy-tasks: new <id> <title> [kind] — the title is missing."
    [[ " $KINDS " == *" $kind "* ]] || die "deploy-tasks: kind must be one of: $KINDS"
    if existing="$(cmd_path "$id")"; then
        die "deploy-tasks: $existing already exists for this issue — edit it instead."
    fi
    mkdir -p "$PENDING"
    file="$PENDING/${id}-$(slug "$title").md"
    cat >"$file" <<MD
# $title

- **Issue:** \`$id\`
- **Kind:** $kind
- **Since:** -

1. …
MD
    printf '%s\n' "$file"
}

cmd_done() {
    local version="${1:-}" files file target
    [[ -n "$version" ]] || die "deploy-tasks: done <version> [file…] — the version is missing."
    shift
    if [[ $# -gt 0 ]]; then
        files="$(printf '%s\n' "$@")"
    else
        files="$(pending_files)"
    fi
    [[ -n "$files" ]] || { printf 'Nothing pending to move.\n'; return 0; }
    target="$DONE/$version"
    mkdir -p "$target"
    while IFS= read -r file; do
        [[ -f "$file" ]] || die "deploy-tasks: $file does not exist."
        if git ls-files --error-unmatch "$file" >/dev/null 2>&1; then
            git mv "$file" "$target/"
        else
            mv "$file" "$target/"
        fi
        printf 'done: %s → %s/\n' "$file" "$target"
    done <<<"$files"
    printf 'Commit the move so the next deploy does not list them again.\n'
}

cmd_lint() {
    # also refuses two files with the same Issue line: `path` would return only the
    # first, so the second task would never be listed for its issue
    local files file id first seen='' bad=0
    files="$(pending_files)"
    [[ -z "$files" ]] && { printf 'ok (nothing pending)\n'; return 0; }
    while IFS= read -r file; do
        lint_file "$file" || bad=1
        id="$(field "$file" Issue)"
        [[ "$id" =~ $ID_RE ]] || continue
        first="$(awk -v id="$id" 'substr($0, 1, 36) == id { print substr($0, 38); exit }' <<<"$seen")"
        if [[ -n "$first" ]]; then
            printf '%s: same "- **Issue:**" as %s — one file per issue, merge them\n' "$file" "$first"
            bad=1
            continue
        fi
        seen+="$id $file"$'\n'
    done <<<"$files"
    [[ $bad -eq 0 ]] && printf 'ok\n'
    return $bad
}

cmd_suspects() {
    local base="${1:-}" main changed added found=0
    if [[ -z "$base" ]]; then
        for main in main master; do
            if git rev-parse --verify -q "$main" >/dev/null; then
                base="$(git merge-base HEAD "$main")"
                break
            fi
        done
    fi
    [[ -n "$base" ]] || die "deploy-tasks: no main/master branch — pass a base."

    changed="$( { git diff --name-status "$base" HEAD; git diff --name-status HEAD; } | sort -u)"
    added="$(awk '$1 == "A" { print $2 }' <<<"$changed")"

    report() {
        found=1
        printf '%s\n' "$1"
    }

    while IFS= read -r file; do
        [[ -z "$file" ]] && continue
        case "$file" in
            app/Console/Commands/*.php) report "new console command: $file — meant to be run once after the deploy?" ;;
            config/*.php) report "new config file: $file — does production need new env values?" ;;
            "$PENDING"/*) ;;
        esac
    done <<<"$added"

    local env_file keys
    for env_file in .env.example .env.production.example; do
        [[ -f "$env_file" ]] || continue
        keys="$( { git diff "$base" -- "$env_file"; git diff HEAD -- "$env_file"; } \
            | sed -n 's/^+\([A-Z][A-Z0-9_]*\)=.*/\1/p' | sort -u | tr '\n' ' ')"
        [[ -n "${keys// /}" ]] && report "new keys in $env_file: ${keys% } — set them in production"
    done

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        case "$line" in
            *routes/console.php|*app/Console/Kernel.php) report "schedule changed: ${line##*[[:space:]]} — does the server's scheduler or a daemon need a change?" ;;
            *composer.json) git diff "$base" -- composer.json | grep -q '^[+-].*"php"' \
                && report "PHP requirement changed in composer.json — production PHP version?" ;;
        esac
    done <<<"$changed"

    if [[ $found -eq 0 ]]; then
        printf 'none\n'
    fi
}

command="${1:-list}"
[[ $# -gt 0 ]] && shift

case "$command" in
    list) cmd_list ;;
    check) cmd_check ;;
    new) cmd_new "$@" ;;
    path) cmd_path "$@" ;;
    done) cmd_done "$@" ;;
    lint) cmd_lint ;;
    suspects) cmd_suspects "$@" ;;
    -h | --help | help) sed -n '2,/^set -euo/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//' ;;
    *) die "deploy-tasks: unknown command '$command' — run with --help." ;;
esac
