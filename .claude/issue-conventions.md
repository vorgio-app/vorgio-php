# Issue conventions

<!--
  Host-owned review rules for the Snagio issue workflow.

  The generic /plan-issue, /implement-step and /review-step skills read THIS
  file instead of embedding any project-specific rule. Fill each section with
  your project's real conventions; delete what doesn't apply. Keep it tight —
  it is a checklist the reviewer applies to every diff, not documentation.
-->

## Non-negotiables

<!-- vorgio-php: the PHP SDK + Laravel (Cashier-style) integration for the Vorgio API.
     Authoritative detail: CLAUDE.md, README.md, CHANGELOG.md. -->

- **Thin SDK.** Forward JSON, attach auth + idempotency headers, decode, map non-2xx
  to typed exceptions. No caching, no client-side validation, no typed DTOs
  (returns stay `array<string, mixed>`) without discussing the trade-off first.
- **Idempotency.** POST/PATCH/PUT/DELETE carry one `Idempotency-Key`, computed once
  outside the retry loop. Resource POST methods take `operationId: ?string`, never a
  raw key; keys are derived via `OperationDerivation` with a `$purpose` unique within
  the operation. Same `operationId` + purpose → byte-identical output forever.
- **Retry policy.** Only transport errors and 5xx are retried. 4xx (incl. 409, 422,
  429) is never retried by the SDK.
- **`runOperation()` state machine** (`Billable`): one `vorgio_operations` row per
  purpose + billable, `lockForUpdate`, persistent UUIDv7. 4xx marks `failed`,
  transport errors leave `pending`. A queue retry must re-enter the same row and
  replay the same keys — never a second side effect.
- **Exceptions** carry the RFC 7807 problem document, raw body and `X-Request-Id`.
  Match server problems by their `type`/status, never by message text.
- **Webhooks** stay byte-compatible with the server (HMAC-SHA256 over
  `<ts>.<raw_body>`, `t=…,v1=…`, `hash_equals`, 5-min window).
- **Public API is semver.** Changing a public method's signature, return shape or
  thrown exception is a breaking change → note it in CHANGELOG.md. Server contract:
  the Vorgio API (`../vorgio`, `/api/v1`) — never assume a field the server does
  not send.
- **Secrets/PII.** Tokens, webhook secrets and customer data are never logged or
  put into exception messages.

## Framework correctness

- `declare(strict_types=1);` in every PHP file.
- Constructor params readonly and named-friendly; docs/examples use named arguments.
- The SDK core (`src/` outside `src/Laravel/`) must work without Laravel installed —
  no `Illuminate\*` imports there.
- Laravel layer: config via `config('vorgio.*')`; migrations under
  `src/Laravel/database/migrations/`; webhook handlers upsert idempotently and skip
  unknown billables silently.
- `ConnectionDoctor` strings are localized under `vorgio::doctor.*` in **all** shipped
  locales (en, de, fr, es) with `:placeholder` tokens — never concatenated text.

## UI / template rules

- None — this is a library without UI. User-facing text exists only in
  `src/Laravel/lang/*` (see Framework correctness).

## UI walkthrough

<!-- How an agent operates this app by hand to check that controls do what their
     labels promise. The protocol lives in .claude/ui-walkthrough.md; this section
     supplies the host-specific parts it needs. Without them the walkthrough stops,
     so fill all four in.

     - Browser tooling: which tools provide navigate / interact / read DOM /
       read console. Name the exact tool identifiers. snagio:install registers
       Playwright MCP in .mcp.json (mcp__playwright__browser_*) unless the
       Playwright plugin is enabled (mcp__plugin_playwright_playwright__*) — the default;
       it drives its own Chrome window, independent of your open tabs.
     - Boot: the CHEAPEST command that yields a running app with usable data.
       Prefer restoring a seeded database snapshot over re-seeding from scratch,
       and a bare HTTP server over a full dev stack (no asset watcher, queue
       worker or log tailer — a walkthrough needs none of them).
     - Base URL and a login per role.
     - Surfaces: a map from template file to (url, role, how to open). Anything
       not reachable by URL alone — a flyout opened from a row action, a wizard
       step — MUST have a row, or every walkthrough burns its budget guessing.
       The loop reads it row by row (`issue-loop.sh surface <name>`), never whole.
       Once the map outgrows a few dozen rows, move the table to
       .claude/ui-surfaces.md (same columns, same header line) and write
       "- Surfaces: see .claude/ui-surfaces.md" here — the helper reads that file
       when it exists, and this section stays small enough to load every time. -->

- Browser tooling: none — library without UI
- Boot: none
- Base URL / login: none
- Surfaces: none — every step is `Walkthrough: none`

## Tests & hygiene

- New behaviour has a Pest test. SDK tests use `vorgioMockClient()` and assert the
  request shape against `$history` (method, URL, headers, JSON body) — never mock
  `VorgioClient` itself. Laravel-side tests live in `tests/Laravel/` (Orchestra
  Testbench).
- Scoped runs only: `vendor/bin/pest tests/<File>Test.php` or `--filter='…'`.
- Format changed files: `composer format` (PHP-CS-Fixer); `composer lint` must be clean.

## Static analysis

- Command: `composer stan`
- Green: `[OK] No errors`

## Full suite

- Command: `composer test`
- Green: `Tests: … passed`, no failures

## Step order

1. Data — Laravel migrations / models in `src/Laravel/` — `tests/Laravel/MigrationsTest.php`
2. Contract — client, exceptions, resource method signatures — `vendor/bin/pest --filter=…`
3. Behaviour — resources, `Billable`, webhook controller, support utilities — `vendor/bin/pest --filter=…`
4. Docs — README, CHANGELOG, examples

## Commit

<!-- How /approve-step stages a step's commit (`issue-loop.sh approve` reads the
     first Stage line):
     - `all` — `git add -A`: everything in the working tree that git does not
       ignore. Right when nothing but the step's work is ever uncommitted.
     - `by-name` — only the files the step's log names under Changed / Fixed
       alongside / Fixed in review, plus the plan and the log. Right when
       unrelated work often sits in the tree; what stays unstaged is listed. -->

- Stage: `all`

## Deploy tasks

- Deploy runs automatically: none — a library, released by tagging a version (needs no task)
- Kinds: `auto` the deploy script runs it (say where) · `check` run a command and read its result first (dry runs) · `manual` only a person can do it
- Gate: none — `bash .claude/scripts/deploy-tasks.sh list` is read before every release

## Reconciliation steps (run when resolving an issue)

- Bump `VorgioClient::VERSION` (`src/VorgioClient.php`) per semver.
- Add a CHANGELOG.md entry under that version (Keep a Changelog format).
- Update README.md where the public behaviour changed.
