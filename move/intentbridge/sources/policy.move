/// `intentbridge::policy` — owned, per-principal spending caps (spec §5.1).
///
/// An `IntentPolicy` is an **owned** object: only its holder can place it in a
/// transaction, so the object model itself gates who may spend. Mutation of the
/// rolling-day counter happens inside the owner's own tx → no shared-object
/// consensus, parallel-executable, cheapest path (spec §0.1, §5.1).
///
/// `PolicyCap` is a separate transferable capability that authorizes *changing*
/// the caps. Splitting "spend" (owned object) from "administer" (cap) lets a B2B
/// tenant hand the policy object to an automated signer while keeping cap-raising
/// authority elsewhere (spec §8, defends T8: SDK consumer cannot self-escalate).
module intentbridge::policy;

use sui::clock::Clock;

// === Error codes ===
// `#[error]` constants surface as human-readable aborts in the CLI/explorer and
// carry their (module, constant) identity off-chain — no separate numeric→message
// table needed. IDs in comments trace back to architecture spec §7.

#[error]
const EPolicyExpired: vector<u8> = b"policy expired";                          // §7 #1
#[error]
const ETxCapExceeded: vector<u8> = b"value exceeds per-transaction cap";       // §7 #2
#[error]
const EDayCapExceeded: vector<u8> = b"value exceeds daily cap";                // §7 #3
#[error]
const ERecipientNotWhitelisted: vector<u8> = b"recipient not in whitelist";   // §7 #4
#[error]
const EZeroAmount: vector<u8> = b"amount must be non-zero";                    // §7 #10
#[error]
const EWrongCap: vector<u8> = b"cap does not administer this policy";         // §7 #11

/// Milliseconds per UTC day — boundary for the rolling-day cap.
const DAY_MS: u64 = 86_400_000;

/// Sentinel meaning "no recipient applies to this action" (e.g. a swap, whose
/// output returns to the sender). Whitelist enforcement is skipped for it; flows
/// that *do* pay a third party (router_pay) pass the real recipient instead.
const NO_RECIPIENT: address = @0x0;

/// Owned per-principal spending policy. All value fields are per-coin **base
/// units** in MVP (USD-equivalent via Pyth is v1, spec §0.1).
public struct IntentPolicy has key, store {
    id: UID,
    owner: address,
    /// Hard ceiling for a single action's value.
    max_per_tx: u64,
    /// Hard ceiling for cumulative value within one UTC day.
    max_per_day: u64,
    /// Value already consumed in the current `day_index`.
    used_today: u64,
    /// `clock.timestamp_ms() / DAY_MS` of the day `used_today` accounts for.
    day_index: u64,
    /// Empty = allow any recipient. Non-empty = recipient must be a member.
    recipient_whitelist: vector<address>,
    /// Policy validity deadline in ms; `0` = never expires.
    expiry_ms: u64,
    /// Strictly-increasing per-policy nonce; seeds intent_hash uniqueness so the
    /// guardian consumed-set can never collide (move-notes 2026-06-15).
    next_seq: u64,
}

/// Capability authorizing cap/whitelist/expiry edits on one specific policy.
public struct PolicyCap has key, store {
    id: UID,
    policy_id: ID,
}

/// Create a policy + its admin cap, bound to `ctx.sender()` as owner.
/// Returns both so callers can route them (keep, or split cap to a tenant admin).
public fun new(
    max_per_tx: u64,
    max_per_day: u64,
    recipient_whitelist: vector<address>,
    expiry_ms: u64,
    clock: &Clock,
    ctx: &mut TxContext,
): (IntentPolicy, PolicyCap) {
    let policy = IntentPolicy {
        id: object::new(ctx),
        owner: ctx.sender(),
        max_per_tx,
        max_per_day,
        used_today: 0,
        day_index: clock.timestamp_ms() / DAY_MS,
        recipient_whitelist,
        expiry_ms,
        next_seq: 0,
    };
    let cap = PolicyCap { id: object::new(ctx), policy_id: object::id(&policy) };
    (policy, cap)
}

/// Convenience entry: create a policy and transfer both objects to the sender.
#[allow(lint(self_transfer))]
public fun create(
    max_per_tx: u64,
    max_per_day: u64,
    recipient_whitelist: vector<address>,
    expiry_ms: u64,
    clock: &Clock,
    ctx: &mut TxContext,
) {
    let (policy, cap) = new(max_per_tx, max_per_day, recipient_whitelist, expiry_ms, clock, ctx);
    let sender = ctx.sender();
    transfer::transfer(policy, sender);
    transfer::transfer(cap, sender);
}

/// Enforce all caps for an action of `value` to `recipient`, rolling the day
/// counter as a side effect. Aborts on any violation; on success `used_today`
/// is incremented. Called by in-package routers (`router_swap`, future
/// `router_pay`) before any token movement (spec §4.2, defends T1 ordering).
///
/// Day rollover: when the clock crosses into a new `day_index`, `used_today` is
/// reset to 0 before accounting — so a stale counter can neither falsely block
/// (yesterday's spend) nor falsely permit (it is zeroed, not carried).
public(package) fun assert_within(
    policy: &mut IntentPolicy,
    value: u64,
    recipient: address,
    clock: &Clock,
) {
    assert!(value != 0, EZeroAmount);

    let now = clock.timestamp_ms();

    // Policy lifetime (0 = perpetual).
    if (policy.expiry_ms != 0) {
        assert!(now <= policy.expiry_ms, EPolicyExpired);
    };

    // Roll the day window before checking the daily cap.
    let today = now / DAY_MS;
    if (today > policy.day_index) {
        policy.day_index = today;
        policy.used_today = 0;
    };

    // Per-transaction ceiling.
    assert!(value <= policy.max_per_tx, ETxCapExceeded);

    // Per-day ceiling, checked via subtraction so the running total can never
    // overflow u64. The guard also covers `used_today > max_per_day`, which is
    // reachable when an admin lowers `max_per_day` below the day's spend via
    // `set_caps` — without it the subtraction would underflow-abort instead of
    // surfacing the intended cap error.
    let remaining = if (policy.used_today >= policy.max_per_day) {
        0
    } else {
        policy.max_per_day - policy.used_today
    };
    assert!(value <= remaining, EDayCapExceeded);

    // Recipient allow-list: enforced only for a real third-party recipient.
    if (!policy.recipient_whitelist.is_empty() && recipient != NO_RECIPIENT) {
        assert!(
            policy.recipient_whitelist.contains(&recipient),
            ERecipientNotWhitelisted,
        );
    };

    // Safe: value <= remaining = max_per_day - used_today ⇒ sum <= max_per_day.
    policy.used_today = policy.used_today + value;
}

// === Admin mutators (PolicyCap-gated) ===

/// Replace per-tx / per-day ceilings. Does not retroactively touch `used_today`.
public fun set_caps(
    cap: &PolicyCap,
    policy: &mut IntentPolicy,
    max_per_tx: u64,
    max_per_day: u64,
) {
    assert_cap(cap, policy);
    policy.max_per_tx = max_per_tx;
    policy.max_per_day = max_per_day;
}

/// Replace the recipient allow-list (empty vector = allow all).
public fun set_recipient_whitelist(
    cap: &PolicyCap,
    policy: &mut IntentPolicy,
    recipient_whitelist: vector<address>,
) {
    assert_cap(cap, policy);
    policy.recipient_whitelist = recipient_whitelist;
}

/// Replace the policy expiry (`0` = perpetual).
public fun set_expiry(cap: &PolicyCap, policy: &mut IntentPolicy, expiry_ms: u64) {
    assert_cap(cap, policy);
    policy.expiry_ms = expiry_ms;
}

/// Abort unless `cap` administers exactly `policy`.
fun assert_cap(cap: &PolicyCap, policy: &IntentPolicy) {
    assert!(cap.policy_id == object::id(policy), EWrongCap);
}

// === Views ===

public fun owner(p: &IntentPolicy): address { p.owner }
public fun max_per_tx(p: &IntentPolicy): u64 { p.max_per_tx }
public fun max_per_day(p: &IntentPolicy): u64 { p.max_per_day }
public fun used_today(p: &IntentPolicy): u64 { p.used_today }
public fun day_index(p: &IntentPolicy): u64 { p.day_index }
public fun expiry_ms(p: &IntentPolicy): u64 { p.expiry_ms }
public fun recipient_whitelist(p: &IntentPolicy): &vector<address> { &p.recipient_whitelist }
public fun policy_id_of_cap(c: &PolicyCap): ID { c.policy_id }
public fun next_seq(p: &IntentPolicy): u64 { p.next_seq }

/// Advance the nonce. Package-visible: only in-package routers bump it, once per
/// executed intent, after the route succeeds.
public(package) fun bump_seq(p: &mut IntentPolicy) { p.next_seq = p.next_seq + 1; }
