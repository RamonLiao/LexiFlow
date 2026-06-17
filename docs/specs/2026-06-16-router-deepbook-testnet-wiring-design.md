# IntentBridge — `router_deepbook` testnet wiring — design

> Date: 2026-06-16 · Status: approved (pre-plan) · Supersedes: nothing (new module)
> Closes TODO: "testnet-wiring — real DeepBook V3 `swap_exact_in` entry + `Move.toml` dep"

## 1. Goal

Wire the offline swap core (`router_swap::authorize_swap` / `finalize`) to a **real
DeepBook V3 route** via a thin, concrete entry module, plus the `Move.toml`
dependency. This discharges the three carry-over notes from
`move-notes.md` "receipt + router_swap — 2026-06-16".

Non-goals: margin, limit orders, BalanceManager flows, multi-hop routing, DEEP
fee optimization. One-shot market swap only.

## 2. Confirmed external facts (DeepBook V3 source, MystenLabs/deepbookv3)

Permissionless one-shot swap — **no BalanceManager needed**:

```move
public fun swap_exact_base_for_quote<Base, Quote>(
    self: &mut Pool<Base, Quote>,
    base_in: Coin<Base>,
    deep_in: Coin<DEEP>,
    min_quote_out: u64,
    clock: &Clock,
    ctx: &mut TxContext,
): (Coin<Base>, Coin<Quote>, Coin<DEEP>)   // (base leftover, quote out, DEEP leftover)

public fun swap_exact_quote_for_base<Base, Quote>(
    self, quote_in: Coin<Quote>, deep_in: Coin<DEEP>, min_base_out, clock, ctx,
): (Coin<Base>, Coin<Quote>, Coin<DEEP>)   // (base out, quote leftover, DEEP leftover)
```

- `pay_with_deep = deep_in.value() > 0`. Passing `coin::zero<DEEP>` ⇒ input-fee
  path (no DEEP needed, no DEEP discount). So `Coin<DEEP>` is **required as a
  parameter but may be a zero coin**.
- Returns **three coins**. The entry routes the output coin to `finalize`, and
  refunds the two leftovers to `sender`.
- `min_*_out` is enforced inside DeepBook; `finalize` re-asserts `>= min_out`
  (belt-and-suspenders, same value, single source).

## 3. Design

### 3.1 New module: `intentbridge::router_deepbook`

`router_swap` stays DeepBook-agnostic (unit-testable without a concrete `Pool`).
The concrete route is isolated in a new module that imports DeepBook. **No new
structs** — reuses the existing `SwapAuthorized` hot potato and `GuardianVerdict`
fields, so no upgrade-incompatible schema change.

Two directional functions. **`public fun`, NOT `public entry`** (architect 🟡5):
both take `&mut Pool` (shared) and return nothing, so `public fun` is callable
from wallets AND PTBs AND other Move modules — strictly more composable, equally
atomic (atomicity comes from the transaction, not from `entry`).

```move
// base → quote  (TIn = Base, TOut = Quote) — pool is Pool<Base, Quote>
public fun swap_base_to_quote<Base, Quote>(
    policy: &mut IntentPolicy,
    reg: &mut GuardianRegistry,
    enclave: &Enclave<GuardianWitness>,
    pool: &mut Pool<Base, Quote>,
    coin_in: Coin<Base>,
    deep_in: Coin<DEEP>,
    // verdict fields (9): intent_hash, decision, severity, risk_card_hash,
    //   checks_bitmap, issued_ms, expiry_ms, enclave_ver, signature
    // intent args (4): min_out, recipient, max_slippage_bps, intent_expiry_ms
    clock: &Clock,
    ctx: &mut TxContext,
)

// quote → base  (TIn = Quote, TOut = Base) — pool is STILL Pool<Base, Quote>
public fun swap_quote_to_base<Base, Quote>(...)   // body written out in §3.2
```

> **⚠️ Type-param flip (architect 🔴2/🟡8 — real footgun).** The pool object is
> `Pool<Base, Quote>` in BOTH directions. But `authorize_swap<TIn, TOut>` follows
> the swap direction:
> - base→quote: `authorize_swap<Base, Quote>` (TIn=Base, TOut=Quote)
> - quote→base: **`authorize_swap<Quote, Base>`** (TIn=Quote, TOut=Base) — the
>   type-arg order is FLIPPED relative to the pool. Writing
>   `authorize_swap<Base, Quote>` in the quote→base function records the wrong
>   types in the receipt and mis-binds the intent hash. The two bodies are NOT
>   copy-paste symmetric.

Decision rationale (brainstorming, user-confirmed):
- **Two directional functions** (not one generic + `is_bid`): the monomorphized
  `Pool<Base, Quote>` type guards orientation at PTB resolution; no runtime
  TIn/TOut↔Base/Quote reconciliation. Modest duplication accepted.
- **`Coin<DEEP>` param, zero allowed**: closest to DeepBook native semantics;
  maximum testnet flexibility; leftover DEEP refunded.
- **Leftovers → sender**: change belongs to the payer. `recipient` receives only
  the clean `TOut` output (matches receipt semantics).
- **`intent_expiry_ms` asserted against `Clock`** in the entry: closes
  carry-over #2. User-intent expiry is independent of the guardian verdict TTL
  (user may set a shorter window).

### 3.2 Function bodies — atomic, fixed order (BOTH written out — architect 🔴2)

**Invariant (architect 🔴1):** `SwapAuthorized` is a no-abilities struct that
captures NO references (no `&TxContext`, no `&Coin`). Therefore the `ctx` borrow
taken by `authorize_swap` (which needs only `&TxContext`) is released before the
DeepBook swap reborrows `ctx` as `&mut`. If `auth` ever captured a reference,
step "swap" would fail to compile. Keep `SwapAuthorized` reference-free.

#### `swap_base_to_quote<Base, Quote>`  (TIn=Base, TOut=Quote)

1. **`assert!(clock.timestamp_ms() <= intent_expiry_ms, EIntentExpired)`**
   (carry-over #2 closed; cheap fail-fast before expensive crypto).
2. `let sender = ctx.sender();`
3. `let amount_in = coin_in.value();`
4. `let auth = router_swap::authorize_swap<Base, Quote>(policy, reg, enclave,
   <9 verdict fields>, amount_in, min_out, recipient, max_slippage_bps,
   intent_expiry_ms, clock, ctx);`
   — runs **all** security asserts (intent_hash re-derive == verdict, guardian
   verify+freshness+PASS+replay-consume, policy caps). `auth` untouched by step 5.
5. `let (base_left, quote_out, deep_left) =
   pool.swap_exact_base_for_quote<Base, Quote>(coin_in, deep_in, min_out, clock, ctx);`
6. `router_swap::finalize<Quote>(auth, quote_out, clock);`
   — re-asserts `>= min_out`, transfers `quote_out` to `recipient`, emits receipt.
7. `refund_to_sender(base_left, sender); refund_to_sender(deep_left, sender);`
8. `policy::bump_seq(policy);` — **LAST** (carry-over #1).

#### `swap_quote_to_base<Base, Quote>`  (TIn=Quote, TOut=Base) — NOT a copy-paste

Pool is still `Pool<Base, Quote>`. Note the **flipped** `authorize_swap<Quote, Base>`
and the **different return-tuple meaning** (`swap_exact_quote_for_base` returns
`(Coin<Base> /*OUT*/, Coin<Quote> /*leftover*/, Coin<DEEP>)` — element 0 is the
OUTPUT, not the leftover):

1. `assert!(clock.timestamp_ms() <= intent_expiry_ms, EIntentExpired)`
2. `let sender = ctx.sender();`
3. `let amount_in = coin_in.value();`  (`coin_in: Coin<Quote>`)
4. `let auth = router_swap::authorize_swap<Quote, Base>(...);`  ← FLIPPED type args
5. `let (base_out, quote_left, deep_left) =
   pool.swap_exact_quote_for_base<Base, Quote>(coin_in, deep_in, min_out, clock, ctx);`
6. `router_swap::finalize<Base>(auth, base_out, clock);`  ← finalize the OUTPUT (element 0)
7. `refund_to_sender(quote_left, sender); refund_to_sender(deep_left, sender);`
8. `policy::bump_seq(policy);`

**Why bump-last is safe (architect 🔴3 — corrected reason).** It is NOT mere
atomicity. The guarantee is: (a) `authorize_swap`'s replay-consume and the final
`bump_seq` execute in the SAME transaction → if any step aborts (e.g. DeepBook
`min_out` too high in step 5), the whole tx reverts, rolling back BOTH consume
and bump together — they can never diverge; AND (b) `IntentPolicy` is an OWNED
object → single-writer per sender → Sui serializes that sender's txs, so no
concurrent tx can bump `next_seq` between the off-chain `next_seq` read and this
tx landing. The deadlock in carry-over #1 only arises if a tx SUCCEEDS without
bumping; here consume and bump are inseparable, so it cannot.

`min_out` is the same variable passed to both `authorize_swap` (hash-bound) and
the DeepBook swap (route-bound, as `min_quote_out`/`min_base_out` per direction)
→ single source of truth.

**`refund_to_sender` helper (architect 🟡4 — avoid dust):**
```move
fun refund_to_sender<T>(c: Coin<T>, sender: address) {
    if (c.value() == 0) c.destroy_zero()
    else transfer::public_transfer(c, sender);
}
```
DeepBook leftovers are often zero (exact lot fill) or non-zero (partial/fee path);
the runtime check destroys zero coins instead of littering the sender with dust
objects on every swap.

### 3.3 `Move.toml`

```toml
[dependencies]
DeepBook = { git = "https://github.com/MystenLabs/deepbookv3.git", subdir = "packages/deepbook", rev = "<PINNED_COMMIT>" }
Token    = { git = "https://github.com/MystenLabs/deepbookv3.git", subdir = "packages/token",    rev = "<PINNED_COMMIT>" }
```

- **Pin an exact commit** (NOT `main`) — architect finding D, reproducible build.
- At deploy time, confirm the pinned rev's `published-at` matches the DeepBook
  package **deployed on testnet** for BOTH packages; mismatch ⇒ calls hit a stale
  package. (`Token` provides `token::deep::DEEP`.)
- **Architect 🟡7 — transitive-dep / named-address collision.** `deepbook` likely
  already depends on `token` transitively. First try declaring ONLY `DeepBook`
  and importing `token::deep::DEEP` via the transitive resolution; add `Token`
  explicitly only if the build reports `deep`/`token` unresolved. If both are
  declared they MUST share the identical `rev`, or the build fails on a duplicate
  named address (`deepbook` / `token`). Resolve empirically at build time.
- Sui framework remains an implicit system dep (no explicit entry).

## 4. Testing strategy (surfaced trade-off)

Assembling a real `Pool<Base, Quote>` inside a Move unit test is impractical
(full DeepBook pool init + registry + governance state). Therefore:

- **`router_swap::authorize_swap`** — existing 12 unit tests already cover the
  entire security surface. **Unchanged.** This is where correctness is proven.
- **`router_deepbook` entries** — thin glue (expiry assert → authorize → swap →
  finalize → refund → bump). Verified by **testnet e2e (TS SDK script)**, not a
  Move unit test.
- **Monkey testing on testnet**: expired `intent_expiry_ms`, wrong direction
  (TIn/TOut swapped vs pool), `min_out` set too high (DeepBook abort path),
  missing DEEP on a DEEP-required pool, replay (second submit with stale nonce),
  zero-`deep_in` input-fee path.

`scripts/gen_all.mjs` is extended to produce a valid testnet verdict whose
`intent_hash == blake2b256(BCS(IntentPreimage))` re-derived on-chain, using the
**real testnet type names** for `TIn`/`TOut` (the published coin types of the
chosen pool, e.g. `SUI` / `USDC`), not the `0x0::router_swap_tests::TIN` unit
vector.

## 5. Schema-freeze status

The entry introduces **no new struct fields**. All five frozen schemas
(`IntentPolicy`, `GuardianVerdict`, `IntentPreimage`, `SwapAuthorized`,
`IntentExecuted`) are untouched. ✅ No upgrade-incompatible change.

## 6. Carry-over closure map

| Carry-over (move-notes 2026-06-16) | This design |
|---|---|
| #1 `bump_seq` mandatory in real entry | Step 8, last, atomic in entry |
| #2 `intent_expiry_ms` not asserted | Step 1, `EIntentExpired` against `Clock` |
| #3 `finalize` accepts any `Coin<TOut>` | Entry binds it to the genuine DeepBook route output (step 5→6) |

## 7. New error codes (per-module `#[error]` string pattern)

- `EIntentExpired: vector<u8> = b"intent expired (intent_expiry_ms < now)"` — §7 #42

## 8. Open / deploy-time items (not blocking design)

- Exact pinned DeepBook rev + matching testnet package addr (deploy chat).
- Chosen testnet pool (`Base`/`Quote` pair) for the e2e demo (OQ-E adjacent).
- OQ-B: TTL numeric tuning after first real enclave round-trip on testnet.
