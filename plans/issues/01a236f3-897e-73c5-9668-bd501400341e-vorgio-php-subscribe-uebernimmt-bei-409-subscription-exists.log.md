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
