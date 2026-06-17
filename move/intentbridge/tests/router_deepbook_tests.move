#[test_only]
module intentbridge::router_deepbook_tests;

use intentbridge::router_deepbook;
use sui::clock;
use sui::coin;
use sui::test_scenario as ts;

const SENDER: address = @0xA1;

#[test]
fun expiry_ok_when_now_equals_deadline() {
    let mut sc = ts::begin(SENDER);
    let mut clk = clock::create_for_testing(sc.ctx());
    clk.set_for_testing(10_000);
    // now (10_000) == intent_expiry_ms (10_000) → boundary must NOT abort.
    router_deepbook::assert_intent_not_expired(&clk, 10_000);
    clk.destroy_for_testing();
    sc.end();
}

#[test]
#[expected_failure(abort_code = intentbridge::router_deepbook::EIntentExpired)]
fun expiry_aborts_when_now_past_deadline() {
    let mut sc = ts::begin(SENDER);
    let mut clk = clock::create_for_testing(sc.ctx());
    clk.set_for_testing(10_001);
    router_deepbook::assert_intent_not_expired(&clk, 10_000); // now > deadline → abort
    clk.destroy_for_testing();
    sc.end();
}

public struct DUST has drop {}

#[test]
fun refund_zero_coin_is_destroyed_not_sent() {
    let mut sc = ts::begin(SENDER);
    let zero = coin::zero<DUST>(sc.ctx());
    router_deepbook::refund_to_sender(zero, SENDER); // must destroy_zero, no abort
    sc.next_tx(SENDER);
    // sender received NO coin object (zero was destroyed, not transferred).
    assert!(!ts::has_most_recent_for_address<coin::Coin<DUST>>(SENDER), 0);
    sc.end();
}

#[test]
fun refund_nonzero_coin_is_transferred_to_sender() {
    let mut sc = ts::begin(SENDER);
    let c = coin::mint_for_testing<DUST>(7, sc.ctx());
    router_deepbook::refund_to_sender(c, SENDER);
    sc.next_tx(SENDER);
    let got = ts::take_from_address<coin::Coin<DUST>>(&sc, SENDER);
    assert!(coin::value(&got) == 7, 1);
    ts::return_to_address(SENDER, got);
    sc.end();
}
