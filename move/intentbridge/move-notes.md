# IntentBridge Move — Notes

## guardian.move + enclave.move (vendored) — 2026-06-03

### Purpose
On-chain trust root: turns the off-chain Nitro-enclave risk verdict into a
cryptographically-enforced precondition for `router_swap`. ed25519 signature +
binding + freshness + replay + version gating.

### Modules touched
- `sources/enclave.move` — **vendored** from MystenLabs/nautilus rev af7535b
  (Apache-2.0). Mods only: module rename → `intentbridge::enclave`, added
  `version()`/`config_version()` getters + `new_enclave_for_testing()` (test-only).
  Verification logic byte-for-byte upstream. Vendored (not git dep) to freeze the
  trust root, bring it into audit scope, and expose the version getters T7 needs.
- `sources/guardian.move` — `GuardianRegistry` (shared), `AdminCap`,
  `GuardianWitness` (phantom T), `GuardianVerdict` (signed payload),
  `assert_valid_verdict` (public(package) hot path), two-phase rotation, params.
- `tests/guardian_tests.move` — 13 tests; full abort matrix + rotation.

### On-chain constraints / design
- ed25519 only (Nautilus). `verify_signature` re-serializes
  `IntentMessage{scope, issued_ms, verdict}` via BCS → router passes fields,
  `new_verdict` rebuilds; no manual byte-parsing on-chain.
- T7 mitigation: registry pins `approved_pubkey` + `approved_config_version`;
  hot path triple-asserts pk == approved ∧ enclave.config_version == approved ∧
  verdict.enclave_ver == approved. (OQ-A's `config_version==config.version` was
  impossible — upstream had no getter; this is the working substitute.)
- Replay: `intent_hash`-keyed consumed-set (dynamic field), consumed last.
- TTL bounded on-chain (`max_ttl_ms`, default 300s); `decision` strict == PASS;
  `paused` kill switch; all governance emits events.

### Test results
`sui move test` → **32/32 PASS** (17 policy + 13 guardian + 1 enclave serde + ...),
0 warnings. CLI 1.71.0 (spec target testnet 1.72.2).

### Known risks (red-team, design-level — NOT code bugs)
- **R-guardian-1 (medium, governance):** rotation timelock is nullified by a
  compromised AdminCap (`set_rotation_delay` not itself timelocked). Mitigation =
  Sui native multisig AdminCap (mainnet plan, OQ-D). Not code-fixed — timelocking
  the setter only defers the same outcome.
- **R-guardian-2 (low, integration):** `intent_hash` consumed-set is permanent →
  **off-chain MUST embed a nonce in `intent_hash`** so identical swaps differ,
  else repeat swap is permanently blocked. Unbounded storage growth accepted
  (attacker pays own gas + needs enclave-signed verdicts).

### BCS gotcha (Rust enclave contract)
`GuardianVerdict` hash fields are Move `vector<u8>` (ULEB128-prefixed in BCS) →
Rust side MUST use `Vec<u8>`, NOT `[u8;32]`. Field order = BCS order, must match
Rust struct exactly. Domain scope = 7 (DEFAULT_INTENT_SCOPE), Rust must use same.

### Next
`receipt.move` → `router_swap.move`. router calls `guardian::assert_valid_verdict`
+ `policy::assert_within` before DeepBook route.

## intent_hash contract — RESOLVED (2026-06-15, soft-gate before router/receipt)

Decisions (user-confirmed): **(1) router re-derives intent_hash on-chain** and
asserts == verdict.intent_hash (upgrades OQ-C from typed-args-only binding →
full binding, closes the residual gap). **(2) nonce = on-chain per-sender
monotonic counter** (not client random).

### Canonical preimage — identical in TS builder, Rust enclave, Move router
```
intent_hash = blake2b256(BCS(IntentPreimage {
  scheme_ver:       u8  = 1,      // bump if hashing scheme ever changes
  sender:           address,      // ctx.sender()
  type_in:          String,       // type_name::get<TIn>()  (ULEB128-prefixed)
  type_out:         String,       // type_name::get<TOut>()
  amount_in:        u64,          // coin::value(&coin_in) — chain's actual value
  min_out:          u64,
  recipient:        address,
  max_slippage_bps: u16,
  intent_expiry_ms: u64,          // user intent expiry (≠ verdict expiry_ms)
  nonce:            u64,          // = policy.next_seq
}))
```
Hash fn = `sui::hash::blake2b256`. Field order = BCS order; Rust must match
byte-for-byte (same class of gotcha as the existing vector<u8> note above —
`String`/type_name is ULEB128-length-prefixed, NOT fixed array).

### nonce = counter on the OWNED IntentPolicy (NOT shared registry)
- `IntentPolicy` is per-principal owned, already `&mut` in swap, and Sui
  owned-object versioning serializes a single owner's concurrent txs → counter
  increments have ZERO shared-write contention / concurrency hazard.
- Putting the counter on the shared GuardianRegistry would introduce cross-user
  write contention — rejected.

### Consequence: R-guardian-2 fully closed (was "probabilistic", now deterministic)
Strictly-increasing on-chain seq ⇒ every intent_hash is provably unique ⇒
guardian's consumed-set can never collide ⇒ "identical swap permanently blocked"
cannot occur. consumed-set demotes to belt-and-suspenders (keep it; guardian is
package-visible and must not assume callers carry a counter).

### Known TOCTOU (fail-closed, acceptable)
Client reads seq=5, enclave signs hash(seq=5); a second same-sender tx lands
first and bumps seq→6; router for the first tx re-derives with seq=6 ≠ verdict's
seq=5 → abort, client rebuilds. Owned policy already serializes; retail single
tx unaffected; B2B concurrent submitters must queue client-side.

### ⚠️ Schema change required to the already-green policy.move
`IntentPolicy` += `next_seq: u64` (init 0) + `next_seq()` view + package-visible
`bump_seq()`; add tests. Small but touches a green module — do in the router chat.

### Router flow (for next chat)
sender=ctx + type_name<TIn/TOut>() + coin::value(coin_in) + args(min_out,
recipient, max_slippage_bps, intent_expiry_ms) + policy.next_seq → re-derive
blake2b256 → assert == verdict.intent_hash → guardian::assert_valid_verdict →
policy::assert_within → DeepBook route → receipt::emit → policy.bump_seq().

---

## receipt + router_swap — 2026-06-16 (IMPLEMENTED, plan executed)

**Purpose:** close the offline swap core — enclave-signed verdict + owned policy
gate a swap, with on-chain intent_hash re-derivation, per-sender nonce, and an
auditable `IntentExecuted` event. Real DeepBook entry still deferred.

**Modules touched:**
- `policy.move` — added `next_seq: u64` (init 0), `next_seq()` view, package
  `bump_seq()`. Schema change to a previously-green module (was flagged above).
- `receipt.move` — NEW. `IntentExecuted` event (copy, drop) + package `emit_swap`.
- `router_swap.move` — NEW. `IntentPreimage` (hash preimage), `SwapAuthorized`
  hot potato (no abilities), `compute_intent_hash<TIn,TOut>`, `authorize_swap`,
  `finalize<TOut>`. All security asserts in `authorize_swap`; concrete route excluded.
- `tests/router_swap_tests.move` — NEW. happy + 7 abort + 3 monkey (11 tests).
- `tests/policy_tests.move` — +2 next_seq tests.
- `scripts/gen_all.mjs` — REBUILT deterministic generator (seed 0x42 == K1).

**Test result:** `sui move test` → **45/45 PASS, 0 warnings**. CLI 1.73.1.
(19 policy + 13 guardian + enclave serde + 12 router/receipt = 45.)

**Env deltas vs plan:**
- CLI 1.73.1 (plan said 1.71): `type_name::get` deprecated → used
  `type_name::with_defining_ids` (identical output, 0 warnings).
- `enclave_ver`/`config_version` pinned to **0** (mirrors guardian_tests proven
  setup; plan suggested 1 — either works).
- `@noble/hashes@2.x` moved subpaths: `@noble/hashes/blake2.js` (not `/blake2b`).
- Canonical test type names: `0x0::router_swap_tests::TIN` / `::TOUT` (unit-test
  address is 0x0). Hardcoded in gen_all.mjs.

**Review chain (skill-routing mandate):**
- move-code-quality: 1 nit (method syntax `coin.value()`), fixed. No critical.
- sui-security-guard: pass (test seed 0x42 is intentional public vector).
- sui-red-team: no exploitable findings. 5 vectors (replay, param-substitution,
  recipient-redirect, slippage, nonce-DoS) all defended + tested.

**⚠️ Carry-over notes for the deferred DeepBook entry (CRITICAL):**
1. **`bump_seq` is mandatory in the real entry.** authorize→finalize→bump are 3
   separate package calls. Omit `bump` → enclave re-signs nonce=0 whose hash is
   already consumed → permanent `EReplayed` deadlock for that policy (fail-closed
   but bricks it). The entry MUST orchestrate all three atomically.
2. **`intent_expiry_ms` is hash-bound but never asserted against `Clock`.** The
   guardian verdict TTL (≤5min) is the real freshness gate, making it effectively
   redundant. Either assert it in the entry or document it as advisory.
3. **`finalize` accepts any `Coin<TOut>`** — it does not verify the coin came from
   the real route. That binding is the deferred entry's responsibility (it calls
   `deepbook::pool::*` then passes the genuine output to `finalize`).

**Pre-publish schema-freeze (spec §2, architect finding A🔴):** struct field adds
are upgrade-incompatible. receipt/router were the LAST modules; all schemas
(`IntentPolicy`, `GuardianVerdict`, `IntentPreimage`, `SwapAuthorized`,
`IntentExecuted`) MUST be frozen before first testnet publish.

**Throughput note (architect finding B🟡):** guardian hot path `&mut` writes the
shared-registry consumed-set → global swap serialization ceiling. nonce already
makes each hash unique, so consumed-set is belt-and-suspenders; MVP accepts it.

---

## router_deepbook review chain — 2026-06-17

- **Security:** 0 exploitable issues. move-code-quality + sui-security-guard + sui-red-team all clean on router_deepbook.move; 5 money-path attack vectors (direction confusion, leftover redirect, fee-coin substitution, nonce/replay, expiry bypass) all DEFENDED.

- **INVARIANT to preserve under refactor:** `bump_seq` MUST stay LAST and guardian replay-consume MUST stay atomic within the swap tx. The whole tx is all-or-nothing; if a future refactor moved `bump_seq` before `finalize` or made `consume` non-atomic, nonce N could be permanently burned. The `// LAST` comment encodes this.

- **`max_slippage_bps` binding scope:** `max_slippage_bps` is bound into the signed `intent_hash` but has NO on-chain enforcement; on-chain slippage protection is solely `min_out` (router_swap.move `finalize`). The bps field is for off-chain/enclave accounting only. (Auditor will ask — documented here.)

- **Operational risk (out of scope for swap logic, raise before mainnet):** testnet guardian uses `rotation_delay_ms=0` and a single AdminCap → compromised admin key can instantly re-point the trust root and sign arbitrary PASS verdicts. Mainnet MUST use multisig AdminCap + non-zero `rotation_delay_ms`.

- **Rejected review finding (kept for traceability):** move-code-quality suggested `transfer::public_transfer(c,sender)` → method syntax `c.public_transfer(sender)`. REJECTED — router_swap.move:151 already uses the free-function form; conformance to existing codebase convention wins (CLAUDE Rule 11).

---

## Task 7 deploy IDs (testnet) — 2026-06-19

**Re-published (FRESH)** digest `FeKgNdcuZSCRDnVrhS8D3xZmD54v2egVtUXnxWmSgRxw`, status success. CLI 1.73.1.

> ⚠️ First publish (`0x3b2bec…`, digest `bduprVtC…`) is VOID: it was built from the pre-fix
> `register_enclave_demo` that RETURNED a key-only `Enclave` (no `store`) — a PTB cannot
> share/transfer it, so no enclave could be registered. Fixed (commit 4eb5710: share
> internally). Public-fn signature change is upgrade-incompatible → fresh re-publish. The
> abandoned pkg/cap/config under `0x3b2bec…` are dead (testnet gas only).

- `PACKAGE_ID`   = `0x127588109839c98b5a5a3af48ef40f80806d3af1e0d46f5d2dd8a0d6ffe3ce45`
- `ADMIN_CAP_ID` = `0x8bae5dc7ceb39ec6cdd5469865bcdc95ad1f1f8307da919317f30a3c51b5826e` (owned by sender)
- `UPGRADE_CAP`  = `0xf6790b5cdf13117c152c30e1018f87377fd2c34ae22b9391eb958cfc43c50752` (owned)
- `REGISTRY_ID`  = `0x0779aa2e1495b39f18d8be0d0fb1786df8bdabc6775215deb92c59d3056fa99f` (shared, initial_shared_version 908623101)
- SENDER = `0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c`

Registry post-bootstrap (trust root pinned): `approved_pubkey` = `IVL40Zt5...` (base64; = 0x42-seed
pk `2152f8d1...db12`), `approved_config_version=0`, `intent_scope=7`, `max_ttl_ms=300000`,
`rotation_delay_ms=0`, `paused=false`.

CLI `sui client object --json` field shape: `content.<field>` (NOT content.fields.<field>).

**⚠️ Post-publish unit-test gotcha:** `sui client publish` writes `Published.toml` (`[published.testnet]
published-at=...`). Once present, `sui move build/test` resolves the `intentbridge` named address to
the published id instead of `0x0`, so the 0x0-hardcoded unit-test vectors fail (9 router_swap_tests,
abort 200 / EIntentHashMismatch). To run the unit suite green (52/52) move `Published.toml` aside
first: `mv Published.toml /tmp/ && sui move test && mv /tmp/Published.toml .`. The e2e/real swap uses
the published address from CONFIG and is unaffected.

### ⚠️ MAINNET CHECKLIST (demo backdoor on-chain as of this publish)
- [ ] DELETE `enclave::register_enclave_demo` + `router_swap::debug_type_names` + their tests
      before mainnet — must be a FRESH mainnet publish, NOT `sui client upgrade`
      (upgrade can't remove a public fun).
- [ ] mainnet trust root via real `register_enclave` (Nitro attestation).
- [ ] AdminCap → Sui native multisig; `rotation_delay_ms` > 0.

### Setup IDs (Task 4 done; policy filled by Task 5)
- CAP_ID      = `0xaabd20a9767eee64ac322d5a328783caf02099d22f617d101d7323e8d6de0efd` (owned, Cap<GuardianWitness>)
- CONFIG_ID   = `0x33738f3636746fa65466e60e672dacf3ff3d768a95813b227f4a69ac60070b79` (shared, EnclaveConfig)
- ENCLAVE_ID  = `0x03cdb48063b00a227464088499fd7f57bf433a50472accc9777fe2fcf27d5f6b` (shared, Enclave<GuardianWitness>)
- ENCLAVE_PK  = `2152f8d19b791d24453242e15f2eab6cb7cffa7b6a5ed30097960e069881db12` (gen_all.mjs enclave_pk, seed 0x42)
- POLICY_ID / POLICY_CAP_ID = (pending Task 5)

### Task 5-7 real-chain validation — 2026-06-19
**Canonical type strings captured (devInspect debug_type_names on deployed pkg) — match config:**
- SUI:    `0000...0002::sui::SUI`
- DBUSDC: `f7152c05...e0d7::DBUSDC::DBUSDC`

**SDK gotchas (e2e/gen_all):**
- `SuiGrpcClient` needs explicit `baseUrl: https://fullnode.testnet.sui.io:443` (network alone → undefined URL).
- verdict `issued_ms/expiry_ms` MUST be real epoch-ms (guardian checks `now <= expiry_ms` vs Clock);
  gen_all TESTNET now uses Date.now() ± 120s (< max_ttl 300s).
- `amount_in` is hash-bound to `coin::value(coin_in)` → PTB splits exactly AMOUNT_IN off `tx.gas` (SUI base).
- DEEP fee via `coin::zero<DEEP>` (input-fee path; no DEEP holding).

**Monkey matrix (real testnet simulate):**
- happy-path: full guardian authorize_swap chain PASSES on real chain (trust-root pk, ed25519 sig,
  freshness/TTL, intent_hash binding, policy cap, nonce) — reaches the DeepBook call.
- expired → EIntentExpired ✓ | min-out → EIntentHashMismatch ✓ | tamper → EIntentHashMismatch ✓
- zero-deep → reaches DeepBook (abort 11, see below) ✓ | wrong-dir → gas-masked (defense redundantly
  proven by min-out/tamper hash binding) | replay → skipped (needs a real successful swap first).

**⚠️ BLOCKER for fully-executing swap — DeepBook version pin mismatch:**
- Our build links deepbook published-at `0x74cd5657...` (pinned rev c44689d2). Live testnet DeepBook
  (per @mysten/deepbook-v3 1.5.1 testnetPackageIds) = `0x22be4cade64bf2d02412c7e8d0e8beea2f78828b948118d46735315409371a3c`.
- Pool `0x1c19362c...` (type defined by `0xfb28c4...`) is governed by the newer version → calling the
  older 0x74cd5657 package hits `pool::load_inner` abort 11 (version gate / EPackageVersionDisabled).
- FIX (deferred decision): repin Move.toml deepbook+token to the rev whose testnet published-at =
  0x22be4cad, rebuild, re-publish intentbridge, retry. None of the locally-cached deepbookv3 revs
  map to 0x22be4cad. This is an external-dependency version detail; IntentBridge contract logic is
  fully proven on real chain up to the DEX boundary.

---

## Self-Deployed DeepBook Real Fill (Method B) — 2026-06-20

**Result: full IntentBridge swap with a REAL on-chain fill on testnet.** Breaks the Task-7
DeepBook version-pin blocker by self-deploying our own DeepBook + a whitelisted SUI/DEEP pool.

### Lineage diligence (why repin was impossible)
- Live testnet pool `0x1c19362c` type lineage = original-id `0x5da5bbf6`, published-at
  `0x22be4cad` (on-chain version 17). Our pinned `0xfb28c4`/`0x74cd5657`/v8 are a DIFFERENT
  lineage — types don't match. No public source maps to the live deployment → repin/override
  cannot work. (Verify lineage via dynamic-field valueType / type_origin_table, not just version.)

### Solution
Vendor DeepBook (`c44689d2`, CURRENT_VERSION=8) into `move/deepbook-vendor/`, publish OURSELVES,
create a **whitelisted** SUI/DEEP pool (`create_pool_admin(whitelisted=true)` → zero fee, no
DEEP-price oracle, sidesteps `EInvalidDeepPrice`), seed a resting bid, repin IntentBridge, fresh
publish, re-bootstrap trust root, real swap + monkey. Router Move code UNCHANGED.

### Captured ids (testnet, DEMO-ONLY — DELETE before mainnet)
- deepbookPkg = `0xa2afeb5a2658a02ce1c611be994424c41d70956d21e2dd78b53b9c160ebb440d`
- tokenPkg    = `0x5bebd68fff8042477c4f6d3be8f2eeea0d7251336660f65f36db4337a9a904c8` (DEEP type = `…904c8::deep::DEEP`)
- registry(deepbook) = `0xa215e6fe2fc65f7686f54d498d6e406a7cf726490c06b20b2ccd467855d16f5f`
- DeepbookAdminCap = `0x3793987e12f7572412f2fa0ca306e17d08ef7ce72de30cf37583bc5711a0ff70`
- deepCoin (10^16) = `0x2f49f558ea3ec0af81de5199e7a008daba578fa35fcd9dde02f3d4194d8eabd2`
- poolId (whitelisted SUI/DEEP) = `0xd85b4bf1bc8a72c99b6654ec9d10b380504e75c1646abc272d3b3768b30251c3`
  - params: tick=1000, lot=1e6, min_size=1e7; seed bid price_scaled=1e8 (P=100 DEEP/SUI), qty=1e9 (1 SUI)
- balanceManager = `0x5daf1079f357e313502a34c99b74450317f33b4a476060869099a4cd2208797a`
- intentbridgePkg = `0xb7b60859f62d81384b49bfc3a166c1907ad1798cf37cf3f100bff3c4164f07b7`
- ibAdminCap = `0x27f1da5af0de4183c9df4d8f399288db98001422cc6c5f313d5e1eff1f96bc26`
- ibRegistry(guardian) = `0x94048f131e0a7ba87124b76849485622b913d086c016509cff85693bbfdef307`
- guardianCap = `0xca19053b0baebb17498e7070f3a2bdeb18f09d970ce226879dc3b795012e3034`
- enclaveConfig = `0x012b933df3e5877a0c898585ab88e4764077bb9f8271d131b06349ff779ffe5c`
- enclave = `0x00019713b91725ba686a4bbbe6091198393339a06f25153c73b256bf913d98c8` (pk = 0x42-seed, config_version=0)
- policy = `0x68b39212ffa7fbbfec6cb939782411eda341cd50fa59333b142a5ca02625ec9d` / policyCap = `0x4ae356aa…29df`

All persisted to `scripts/deepbook-config.json` (single source of truth; e2e/setup/deploy scripts read it).

### Real swap
- digest `CEbD1nvNjCfPtLDUMgFT7RMpzAsv1z5cyQYwMWRePajq`: 0.1 SUI → **+10 DEEP** (non-zero fill).
- IntentExecuted amount_in=1e8 amount_out=1e7; policy.next_seq 0→1 (nonce consumed).
- Monkey (6, REAL aborts with named codes): expired→EIntentExpired | min-out/tamper→EIntentHashMismatch
  | wrong-dir→TypeMismatch | zero-deep→fills (whitelisted, DEEP optional) | replay→EIntentHashMismatch
  (nonce now 1; replayed verdict signed nonce 0 → router-recompute mismatch — nonce monotonicity is
  the primary replay defense, consumed-set is belt-and-suspenders).

### Gotchas (this task)
- `--with-unpublished-dependencies` BUNDLES token into deepbook's package (single id) → downstream
  intentbridge sees deepbook+token sharing one original-id → "cyclic dependency". FIX: publish token
  standalone FIRST, then deepbook (depends on published token) → distinct ids. (Leaf-first publish.)
- `@mysten/sui` 2.19 grpc results are wrapped: `res.Transaction.{digest,status,effects,objectTypes}`;
  simulate too (`res.Transaction.effects`, NOT `res.effects`). The old e2e read `res.effects` → every
  simulate returned effects=undefined → success=false, so Task-7 monkey `assertAborts` were trivially
  passing. Real fix surfaced genuine named aborts.
- grpc event shape: `e.eventType` + `e.json` (not `type`/`parsedJson`).
- Pool created via `create_pool` is SHARED internally → capture poolId from effects objectTypes map
  (or registry pools dynamic-field), not owned objects.
- amount_in MUST be ≥ pool min_size (1e7) and a lot_size (1e6) multiple, else SILENT 0-fill (not abort).
- Fresh re-publish needs the old `Published.toml [published.testnet]` removed first (else CLI refuses).
