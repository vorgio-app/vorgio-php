# Plan: vorgio-php: subscribe() übernimmt bei 409 „subscription-exists“ das bestehende Abo statt zu scheitern

- **Issue:** `01a236f3-897e-73c5-9668-bd501400341e`
- **Type:** improvement
- **Plan written:** 2026-12-02

## Context

`Billable::subscribe()` guards against duplicate subscriptions only locally (the
`vorgio_subscriptions` row and the `vorgio_operations` row). When the caller rolls back
its own transaction around `subscribe()`, both rows vanish while Vorgio keeps the
template, and the next attempt creates a second subscription with a new key. The server
now refuses a second recurring checkout for the same client with HTTP 409, problem type
`https://vorgio.app/problems/subscription-exists`, carrying `client_id` and the existing
template as `invoice` (`../vorgio/app/Http/Controllers/Api/V1/CheckoutController.php:77`).
Today that 409 surfaces as a plain `VorgioApiException`, marks the operation `failed` and
leaves the caller without a local subscription. The change lands in `VorgioClient::throwForResponse()`
(typed exception), `Billable::subscribe()` (adopt or rethrow) and `VorgioSubscriptionStarted`
(`adopted` flag), released as 0.6.0.

## Design decisions

**D1 — The client maps the 409 to `VorgioSubscriptionExistsException`, not `Billable`.** `throwForResponse()` throws it for status 409 + that exact `type`, like it does for 422/429; it extends `VorgioApiException`, so existing catches keep working, and non-Laravel callers of `checkouts()->create()` / `subscriptions()->start()` get it too.
**D2 — Match on status 409 and the exact `type` URI.** The server's `PROBLEM_BASE` is a constant (`https://vorgio.app/problems/`); never the title or detail text.
**D3 — Adopt only when the existing template's `every` equals the requested one and both `invoice.id` and `client_id` are present.** Otherwise the typed exception is rethrown unchanged, so `runOperation()` marks the operation `failed` — `runOperation()` itself is not touched.
**D4 — The `adopted` flag travels from `apiCall` to `onSuccess` by a by-reference local, not a marker key in the synthesized response.** The synthesized response keeps exactly the success shape `['data' => ['client_id', 'invoice']]`.
**D5 — `VorgioClient::VERSION` goes to `0.6.0` with a dated `## [0.6.0]` CHANGELOG section; no git tag.** The tag waits for the maintainer.

## Acceptance criteria

- [ ] 409 `subscription-exists` with the same `every` → `subscribe()` returns a local `Subscription` with `vorgio_invoice_id` = the existing template, the operation is `completed`, `VorgioSubscriptionStarted` fires with `adopted = true`.
- [ ] 409 `subscription-exists` with a different `every` → `VorgioSubscriptionExistsException` carrying the existing template, no local subscription, operation `failed`.
- [ ] Other 409s and other 4xx behave as before (regression tests).
- [ ] Success without 409 is unchanged, `adopted = false`.
- [ ] `CHANGELOG.md` has a `0.6.0` section, README updated; tag `v0.6.0` only after the maintainer's approval (no Packagist step).

**Sibling inventory — callers that can receive `subscription-exists`** (`grep -rn "'/checkouts'\|subscriptions()->start\|checkouts()->create" src`)

| call site | same defect? | handled in |
|---|---|---|
| `src/Resource/Subscriptions.php:38` (`start()` → `/checkouts`) | yes — gets the typed exception | Step 1 (client mapping) |
| `src/Resource/Checkouts.php:33` (`create()` → `/checkouts`) | yes — gets the typed exception; no adoption (raw resource, caller decides) | Step 1 (client mapping) |
| `src/Laravel/Billable.php:210` (`subscribe()`) | yes — the reported one | Step 2 |
| `createAsVorgioCustomer()` / `changeBillingCycle()` / `cancelSubscription()` | no — their endpoints never send `subscription-exists` | — |
| `/v1/checkout-intents` (server) | no — the SDK has no resource for it | — |

## Steps

<!-- Ladder: 2 Contract → 3 Behaviour (+ 4 Docs riding along) -->

### Step 1 — Map 409 subscription-exists to a typed VorgioSubscriptionExistsException — ✅ done

- **Goal:** `VorgioClient::throwForResponse()` throws `VorgioSubscriptionExistsException` (extends `VorgioApiException`, status 409) for a 409 with type `https://vorgio.app/problems/subscription-exists`; it exposes `existingInvoice(): array<string, mixed>` (the problem's `invoice`, `[]` if absent) and `clientId(): ?string`. Any other 409 still throws a plain `VorgioApiException`.
- **Files:** `src/Exception/VorgioSubscriptionExistsException.php` — new; `src/VorgioClient.php` — mapping branch in `throwForResponse()`; `tests/VorgioClientTest.php` — typed 409 (accessors, problem, requestId), other 409 stays plain `VorgioApiException`, 409 with the type but no `invoice` → `existingInvoice() === []`.
- **Verify:** `vendor/bin/pest tests/VorgioClientTest.php` — new and existing tests pass; `composer lint` and `composer stan` clean.
- **Review hardest:** the match is on status **and** the exact type — a 409 idempotency conflict (other type) must not become the new class; no `Illuminate\*` import in the core exception.
- **Risks:** `requestRaw()` shares `throwForResponse()` — a 409 there now may be typed too, which is harmless (subclass).
- **Walkthrough:** none

### Step 2 — subscribe() adopts the existing subscription on a matching 409, releases 0.6.0 with CHANGELOG and README — ✅ done

- **Goal:** In `subscribe()`'s `apiCall`, catch `VorgioSubscriptionExistsException`; when `existingInvoice()['id']` is set and `existingInvoice()['every'] === $every`, return `['data' => ['client_id' => clientId(), 'invoice' => existingInvoice()]]` and set a by-reference `$adopted = true`; otherwise rethrow. `VorgioSubscriptionStarted` gains `public readonly bool $adopted = false` and `onSuccess` passes the flag. `VERSION` = `0.6.0`; `CHANGELOG.md` gets `## [0.6.0] — <date>` (Added: exception, `adopted`; Changed: `subscribe()` adopts); README's `subscribe()` section explains the adoption and the exception.
- **Files:** `src/Laravel/Billable.php` — `subscribe()`; `src/Laravel/Events/VorgioSubscriptionStarted.php` — `adopted`; `tests/Laravel/BillableTraitTest.php` — adopt (row, `vorgio_invoice_id`, `next_invoice_at`, operation `completed`, event `adopted === true`), mismatch (exception with template, no row, operation `failed`), other 409 and a 422 (operation `failed`, plain exception), success path asserts `adopted === false`; `src/VorgioClient.php` — `VERSION`; `CHANGELOG.md`; `README.md`.
- **Verify:** `vendor/bin/pest tests/Laravel/BillableTraitTest.php` — new and existing tests pass; `vendor/bin/pest --filter='User-Agent headers'` still passes after the version bump; `composer lint` and `composer stan` clean.
- **Review hardest:** the mismatch path must leave **no** local subscription and a `failed` operation, and the adopted `Subscription` must take `next_invoice_at` from the existing template, not from the request.
- **Risks:** `upsertVorgioBillable()` fires `VorgioCustomerCreated` on adoption when no local billable exists — correct, but listeners see it; a missing `client_id` in the problem would crash `onSuccess` — adopt only when it is present (else rethrow).
- **Walkthrough:** none
