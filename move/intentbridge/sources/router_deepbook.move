/// `intentbridge::router_deepbook` — the concrete DeepBook V3 route. Two
/// directional functions discharge the `router_swap` authorization through a
/// real permissionless swap. All DeepBook coupling is isolated here so
/// `router_swap` stays route-agnostic and unit-testable.
module intentbridge::router_deepbook;

use sui::clock::Clock;
use sui::coin::Coin;

#[error]
const EIntentExpired: vector<u8> = b"intent expired (now > intent_expiry_ms)"; // §7 #42

/// Fail-fast freshness gate on the user's intent expiry. Independent of (and
/// usually shorter than) the guardian verdict TTL. Boundary now == deadline is OK.
public(package) fun assert_intent_not_expired(clock: &Clock, intent_expiry_ms: u64) {
    assert!(clock.timestamp_ms() <= intent_expiry_ms, EIntentExpired);
}
