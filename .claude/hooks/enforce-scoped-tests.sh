#!/usr/bin/env bash
# PreToolUse hook (Bash): while a work-issue run is in flight, never run a complete
# test suite — only the tests that belong to the change, or new ones.
#
# Why a hook: a plan's Verify line, a host convention or a pressure-test question
# ("does the whole suite still pass?") keeps talking the model into the full run, and
# the loop pays for it in every implement AND every review. The complete backend /
# unit suite runs once, by the user, before /work-issue resolves (`## Full suite` in
# .claude/issue-conventions.md); the complete e2e suite never gates an issue.
#
# What counts as complete: a test runner started without anything that narrows it —
#   php artisan test · vendor/bin/pest · vendor/bin/phpunit · composer test
#     narrowed by: a path (contains / or .php, not bare tests/), --filter, --dirty, --group
#   npm|yarn|pnpm test / run <script with test or e2e in its name>
#     narrowed by: an argument after `--` (npm) or after the script (yarn/pnpm)
#     a script with lint in its name (e2e:lint) runs no tests and is never complete
#   npx vitest [run] · npx jest · npx playwright test · vp test run
#     narrowed by: any non-flag argument (a file, a spec, a name filter), -t, --grep
#   node --test
#     narrowed by: a file argument without a glob
# Bare `.`, `test`, `tests` and globs (`*`) narrow nothing. Neither does a shell variable
# (`$f`, `${files[@]}`): the hook sees the command text, not the expanded value — the
# block message then says so, so the next attempt spells the paths out.
#
# Dormant outside a work-issue run (no .claude/.work-issue-active marker), and scoped
# to the session that armed it, exactly like enforce-issue-step-gate.sh.
#
# Exit 0 = allow. Exit 2 = block, stderr fed back to the model.

set -o pipefail

root="${CLAUDE_PROJECT_DIR:-$PWD}"
marker="$root/.claude/.work-issue-active"
[ -f "$marker" ] || exit 0

input=$(cat)
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
[ -n "$cmd" ] || exit 0

marker_session=$(head -n1 "$marker" | awk '{print $2}' | tr -d '[:space:]')
current_session=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null || true)
if [ -n "$marker_session" ] \
   && [ "$current_session" != "$marker_session" ] \
   && [ "${CLAUDE_CODE_SESSION_ID:-}" != "$marker_session" ]; then
  exit 0
fi

# Is this argument list narrowed to part of the suite?  $1 = php | js | node
narrowed() {
  local kind="$1"; shift
  local a
  for a in "$@"; do
    case "$a" in
      --filter|--filter=*|--dirty|--group|--group=*|-t|--grep|--grep=*|-g|--testNamePattern|--testNamePattern=*|--test-name-pattern|--test-name-pattern=*)
        return 0 ;;
      -*) continue ;;
      .|./|test|test/|tests|tests/|"") continue ;;
      *\**) continue ;;
    esac
    case "$kind" in
      php)  case "$a" in */*|*.php|*::*) return 0 ;; esac ;;
      node) case "$a" in */*|*.js|*.mjs|*.cjs|*.ts) return 0 ;; esac ;;
      js)   return 0 ;;
    esac
  done
  return 1
}

# Words after a literal `--`, or nothing.
after_dashdash() {
  local seen=""
  for a in "$@"; do
    if [ -n "$seen" ]; then printf '%s\n' "$a"; elif [ "$a" = "--" ]; then seen=1; fi
  done
}

check_segment() {
  local seg="$1" w=() i n tool script
  read -r -a w <<<"$seg" || true
  n=${#w[@]}
  [ "$n" -gt 0 ] || return 0
  # Drop leading VAR=value, env, time, command, exec, nice.
  i=0
  while [ "$i" -lt "$n" ]; do
    case "${w[$i]}" in
      *=*|env|time|command|exec|nice|sudo) i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  w=("${w[@]:$i}"); n=${#w[@]}
  [ "$n" -gt 0 ] || return 0

  # php … artisan test …
  for ((i = 0; i < n - 1; i++)); do
    case "${w[$i]}" in
      *artisan)
        if [ "${w[$((i + 1))]}" = "test" ]; then
          narrowed php "${w[@]:$((i + 2))}" || return 1
          return 0
        fi ;;
    esac
  done

  tool="${w[0]##*/}"
  case "$tool" in
    pest|phpunit)
      narrowed php "${w[@]:1}" || return 1 ;;
    composer)
      local rest=("${w[@]:1}")
      [ "${rest[0]:-}" = "run" ] || [ "${rest[0]:-}" = "run-script" ] && rest=("${rest[@]:1}")
      case "${rest[0]:-}" in
        test|test:*|tests) narrowed php $(after_dashdash "${rest[@]}") || return 1 ;;
      esac ;;
    npm|yarn|pnpm)
      local rest=() skip=""
      for a in "${w[@]:1}"; do
        if [ -n "$skip" ]; then skip=""; continue; fi
        case "$a" in
          --prefix|-C|--cwd|--dir|-w|--workspace) skip=1 ;;
          -*) ;;
          *) rest+=("$a") ;;
        esac
      done
      script=""
      case "${rest[0]:-}" in
        test|t|tst) script=test ;;
        run|run-script) script="${rest[1]:-}" ;;
        exec|dlx|x) # pnpm exec vitest … / yarn dlx …
          check_segment "${rest[*]:1}"; return $? ;;
        vitest|jest|playwright) check_segment "npx ${rest[*]}"; return $? ;;
        *) [ "$tool" != npm ] && script="${rest[0]:-}" ;;
      esac
      case "$script" in
        *lint*) ;;
        *test*|*e2e*|*spec*)
          if [ "$tool" = npm ]; then
            narrowed js $(after_dashdash "${w[@]}") || return 1
          else
            # yarn/pnpm pass everything after the script name through
            local pos=0 j args=()
            for ((j = 1; j < n; j++)); do
              if [ "$pos" = 1 ]; then args+=("${w[$j]}"); fi
              [ "${w[$j]}" = "$script" ] && pos=1
            done
            narrowed js ${args[@]+"${args[@]}"} || return 1
          fi ;;
      esac ;;
    npx|bunx)
      local rest=() a
      for a in "${w[@]:1}"; do case "$a" in -y|--yes|--no-install) ;; *) rest+=("$a") ;; esac; done
      case "${rest[0]:-}" in
        vitest)     [ "${rest[1]:-}" = run ] && rest=("${rest[@]:2}") || rest=("${rest[@]:1}")
                    narrowed js ${rest[@]+"${rest[@]}"} || return 1 ;;
        jest)       narrowed js "${rest[@]:1}" || return 1 ;;
        playwright) [ "${rest[1]:-}" = test ] && { narrowed js "${rest[@]:2}" || return 1; } ;;
        pest|phpunit) narrowed php "${rest[@]:1}" || return 1 ;;
      esac ;;
    vitest)
      local rest=("${w[@]:1}")
      [ "${rest[0]:-}" = run ] && rest=("${rest[@]:1}")
      narrowed js ${rest[@]+"${rest[@]}"} || return 1 ;;
    playwright)
      [ "${w[1]:-}" = test ] && { narrowed js "${w[@]:2}" || return 1; } ;;
    vp)
      if [ "${w[1]:-}" = test ]; then
        local rest=("${w[@]:2}")
        [ "${rest[0]:-}" = run ] && rest=("${rest[@]:1}")
        narrowed js ${rest[@]+"${rest[@]}"} || return 1
      fi ;;
    node)
      local a has=""
      for a in "${w[@]:1}"; do [ "$a" = "--test" ] && has=1; done
      if [ -n "$has" ]; then narrowed node "${w[@]:1}" || return 1; fi ;;
  esac
  return 0
}

# Split the command into simple commands on && || ; | and newlines.
segments=$(printf '%s\n' "$cmd" | awk '{ gsub(/&&|\|\||;|\|/, "\n"); print }')
while IFS= read -r seg; do
  seg="${seg#"${seg%%[![:space:]]*}"}"
  [ -n "$seg" ] || continue
  if ! check_segment "$seg"; then
    case "$seg" in
      *'$'*)
        {
          echo "Blocked: \`$seg\` — the test path sits in a shell variable."
          echo
          echo "This hook reads the command text, not the expanded value, so a run whose files"
          echo "come from a variable or a loop counts as a complete suite. Write the test files out"
          echo "as arguments, all of them in ONE call — no loop, no variable:"
          echo "  php artisan test --compact tests/Feature/ATest.php tests/Unit/BTest.php"
          echo "  npm run e2e -- tests/e2e/a.spec.js tests/e2e/b.spec.js"
        } >&2
        exit 2 ;;
    esac
    {
      echo "Blocked: \`$seg\` runs a complete test suite."
      echo
      echo "While a work-issue run is in flight, only the tests that belong to the change run:"
      echo "the touched or new test files, a --filter / name filter, or the one e2e spec of the"
      echo "surface — e.g. \`php artisan test --compact tests/Feature/FooTest.php\`,"
      echo "\`npx vitest run test/foo.test.js\`, \`npm run e2e -- tests/e2e/foo.spec.js\`."
      echo
      echo "The complete backend / unit suite runs once, by the user, before /work-issue"
      echo "resolves the issue (\`## Full suite\` in .claude/issue-conventions.md). The complete"
      echo "e2e suite never gates an issue. If a Verify line asks for the whole suite, run the"
      echo "tests of this step instead and say so in the report."
    } >&2
    exit 2
  fi
done <<<"$segments"
exit 0
