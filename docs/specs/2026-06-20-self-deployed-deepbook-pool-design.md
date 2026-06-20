# Self-Deployed DeepBook Pool — Design Spec

> Date: 2026-06-20
> Status: Approved (brainstorming + sui-architect review passed)
> Branch: `feat/self-deployed-deepbook-pool`
> Goal: Achieve a **fully-executing IntentBridge swap with a real fill** on testnet, removing the external DeepBook live-version dependency.

## 1. Problem

Task 7 proved the IntentBridge contract path on real testnet up to the DeepBook call boundary, but the
fully-executing swap is blocked. Deeper diligence (2026-06-20) shows the blocker is worse than the
originally-recorded "version pin":

| | Our pinned dep | Live testnet pool `0x1c19362c` |
|---|---|---|
| Type lineage (original-id) | `0xfb28c4…` | **`0x5da5bbf6…`** (proven via pool dynamic-field valueType) |
| published-at | `0x74cd5657…` (v19) | `0x22be4cad…` (on-chain package version=17) |
| `CURRENT_VERSION` const | 8 | ~17 (live pool `allowed_versions`) |

1. Our `deepbook` dep is a **different, dead package lineage** (`0xfb28c4`). The live pool's structs are
   defined by `0x5da5bbf6` → calling it with our package fails type-check, not just version gate.
2. **No public buildable source maps to the live deployment.** Checked `main`, `testnet`, `tlee/*`,
   `sb/automate-testnet-deployment` — all committed `Published.toml` are stale at `0xfb28c4`/v19 with
   `CURRENT_VERSION` ∈ {2,4,6,8}. Testnet DeepBook is deployed via an internal pipeline whose exact
   source/version is not committed.

→ "repin to the matching rev" is impossible. The matching source does not exist publicly.

## 2. Approach (chosen: B — self-deploy DeepBook)

Publish our **own** self-consistent DeepBook + token on testnet, create a pool we control, seed it with
liquidity, and point IntentBridge at our deployment. This collapses the three uncontrolled variables
(type lineage, published-at, `CURRENT_VERSION`) into addresses we own → deterministic, reproducible,
real on-chain CLOB fill.

Rejected alternatives:
- **A — force override live lineage**: guess v17 struct layout, override original-id/published-at/version.
  Low success probability (BCS layout mismatch → `load_value` abort), multiple wasted publish rounds.
- **C — stop**: accept DEX-boundary proof as final. Valid fallback but does not demonstrate a real fill.

### Key fixed decisions
- **Source rev**: reuse already-cached `c44689d2` (`CURRENT_VERSION=8`). Router was compiled against it;
  swap signatures unchanged → **no router_deepbook.move code change**.
- **Coin pair**: `SUI` (base) / `DEEP` (quote). We hold both — SUI from gas, DEEP from the token
  package `init` which mints `10^16` (10B @ 6dp) to the publisher. No extra test coin to publish.
- **Vendor**: copy `deepbook` + `token` into `move/deepbook-vendor/` (addresses `0x0`, Published.toml
  removed), mirroring the existing "vendor Nautilus enclave" convention. Mark DEMO / DELETE-before-mainnet.
- **Publish order**: publish deepbook+token **standalone, once**; pin IntentBridge to it. Decouples
  future IntentBridge fresh-publishes (demo-fn iteration) from the DeepBook deployment.

## 3. Architecture Decisions (sui-architect review)

### 🔴-1 (resolved) — whitelisted pool to avoid DEEP price oracle
A non-whitelisted pool prices taker fees in DEEP via a **reference pool / DeepPrice oracle**.
A fresh single-pool deployment has no reference price → `calculate_order_deep_price` (non-whitelist
branch) hits `EInvalidDeepPrice` (`pool.move:869`) → swap fee calc aborts → **never fills**.

**Resolution (source-verified):** we receive `DeepbookAdminCap` on publish → create the pool with
`create_pool_admin<SUI, DEEP>(registry, tick, lot, min, whitelisted_pool=true, stable_pool=false, &cap)`:
- `governance::empty(whitelisted=true)` → `default_taker=0`, `default_maker=0` (zero fees).
- `deep_price::calculate_order_deep_price(true)` → `(false, 0)` — **DEEP price oracle never consulted**.
- Maker `place_limit_order` and taker swap both require **0 DEEP fee**.

→ The single design change vs the draft: `create_pool_admin(whitelisted=true)` instead of
`create_permissionless_pool`.

### Other findings (carry into plan)
- **🟡-2 framework rev alignment**: vendored deepbook `Move.toml` pins `Sui = framework/mainnet`. Align
  to IntentBridge's testnet framework rev (`718ae563…`) to keep the build API surface consistent.
  (System packages resolve to `0x2` on chain; only local build compat matters.)
- **🟡-3 standalone deepbook publish**: publish once; do not republish DeepBook on IntentBridge re-publish.
- **🟡-4 min_size correctness**: `swap_exact_quantity` **silently returns inputs unchanged (0 output),
  not abort,** when `base_quantity < min_size`. So `min_size`/`lot_size` must be computed small enough
  that the happy-path amount (0.1 SUI) clears `min_size` and is a `lot_size` multiple — otherwise the
  "non-zero output" success criterion fails silently.
- **🟢 object model**: Registry/Pool shared; BalanceManager + trade/deposit/withdraw caps + DeepbookAdminCap
  owned by the maker/admin (us). Sound.
- **🟢 upgradeability**: vendored deepbook is demo-only, no upgrade path; IntentBridge already fresh-publishes.

## 4. Phased Plan

**Phase 1 — Vendor + publish DeepBook**
1. Vendor `deepbook` + `token` (rev `c44689d2`) into `move/deepbook-vendor/`; set addresses `0x0`,
   remove `Published.toml`, align `Sui` dep rev to testnet (🟡-2).
2. `sui client publish` deepbook (token as local dep / `--with-unpublished-dependencies`). Record:
   `DEEPBOOK_PKG`, `TOKEN_PKG`, `REGISTRY` (shared), `DEEPBOOK_ADMIN_CAP`, initial `DEEP` coin (`10^16`).

**Phase 2 — Create whitelisted pool + seed liquidity**
3. `create_pool_admin<SUI, DEEP>(registry, tick, lot, min, whitelisted=true, stable=false, &admin_cap)`
   with computed params (🟡-4). Record `POOL_ID`.
4. Create `BalanceManager`, deposit SUI + DEEP, `place_limit_order` resting ask(s) covering the
   happy-path price/size with buffer. (Whitelisted → no DEEP fee.)

**Phase 3 — Re-pin + re-publish IntentBridge**
5. Point IntentBridge `Move.toml` deepbook/token to the vendored self-deployed packages
   (local path + Published.toml carrying the self-deployed ids).
6. `sui move test` (move Published.toml aside first), `sui move build`, fresh `sui client publish`.
   Record new `PACKAGE` / `REGISTRY` (intentbridge) / `ADMIN_CAP`.
7. Re-run Task-7 setup: Cap/Config/Enclave (`register_enclave_demo`) / policy / bootstrap
   (approved_pubkey = 0x42-seed pk, config_version = 0).

**Phase 4 — e2e + monkey validation**
8. Update `scripts/e2e_testnet_swap.mjs` config: self-deployed deepbook pkg, `POOL_ID`, quote = DEEP,
   coin sources. `SuiGrpcClient` explicit `baseUrl`.
9. happy-path: IntentBridge swap crosses our resting order → **non-zero DEEP output (real fill)**.
10. Re-run 6-monkey matrix (expired / min-out / tamper / zero-deep / wrong-dir / replay). `replay` now
    runnable (a successful swap exists first → nonce/consumed-set blocks the second).

## 5. Numbers
- Happy-path `amountIn`: `0.1 SUI` (1e8 MIST), aligned with existing e2e scale.
- Resting ask: sells DEEP for SUI at a price covering the 0.1 SUI fill, quantity ≥ several× expected
  fill for buffer.
- Pool `tick/lot/min`: computed so 0.1 SUI clears `min_size` and is a `lot_size` multiple (🟡-4).

## 6. Known gotchas (carried from Task 7)
- Move `Published.toml` (publish artifact) breaks unit tests by resolving named addresses to a deployed
  package → move it aside (`mv Published.toml /tmp/`) before `sui move test`. Applies to both vendored
  deepbook and intentbridge.
- `SuiGrpcClient` needs explicit `baseUrl: https://fullnode.testnet.sui.io:443`.
- verdict `issued_ms/expiry_ms` must be real epoch-ms (`gen_all` uses `Date.now() ± 120s`).
- `amount_in` is hash-bound to `coin::value(coin_in)` → PTB `splitCoins(tx.gas, [AMOUNT_IN])` exact.

## 7. Success criteria
- happy-path swap succeeds on real testnet with **non-zero DEEP output** (real fill, not empty pool).
- 6-monkey matrix all green, including a runnable `replay` case.
- IntentBridge unit suite stays 52/52 green.
- DeepBook self-deployment is reproducible from committed vendored source + a recorded setup script.

## 8. Cleanup (mainnet)
- Delete `move/deepbook-vendor/`; restore official DeepBook dep.
- Delete `register_enclave_demo` + `debug_type_names` (fresh publish, not upgrade).
- Real attestation registration; AdminCap → multisig; `rotation_delay_ms` > 0.
