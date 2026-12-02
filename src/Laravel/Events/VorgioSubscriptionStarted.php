<?php

declare(strict_types=1);

namespace Vorgio\Laravel\Events;

use Vorgio\Laravel\Models\Subscription;

final class VorgioSubscriptionStarted
{
    /**
     * @param  bool  $adopted  True when `subscribe()` did not create a new
     *   subscription but took over the one Vorgio already ran for this
     *   client (409 `subscription-exists` with the same cadence).
     */
    public function __construct(
        public readonly Subscription $subscription,
        public readonly bool $adopted = false,
    ) {
    }
}
