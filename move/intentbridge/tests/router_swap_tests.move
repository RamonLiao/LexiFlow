#[test_only]
module intentbridge::router_swap_tests;

use intentbridge::enclave::{Self, Enclave, EnclaveConfig};
use intentbridge::guardian::{Self, GuardianRegistry, GuardianWitness, AdminCap};
use intentbridge::policy::{Self, IntentPolicy, PolicyCap};
use intentbridge::router_swap;
use sui::clock::{Self, Clock};
use sui::coin::{Self, Coin};
use sui::test_scenario::{Self as ts, Scenario};

// Tests-only route output coin types (never construct a real DeepBook Pool).
public struct TIN has drop {}
public struct TOUT has drop {}

const ADMIN: address = @0xAD;
const SENDER: address = @0xA1;       // must match gen_all.mjs SENDER (32-byte padded)
const RECIPIENT: address = @0xB2;    // must match gen_all.mjs RECIPIENT

// ed25519 test key: seed 0x42×32 → this pubkey (same as guardian_tests K1).
const PK: vector<u8> = x"2152f8d19b791d24453242e15f2eab6cb7cffa7b6a5ed30097960e069881db12";

// === Vectors from `node scripts/gen_all.mjs` (seed 0x42, enclave_ver 0) ===
fun risk_card_hash(): vector<u8> { x"5555555555555555555555555555555555555555555555555555555555555555" }
// PASS scenario: amount_in=1_000_000, nonce=0, decision=0.
fun intent_hash(): vector<u8> { x"1c70a538a347666f02ca34769acd80a81eb7f7f50753d655de981b003c149921" }
fun sig_pass(): vector<u8> { x"b03a1453616de6f849e93f7d9a631b1bf86673a3a4b4c18ed7fad4faad30898154876d706211deb31730be9e9ed1b29612ee473ab6e1d66646e969a0cf9e4a0f" }
// BLOCK scenario: same hash (decision not in preimage), decision=1.
fun sig_block(): vector<u8> { x"1f776f66a8752984454555e779f5ad03674f25c76532a37f617e93412d67a0250d0c2c9df8f45521d21bc3ce01cabc88a3851f9a982e2b7cf0c1712ccee8aa0e" }
// ZERO_AMOUNT scenario: amount_in=0, nonce=0, decision=0.
fun intent_hash_zero(): vector<u8> { x"02f74bcd5c8d9ee9ea611a7b955fb57453cb9e565163a91fea88d84fe5bdb5f4" }
fun sig_zero(): vector<u8> { x"9f56ff289f61d8b0f84328bf06da54582472f98f67cc7ba9b106ee1df8f5923b15546328d8cc63241892bd6fa2a234e2c2ea1b7d691b1507608b74263975aa03" }

#[test]
fun happy_path_executes_and_emits() {
    let mut sc = ts::begin(ADMIN);
    let (mut reg, enclave, clock) = setup(&mut sc, PK, 1_500); // issued 1000 <= 1500 <= expiry 2000

    sc.next_tx(SENDER);
    let (mut policy, pcap) = policy::new(
        2_000_000, 5_000_000, vector[], 0, &clock, sc.ctx(),
    );
    let auth = router_swap::authorize_swap<TIN, TOUT>(
        &mut policy, &mut reg, &enclave,
        intent_hash(), 0, 0, risk_card_hash(), 0,
        1_000, 2_000, 0,
        sig_pass(),
        1_000_000, 900_000, RECIPIENT,
        100, 10_000,
        &clock, sc.ctx(),
    );
    assert!(router_swap::auth_recipient(&auth) == RECIPIENT, 0);

    // mock route: mint the output coin DeepBook would have produced.
    let out = coin::mint_for_testing<TOUT>(950_000, sc.ctx());
    router_swap::finalize<TOUT>(auth, out, &clock);
    policy::bump_seq(&mut policy);
    assert!(policy::next_seq(&policy) == 1, 1);

    // recipient received the coin + exactly one IntentExecuted event.
    let fx = sc.next_tx(SENDER);
    assert!(fx.num_user_events() == 1, 2);
    let got = sc.take_from_address<Coin<TOUT>>(RECIPIENT);
    assert!(coin::value(&got) == 950_000, 3);

    ts::return_to_address(RECIPIENT, got);
    teardown(reg, enclave, clock, policy, pcap);
    sc.end();
}

/// Stand up registry + an approved enclave (pubkey = `pk`) at config_version 0,
/// returning the shared registry handle, the enclave value, and a clock at `now_ms`.
fun setup(s: &mut Scenario, pk: vector<u8>, now_ms: u64): (GuardianRegistry, Enclave<GuardianWitness>, Clock) {
    guardian::init_for_testing(s.ctx());
    s.next_tx(ADMIN);
    {
        let admin = s.take_from_sender<AdminCap>();
        let cap = guardian::new_guardian_cap(&admin, s.ctx());
        enclave::create_enclave_config<GuardianWitness>(
            &cap, b"guardian".to_string(), b"p0", b"p1", b"p2", s.ctx(),
        );
        transfer::public_transfer(cap, ADMIN);
        s.return_to_sender(admin);
    };
    s.next_tx(ADMIN);
    let mut reg = s.take_shared<GuardianRegistry>();
    {
        let admin = s.take_from_sender<AdminCap>();
        let config = s.take_shared<EnclaveConfig<GuardianWitness>>();
        let enc = enclave::new_enclave_for_testing<GuardianWitness>(pk, 0, s.ctx());
        guardian::bootstrap_enclave(&admin, &mut reg, &enc, &config);
        enclave::destroy(enc);
        ts::return_shared(config);
        s.return_to_sender(admin);
    };
    let approved = enclave::new_enclave_for_testing<GuardianWitness>(pk, 0, s.ctx());
    let mut clock = clock::create_for_testing(s.ctx());
    clock.set_for_testing(now_ms);
    (reg, approved, clock)
}

fun teardown(
    reg: GuardianRegistry,
    enc: Enclave<GuardianWitness>,
    clock: Clock,
    policy: IntentPolicy,
    pcap: PolicyCap,
) {
    ts::return_shared(reg);
    enclave::destroy(enc);
    clock.destroy_for_testing();
    std::unit_test::destroy(policy);
    std::unit_test::destroy(pcap);
}

/// Full authorize→finalize flow with overridable knobs; one dimension per abort
/// test. `min_out` is fixed at 900_000; `out_value` is the mock route output.
/// On a non-aborting run it asserts the recipient received the coin and cleans up.
fun exec(
    max_per_tx: u64,
    whitelist: vector<address>,
    ih: vector<u8>,
    decision: u8,
    sig: vector<u8>,
    amount_in: u64,
    recipient_arg: address,
    out_value: u64,
    bump_before: bool,
) {
    let mut sc = ts::begin(ADMIN);
    let (mut reg, enclave, clock) = setup(&mut sc, PK, 1_500);
    sc.next_tx(SENDER);
    let (mut policy, pcap) = policy::new(max_per_tx, 5_000_000, whitelist, 0, &clock, sc.ctx());
    if (bump_before) policy::bump_seq(&mut policy);
    let auth = router_swap::authorize_swap<TIN, TOUT>(
        &mut policy, &mut reg, &enclave,
        ih, decision, 0, risk_card_hash(), 0,
        1_000, 2_000, 0, sig,
        amount_in, 900_000, recipient_arg, 100, 10_000,
        &clock, sc.ctx(),
    );
    let out = coin::mint_for_testing<TOUT>(out_value, sc.ctx());
    router_swap::finalize<TOUT>(auth, out, &clock);
    policy::bump_seq(&mut policy);
    // Only reached when nothing aborted:
    sc.next_tx(SENDER);
    let got = sc.take_from_address<Coin<TOUT>>(recipient_arg);
    assert!(coin::value(&got) == out_value, 99);
    ts::return_to_address(recipient_arg, got);
    teardown(reg, enclave, clock, policy, pcap);
    sc.end();
}

// === Task 7: abort matrix ===

#[test, expected_failure(abort_code = router_swap::EIntentHashMismatch)]
fun aborts_on_tampered_recipient() {
    // verdict carries hash for RECIPIENT; authorize with @0xBAD → re-derived differs.
    exec(2_000_000, vector[], intent_hash(), 0, sig_pass(), 1_000_000, @0xBAD, 950_000, false);
}

#[test, expected_failure(abort_code = router_swap::EIntentHashMismatch)]
fun aborts_on_tampered_amount() {
    exec(2_000_000, vector[], intent_hash(), 0, sig_pass(), 999_999, RECIPIENT, 950_000, false);
}

#[test, expected_failure(abort_code = guardian::EGuardianBlock)]
fun aborts_on_non_pass_decision() {
    // hash binds (decision not in preimage); guardian rejects decision=1.
    exec(2_000_000, vector[], intent_hash(), 1, sig_block(), 1_000_000, RECIPIENT, 950_000, false);
}

#[test, expected_failure(abort_code = policy::ETxCapExceeded)]
fun aborts_when_over_per_tx_cap() {
    exec(500_000, vector[], intent_hash(), 0, sig_pass(), 1_000_000, RECIPIENT, 950_000, false);
}

#[test, expected_failure(abort_code = policy::ERecipientNotWhitelisted)]
fun aborts_when_recipient_not_whitelisted() {
    exec(2_000_000, vector[@0xCAFE], intent_hash(), 0, sig_pass(), 1_000_000, RECIPIENT, 950_000, false);
}

#[test, expected_failure(abort_code = router_swap::ESlippage)]
fun aborts_when_output_below_min_out() {
    exec(2_000_000, vector[], intent_hash(), 0, sig_pass(), 1_000_000, RECIPIENT, 800_000, false);
}

#[test, expected_failure(abort_code = guardian::EReplayed)]
fun aborts_on_replay() {
    let mut sc = ts::begin(ADMIN);
    let (mut reg, enclave, clock) = setup(&mut sc, PK, 1_500);
    sc.next_tx(SENDER);
    let (mut policy, pcap) = policy::new(2_000_000, 5_000_000, vector[], 0, &clock, sc.ctx());
    let auth = router_swap::authorize_swap<TIN, TOUT>(
        &mut policy, &mut reg, &enclave,
        intent_hash(), 0, 0, risk_card_hash(), 0, 1_000, 2_000, 0, sig_pass(),
        1_000_000, 900_000, RECIPIENT, 100, 10_000, &clock, sc.ctx(),
    );
    let out = coin::mint_for_testing<TOUT>(950_000, sc.ctx());
    router_swap::finalize<TOUT>(auth, out, &clock);
    // do NOT bump → nonce stays 0 → identical hash; guardian already consumed it.
    let auth2 = router_swap::authorize_swap<TIN, TOUT>(
        &mut policy, &mut reg, &enclave,
        intent_hash(), 0, 0, risk_card_hash(), 0, 1_000, 2_000, 0, sig_pass(),
        1_000_000, 900_000, RECIPIENT, 100, 10_000, &clock, sc.ctx(),
    );
    let out2 = coin::mint_for_testing<TOUT>(950_000, sc.ctx()); // unreachable
    router_swap::finalize<TOUT>(auth2, out2, &clock);
    teardown(reg, enclave, clock, policy, pcap);
    sc.end();
}

// === Task 8: monkey tests ===

#[test, expected_failure(abort_code = router_swap::EIntentHashMismatch)]
fun toctou_stale_nonce_fails_closed() {
    // Concurrent same-sender tx bumped seq to 1 first; verdict was signed for
    // nonce=0 → authorize re-derives with nonce=1 → mismatch → fail-closed.
    exec(2_000_000, vector[], intent_hash(), 0, sig_pass(), 1_000_000, RECIPIENT, 950_000, true);
}

#[test, expected_failure(abort_code = policy::EZeroAmount)]
fun zero_amount_rejected() {
    // hash binds (amount 0 in preimage), guardian passes, policy rejects zero.
    exec(2_000_000, vector[], intent_hash_zero(), 0, sig_zero(), 0, RECIPIENT, 950_000, false);
}

#[test]
fun min_out_exact_boundary_passes() {
    // output exactly == min_out (900_000) is inclusive → passes.
    exec(2_000_000, vector[], intent_hash(), 0, sig_pass(), 1_000_000, RECIPIENT, 900_000, false);
}

#[test]
fun test_debug_type_names_matches_compute() {
    let (tin, tout) = intentbridge::router_swap::debug_type_names<TIN, TOUT>();
    // TIN/TOUT are the existing test witness types in this file.
    assert!(tin == b"0000000000000000000000000000000000000000000000000000000000000000::router_swap_tests::TIN", 200);
    assert!(tout == b"0000000000000000000000000000000000000000000000000000000000000000::router_swap_tests::TOUT", 201);
}
