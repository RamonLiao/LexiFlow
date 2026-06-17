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
