/// `intentbridge::guardian` — the on-chain trust root that turns the off-chain
/// risk engine's decision into a *cryptographically enforced precondition* for a
/// swap (spec §0.1, §4.2, §5.2).
///
/// A `GuardianVerdict` is produced inside an AWS Nitro Enclave (Nautilus), signed
/// with the enclave's ed25519 key, and verified here. `router_swap` may only move
/// funds if `assert_valid_verdict` passes — i.e. a fresh, unexpired, PASS verdict
/// bound to *this exact* intent hash, signed by the **currently-approved** enclave
/// build, and not previously consumed.
///
/// ## Trust model (two phases)
/// - **Registration (rare, expensive):** the full Nitro attestation document is
///   verified once by `intentbridge::enclave::register_enclave`, which checks the
///   build's PCRs against an `EnclaveConfig<GuardianWitness>` and binds the enclave's
///   pubkey into a shared `Enclave<GuardianWitness>`.
/// - **Per-swap (cheap, hot path):** only an ed25519 signature check against the
///   approved pubkey, plus the binding/freshness/replay asserts below.
///
/// ## Why a guardian-side registry instead of trusting any `Enclave<GuardianWitness>`
/// `enclave::verify_signature` checks *only* the signature — it does not check
/// that the enclave is the build we currently approve (threat-model T7). Anyone
/// could pass a stale or rogue `Enclave<GuardianWitness>` object. So the registry pins
/// the **approved pubkey + config version**, and the hot path asserts the passed
/// enclave matches. Rotation is two-phase with a timelock so a single compromised
/// admin key cannot instantly re-point the trust root.
module intentbridge::guardian;

use intentbridge::enclave::{Self, Enclave, EnclaveConfig, Cap};
use sui::clock::Clock;
use sui::dynamic_field as df;
use sui::event;

// === Error codes (spec §7; human-readable `#[error]` strings, per-module) ===

#[error]
const ENotApproved: vector<u8> = b"no enclave approved yet (fail-closed)";        // §7 #20
#[error]
const EWrongEnclave: vector<u8> = b"enclave pubkey not the approved build";       // §7 #21
#[error]
const EStaleVersion: vector<u8> = b"enclave/verdict version not approved";        // §7 #22
#[error]
const EBadSignature: vector<u8> = b"verdict signature invalid";                   // §7 #23
#[error]
const EIntentMismatch: vector<u8> = b"verdict not bound to this intent";          // §7 #24
#[error]
const EGuardianBlock: vector<u8> = b"guardian decision is not PASS";              // §7 #25
#[error]
const EVerdictExpired: vector<u8> = b"verdict expired";                           // §7 #26
#[error]
const ETtlTooLong: vector<u8> = b"verdict ttl exceeds on-chain maximum";          // §7 #27
#[error]
const EReplayed: vector<u8> = b"verdict already consumed";                        // §7 #28
#[error]
const EPaused: vector<u8> = b"guardian paused";                                   // §7 #29
#[error]
const ENoPending: vector<u8> = b"no pending rotation";                            // §7 #30
#[error]
const ETimelock: vector<u8> = b"rotation timelock not elapsed";                   // §7 #31

/// `decision` value that authorizes execution. Any other value is a hard block —
/// "not BLOCK" is never treated as pass (audit hardening).
const DECISION_PASS: u8 = 0;

/// Default fixed intent scope for IntentBridge verdicts (Nautilus
/// `IntentMessage.intent`). Domain-separates guardian verdicts from any other
/// message a shared enclave key might sign. The Rust enclave MUST use the same
/// scope. Stored mutably in the registry so it is auditable / adjustable.
const DEFAULT_INTENT_SCOPE: u8 = 7;

/// Default max verdict lifetime. `expiry - issued` may not exceed this, so a
/// buggy or malicious enclave cannot mint a long-lived replayable verdict.
const DEFAULT_MAX_TTL_MS: u64 = 300_000; // 5 min

/// Phantom witness tagging the Nautilus enclave objects as IntentBridge's. Only
/// this module can construct it, so only this module can mint a `Cap<GuardianWitness>`.
public struct GuardianWitness has drop {}

/// Admin authority over the registry. Its holder should be a Sui native multisig
/// address in production (OQ-D); on testnet a single key is acceptable since the
/// rotation timelock still bounds the blast radius.
public struct AdminCap has key, store { id: UID }

/// Shared trust-root configuration. Replay-consumed verdict keys live as dynamic
/// fields on `id` (unbounded but each intent executes at most once — idempotency).
public struct GuardianRegistry has key {
    id: UID,
    /// ed25519 pubkey of the approved enclave build. Empty until first bootstrap
    /// → fail-closed (no swaps possible).
    approved_pubkey: vector<u8>,
    /// `EnclaveConfig.version` the approved build registered at.
    approved_config_version: u64,
    /// Pending rotation target (set by `propose_enclave`, cleared on activate).
    pending_pubkey: Option<vector<u8>>,
    pending_config_version: u64,
    /// Earliest ms at which the pending rotation may be activated.
    pending_activate_ms: u64,
    /// Timelock delay applied to rotations (0 = immediate; tighten on mainnet).
    rotation_delay_ms: u64,
    /// Upper bound on `expiry_ms - issued_ms` accepted from a verdict.
    max_ttl_ms: u64,
    /// Domain-separation scope expected in the signed `IntentMessage`.
    intent_scope: u8,
    /// Circuit breaker — when true, `assert_valid_verdict` aborts.
    paused: bool,
}

/// The signed payload. Field order is the BCS serialization order and MUST match
/// the Rust struct byte-for-byte. NOTE: hash fields are `vector<u8>` (ULEB128
/// length-prefixed in BCS) — the Rust side must use `Vec<u8>`, NOT `[u8; 32]`
/// (fixed arrays serialize without a length prefix and would not match).
public struct GuardianVerdict has copy, drop {
    intent_hash: vector<u8>,
    decision: u8,
    severity: u8,
    risk_card_hash: vector<u8>,
    checks_bitmap: u16,
    issued_ms: u64,
    expiry_ms: u64,
    enclave_ver: u64,
}

/// Dynamic-field key namespacing consumed-verdict markers on the registry.
public struct ConsumedKey(vector<u8>) has copy, drop, store;

// === Events (compliance audit trail, Persona C via gRPC) ===

public struct EnclaveProposed has copy, drop {
    pubkey: vector<u8>,
    config_version: u64,
    activate_ms: u64,
}
public struct EnclaveActivated has copy, drop {
    pubkey: vector<u8>,
    config_version: u64,
}
public struct GuardianPauseToggled has copy, drop { paused: bool }

// === Init ===

fun init(ctx: &mut TxContext) {
    let registry = GuardianRegistry {
        id: object::new(ctx),
        approved_pubkey: vector[],
        approved_config_version: 0,
        pending_pubkey: option::none(),
        pending_config_version: 0,
        pending_activate_ms: 0,
        rotation_delay_ms: 0, // testnet: immediate; raise before mainnet
        max_ttl_ms: DEFAULT_MAX_TTL_MS,
        intent_scope: DEFAULT_INTENT_SCOPE,
        paused: false,
    };
    transfer::share_object(registry);
    transfer::transfer(AdminCap { id: object::new(ctx) }, ctx.sender());
}

// === Enclave provisioning (admin) ===

/// Mint the Nautilus `Cap<GuardianWitness>` needed to create/update an
/// `EnclaveConfig<GuardianWitness>`. Admin-gated so only the registry owner can stand up
/// a guardian enclave config.
public fun new_guardian_cap(
    _: &AdminCap,
    ctx: &mut TxContext,
): Cap<GuardianWitness> {
    enclave::new_cap(GuardianWitness {}, ctx)
}

/// First-time approval: only allowed while no enclave is approved yet. Bypasses
/// the timelock (there is no trust root to protect against yet). The passed
/// enclave must be registered against `config` (its `config_version` current).
public fun bootstrap_enclave(
    _: &AdminCap,
    reg: &mut GuardianRegistry,
    enclave: &Enclave<GuardianWitness>,
    config: &EnclaveConfig<GuardianWitness>,
) {
    assert!(reg.approved_pubkey.is_empty(), EWrongEnclave);
    assert!(enclave.config_version() == config.version(), EStaleVersion);
    reg.approved_pubkey = *enclave.pk();
    reg.approved_config_version = enclave.config_version();
    event::emit(EnclaveActivated {
        pubkey: reg.approved_pubkey,
        config_version: reg.approved_config_version,
    });
}

/// Stage a rotation to a new (or re-attested) enclave build. Takes effect only
/// after `rotation_delay_ms`, via `activate_enclave`. The proposed enclave must
/// be registered against the current `config` version.
public fun propose_enclave(
    _: &AdminCap,
    reg: &mut GuardianRegistry,
    enclave: &Enclave<GuardianWitness>,
    config: &EnclaveConfig<GuardianWitness>,
    clock: &Clock,
) {
    assert!(enclave.config_version() == config.version(), EStaleVersion);
    let activate_ms = clock.timestamp_ms() + reg.rotation_delay_ms;
    reg.pending_pubkey = option::some(*enclave.pk());
    reg.pending_config_version = enclave.config_version();
    reg.pending_activate_ms = activate_ms;
    event::emit(EnclaveProposed {
        pubkey: *enclave.pk(),
        config_version: enclave.config_version(),
        activate_ms,
    });
}

/// Promote the pending rotation once its timelock has elapsed.
public fun activate_enclave(_: &AdminCap, reg: &mut GuardianRegistry, clock: &Clock) {
    assert!(reg.pending_pubkey.is_some(), ENoPending);
    assert!(clock.timestamp_ms() >= reg.pending_activate_ms, ETimelock);
    reg.approved_pubkey = reg.pending_pubkey.extract();
    reg.approved_config_version = reg.pending_config_version;
    reg.pending_config_version = 0;
    reg.pending_activate_ms = 0;
    event::emit(EnclaveActivated {
        pubkey: reg.approved_pubkey,
        config_version: reg.approved_config_version,
    });
}

// === Admin parameters ===

public fun set_rotation_delay(_: &AdminCap, reg: &mut GuardianRegistry, delay_ms: u64) {
    reg.rotation_delay_ms = delay_ms;
}

public fun set_max_ttl(_: &AdminCap, reg: &mut GuardianRegistry, max_ttl_ms: u64) {
    reg.max_ttl_ms = max_ttl_ms;
}

public fun set_intent_scope(_: &AdminCap, reg: &mut GuardianRegistry, scope: u8) {
    reg.intent_scope = scope;
}

public fun set_paused(_: &AdminCap, reg: &mut GuardianRegistry, paused: bool) {
    reg.paused = paused;
    event::emit(GuardianPauseToggled { paused });
}

// === Verdict construction (called by router with client-supplied fields) ===

/// Reconstruct the signed payload on-chain from individual fields. The signature
/// is verified over the BCS of `IntentMessage{scope, issued_ms, this}`, so no
/// manual byte-parsing is needed — `verify_signature` re-serializes identically.
public fun new_verdict(
    intent_hash: vector<u8>,
    decision: u8,
    severity: u8,
    risk_card_hash: vector<u8>,
    checks_bitmap: u16,
    issued_ms: u64,
    expiry_ms: u64,
    enclave_ver: u64,
): GuardianVerdict {
    GuardianVerdict {
        intent_hash,
        decision,
        severity,
        risk_card_hash,
        checks_bitmap,
        issued_ms,
        expiry_ms,
        enclave_ver,
    }
}

// === Hot path: the precondition router_swap depends on ===

/// Abort unless `verdict` is a valid, fresh, PASS, non-replayed authorization for
/// `intent_hash_expected`, signed by the currently-approved guardian enclave.
/// On success the verdict's `intent_hash` is consumed (one-shot) so the same
/// signed verdict cannot be replayed. Package-visible: only in-package routers
/// gate funds with it.
///
/// Check order is deliberate — all binding/freshness/signature asserts run before
/// the intent_hash is consumed, so a rejected verdict never burns the intent.
public(package) fun assert_valid_verdict(
    reg: &mut GuardianRegistry,
    enclave: &Enclave<GuardianWitness>,
    verdict: GuardianVerdict,
    signature: vector<u8>,
    intent_hash_expected: vector<u8>,
    clock: &Clock,
) {
    assert!(!reg.paused, EPaused);

    // 1. Trust root: this enclave is the approved build (T7).
    assert!(!reg.approved_pubkey.is_empty(), ENotApproved);
    assert!(*enclave.pk() == reg.approved_pubkey, EWrongEnclave);
    assert!(enclave.config_version() == reg.approved_config_version, EStaleVersion);
    assert!(verdict.enclave_ver == reg.approved_config_version, EStaleVersion);

    // 2. Signature over IntentMessage{scope, issued_ms, verdict} (ed25519).
    assert!(
        enclave::verify_signature<GuardianWitness, GuardianVerdict>(
            enclave,
            reg.intent_scope,
            verdict.issued_ms,
            verdict,
            &signature,
        ),
        EBadSignature,
    );

    // 3. Bind to this intent + decision PASS.
    assert!(verdict.intent_hash == intent_hash_expected, EIntentMismatch);
    assert!(verdict.decision == DECISION_PASS, EGuardianBlock);

    // 4. Freshness + bounded TTL (defends stale-verdict replay, T2).
    let now = clock.timestamp_ms();
    assert!(verdict.expiry_ms >= verdict.issued_ms, EVerdictExpired);
    assert!(verdict.expiry_ms - verdict.issued_ms <= reg.max_ttl_ms, ETtlTooLong);
    assert!(now <= verdict.expiry_ms, EVerdictExpired);

    // 5. One-shot: consume the intent_hash last, after every check passes.
    let key = ConsumedKey(intent_hash_expected);
    assert!(!df::exists_(&reg.id, key), EReplayed);
    df::add(&mut reg.id, key, true);
}

// === Views ===

public fun approved_pubkey(reg: &GuardianRegistry): &vector<u8> { &reg.approved_pubkey }
public fun approved_config_version(reg: &GuardianRegistry): u64 { reg.approved_config_version }
public fun rotation_delay_ms(reg: &GuardianRegistry): u64 { reg.rotation_delay_ms }
public fun max_ttl_ms(reg: &GuardianRegistry): u64 { reg.max_ttl_ms }
public fun intent_scope(reg: &GuardianRegistry): u8 { reg.intent_scope }
public fun is_paused(reg: &GuardianRegistry): bool { reg.paused }
public fun has_pending(reg: &GuardianRegistry): bool { reg.pending_pubkey.is_some() }
public fun is_consumed(reg: &GuardianRegistry, intent_hash: vector<u8>): bool {
    df::exists_(&reg.id, ConsumedKey(intent_hash))
}

public fun verdict_intent_hash(v: &GuardianVerdict): &vector<u8> { &v.intent_hash }
public fun verdict_decision(v: &GuardianVerdict): u8 { v.decision }
public fun verdict_risk_card_hash(v: &GuardianVerdict): &vector<u8> { &v.risk_card_hash }
public fun verdict_enclave_ver(v: &GuardianVerdict): u64 { v.enclave_ver }

// === Test-only ===

#[test_only]
public fun init_for_testing(ctx: &mut TxContext) { init(ctx) }
