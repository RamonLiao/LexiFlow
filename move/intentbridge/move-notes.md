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

**Publish** digest `bduprVtCXy6nBEEg1smh7LNEA4c4wKCdrF53E6AKRfV`, status success. CLI 1.73.1.

- `PACKAGE_ID`   = `0x3b2bec2d06c0c20aad8055581cf6c215db0d3b5a555284ddc375261a4471712a`
- `ADMIN_CAP_ID` = `0x2117baf2281fcd5010322c9b7e64c830c2d20cd498306eff3e3dba110e705ce3` (owned by sender)
- `UPGRADE_CAP`  = `0x3e23268a0ca84250463f4c5488ac7c1767dd8276ba98df23a001fdefe706be03` (owned)
- `REGISTRY_ID`  = `0xb91fa924f1bd394b8c3de2830eb7b95a41a175ad71e4de90d2e0a6f6f652697d` (shared, initial_shared_version 908623097)
- SENDER = `0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c`

Registry post-publish (fail-closed verified): `approved_pubkey` empty, `approved_config_version=0`,
`intent_scope=7`, `max_ttl_ms=300000`, `rotation_delay_ms=0`, `paused=false`.

CLI `sui client object --json` field shape: `content.<field>` (NOT content.fields.<field>).

### ⚠️ MAINNET CHECKLIST (demo backdoor on-chain as of this publish)
- [ ] DELETE `enclave::register_enclave_demo` + `router_swap::debug_type_names` + their tests
      before mainnet — must be a FRESH mainnet publish, NOT `sui client upgrade`
      (upgrade can't remove a public fun).
- [ ] mainnet trust root via real `register_enclave` (Nitro attestation).
- [ ] AdminCap → Sui native multisig; `rotation_delay_ms` > 0.

### Setup IDs (filled by Task 4-5)
- CAP_ID      = (pending)
- CONFIG_ID   = (pending)
- ENCLAVE_ID  = (pending)
- ENCLAVE_PK  = (pending — gen_all.mjs enclave_pk, seed 0x42)
- POLICY_ID / POLICY_CAP_ID = (pending)
