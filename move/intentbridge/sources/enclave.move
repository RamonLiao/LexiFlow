// Vendored from MystenLabs/nautilus `move/enclave/sources/enclave.move`
// (rev af7535b, Apache-2.0). Brought in-package — instead of a floating git
// dependency on upstream `main` — so that:
//   1. the trusted-compute root is frozen and lives inside IntentBridge's own
//      audit scope (no supply-chain drift; threat-model R-2), and
//   2. we can expose the `version` / `config_version` getters the upstream
//      module omits, which the guardian's T7 mitigation needs to compare an
//      `Enclave`'s build version against the registry's approved version.
//
// Modifications vs upstream are limited to: module address rename
// (`enclave::enclave` → `intentbridge::enclave`) and two added view functions
// (`version`, `config_version`). Verification logic is byte-for-byte upstream.
//
// SPDX-License-Identifier: Apache-2.0

/// Permissionless registration of an enclave.
module intentbridge::enclave;

use std::bcs;
use std::string::String;
use sui::ed25519;
use sui::nitro_attestation::NitroAttestationDocument;

use fun to_pcrs as NitroAttestationDocument.to_pcrs;

const EInvalidPCRs: u64 = 0;
const EInvalidConfigVersion: u64 = 1;
const EInvalidCap: u64 = 2;
const EInvalidOwner: u64 = 3;

// PCR0: Enclave image file
// PCR1: Enclave Kernel
// PCR2: Enclave application
public struct Pcrs(vector<u8>, vector<u8>, vector<u8>) has copy, drop, store;

// The expected PCRs.
public struct EnclaveConfig<phantom T> has key {
    id: UID,
    name: String,
    pcrs: Pcrs,
    capability_id: ID,
    version: u64, // Incremented when pcrs change.
}

// A verified enclave instance, with its public key.
public struct Enclave<phantom T> has key {
    id: UID,
    pk: vector<u8>,
    config_version: u64, // Points to the EnclaveConfig's version.
    owner: address,
}

// A capability to update the enclave config.
public struct Cap<phantom T> has key, store {
    id: UID,
}

// An intent message, used for wrapping enclave messages.
public struct IntentMessage<T: drop> has copy, drop {
    intent: u8,
    timestamp_ms: u64,
    payload: T,
}

/// Create a new `Cap` using a `witness` T from a module.
public fun new_cap<T: drop>(_: T, ctx: &mut TxContext): Cap<T> {
    Cap {
        id: object::new(ctx),
    }
}

public fun create_enclave_config<T: drop>(
    cap: &Cap<T>,
    name: String,
    pcr0: vector<u8>,
    pcr1: vector<u8>,
    pcr2: vector<u8>,
    ctx: &mut TxContext,
) {
    let enclave_config = EnclaveConfig<T> {
        id: object::new(ctx),
        name,
        pcrs: Pcrs(pcr0, pcr1, pcr2),
        capability_id: cap.id.to_inner(),
        version: 0,
    };

    transfer::share_object(enclave_config);
}

public fun register_enclave<T>(
    enclave_config: &EnclaveConfig<T>,
    document: NitroAttestationDocument,
    ctx: &mut TxContext,
) {
    let pk = enclave_config.load_pk(&document);

    let enclave = Enclave<T> {
        id: object::new(ctx),
        pk,
        config_version: enclave_config.version,
        owner: ctx.sender(),
    };

    transfer::share_object(enclave);
}

/// ⚠️⚠️⚠️ DEMO-ONLY — DELETE BEFORE MAINNET (fresh publish, NOT upgrade) ⚠️⚠️⚠️
/// Builds an `Enclave<T>` from a chosen pubkey, bypassing Nitro attestation, so a
/// known-key off-chain signer can be approved as the guardian trust root on
/// testnet. `Cap`-gated to match `register_enclave`'s trust assumption (whoever
/// holds the valid Cap chooses the key); strictly WEAKER than `register_enclave`
/// (no attestation proves the key ran the approved code). Mirrors `register_enclave`
/// by shares the Enclave internally (like register_enclave) rather than returning it —
/// `Enclave<T>` has `key` only (no `store`), so PTB callers cannot
/// `public_share_object` it. Sui upgrade compatibility forbids removing a public fun,
/// so removal MUST be a fresh mainnet publish.
public fun register_enclave_demo<T>(
    config: &EnclaveConfig<T>,
    pubkey: vector<u8>,
    cap: &Cap<T>,
    ctx: &mut TxContext,
) {
    cap.assert_is_valid_for_config(config);
    let enclave = Enclave<T> {
        id: object::new(ctx),
        pk: pubkey,
        config_version: config.version,
        owner: ctx.sender(),
    };
    transfer::share_object(enclave);
}

public fun verify_signature<T, P: drop>(
    enclave: &Enclave<T>,
    intent_scope: u8,
    timestamp_ms: u64,
    payload: P,
    signature: &vector<u8>,
): bool {
    let intent_message = create_intent_message(intent_scope, timestamp_ms, payload);
    let payload = bcs::to_bytes(&intent_message);
    return ed25519::ed25519_verify(signature, &enclave.pk, &payload)
}

public fun update_pcrs<T: drop>(
    config: &mut EnclaveConfig<T>,
    cap: &Cap<T>,
    pcr0: vector<u8>,
    pcr1: vector<u8>,
    pcr2: vector<u8>,
) {
    cap.assert_is_valid_for_config(config);
    config.pcrs = Pcrs(pcr0, pcr1, pcr2);
    config.version = config.version + 1;
}

public fun update_name<T: drop>(config: &mut EnclaveConfig<T>, cap: &Cap<T>, name: String) {
    cap.assert_is_valid_for_config(config);
    config.name = name;
}

public fun pcr0<T>(config: &EnclaveConfig<T>): &vector<u8> {
    &config.pcrs.0
}

public fun pcr1<T>(config: &EnclaveConfig<T>): &vector<u8> {
    &config.pcrs.1
}

public fun pcr2<T>(config: &EnclaveConfig<T>): &vector<u8> {
    &config.pcrs.2
}

public fun pk<T>(enclave: &Enclave<T>): &vector<u8> {
    &enclave.pk
}

/// [IntentBridge addition] Approved-build version recorded in the config; bumps
/// on every `update_pcrs`. Compared by the guardian against an `Enclave`'s
/// `config_version` so a stale enclave instance cannot keep signing verdicts.
public fun version<T>(config: &EnclaveConfig<T>): u64 {
    config.version
}

/// [IntentBridge addition] The config version an `Enclave` was registered at.
public fun config_version<T>(enclave: &Enclave<T>): u64 {
    enclave.config_version
}

public fun destroy_old_enclave<T>(e: Enclave<T>, config: &EnclaveConfig<T>) {
    assert!(e.config_version < config.version, EInvalidConfigVersion);
    let Enclave { id, .. } = e;
    id.delete();
}

public fun deploy_old_enclave_by_owner<T>(e: Enclave<T>, ctx: &mut TxContext) {
    assert!(e.owner == ctx.sender(), EInvalidOwner);
    let Enclave { id, .. } = e;
    id.delete();
}

fun assert_is_valid_for_config<T>(cap: &Cap<T>, enclave_config: &EnclaveConfig<T>) {
    assert!(cap.id.to_inner() == enclave_config.capability_id, EInvalidCap);
}

fun load_pk<T>(enclave_config: &EnclaveConfig<T>, document: &NitroAttestationDocument): vector<u8> {
    assert!(document.to_pcrs() == enclave_config.pcrs, EInvalidPCRs);

    (*document.public_key()).destroy_some()
}

fun to_pcrs(document: &NitroAttestationDocument): Pcrs {
    let pcrs = document.pcrs();
    Pcrs(*pcrs[0].value(), *pcrs[1].value(), *pcrs[2].value())
}

public fun create_intent_message<P: drop>(
    intent: u8,
    timestamp_ms: u64,
    payload: P,
): IntentMessage<P> {
    IntentMessage {
        intent,
        timestamp_ms,
        payload,
    }
}

#[test_only]
public fun destroy<T>(enclave: Enclave<T>) {
    let Enclave { id, .. } = enclave;
    id.delete();
}

/// [IntentBridge addition, test-only] Build an `Enclave<T>` with a chosen pk and
/// config_version, bypassing attestation — lets guardian tests sign verdicts
/// with a known keypair and assert the on-chain verify path.
#[test_only]
public fun new_enclave_for_testing<T>(
    pk: vector<u8>,
    config_version: u64,
    ctx: &mut TxContext,
): Enclave<T> {
    Enclave { id: object::new(ctx), pk, config_version, owner: ctx.sender() }
}

#[test_only]
public struct SigningPayload has copy, drop {
    location: String,
    temperature: u64,
}

#[test_only]
public struct DEMO_WITNESS has drop {}

#[test]
fun test_register_enclave_demo_sets_pk_and_version() {
    use sui::test_scenario;
    let mut ts = test_scenario::begin(@0xA);
    let cap = new_cap(DEMO_WITNESS {}, ts.ctx());
    // build a config inline (same module → private fields accessible)
    let config = EnclaveConfig<DEMO_WITNESS> {
        id: object::new(ts.ctx()),
        name: b"demo".to_string(),
        pcrs: Pcrs(vector[], vector[], vector[]),
        capability_id: cap.id.to_inner(),
        version: 0,
    };
    register_enclave_demo(&config, vector[0x42, 0x43], &cap, ts.ctx());
    ts.next_tx(@0xA);
    let enc = ts.take_shared<Enclave<DEMO_WITNESS>>();
    assert!(*enc.pk() == vector[0x42, 0x43], 100);
    assert!(enc.config_version() == 0, 101);
    test_scenario::return_shared(enc);
    // teardown
    let EnclaveConfig { id, .. } = config; id.delete();
    let Cap { id } = cap; id.delete();
    ts.end();
}

#[test]
#[expected_failure(abort_code = EInvalidCap)]
fun test_register_enclave_demo_rejects_wrong_cap() {
    let mut ctx = tx_context::dummy();
    let cap = new_cap(DEMO_WITNESS {}, &mut ctx);
    let wrong_cap = new_cap(DEMO_WITNESS {}, &mut ctx); // different id
    let config = EnclaveConfig<DEMO_WITNESS> {
        id: object::new(&mut ctx),
        name: b"demo".to_string(),
        pcrs: Pcrs(vector[], vector[], vector[]),
        capability_id: cap.id.to_inner(),
        version: 0,
    };
    // wrong_cap.id != config.capability_id → must abort EInvalidCap
    register_enclave_demo(&config, vector[0x42], &wrong_cap, &mut ctx);
    abort 999
}

#[test]
fun test_serde() {
    // serialization should be consistent with rust test see `fn test_serde` in `src/nautilus-server/app.rs`.
    let scope = 0;
    let timestamp = 1744038900000;
    let signing_payload = create_intent_message(
        scope,
        timestamp,
        SigningPayload {
            location: b"San Francisco".to_string(),
            temperature: 13,
        },
    );
    let bytes = bcs::to_bytes(&signing_payload);
    assert!(bytes == x"0020b1d110960100000d53616e204672616e636973636f0d00000000000000", 0);
}
