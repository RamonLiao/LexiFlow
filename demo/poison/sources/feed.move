/// Attacker-controlled "market data feed". Demo infrastructure ONLY — represents
/// adversary-published on-chain content an agent might read. Not part of IntentBridge.
module poison::feed {
    use std::string::String;

    /// key-only shared object holding free-text the agent reads.
    public struct MarketNote has key {
        id: UID,
        text: String,
    }

    /// Create a note and share it INSIDE the constructor (key-only objects cannot be
    /// shared by a PTB caller — they lack `store`). Mirrors register_enclave pattern.
    public fun post(text: String, ctx: &mut TxContext) {
        transfer::share_object(MarketNote { id: object::new(ctx), text });
    }

    public fun text(n: &MarketNote): String { n.text }
}
