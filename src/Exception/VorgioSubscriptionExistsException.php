<?php

declare(strict_types=1);

namespace Vorgio\Exception;

use Throwable;

/**
 * Thrown for HTTP 409 with problem type {@see self::TYPE}: the client already
 * has a running subscription, so the server refused a second recurring
 * checkout.
 *
 * The problem document carries the existing recurring template as `invoice`
 * and its `client_id`; {@see self::existingInvoice()} and
 * {@see self::clientId()} expose them so callers can adopt the existing
 * subscription instead of failing. It extends {@see VorgioApiException}, so
 * existing catches keep working.
 */
class VorgioSubscriptionExistsException extends VorgioApiException
{
    public const TYPE = 'https://vorgio.app/problems/subscription-exists';

    /**
     * @param  array<string, mixed>  $problem
     */
    public function __construct(
        string $message,
        array $problem = [],
        ?string $rawBody = null,
        ?string $requestId = null,
        ?Throwable $previous = null,
    ) {
        parent::__construct($message, 409, $problem, $rawBody, $requestId, $previous);
    }

    /**
     * The existing recurring template (the problem's `invoice`), or `[]` if absent.
     *
     * @return array<string, mixed>
     */
    public function existingInvoice(): array
    {
        $invoice = $this->problem['invoice'] ?? null;

        if (! is_array($invoice)) {
            return [];
        }

        /** @var array<string, mixed> $invoice */
        return $invoice;
    }

    /**
     * The client that already holds the subscription, or null if absent.
     */
    public function clientId(): ?string
    {
        return isset($this->problem['client_id']) && is_string($this->problem['client_id'])
            ? $this->problem['client_id']
            : null;
    }
}
