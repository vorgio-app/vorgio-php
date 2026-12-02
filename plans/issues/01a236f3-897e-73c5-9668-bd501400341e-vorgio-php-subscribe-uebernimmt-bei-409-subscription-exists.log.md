# Work log — 01a236f3-897e-73c5-9668-bd501400341e-vorgio-php-subscribe-uebernimmt-bei-409-subscription-exists

- **Issue:** `01a236f3-897e-73c5-9668-bd501400341e`

## Issue snapshot (2026-12-02)

- **Id:** `01a236f3-897e-73c5-9668-bd501400341e`
- **Type:** improvement
- **Group:** —
- **Status:** in_progress
- **Title:** vorgio-php: subscribe() übernimmt bei 409 „subscription-exists“ das bestehende Abo statt zu scheitern

> **Repo:** Dieses Issue wird **nicht** in der Vorgio-App umgesetzt, sondern im SDK `vorgio-app/vorgio-php` (lokal `~/workspace/vorgio-php`, Pest, PHP 8.2+, aktuell Version 0.5.0). Es liegt im Vorgio-Snagio-Projekt, weil vorgio-php kein eigenes Snagio-Projekt hat. `/work-issue` also aus `~/workspace/vorgio-php` heraus starten oder dort arbeiten.

## Today
`Vorgio\Laravel\Billable::subscribe()` (`src/Laravel/Billable.php:182`) verhindert doppelte Abos nur lokal:
- `vorgioSubscription()->first()` und
- die `operations`-Tabelle in `runOperation()` (`src/Laravel/Billable.php:403`), aus deren `operation_id` der `Idempotency-Key` entsteht.

Beides liegt in der Datenbank des Aufrufers. Ruft der Aufrufer `subscribe()` innerhalb seiner eigenen Transaktion auf und rollt diese danach zurück, verschwinden Subscription-Zeile **und** Operation. Vorgio hat das Abo aber angelegt. Der nächste Versuch läuft mit neuem Key als neues Abo durch. So sind am 01.12.2026 in der Mitgliederverwaltung (`ActivateAssociationBillingAction`) fünf laufende Vorlagen und fünf Rechnungen für „KGA "Sanssouci" e.V.“ entstanden.

Die Vorgio-App lehnt künftig einen zweiten wiederkehrenden Checkout für denselben Kunden (`client.external_id`) mit laufender Vorlage mit **409** ab (Issue `01a236e3-ff95-73db-979e-d5836262379d`). Heute würde `runOperation()` diesen 409 als `VorgioApiException` behandeln, die Operation auf `failed` setzen und den Fehler werfen. Der Aufrufer hätte dann lokal kein Abo, obwohl in Vorgio eines läuft.

## Instead
`subscribe()` erkennt den 409 und **übernimmt** das bestehende Abo lokal, statt zu scheitern.

**Server-Vertrag (liefert Issue `01a236e3-ff95-…`):**
- HTTP 409, RFC 7807, `type` = `https://vorgio.app/problems/subscription-exists`
- Extension-Felder: `client_id` (Vorgio-Kunden-ID) und `invoice` (die bestehende Vorlage als `InvoiceResource`, also dieselbe Form wie `data.invoice` in der Erfolgsantwort von `subscriptions()->start()`, mit `id`, `every`, `next_invoice_at`).

**SDK-Verhalten:**
1. Im `apiCall`-Closure von `subscribe()` einen `VorgioApiException` mit `statusCode === 409` und `problemType()` = `…/subscription-exists` abfangen und in eine Antwort derselben Form wie der Erfolg umwandeln (`['data' => ['client_id' => …, 'invoice' => …]]`). Dann markiert `runOperation()` die Operation als `completed`, und der bestehende `onSuccess` legt die Subscription an (`upsertVorgioBillable`, `vorgio_invoice_id` = ID der bestehenden Vorlage, `every`, `next_invoice_at`, `status` = active).
2. **Rhythmus passt nicht:** Hat die bestehende Vorlage ein anderes `every` als angefordert, wird **nicht** übernommen. Stattdessen kommt eine neue Exception `VorgioSubscriptionExistsException` (erbt von `VorgioApiException`, Status 409) mit Zugriff auf die bestehende Vorlage. Die Operation wird `failed` wie bei anderen 4xx.
3. `VorgioSubscriptionStarted` wird auch bei einer Übernahme ausgelöst, damit Listener des Aufrufers die lokale Subscription sehen. Neues Property `public readonly bool $adopted = false` am Event, abwärtskompatibel per Default-Wert.
4. Andere 409 (z. B. Idempotency-Konflikt bei abweichendem Body, siehe `src/Support/OperationDerivation.php`) verhalten sich unverändert.

**Release:** `0.6.0` (Minor), Eintrag in `CHANGELOG.md` unter „Added“/„Changed“, README-Abschnitt zu `subscribe()` ergänzen.

## Why
Der Server-Schutz allein verhindert die Dublette. Ohne SDK-Anpassung endet aber jede Aktivierung nach einem Rollback mit einem Fehler, und der Aufrufer hat lokal kein Abo, obwohl in Vorgio eines läuft und abrechnet.

## Where
- `src/Laravel/Billable.php` (`subscribe()`, `runOperation()`, `upsertVorgioBillable()`)
- `src/Exception/VorgioApiException.php` (`statusCode`, `problem`, `problemType()`), neu `src/Exception/VorgioSubscriptionExistsException.php`
- `src/Laravel/Events/VorgioSubscriptionStarted.php`
- Tests: `tests/Laravel/…` (Billable-Tests mit gefaktem HTTP)

## Acceptance criteria
- [ ] 409 `subscription-exists` mit gleichem `every` → `subscribe()` gibt eine lokale `Subscription` mit `vorgio_invoice_id` = bestehende Vorlage zurück, die Operation ist `completed`, `VorgioSubscriptionStarted` kommt mit `adopted = true`.
- [ ] 409 `subscription-exists` mit anderem `every` → `VorgioSubscriptionExistsException` mit Daten der bestehenden Vorlage, keine lokale Subscription, Operation `failed`.
- [ ] Andere 409 und andere 4xx verhalten sich wie bisher (Regressionstests).
- [ ] Erfolgsfall ohne 409 ist unverändert, `adopted = false`.
- [ ] `CHANGELOG.md` mit Abschnitt `0.6.0`, README aktualisiert, Tag `v0.6.0` erst nach Freigabe durch den Maintainer (kein Packagist-Schritt, siehe Gating bis zum Launch).

## Out of scope
- Server-seitiger 409 (Issue `01a236e3-ff95-73db-979e-d5836262379d`)
- Versionssprung in der Mitgliederverwaltung: `composer.json` verlangt `"vorgio-app/vorgio-php": "^0.5"`, das schließt 0.6 aus. Das Anheben auf `^0.6` passiert dort in einem eigenen Schritt.
- vorgio-for-woocommerce (nutzt `subscribe()` nicht über `Billable`, prüfen bei Bedarf)

## Decision (2026-12-02)

**D1 — The client maps the 409 to `VorgioSubscriptionExistsException`.** Alternative: catch the plain `VorgioApiException` in `Billable` and only build the typed exception there for the mismatch. Lost because raw `checkouts()->create()` / `subscriptions()->start()` callers (non-Laravel, e.g. vorgio-for-woocommerce) would then have to match the type URI themselves; the client already maps 422/429 to subclasses, so this follows the pattern. Cost: a 409 through `requestRaw()` could also be typed — harmless, it is a subclass.

**D2 — Match on 409 + the exact type URI.** Verified against the server: `PROBLEM_BASE = 'https://vorgio.app/problems/'` is a constant in `../vorgio/app/Exceptions/Handler.php`, so a suffix match buys nothing. Message text is never matched (non-negotiable).

**D3 — Adopt only on equal `every` with `invoice.id` and `client_id` present; otherwise rethrow.** The issue asks for the mismatch exception; a malformed problem (missing id/client) is treated the same way rather than crashing `onSuccess` with a half-filled row. Rethrowing inside `apiCall` keeps `runOperation()` unchanged — it already marks any `VorgioApiException` `failed`.

**D4 — `adopted` flag via a by-reference local.** Alternative: a marker key in the synthesized response. Lost because it would make the synthesized response differ from the server's success shape and could collide with a future server field.

**D5 — Bump `VERSION` to 0.6.0 with a dated CHANGELOG section, no tag.** CLAUDE.md requires the bump on release and 0.5.0 was done the same way in one commit; the AC reserves the tag for the maintainer.

Sibling check: only `/v1/checkouts` (via `Checkouts::create` and `Subscriptions::start`) can send `subscription-exists` from the SDK's surface; `/v1/checkout-intents` also sends it server-side, but the SDK has no resource for it. The webhook controller never creates `Subscription` rows, so adoption cannot race a webhook insert.

## Mode (2026-12-02)

- **Mode:** auto

## Step 1 — started (2026-12-02)

base_sha: 49ee4cc7b83323f17464df01a92196c8aa18cc93
mode: fresh

## Step 1 — implemented (2026-12-02)

base_sha: 49ee4cc7b83323f17464df01a92196c8aa18cc93

### Changed
- `src/Exception/VorgioSubscriptionExistsException.php` — new; extends `VorgioApiException` with status fixed to 409, `TYPE` constant (`https://vorgio.app/problems/subscription-exists`), `existingInvoice(): array<string, mixed>` (problem `invoice`, `[]` if absent/non-array) and `clientId(): ?string`. No `Illuminate\*` import.
- `src/VorgioClient.php` — `throwForResponse()` throws the new exception when status === 409 **and** `$decoded['type'] === VorgioSubscriptionExistsException::TYPE` (strict compare); every other 409 falls through to plain `VorgioApiException`.
- `tests/VorgioClientTest.php` — 4 tests: typed 409 (accessors, problem, problemType, requestId, message, single request), typed 409 without `invoice`/`client_id` → `[]`/null, other-type 409 stays plain `VorgioApiException`, subscription-exists type on a 400 stays plain.

### Fixed alongside
- none

### Carry forward
- none

### Verification
```
vendor/bin/pest tests/VorgioClientTest.php → Tests:    21 passed (50 assertions)
composer format → files: [] (nothing to fix)
composer lint → files: [] (clean)
composer stan → [OK] No errors
```
tree: a9e5b1320a5c1506c407614e5caa97d466f7be8f

### Self-critique
- Constructor drops the `$statusCode` parameter (fixed 409), mirroring `VorgioRateLimitedException` which fixes 429 — keeps the class honest about what it represents.
- Did not add `VorgioSubscriptionExistsException::TYPE`-style constants for other problems; out of scope.
- `requestRaw()` shares `throwForResponse()`, so a 409 subscription-exists there is typed too — harmless (subclass), no test added for that path since no binary endpoint can return it.
- Least sure: whether `TYPE` as a public constant is desired public surface; it is useful for Step 2 and callers that match on `problemType()`.

### Pressure-test questions for the reviewer
1. Does a 409 with any other `type` (e.g. idempotency conflict) still produce a plain `VorgioApiException`? (test "keeps other 409 problems a plain VorgioApiException")
2. Is the match strict on both status and exact type URI, never title/detail?
3. Does the exception message stay free of PII (only title + detail, no client_id/invoice data)?

## Step 1 — reviewed (2026-12-02)

Verdict: approve

### 🔴 Blocking
- none

### Fixed in review
- none

### Fixed alongside
- none

### Carry forward
- none

### Checked
Goal met (typed 409 on exact type, accessors, other 409 / other status stay plain) · `vendor/bin/pest tests/VorgioClientTest.php` → 21 passed (50 assertions), run by reviewer · `composer stan` → [OK] No errors · `composer lint` → files: [] · server contract checked against `../vorgio/app/Exceptions/Handler.php` (PROBLEM_BASE `https://vorgio.app/problems/` + `subscription-exists`, extras `client_id` + `invoice`) · conventions: Non-negotiables, Framework correctness, Tests & hygiene, Static analysis · self-critique claims verified (fixed-409 ctor mirrors `VorgioRateLimitedException`; no `Illuminate\*` import; `requestRaw()` sharing harmless) · walkthrough n/a (none)

### Answers to the pressure-test questions
1. Yes. `src/VorgioClient.php` branch requires `$status === 409 && ($decoded['type'] ?? null) === VorgioSubscriptionExistsException::TYPE`; test "keeps other 409 problems a plain VorgioApiException" (type `idempotency-conflict`, even with an `invoice` field) asserts `not->toBeInstanceOf(VorgioSubscriptionExistsException::class)` and passes. The real server type is `idempotency-key-conflict`, which also does not match.
2. Yes. Strict `===` on both status and the full type URI; title/detail are only used to build the message. Test "does not type a subscription-exists problem that arrives with a status other than 409" pins the status half.
3. Yes. The message is the shared `$title: $detail` built before the branch; `client_id`/`invoice` stay only in `$problem` (the RFC 7807 document every exception already carries) and are never interpolated into the message.

## Step 1 — approved (2026-12-02)

snagio: ticked
