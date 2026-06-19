/// `intentbridge::router_swap` — the swap envelope. `authorize_swap` runs every
/// security precondition (on-chain intent_hash re-derivation, guardian verdict
/// verify, policy caps) and mints a `SwapAuthorized` hot potato. The concrete
/// DeepBook route lives in a thin testnet entry (not in this module); the route's
/// output coin is discharged through `finalize`, which transfers to the bound
/// recipient and emits the receipt. The caller bumps the policy nonce last.
module intentbridge::router_swap;

use intentbridge::enclave::Enclave;
use intentbridge::guardian::{Self, GuardianRegistry, GuardianWitness};
use intentbridge::policy::{Self, IntentPolicy};
use intentbridge::receipt;
use std::bcs;
use std::type_name;
use sui::clock::Clock;
use sui::coin::Coin;
use sui::hash;

#[error]
const EIntentHashMismatch: vector<u8> = b"router-recomputed hash != verdict.intent_hash"; // §7 #40
#[error]
const ESlippage: vector<u8> = b"swap output below min_out";                                // §7 #41

/// Hashing scheme version. Bump if the preimage layout ever changes.
const SCHEME_VER: u8 = 1;

/// Canonical intent preimage. Field order == BCS order; the TS builder and Rust
/// enclave MUST serialize byte-for-byte identically. `type_name` strings and any
/// vector are ULEB128-length-prefixed in BCS (same hazard as guardian's vector<u8>).
public struct IntentPreimage has drop {
    scheme_ver: u8,
    sender: address,
    type_in: std::ascii::String,
    type_out: std::ascii::String,
    amount_in: u64,
    min_out: u64,
    recipient: address,
    max_slippage_bps: u16,
    intent_expiry_ms: u64,
    nonce: u64,
}

/// Hot potato: NO abilities. Minted by `authorize_swap`, dischargeable only via
/// `finalize` — the type system forces route + receipt to run after authorization.
public struct SwapAuthorized {
    amount_in: u64,
    min_out: u64,
    recipient: address,
    intent_hash: vector<u8>,
    risk_card_hash: vector<u8>,
    enclave_ver: u64,
    sender: address,
}

/// Re-derive the intent hash on-chain from the swap's actual parameters.
/// `<TIn, TOut>` supply the canonical type names. Public for test vectoring.
public fun compute_intent_hash<TIn, TOut>(
    sender: address,
    amount_in: u64,
    min_out: u64,
    recipient: address,
    max_slippage_bps: u16,
    intent_expiry_ms: u64,
    nonce: u64,
): vector<u8> {
    let preimage = IntentPreimage {
        scheme_ver: SCHEME_VER,
        sender,
        type_in: type_name::into_string(type_name::with_defining_ids<TIn>()),
        type_out: type_name::into_string(type_name::with_defining_ids<TOut>()),
        amount_in,
        min_out,
        recipient,
        max_slippage_bps,
        intent_expiry_ms,
        nonce,
    };
    hash::blake2b256(&bcs::to_bytes(&preimage))
}

/// ⚠️ DEMO-ONLY — DELETE BEFORE MAINNET. Returns the type-name bytes exactly as
/// compute_intent_hash derives them, so off-chain tooling can capture the canonical
/// strings of the deployed package via devInspect (no false-green from local builds).
public fun debug_type_names<TIn, TOut>(): (vector<u8>, vector<u8>) {
    (
        type_name::into_string(type_name::with_defining_ids<TIn>()).into_bytes(),
        type_name::into_string(type_name::with_defining_ids<TOut>()).into_bytes(),
    )
}

/// Run every precondition and mint the authorization. `<TIn, TOut>` must match the
/// coins the caller will route. Order is deliberate: re-derive & bind the hash
/// before touching guardian/policy state; guardian consumes the hash internally.
/// `amount_in` is the route input value (caller passes `coin::value(&coin_in)`).
public(package) fun authorize_swap<TIn, TOut>(
    policy: &mut IntentPolicy,
    reg: &mut GuardianRegistry,
    enclave: &Enclave<GuardianWitness>,
    // verdict fields (rebuilt via guardian::new_verdict):
    intent_hash: vector<u8>,
    decision: u8,
    severity: u8,
    risk_card_hash: vector<u8>,
    checks_bitmap: u16,
    issued_ms: u64,
    expiry_ms: u64,
    enclave_ver: u64,
    signature: vector<u8>,
    // intent args (part of the preimage):
    amount_in: u64,
    min_out: u64,
    recipient: address,
    max_slippage_bps: u16,
    intent_expiry_ms: u64,
    clock: &Clock,
    ctx: &TxContext,
): SwapAuthorized {
    let sender = ctx.sender();
    let nonce = policy::next_seq(policy);

    let derived = compute_intent_hash<TIn, TOut>(
        sender, amount_in, min_out, recipient, max_slippage_bps, intent_expiry_ms, nonce,
    );
    assert!(derived == intent_hash, EIntentHashMismatch);

    let verdict = guardian::new_verdict(
        intent_hash, decision, severity, risk_card_hash, checks_bitmap,
        issued_ms, expiry_ms, enclave_ver,
    );
    // signature / version / freshness / PASS / replay-consume (aborts on failure):
    guardian::assert_valid_verdict(reg, enclave, verdict, signature, derived, clock);

    // owned-object caps (recipient gates the whitelist):
    policy::assert_within(policy, amount_in, recipient, clock);

    SwapAuthorized {
        amount_in,
        min_out,
        recipient,
        intent_hash,
        risk_card_hash,
        enclave_ver,
        sender,
    }
}

/// Discharge the authorization: enforce min_out on the routed output, transfer it
/// to the bound recipient, and emit the compliance receipt. The caller bumps the
/// policy nonce afterwards (it holds `&mut IntentPolicy`). `<TOut>` is the route
/// output coin type.
public(package) fun finalize<TOut>(
    auth: SwapAuthorized,
    coin_out: Coin<TOut>,
    clock: &Clock,
) {
    let SwapAuthorized {
        amount_in, min_out, recipient, intent_hash, risk_card_hash, enclave_ver, sender,
    } = auth;
    let amount_out = coin_out.value();
    assert!(amount_out >= min_out, ESlippage);
    transfer::public_transfer(coin_out, recipient);
    receipt::emit_swap(
        sender, intent_hash, risk_card_hash, enclave_ver, amount_in, amount_out, clock,
    );
}

// === Views (testing / off-chain) ===
public fun auth_amount_in(a: &SwapAuthorized): u64 { a.amount_in }
public fun auth_recipient(a: &SwapAuthorized): address { a.recipient }
public fun auth_intent_hash(a: &SwapAuthorized): &vector<u8> { &a.intent_hash }
