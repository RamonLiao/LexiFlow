/// `intentbridge::receipt` — the compliance audit trail (spec §5.3). Each executed
/// intent emits one `IntentExecuted`, indexed off-chain by Persona C via gRPC.
/// `emit_swap` is package-visible so only an in-package router can write the log —
/// an external caller cannot forge compliance events.
module intentbridge::receipt;

use sui::clock::Clock;
use sui::event;

/// `kind` discriminant. 0 = SWAP. 1 (PAY) reserved for a future `router_pay`.
const KIND_SWAP: u8 = 0;

public struct IntentExecuted has copy, drop {
    sender: address,
    intent_hash: vector<u8>,
    risk_card_hash: vector<u8>,
    /// MVP: always none. v1 wires Walrus (blob id of the full risk card).
    walrus_blob_id: Option<vector<u8>>,
    enclave_ver: u64,
    kind: u8,
    amount_in: u64,
    amount_out: u64,
    timestamp_ms: u64,
}

/// Emit a SWAP execution record. Called by `router_swap::finalize`.
public(package) fun emit_swap(
    sender: address,
    intent_hash: vector<u8>,
    risk_card_hash: vector<u8>,
    enclave_ver: u64,
    amount_in: u64,
    amount_out: u64,
    clock: &Clock,
) {
    event::emit(IntentExecuted {
        sender,
        intent_hash,
        risk_card_hash,
        walrus_blob_id: option::none(),
        enclave_ver,
        kind: KIND_SWAP,
        amount_in,
        amount_out,
        timestamp_ms: clock.timestamp_ms(),
    });
}
