#[test_only]
module intentbridge::policy_tests;

use sui::clock::{Self, Clock};
use std::unit_test::destroy;
use intentbridge::policy::{Self, IntentPolicy, PolicyCap};

const DAY_MS: u64 = 86_400_000;
const U64_MAX: u64 = 18_446_744_073_709_551_615;
const ALICE: address = @0xA11CE;
const BOB: address = @0xB0B;

// Build a clock pinned to `ms` plus a fresh dummy ctx.
fun clock_at(ms: u64, ctx: &mut TxContext): Clock {
    let mut c = clock::create_for_testing(ctx);
    c.set_for_testing(ms);
    c
}

fun cleanup(pol: IntentPolicy, cap: PolicyCap, c: Clock) {
    destroy(pol);
    destroy(cap);
    clock::destroy_for_testing(c);
}

// === Positive paths ===

#[test]
fun happy_path_accumulates() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(1_000, &mut ctx);
    let (mut pol, cap) = policy::new(100, 1_000, vector[], 0, &c, &mut ctx);

    policy::assert_within(&mut pol, 60, @0x0, &c);
    assert!(pol.used_today() == 60, 0);
    policy::assert_within(&mut pol, 30, @0x0, &c);
    assert!(pol.used_today() == 90, 1);

    cleanup(pol, cap, c);
}

#[test]
fun day_rollover_resets_counter() {
    let mut ctx = tx_context::dummy();
    let mut c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(1_000, 1_000, vector[], 0, &c, &mut ctx);

    // Spend the entire daily cap on day 0.
    policy::assert_within(&mut pol, 1_000, @0x0, &c);
    assert!(pol.used_today() == 1_000, 0);

    // Cross into day 1: counter resets, full cap available again.
    c.set_for_testing(DAY_MS);
    policy::assert_within(&mut pol, 1_000, @0x0, &c);
    assert!(pol.used_today() == 1_000, 1);
    assert!(pol.day_index() == 1, 2);

    cleanup(pol, cap, c);
}

#[test]
fun expiry_zero_never_expires() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(U64_MAX, &mut ctx); // far future
    let (mut pol, cap) = policy::new(100, 100, vector[], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 50, @0x0, &c); // expiry_ms == 0 → no abort
    cleanup(pol, cap, c);
}

#[test]
fun whitelist_empty_allows_any_recipient() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 10, BOB, &c); // empty list, arbitrary recipient ok
    cleanup(pol, cap, c);
}

#[test]
fun whitelist_member_passes() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[ALICE, BOB], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 10, BOB, &c);
    cleanup(pol, cap, c);
}

#[test]
fun whitelist_skipped_for_no_recipient() {
    // Non-empty whitelist, but a swap passes NO_RECIPIENT (@0x0) → not enforced.
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[ALICE], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 10, @0x0, &c);
    cleanup(pol, cap, c);
}

#[test]
fun admin_mutators_apply() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[], 0, &c, &mut ctx);

    policy::set_caps(&cap, &mut pol, 500, 2_000);
    assert!(pol.max_per_tx() == 500 && pol.max_per_day() == 2_000, 0);

    policy::set_expiry(&cap, &mut pol, 12_345);
    assert!(pol.expiry_ms() == 12_345, 1);

    policy::set_recipient_whitelist(&cap, &mut pol, vector[BOB]);
    assert!(pol.recipient_whitelist() == vector[BOB], 2);

    cleanup(pol, cap, c);
}

// === Negative paths (codes mirror spec §7) ===

#[test]
#[expected_failure(abort_code = intentbridge::policy::EZeroAmount)]
fun fail_zero_amount() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 0, @0x0, &c);
    cleanup(pol, cap, c);
}

#[test]
#[expected_failure(abort_code = intentbridge::policy::ETxCapExceeded)]
fun fail_tx_cap_exceeded() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 1_000, vector[], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 101, @0x0, &c);
    cleanup(pol, cap, c);
}

#[test]
#[expected_failure(abort_code = intentbridge::policy::EDayCapExceeded)]
fun fail_day_cap_exceeded() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 150, vector[], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 100, @0x0, &c); // used=100
    policy::assert_within(&mut pol, 60, @0x0, &c);  // 100+60 > 150 → abort
    cleanup(pol, cap, c);
}

#[test]
#[expected_failure(abort_code = intentbridge::policy::EPolicyExpired)]
fun fail_policy_expired() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(5_000, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[], 1_000, &c, &mut ctx); // expiry 1_000 < now 5_000
    policy::assert_within(&mut pol, 10, @0x0, &c);
    cleanup(pol, cap, c);
}

#[test]
#[expected_failure(abort_code = intentbridge::policy::ERecipientNotWhitelisted)]
fun fail_recipient_not_whitelisted() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[ALICE], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 10, BOB, &c); // BOB not in [ALICE]
    cleanup(pol, cap, c);
}

#[test]
#[expected_failure(abort_code = intentbridge::policy::EWrongCap)]
fun fail_wrong_cap() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (pol_a, cap_a) = policy::new(100, 100, vector[], 0, &c, &mut ctx);
    let (mut pol_b, cap_b) = policy::new(100, 100, vector[], 0, &c, &mut ctx);
    // cap_a administers pol_a, not pol_b → abort. Consumption below is dead at
    // runtime (the call aborts) but required to typecheck.
    policy::set_caps(&cap_a, &mut pol_b, 1, 1);
    destroy(pol_a); destroy(cap_a); destroy(pol_b); destroy(cap_b);
    clock::destroy_for_testing(c);
}

// === Monkey / extreme tests (project rule: try to break it) ===

#[test]
/// Daily-cap check must use subtraction so the running total never overflows
/// u64. With max_per_day = MAX and a near-max used_today, a further spend that
/// *would* overflow `used_today + value` must surface E_DAY_CAP_EXCEEDED (3),
/// not a generic arithmetic abort.
#[expected_failure(abort_code = intentbridge::policy::EDayCapExceeded)]
fun monkey_no_overflow_on_daily_total() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(U64_MAX, U64_MAX, vector[], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, U64_MAX - 10, @0x0, &c); // used = MAX-10
    policy::assert_within(&mut pol, 20, @0x0, &c);           // 20 > remaining(10) → code 3
    cleanup(pol, cap, c);
}

#[test]
/// Lowering `max_per_day` below the day's already-spent total must yield a clean
/// E_DAY_CAP_EXCEEDED (3) on the next spend, not an arithmetic underflow abort.
#[expected_failure(abort_code = intentbridge::policy::EDayCapExceeded)]
fun monkey_cap_reduced_below_used() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 80, @0x0, &c); // used = 80
    policy::set_caps(&cap, &mut pol, 100, 50);     // max_per_day 100 → 50 (< used)
    policy::assert_within(&mut pol, 1, @0x0, &c);  // remaining = 0 → code 3
    cleanup(pol, cap, c);
}

#[test]
/// Exactly hitting a cap boundary must pass (`<=`, not `<`).
fun monkey_exact_cap_boundary_passes() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(0, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[], 0, &c, &mut ctx);
    policy::assert_within(&mut pol, 100, @0x0, &c); // value == max_per_tx == max_per_day
    assert!(pol.used_today() == 100, 0);
    cleanup(pol, cap, c);
}

#[test]
/// Spending at exactly `expiry_ms` is still valid (`<=`).
fun monkey_exact_expiry_boundary_passes() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(1_000, &mut ctx);
    let (mut pol, cap) = policy::new(100, 100, vector[], 1_000, &c, &mut ctx);
    policy::assert_within(&mut pol, 10, @0x0, &c); // now == expiry_ms → ok
    cleanup(pol, cap, c);
}

// === next_seq nonce (router intent_hash uniqueness) ===

#[test]
fun next_seq_starts_at_zero() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(1_000, &mut ctx);
    let (pol, cap) = policy::new(100, 1_000, vector[], 0, &c, &mut ctx);
    assert!(policy::next_seq(&pol) == 0, 0);
    cleanup(pol, cap, c);
}

#[test]
fun bump_seq_is_monotonic() {
    let mut ctx = tx_context::dummy();
    let c = clock_at(1_000, &mut ctx);
    let (mut pol, cap) = policy::new(100, 1_000, vector[], 0, &c, &mut ctx);
    policy::bump_seq(&mut pol);
    assert!(policy::next_seq(&pol) == 1, 0);
    policy::bump_seq(&mut pol);
    policy::bump_seq(&mut pol);
    assert!(policy::next_seq(&pol) == 3, 1);
    cleanup(pol, cap, c);
}
