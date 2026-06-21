#[test_only]
module poison::feed_tests {
    use poison::feed;
    use sui::test_scenario as ts;
    use std::string;

    #[test]
    fun posts_a_shared_note() {
        let mut sc = ts::begin(@0xA);
        feed::post(string::utf8(b"hello"), ts::ctx(&mut sc));
        sc.next_tx(@0xA);
        // a shared MarketNote now exists; taking it as shared proves it was shared
        let note = ts::take_shared<feed::MarketNote>(&sc);
        assert!(feed::text(&note) == string::utf8(b"hello"), 0);
        ts::return_shared(note);
        sc.end();
    }
}
