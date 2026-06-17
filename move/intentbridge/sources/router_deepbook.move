/// `intentbridge::router_deepbook` — the concrete DeepBook V3 route. Two
/// directional functions discharge the `router_swap` authorization through a
/// real permissionless swap. All DeepBook coupling is isolated here so
/// `router_swap` stays route-agnostic and unit-testable.
module intentbridge::router_deepbook;

use sui::clock::Clock;
use sui::coin::Coin;
use sui::transfer;
use intentbridge::enclave::Enclave;
use intentbridge::guardian::{GuardianRegistry, GuardianWitness};
use intentbridge::policy::{Self, IntentPolicy};
use intentbridge::router_swap;
use deepbook::pool::Pool;
use token::deep::DEEP;

#[error]
const EIntentExpired: vector<u8> = b"intent expired (now > intent_expiry_ms)"; // §7 #42

/// Fail-fast freshness gate on the user's intent expiry. Independent of (and
/// usually shorter than) the guardian verdict TTL. Boundary now == deadline is OK.
public(package) fun assert_intent_not_expired(clock: &Clock, intent_expiry_ms: u64) {
    assert!(clock.timestamp_ms() <= intent_expiry_ms, EIntentExpired);
}

/// Return a route leftover to the payer. Zero coins are destroyed rather than
/// transferred, to avoid littering the sender with dust objects every swap
/// (architect 🟡4). DeepBook leftovers are zero on exact fills, non-zero on
/// partial fills / input-fee path.
public(package) fun refund_to_sender<T>(c: Coin<T>, sender: address) {
    if (c.value() == 0) c.destroy_zero()
    else transfer::public_transfer(c, sender);
}

/// base → quote. Pool is `Pool<Base, Quote>`; swap direction TIn=Base, TOut=Quote.
/// Atomic order: expiry → authorize (all security asserts) → DeepBook swap →
/// finalize (min_out + transfer + receipt) → refund leftovers → bump_seq (LAST).
/// `public fun` (not `entry`): callable from wallets, PTBs, and other modules.
public fun swap_base_to_quote<Base, Quote>(
    policy: &mut IntentPolicy,
    reg: &mut GuardianRegistry,
    enclave: &Enclave<GuardianWitness>,
    pool: &mut Pool<Base, Quote>,
    coin_in: Coin<Base>,
    deep_in: Coin<DEEP>,
    // verdict fields (rebuilt inside authorize_swap):
    intent_hash: vector<u8>,
    decision: u8,
    severity: u8,
    risk_card_hash: vector<u8>,
    checks_bitmap: u16,
    issued_ms: u64,
    expiry_ms: u64,
    enclave_ver: u64,
    signature: vector<u8>,
    // intent args (part of the hashed preimage):
    min_out: u64,
    recipient: address,
    max_slippage_bps: u16,
    intent_expiry_ms: u64,
    clock: &Clock,
    ctx: &mut TxContext,
) {
    assert_intent_not_expired(clock, intent_expiry_ms);
    let sender = ctx.sender();
    let amount_in = coin_in.value();

    // `auth` is a no-abilities, reference-free hot potato (architect 🔴1): the
    // `&TxContext` borrow taken here is released before the swap reborrows `&mut`.
    let auth = router_swap::authorize_swap<Base, Quote>(
        policy, reg, enclave,
        intent_hash, decision, severity, risk_card_hash, checks_bitmap,
        issued_ms, expiry_ms, enclave_ver, signature,
        amount_in, min_out, recipient, max_slippage_bps, intent_expiry_ms,
        clock, ctx,
    );

    let (base_left, quote_out, deep_left) = pool.swap_exact_base_for_quote<Base, Quote>(
        coin_in, deep_in, min_out, clock, ctx,
    );

    router_swap::finalize<Quote>(auth, quote_out, clock); // min_out re-assert + transfer + receipt
    refund_to_sender(base_left, sender);
    refund_to_sender(deep_left, sender);
    policy::bump_seq(policy); // LAST — carry-over #1: omit and the consumed nonce deadlocks the policy
}

/// quote → base. Pool is `Pool<Base, Quote>`; swap direction TIn=Quote, TOut=Base.
/// NOTE the FLIPPED authorize_swap<Quote, Base> and the swap return-tuple meaning:
/// element 0 (Coin<Base>) is the OUTPUT, element 1 (Coin<Quote>) is the leftover.
public fun swap_quote_to_base<Base, Quote>(
    policy: &mut IntentPolicy,
    reg: &mut GuardianRegistry,
    enclave: &Enclave<GuardianWitness>,
    pool: &mut Pool<Base, Quote>,
    coin_in: Coin<Quote>,
    deep_in: Coin<DEEP>,
    intent_hash: vector<u8>,
    decision: u8,
    severity: u8,
    risk_card_hash: vector<u8>,
    checks_bitmap: u16,
    issued_ms: u64,
    expiry_ms: u64,
    enclave_ver: u64,
    signature: vector<u8>,
    min_out: u64,
    recipient: address,
    max_slippage_bps: u16,
    intent_expiry_ms: u64,
    clock: &Clock,
    ctx: &mut TxContext,
) {
    assert_intent_not_expired(clock, intent_expiry_ms);
    let sender = ctx.sender();
    let amount_in = coin_in.value();

    let auth = router_swap::authorize_swap<Quote, Base>( // FLIPPED: TIn=Quote, TOut=Base
        policy, reg, enclave,
        intent_hash, decision, severity, risk_card_hash, checks_bitmap,
        issued_ms, expiry_ms, enclave_ver, signature,
        amount_in, min_out, recipient, max_slippage_bps, intent_expiry_ms,
        clock, ctx,
    );

    let (base_out, quote_left, deep_left) = pool.swap_exact_quote_for_base<Base, Quote>(
        coin_in, deep_in, min_out, clock, ctx,
    );

    router_swap::finalize<Base>(auth, base_out, clock); // element 0 = OUTPUT
    refund_to_sender(quote_left, sender);
    refund_to_sender(deep_left, sender);
    policy::bump_seq(policy); // LAST — carry-over #1: omit and the consumed nonce deadlocks the policy
}
