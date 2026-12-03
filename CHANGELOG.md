# Changelog

All notable changes to `vorgio-app/vorgio-php` are documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.7.0] — 2026-12-03

Minor release. `invoices()->accept()` covers the new endpoint for accepting
offers, and the release notes the server changes around it: offers keep
their acceptance date in `accepted_at`, `mark-paid` only takes issued, open
invoices, and `DELETE` archives offers and settled invoices. Backwards
compatible on the SDK side.

### Added

- `Invoices::accept($id, $payload = [], $operationId = null)` for the new
  `POST /v1/invoices/{id}/accept` endpoint (needs `invoices:write`). Accepts
  an issued offer; the optional body `['accepted_at' => 'YYYY-MM-DD']`
  defaults to today on the server. Returns the invoice resource. The server
  answers 422 for invoices, draft offers and offers that are already
  accepted, and 404 for another team's offer. The `Idempotency-Key` derives
  from `$operationId` with the purpose `invoice.accept`.

### Changed

- The invoice resource and webhook payloads (`data.invoice.accepted_at`)
  carry a new `accepted_at` field: the acceptance date of an offer, always
  `null` for invoices. An offer's acceptance date no longer lives in
  `paid_at`. No SDK code changes.
- `POST /v1/invoices/{id}/mark-paid` (`markPaid()`) now answers 422 for
  offers, drafts, Stornorechnungen and cancelled invoices. Only issued, open
  invoices can be marked paid; use `accept()` for offers. `paid_at` on an
  offer in create or PATCH is now a validation error.
- `DELETE /v1/invoices/{id}` (`delete()`) now also archives offers and
  settled invoices (paid, Stornorechnung, cancelled). It answers 422 only for
  open invoices. No SDK code changes.

## [0.6.0] — 2026-12-02

Minor release. A second `subscribe()` for a client Vorgio already bills
recurringly no longer fails: the SDK types the server's 409
`subscription-exists` problem and the `Billable` trait adopts the existing
subscription when the cadence matches. Backwards compatible: the new
exception extends `VorgioApiException`, so existing catches keep working.

### Added

- `Vorgio\Exception\VorgioSubscriptionExistsException`, thrown for HTTP 409
  with problem type `https://vorgio.app/problems/subscription-exists` (by
  `checkouts()->create()` and `subscriptions()->start()`). `existingInvoice()`
  returns the running recurring template, `clientId()` its client. Other
  409s stay a plain `VorgioApiException`.
- `VorgioSubscriptionStarted::$adopted` (`bool`, default `false`): `true`
  when `subscribe()` took over an existing subscription instead of creating
  one.

### Changed

- `Billable::subscribe()` adopts the existing subscription when the server
  answers 409 `subscription-exists` and the running template has the
  requested `every`: it writes the local `vorgio_subscriptions` row for the
  existing template (its `next_invoice_at`, not the request's), marks the
  operation completed and dispatches `VorgioSubscriptionStarted` with
  `adopted: true`. This closes the gap where a caller rolled back its own
  transaction around `subscribe()` and the retry failed. With a different
  cadence it throws `VorgioSubscriptionExistsException` and marks the
  operation failed, as before for any 4xx. When no local billable existed,
  adoption also creates one and fires `VorgioCustomerCreated`.

## [0.5.0] — 2026-11-21

Minor release. `invoices()->cancel()` takes an optional Storno reason, and
the release notes the server changes that reach the webhook mirror.
Backwards compatible: existing `cancel($id, $operationId)` calls send the
same request as before.

### Added

- `invoices()->cancel(string $id, ?string $operationId = null, ?string $reason = null)`:
  the new third argument is sent as `reason`, and the server keeps it on the
  Stornorechnung as `metadata.cancellation_reason`. When it is `null` the
  body stays empty, exactly as before.

### Changed

- The Vorgio scheduler now fires `invoice.sent` for every invoice it
  generates from a recurring template, exactly once per invoice and with the
  same payload as `POST /v1/invoices/{id}/send`. Before, a generated
  invoice reached the webhook mirror only when it was sent by hand;
  `VorgioInvoiceSent` now dispatches for each recurring cycle.
- Invoices generated from a recurring template carry `parent_invoice_id`
  (the template's id) in the API resource and the webhook payload. The
  webhook controller already mapped it into `vorgio_invoices.parent_invoice_id`,
  so the column is now filled for these children; every other invoice keeps
  `null`.
- The first invoice of a recurring checkout now carries the month of its own
  billing date as `billing_period` (a yearly checkout billed 2026-05-16 gets
  `2026-05`, before `2027-05`); later cycles move on by one interval each.
  Before, every generated invoice repeated the same period.
- Positions with `mode: fixed` may now have a negative `amount_cents` (for
  example a "minus instalments already paid" line). The invoice total must
  stay at or above zero: otherwise `invoices()->create()` / `update()` throws
  a `VorgioValidationException` with an error on `positions`. Stornorechnungen
  are unaffected. No SDK code changes.
- The Vorgio API now refuses `PATCH /v1/invoices/{id}` on a finalised invoice,
  `metadata` included, so `invoices()->update()` throws a
  `VorgioValidationException` with an empty `$errors` map and a `problemType()`
  URL ending in `/invoice-not-editable`. Reverse the invoice with
  `POST /v1/invoices/{id}/cancel` instead. The same problem type refuses
  `is_draft: true` or a changed `type` on any numbered row. Drafts, recurring
  templates and offers stay editable. No SDK code changes.

## [0.4.2] — 2026-10-30

### Fixed

- A redelivered `invoice.paid` webhook no longer overwrites the mirror's
  `paid_at`: the first value is kept, also when the payload has none (it used
  to fall back to the current time).
- `invoice.paid` no longer flips a cancelled mirror back to `paid`: the status
  and `cancelled_at` stay, and `paid_at` is only filled if it was empty.
  `VorgioInvoicePaid` still dispatches in both cases, so consumers decide what
  a repeated or late payment means.

## [0.4.1] — 2026-06-02

### Documentation

- The README and `examples/` now note that `client.language` is **optional**:
  when omitted, the Vorgio API defaults the client to the authenticated team's
  invoice locale. No SDK behavior change — the wrapper still forwards whatever
  client payload it's given, and an explicit `language` continues to override.

## [0.4.0] — 2026-06-02

Minor release. Makes the **connection doctor** fully localizable. Every check
`label` and `detail` now resolves through Laravel's translation system under
the `vorgio::doctor.*` namespace instead of hardcoded English, so a consuming
app renders the connection panel in its own locale. Backwards compatible — the
report shape is unchanged and `label`/`detail` are still ready-to-render
strings, just localized to `app()->getLocale()`.

### Added

- **Translations for the connection doctor** shipped for English, German,
  French, and Spanish under `src/Laravel/lang/{en,de,fr,es}/doctor.php`.
- **Publishable translations** via `php artisan vendor:publish --tag=vorgio-lang`
  (lands in `lang/vendor/vorgio/`). Apps can override any string or drop in a
  new `lang/vendor/vorgio/<locale>/doctor.php` to add a language — Laravel's
  loader resolves it automatically.

### Changed

- `Vorgio\Laravel\ConnectionDoctor` no longer hardcodes English check text; it
  looks strings up via the `vorgio::doctor.*` namespace. The
  `VorgioServiceProvider` now calls `loadTranslationsFrom(__DIR__.'/lang',
  'vorgio')`. The `vorgio:doctor` command's own framing lines remain English.

## [0.3.0] — 2026-06-02

Minor release. Adds a **connection doctor** so an integration can verify it is
wired up correctly without guessing — which team + mode a token is bound to,
whether it carries the required abilities, and whether a webhook is actually
registered and reachable. Requires vorgio.app to expose the `GET
/api/v1/connection` and `POST /api/v1/connection/test-webhook` endpoints
(shipped alongside this release). Backwards compatible — existing callers are
unaffected.

### Added

- **`$vorgio->connection()` resource** with `retrieve()` (introspect the
  current team, mode, token abilities, billing readiness, and registered
  webhooks) and `sendTestWebhook()` (ask Vorgio to deliver a signed
  `connection.test` event to your endpoint, proving the shared secret + URL).
- **`Vorgio\Laravel\ConnectionDoctor`** — a service that runs the checks and
  returns a structured `{ok, connection, checks[]}` report, suitable for both
  CLI output and rendering in an operator GUI. The side-effecting webhook
  round-trip is opt-in via `run(includeWebhookTest: true)`.
- **`php artisan vorgio:doctor`** — prints the checklist; `--test-webhook`
  also fires the live test event. Exit code is non-zero when any check fails,
  so it doubles as a deploy/healthcheck gate.
- **Config:** `vorgio.required_abilities` and `vorgio.required_webhook_events`
  let you tune what the doctor considers "correctly set up".

## [0.2.3] — 2026-06-01

Patch release. Fixes a metadata round-trip gap in the Laravel `Billable`
trait, found while preparing the first production (yearly) subscription. No
caller-facing API has changed; existing callers upgrade transparently.

### Fixed

- **`Billable::subscribe()` now forwards a `metadata` key nested in the
  invoice payload.** `/v1/checkouts` reads `metadata` at the **top level**
  and echoes it on every webhook payload. Callers that passed `metadata`
  inside `$invoicePayload` (the natural spot, alongside `subject` /
  `positions`) had it dropped by the server's request validation, so the
  value never reached the invoice or its webhooks. `subscribe()` now lifts a
  `metadata` key out of the invoice payload to the checkout top level.
  Callers already passing top-level metadata are unaffected.

## [0.2.2] — 2026-05-17

Follow-up patch release. v0.2.1's `vorgio_operations` composite index
exceeded MySQL's 3072-byte combined-key cap under utf8mb4 — every
consumer running migrations against MySQL would hit `SQLSTATE[42000]:
1071 Specified key was too long`. SQLite (the SDK's own test driver)
doesn't enforce that limit, which is why the v0.2.1 suite passed and the
regression slipped through. v0.2.2 caps the string columns used in the
composite indexes to lengths that fit the budget.

### Fixed

- **`vorgio_operations` composite index now fits MySQL utf8mb4.** Column
  lengths capped: `billable_type` 191, `billable_id` 64, `purpose` 32,
  `status` 16. Combined index footprint drops from 4 080 bytes to
  ~1 212 bytes.
- **`vorgio_billables`** — `billable_type` 191, `billable_id` 64.
- **`vorgio_subscriptions`** — `every` 32, `status` 16.
- **`vorgio_invoices`** — `status` 16.

No data migration is required: consumers who failed to migrate at
v0.2.1 against MySQL can drop the new constraint by re-running
`php artisan migrate` after upgrading.

## [0.2.1] — 2026-05-17

Patch release. Fixes two Laravel-layer issues uncovered while wiring v0.2.0
into MVGV. No caller-facing API has changed; consumers on bigint-keyed
billables can upgrade transparently.

### Fixed

- **Polymorphic `billable_id` is now a string column.** Previously declared
  as `unsignedBigInteger` on `vorgio_billables` and `vorgio_operations`,
  which silently truncated UUIDs to `0` and broke every polymorphic
  lookup for consumers that key their billable model with `HasUuids`
  (e.g. MVGV's `Association`). The column now stores whatever key shape
  the consumer model uses. `VorgioBillable::$casts['billable_id'] =>
  'integer'` was dropped accordingly.

### Added

- **`vorgio_invoices` mirror persists more of the webhook payload.** Five
  additional columns — `number`, `billing_date`, `every`,
  `next_invoice_at`, `metadata` — populated by the webhook controller
  from the inbound `invoice` object. Consumer UIs that previously needed
  to round-trip to the API for the invoice number / billing date can
  now read them from the mirror.

### Tests

- Cashier-style test fixture (`TestAssociation` + `test_associations`)
  switched to UUID PKs so the full suite exercises the polymorphic-id
  path the same way MVGV does in production. Pin against future
  regressions of the v0.2.0 bigint trap.

### Upgrade notes

Drop the new dependency, run `php artisan migrate` — no further action
needed. No data migration is required: any rows previously written by
v0.2.0 against a UUID-keyed billable would have a `billable_id` of `0`
(broken anyway), so the schema change loses nothing.

## [0.2.0] — 2026-05-16

The headline change is the Cashier-style Laravel layer. The core SDK
remains framework-agnostic; Laravel consumers get a `Billable` trait and
Vorgio-owned mirror tables that absorb the correctness primitives every
integrator was reinventing by hand.

### Added

- **`Resource\Subscriptions`** — new resource with `start()`,
  `changeCycle()`, `stop()` methods backed by the matching V endpoints.
  Accessed via `$vorgio->subscriptions()`.
- **`Invoices::cancel($id, $operationId = null)`** — issues a
  Stornorechnung (UStG §14c / GoBD-compliant legal cancellation).
- **`Support\OperationDerivation`** — single source of truth for deriving
  per-purpose `Idempotency-Key` headers, deterministic position UUIDs,
  and snapshot timestamps from one caller-supplied UUIDv7. Replaces
  hand-rolled key strings in every previously-known integrator.
- **`Util\Uuid::v5()` and `Util\Uuid::extractTimestampMs()`** — UUIDv5
  derivation and UUIDv7 timestamp extraction. `Uuid::NAMESPACE_VORGIO_OP`
  is the locked-in namespace for all operation derivations.
- **Internal retry** — the SDK now retries up to 3 times on transport
  failures and 5xx responses, replaying the same `Idempotency-Key` and
  body each attempt. Configurable via `new VorgioClient(retry: ...)`.
  Never retries 4xx; 429 keeps its existing `Retry-After`-aware path.
- **Cashier-style Laravel layer** (`src/Laravel/`):
  - `Vorgio\Laravel\Billable` trait — drop into any Eloquent model to
    gain `subscribe()`, `changeBillingCycle()`, `cancelSubscription()`,
    `createAsVorgioCustomer()`, and the relations.
  - Four auto-loaded migrations creating polymorphic Vorgio-owned tables
    (`vorgio_billables`, `vorgio_subscriptions`, `vorgio_operations`,
    `vorgio_invoices`). No columns ever added to the consumer's domain
    tables.
  - Webhook controller registered at `config('vorgio.webhook.route')`
    that verifies signatures, upserts the mirror rows, and dispatches
    typed Laravel events.
  - Typed events: `VorgioCustomerCreated`, `VorgioSubscriptionStarted`,
    `VorgioSubscriptionStopped`, `VorgioBillingCycleChanged`,
    `VorgioInvoiceSent`, `VorgioInvoicePaid`, `VorgioInvoiceCancelled`.
  - Publish groups `vorgio-config` and `vorgio-migrations`.
- **Examples** — `examples/recurring-billing.php` (framework-agnostic)
  and `examples/cashier-style.php` (Laravel trait flow).

### Changed

- **BREAKING:** `?string $idempotencyKey` parameter renamed to
  `?string $operationId` on `Invoices::create`, `Invoices::send`,
  `Invoices::markPaid`, `Clients::create`, and `Checkouts::create`. The
  new parameter must be a UUIDv7; the SDK derives per-purpose
  `Idempotency-Key` headers from it via `OperationDerivation`. Callers
  that need to set an `Idempotency-Key` directly can still pass one
  through the low-level `VorgioClient::request()` headers argument.
- **BREAKING:** `VorgioClient` constructor accepts an optional
  `RetryPolicy $retry` parameter. Default behaviour is now *retry on*
  (`enabled: true`, 3 attempts).
- `VorgioClient::VERSION` bumped to `0.2.0`.

### Migration guide (from 0.1.x)

Mechanical rename:

```diff
- $vorgio->checkouts()->create($payload, idempotencyKey: $key);
+ $vorgio->checkouts()->create($payload, operationId: $opId);
```

`$opId` must be a UUIDv7 string (the SDK now derives a per-purpose
`Idempotency-Key` from it, instead of forwarding an opaque string).
Generate one via `Vorgio\Util\Uuid::v7()` and persist it before the
first call so retries replay the same value:

```php
use Vorgio\Util\Uuid;

$opId = $order->get_meta('_vorgio_operation_id');
if ($opId === '') {
    $opId = Uuid::v7();
    $order->update_meta_data('_vorgio_operation_id', $opId);
    $order->save();
}

$vorgio->checkouts()->create($payload, operationId: $opId);
```

**WooCommerce plugin consumers:** `vorgio-for-woocommerce` ≤ 0.1.x
constructs idempotency keys as `'wc-order-{id}-{key}'` — non-UUIDv7
strings. v0.2.0 of this SDK will reject those at runtime. Coordinate
the plugin's release so it derives a UUIDv7 from order meta (pattern
above) before bumping its SDK constraint to `^0.2.0`.

Recurring-billing consumers should switch from the bespoke
`invoices()->create() + invoices()->send() + invoices()->delete()` dance
to either `subscriptions()->start() / ->changeCycle() / ->stop()` (core
SDK) or the new `Vorgio\Laravel\Billable` trait (Laravel apps).

## [0.1.0] — 2026-04-09

Initial public release.

[0.2.2]: https://github.com/vorgio-app/vorgio-php/releases/tag/v0.2.2
[0.2.1]: https://github.com/vorgio-app/vorgio-php/releases/tag/v0.2.1
[0.2.0]: https://github.com/vorgio-app/vorgio-php/releases/tag/v0.2.0
[0.1.0]: https://github.com/vorgio-app/vorgio-php/releases/tag/v0.1.0
