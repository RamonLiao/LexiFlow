# Task 7 — Testnet Real On-Chain Swap Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deploy IntentBridge to Sui testnet and execute one real signed DeepBook swap end-to-end (happy-path), plus the 6-mode monkey matrix via simulation, using a demo-only trust-root registration.

**Architecture:** Add a `Cap`-gated `register_enclave_demo` to the vendored `enclave.move` so the fixed-seed (0x42) ed25519 key can be approved on-chain without Nitro attestation. Publish the package, wire up Registry/Enclave/Policy objects, capture exact on-chain type strings, then drive `swap_base_to_quote` with a real CLI-signed transaction. Monkeys stay read-only simulations.

**Tech Stack:** Move 2024.beta (Sui CLI), `@mysten/sui@2.19.0` (`SuiGrpcClient`, `Transaction`), `@mysten/deepbook-v3@1.5.1`, `@mysten/bcs` + `@noble/*` (gen_all.mjs). DeepBook V3 pinned rev `c44689d2a7732638f1c994e6ab2c473bd8138904`.

## Global Constraints

- **Trust root is DEMO-ONLY.** `register_enclave_demo` + `debug_type_names` are demo helpers. Both carry a `// ⚠️ DEMO-ONLY — DELETE BEFORE MAINNET (fresh publish, NOT upgrade)` banner. Sui upgrade compatibility forbids removing a `public fun` → mainnet is a separate fresh publish.
- **No struct/schema changes.** All schemas frozen pre-publish (spec §A🔴). Only additive `public fun`s allowed.
- **Private key never enters node** (A2). Real submit = `tx.build` → `sui keytool sign` → `sui client execute-signed-tx`. Setup PTBs use `sui client ptb` (CLI signs from keystore).
- **All coin type strings stored WITHOUT leading `0x`**, prefix added once at use (existing e2e convention).
- **`sui move test` must stay green** (baseline 49/49). Each Move task re-runs it.
- Active wallet: `0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c` (~22 SUI), env `testnet`.
- Pool: SUI/DBUSDC testnet `0x1c19362ca52b8ffd7a33cee805a67d40f31e6ba303753fd3a4cfdfacea7163a5`, direction base→quote.

---

## File Structure

- `move/intentbridge/sources/enclave.move` — MODIFY: add `register_enclave_demo`.
- `move/intentbridge/sources/router_swap.move` — MODIFY: add demo `debug_type_names` view.
- `move/intentbridge/tests/` — MODIFY: add tests for both demo fns.
- `move/intentbridge/scripts/gen_all.mjs` — MODIFY: fill `TESTNET` vector.
- `move/intentbridge/scripts/e2e_testnet_swap.mjs` — MODIFY: add A2 real-submit path; fill CONFIG.
- `move/intentbridge/move-notes.md` — MODIFY: deploy IDs + mainnet-delete checklist.
- `tasks/progress.md` — MODIFY: Task 7 status.

---

## Task 1: Move `register_enclave_demo` (trust-root demo fn)

**Files:**
- Modify: `move/intentbridge/sources/enclave.move` (add fn after `register_enclave`, ~line 106)
- Test: `move/intentbridge/sources/enclave.move` in-module `#[test]` (matches existing `test_serde` in-module pattern, line 228)

**Interfaces:**
- Produces: `public fun register_enclave_demo<T>(config: &EnclaveConfig<T>, pubkey: vector<u8>, cap: &Cap<T>, ctx: &mut TxContext): Enclave<T>`

- [ ] **Step 1: Write the failing tests** (in-module, after `test_serde`)

```move
#[test_only]
public struct DEMO_WITNESS has drop {}

#[test]
fun test_register_enclave_demo_sets_pk_and_version() {
    let mut ctx = tx_context::dummy();
    let cap = new_cap(DEMO_WITNESS {}, &mut ctx);
    // build a config inline (same module → private fields accessible)
    let config = EnclaveConfig<DEMO_WITNESS> {
        id: object::new(&mut ctx),
        name: b"demo".to_string(),
        pcrs: Pcrs(vector[], vector[], vector[]),
        capability_id: cap.id.to_inner(),
        version: 0,
    };
    let pk = vector[0x42, 0x43, 0x44];
    let enclave = register_enclave_demo(&config, pk, &cap, &mut ctx);
    assert!(*enclave.pk() == vector[0x42, 0x43, 0x44], 100);
    assert!(enclave.config_version() == 0, 101);
    // teardown
    destroy(enclave);
    let EnclaveConfig { id, .. } = config; id.delete();
    let Cap { id } = cap; id.delete();
}

#[test]
#[expected_failure(abort_code = EInvalidCap)]
fun test_register_enclave_demo_rejects_wrong_cap() {
    let mut ctx = tx_context::dummy();
    let cap = new_cap(DEMO_WITNESS {}, &mut ctx);
    let wrong_cap = new_cap(DEMO_WITNESS {}, &mut ctx); // different id
    let config = EnclaveConfig<DEMO_WITNESS> {
        id: object::new(&mut ctx),
        name: b"demo".to_string(),
        pcrs: Pcrs(vector[], vector[], vector[]),
        capability_id: cap.id.to_inner(),
        version: 0,
    };
    // wrong_cap.id != config.capability_id → must abort EInvalidCap
    let enclave = register_enclave_demo(&config, vector[0x42], &wrong_cap, &mut ctx);
    destroy(enclave); // unreachable
    abort 999
}
```

Why these tests: the happy test pins the two load-bearing outputs (pk verbatim, `config_version` from config). The wrong-cap test encodes the 🔴 architect fix — the Cap gate must reject a non-matching Cap, else any `Cap<T>` is accepted.

- [ ] **Step 2: Run tests, verify they fail**

Run: `cd move/intentbridge && sui move test register_enclave_demo`
Expected: FAIL — `register_enclave_demo` unresolved.

- [ ] **Step 3: Implement the demo fn** (insert after line 106, before `verify_signature`)

```move
/// ⚠️⚠️⚠️ DEMO-ONLY — DELETE BEFORE MAINNET (fresh publish, NOT upgrade) ⚠️⚠️⚠️
/// Builds an `Enclave<T>` from a chosen pubkey, bypassing Nitro attestation, so a
/// known-key off-chain signer can be approved as the guardian trust root on
/// testnet. `Cap`-gated to match `register_enclave`'s trust assumption (whoever
/// holds the valid Cap chooses the key); strictly WEAKER than `register_enclave`
/// (no attestation proves the key ran the approved code). Diverges from
/// `register_enclave` by RETURNING the Enclave (caller shares it) rather than
/// sharing internally. Sui upgrade compatibility forbids removing a public fun, so
/// removal MUST be a fresh mainnet publish.
public fun register_enclave_demo<T>(
    config: &EnclaveConfig<T>,
    pubkey: vector<u8>,
    cap: &Cap<T>,
    ctx: &mut TxContext,
): Enclave<T> {
    cap.assert_is_valid_for_config(config);
    Enclave<T> {
        id: object::new(ctx),
        pk: pubkey,
        config_version: config.version,
        owner: ctx.sender(),
    }
}
```

- [ ] **Step 4: Run tests, verify pass + full suite green**

Run: `sui move test`
Expected: PASS, ≥ 51 tests (49 baseline + 2 new), 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add move/intentbridge/sources/enclave.move
git commit -m "feat(enclave): add DEMO-ONLY register_enclave_demo (testnet trust root)"
```

---

## Task 2: Move `debug_type_names` view (exact on-chain type strings)

**Files:**
- Modify: `move/intentbridge/sources/router_swap.move` (add view fn)
- Test: `move/intentbridge/tests/router_swap_tests.move` (assert returns the unit-test type strings)

**Interfaces:**
- Produces: `public fun debug_type_names<TIn, TOut>(): (vector<u8>, vector<u8>)` — returns `(type_in_bytes, type_out_bytes)` exactly as `compute_intent_hash` derives them, for off-chain capture via devInspect.

**Why a fn, not a local test:** `compute_intent_hash` uses `type_name::with_defining_ids<T>().into_string()` (router_swap.move:69-70). For DBUSDC the defining package address is the on-chain testnet package; a local-only test may resolve it differently → false green. devInspect of this fn against the *deployed* package returns the true bytes (architect 🟡).

- [ ] **Step 1: Write the failing test**

```move
#[test]
fun test_debug_type_names_matches_compute() {
    let (tin, tout) = intentbridge::router_swap::debug_type_names<TIN, TOUT>();
    // TIN/TOUT are the existing test witness types in this file.
    assert!(tin == b"0000000000000000000000000000000000000000000000000000000000000000::router_swap_tests::TIN", 200);
    assert!(tout == b"0000000000000000000000000000000000000000000000000000000000000000::router_swap_tests::TOUT", 201);
}
```

Why: locks that `debug_type_names` produces byte-identical output to the hash preimage's type fields (same `with_defining_ids` path), so the devInspect capture in Task 5 is trustworthy.

- [ ] **Step 2: Run, verify fail**

Run: `cd move/intentbridge && sui move test debug_type_names`
Expected: FAIL — fn unresolved.

- [ ] **Step 3: Implement** (add near `compute_intent_hash` in router_swap.move; reuse its exact derivation)

```move
/// ⚠️ DEMO-ONLY — DELETE BEFORE MAINNET. Returns the type-name bytes exactly as
/// compute_intent_hash derives them, so off-chain tooling can capture the canonical
/// strings of the deployed package via devInspect (no false-green from local builds).
public fun debug_type_names<TIn, TOut>(): (vector<u8>, vector<u8>) {
    (
        std::type_name::with_defining_ids<TIn>().into_string().into_bytes(),
        std::type_name::with_defining_ids<TOut>().into_string().into_bytes(),
    )
}
```

(Confirm the exact `type_name` call form against router_swap.move:69-70 and match it verbatim — if it uses an alias/`use`, mirror that.)

- [ ] **Step 4: Run, verify pass + suite green**

Run: `sui move test`
Expected: PASS, ≥ 52 tests, 0 warnings.

- [ ] **Step 5: Commit**

```bash
git add move/intentbridge/sources/router_swap.move move/intentbridge/tests/router_swap_tests.move
git commit -m "feat(router_swap): add DEMO-ONLY debug_type_names view for on-chain type capture"
```

---

## Task 3: Build + publish to testnet

**Files:** none (operational). Captures runtime IDs into a scratch notes block.

- [ ] **Step 1: Build against current toolchain + pinned DeepBook rev**

Run: `cd move/intentbridge && sui move build`
Expected: `BUILD SUCCESSFUL`, 0 errors. If `token` dep is a DeepBook transitive, build resolves it automatically (deploy-time open item — confirm here).

- [ ] **Step 2: Publish**

Run: `sui client publish --gas-budget 500000000 --json`
Expected: JSON effects with `status: success`.

- [ ] **Step 3: Capture IDs from publish effects**

From the JSON `objectChanges`:
- `PACKAGE_ID` = the `published` entry's `packageId`.
- `ADMIN_CAP_ID` = created object of type `…::guardian::AdminCap` (owned by sender).
- `REGISTRY_ID` = created **shared** object of type `…::guardian::GuardianRegistry`.

Record into a temporary block at the bottom of `move-notes.md` under `## Task 7 deploy IDs (testnet)`.

- [ ] **Step 4: Verify the registry exists and is unapproved**

Run: `sui client object <REGISTRY_ID> --json` and confirm `approved_pubkey` is empty (fail-closed default).
Expected: `approved_pubkey: []`.

- [ ] **Step 5: Commit the notes stub**

```bash
git add move/intentbridge/move-notes.md
git commit -m "chore(notes): record Task 7 testnet publish IDs"
```

---

## Task 4: On-chain trust-root setup (Cap → Config → Enclave → bootstrap)

**Files:** none (operational). Appends IDs to the move-notes deploy block.

**Interfaces consumed:** verified signatures —
`guardian::new_guardian_cap(_: &AdminCap, ctx): Cap<GuardianWitness>`;
`enclave::create_enclave_config<T: drop>(cap: &Cap<T>, name, pcr0, pcr1, pcr2, ctx)` (shares config, returns nothing);
`enclave::register_enclave_demo<T>(config: &EnclaveConfig<T>, pubkey, cap: &Cap<T>, ctx): Enclave<T>`;
`guardian::bootstrap_enclave(_: &AdminCap, reg: &mut GuardianRegistry, enclave: &Enclave<GuardianWitness>, config: &EnclaveConfig<GuardianWitness>)`.

- [ ] **Step 1: Get the 0x42 pubkey**

Run: `cd move/intentbridge && node scripts/gen_all.mjs | grep enclave_pk`
Expected: `enclave_pk = x"<64 hex>"`. Record the hex (strip `x"`/`"`) as `ENCLAVE_PK_HEX`.

- [ ] **Step 2: Mint the guardian Cap**

Run (`sui client ptb`, signs from keystore):
```bash
sui client ptb \
  --move-call <PACKAGE_ID>::guardian::new_guardian_cap @<ADMIN_CAP_ID> \
  --assign cap \
  --transfer-objects "[cap]" @<SENDER> \
  --gas-budget 100000000 --json
```
Capture `CAP_ID` = created `…::enclave::Cap<…::guardian::GuardianWitness>` (owned).
(If `new_guardian_cap` returns the Cap by value, `--transfer-objects` to self materializes it as an owned object.)

- [ ] **Step 2 GATE:** `GuardianWitness` is module-private — the Cap **must** come from `new_guardian_cap`, never `enclave::new_cap` (verified, architect 🔴).

- [ ] **Step 3: Create the EnclaveConfig (dummy PCRs, version 0)**

```bash
sui client ptb \
  --move-call <PACKAGE_ID>::enclave::create_enclave_config "<…::guardian::GuardianWitness>" \
    @<CAP_ID> '"demo-enclave"' "vector[]" "vector[]" "vector[]" \
  --gas-budget 100000000 --json
```
Capture `CONFIG_ID` = created **shared** `…::enclave::EnclaveConfig<…::GuardianWitness>`.
(Confirm the type-argument syntax for the witness `T` in `sui client ptb`; `create_enclave_config` takes `cap` by ref and shares the config — no return to transfer.)

- [ ] **Step 4: Register the demo enclave with the 0x42 pk → share it**

```bash
sui client ptb \
  --move-call <PACKAGE_ID>::enclave::register_enclave_demo "<…::GuardianWitness>" \
    @<CONFIG_ID> "vector[<0x42 bytes, comma-sep>]" @<CAP_ID> \
  --assign enc \
  --move-call 0x2::transfer::public_share_object "<…::enclave::Enclave<…::GuardianWitness>>" enc \
  --gas-budget 100000000 --json
```
Capture `ENCLAVE_ID` = the now-shared `Enclave<GuardianWitness>`.
Note: pass `ENCLAVE_PK_HEX` as a `vector[u8,…]`. `Enclave` has only `key` (no `store`) → `public_share_object` is valid; if the CLI rejects sharing a `key`-only type from a variable, fall back to a tiny published entry wrapper — but `register_enclave` itself shares internally, so `public_share_object` on a freshly-created object owned by the tx should work. **Verify on first run.**

- [ ] **Step 5: Bootstrap — pin the approved pubkey + version**

```bash
sui client ptb \
  --move-call <PACKAGE_ID>::guardian::bootstrap_enclave \
    @<ADMIN_CAP_ID> @<REGISTRY_ID> @<ENCLAVE_ID> @<CONFIG_ID> \
  --gas-budget 100000000 --json
```
Expected: `status: success`, `EnclaveActivated`/bootstrap event emitted.

- [ ] **Step 6 GATE: verify the trust root is pinned correctly**

Run: `sui client object <REGISTRY_ID> --json`
Expected: `approved_pubkey` == `ENCLAVE_PK_HEX` (as a byte array), `approved_config_version` == `0`.
This is the load-bearing chain: `enclave.config_version(0)` == `config.version(0)` == `verdict.enclave_ver(0)`.

- [ ] **Step 7: Append IDs to move-notes deploy block + commit**

```bash
git add move/intentbridge/move-notes.md
git commit -m "chore(notes): record Task 7 enclave/registry setup IDs"
```

---

## Task 5: Create policy, capture exact type strings, fill configs

**Files:**
- Modify: `move/intentbridge/scripts/gen_all.mjs` (TESTNET vector)
- Modify: `move/intentbridge/scripts/e2e_testnet_swap.mjs` (CONFIG IDs)
- Modify: `move/intentbridge/move-notes.md` (POLICY IDs)

**Interfaces consumed:** `policy::create(...)` transfers `IntentPolicy` + `PolicyCap` to sender (policy.move:97-109). Confirm exact param list (caps: per-tx, per-day, whitelist vector, expiry) by reading `policy.move` before calling.

- [ ] **Step 1: Create an IntentPolicy with EMPTY whitelist** (no recipient constraint — architect 🟡; `assert_within` skips whitelist when empty, policy.move:157)

```bash
sui client ptb \
  --move-call <PACKAGE_ID>::policy::create \
    <args: max_per_tx=1000000000, max_per_day=1000000000, whitelist=vector[], expiry_ms=<far future>, …> \
  --gas-budget 100000000 --json
```
(Fill `<args>` from the real `policy::create` signature read in this task.)
Capture `POLICY_ID` (owned `IntentPolicy`), `POLICY_CAP_ID` (owned `PolicyCap`).
Verify `next_seq == 0`: `sui client object <POLICY_ID> --json` → `next_seq: "0"`.

- [ ] **Step 2: Capture the exact canonical type strings via devInspect**

Create `scripts/capture_types.mjs` (throwaway): devInspect a `moveCall` to
`<PACKAGE_ID>::router_swap::debug_type_names` with `typeArguments = ['0x2::sui::SUI', '0x<DBUSDC>::DBUSDC::DBUSDC']`, decode the two returned `vector<u8>` to UTF-8.

```js
import { SuiGrpcClient } from '@mysten/sui/grpc';
import { Transaction } from '@mysten/sui/transactions';
const client = new SuiGrpcClient({ network: 'testnet' });
const tx = new Transaction();
tx.moveCall({
  target: '<PACKAGE_ID>::router_swap::debug_type_names',
  typeArguments: ['0x2::sui::SUI',
    '0xf7152c05930480cd740d7311b5b8b45c6f488e3a53a11c3f74a6fac36a52e0d7::DBUSDC::DBUSDC'],
});
const r = await client.devInspectTransactionBlock
  ? await client.devInspectTransactionBlock({ transactionBlock: tx, sender: '<SENDER>' })
  : await client.simulateTransaction({ transaction: tx, include: { effects: true } });
// decode returnValues[0] and [1] (Move vector<u8>) → Buffer → utf8
console.log(JSON.stringify(r, null, 2));
```
Run: `node scripts/capture_types.mjs`
Expected: two strings. **These are the source of truth** — they MUST be pasted verbatim (without leading `0x`) into both gen_all.mjs and e2e CONFIG. If the SUI string is `0000…0002::sui::SUI` and DBUSDC matches the config, low risk; if DBUSDC differs, use the captured value.
(Confirm the correct devInspect method name for `SuiGrpcClient@2.19.0` on first run; delete `capture_types.mjs` after.)

- [ ] **Step 3: Fill `gen_all.mjs` TESTNET vector**

Set: `typeIn`/`typeOut` = captured strings (no `0x`); `sender` = `<SENDER>`; `recipient` = `<SENDER>` (empty whitelist ⇒ unconstrained); `amountIn = 1_000_000n` (0.001 SUI); `minOut = 0n`; `issuedMs`/`expiryMs` within 300s window; `enclaveVer = 0n`. Leave `nonce`/`intentExpiryMs` to env override (already wired).

- [ ] **Step 4: Fill `e2e_testnet_swap.mjs` CONFIG**

Set `PACKAGE_ID, REGISTRY_ID, ENCLAVE_ID, POLICY_ID, POLICY_CAP_ID, SENDER, RECIPIENT, COIN_IN_OBJECT_ID` (a SUI coin object held by sender — pick one ≥ AMOUNT_IN via `sui client gas`), and `BASE_TYPE/QUOTE_TYPE` = captured strings. `DEEP_COIN_OBJECT_ID` will be unused (zero-DEEP path) — set it to any owned coin id to pass the sentinel, or relax the sentinel for it.

- [ ] **Step 5: Sanity dry-run still aborts cleanly (no real submit yet)**

Run: `node scripts/e2e_testnet_swap.mjs --mode expired`
Expected: `✓ [expired] Correctly aborted: …intent expired…` — proves config wiring + verdict generation + on-chain objects resolve.

- [ ] **Step 6: Commit**

```bash
git add move/intentbridge/scripts/gen_all.mjs move/intentbridge/scripts/e2e_testnet_swap.mjs move/intentbridge/move-notes.md
git commit -m "chore(scripts): wire Task 7 testnet config (pool types, deploy IDs, policy)"
```

---

## Task 6: A2 real-submit path + happy-path real swap

**Files:**
- Modify: `move/intentbridge/scripts/e2e_testnet_swap.mjs` (add CLI-signed submit; make happy-path real)

**Interfaces consumed:** `buildSwapPtb` (existing), `readNextSeq` (existing), `generateVerdict` (existing).
**Produces:** `async function submitSigned(client, tx)` → `{ digest, effects, events, success }`.

- [ ] **Step 1: Add the zero-DEEP coin to the happy-path PTB**

In `buildSwapPtb`, replace the `deepCoin = tx.object(deepCoinObjectId)` input with an in-PTB zero coin (matches the zero-deep monkey approach):
```js
const deepCoin = tx.moveCall({
  target: '0x0000000000000000000000000000000000000000000000000000000000000002::coin::zero',
  typeArguments: [`0x${CONFIG.DEEP_TYPE}`],
});
```
(Apply only to the happy-path; leave other modes as-is.)

- [ ] **Step 2: Add `submitSigned` (A2 — key never in node)**

```js
import { execFileSync } from 'node:child_process'; // already imported
async function submitSigned(client, tx) {
  const bytes = await tx.build({ client });               // Uint8Array
  const b64 = Buffer.from(bytes).toString('base64');
  // sui keytool sign --address <SENDER> --data <b64-tx-bytes> --json
  const signOut = JSON.parse(execFileSync('sui',
    ['keytool', 'sign', '--address', CONFIG.SENDER, '--data', b64, '--json'],
    { encoding: 'utf8' }));
  const sig = signOut.suiSignature ?? signOut.signature; // verify key name on first run
  // sui client execute-signed-tx --tx-bytes <b64> --signatures <sig> --json
  const execOut = JSON.parse(execFileSync('sui',
    ['client', 'execute-signed-tx', '--tx-bytes', b64, '--signatures', sig, '--json'],
    { encoding: 'utf8' }));
  const status = execOut.effects?.status?.status;
  return { digest: execOut.digest, effects: execOut.effects, events: execOut.events ?? [],
           success: status === 'success' };
}
```
(`sui keytool sign` JSON key for the signature and `execute-signed-tx` output shape are the one genuine runtime unknown — verify field names on the first invocation and adjust the two `??` fallbacks.)

- [ ] **Step 3: Make happy-path submit for real + verify on-chain effects**

Rewrite `runHappyPath` tail to use `submitSigned` instead of `simulate`, then:
```js
const r = await submitSigned(client, tx);
assertSuccess(r, 'happy-path');
assertEventEmitted(r, 'happy-path');             // IntentExecuted present
const after = await readNextSeq(client);
if (after !== nonce + 1n) { console.error(`✗ next_seq ${nonce}→${after}, expected ${nonce+1n}`); process.exit(1); }
console.log(`✓ [happy-path] next_seq ${nonce}→${after}; recipient received Coin<DBUSDC> (see balanceChanges)`);
```
Guard it behind the default mode (happy-path) so monkeys stay simulate-only.

- [ ] **Step 4: Run the real happy-path swap**

Run: `node scripts/e2e_testnet_swap.mjs --mode happy-path`
Expected: `✓ [happy-path] Transaction succeeded`, `✓ … IntentExecuted emitted: amount_in=1000000, amount_out=<>`, `✓ … next_seq 0→1`.
Gate: if it aborts with hash mismatch → the captured type strings (Task 5 Step 2) are wrong; re-capture. If DeepBook aborts on zero DEEP → the pool requires DEEP fees; fall back to a real small `DEEP_COIN_OBJECT_ID` (acquire DEEP first).

- [ ] **Step 5: Commit**

```bash
git add move/intentbridge/scripts/e2e_testnet_swap.mjs
git commit -m "feat(e2e): A2 CLI-signed real happy-path swap (zero-DEEP, on-chain verify)"
```

---

## Task 7: Monkey matrix (6 modes, simulate) against real objects

**Files:** none (runs the existing modes; happy-path already consumed nonce 0).

- [ ] **Step 1: Run each monkey, record outcome**

```bash
for m in expired wrong-dir min-out replay zero-deep tamper; do
  echo "=== $m ==="; node scripts/e2e_testnet_swap.mjs --mode $m || true
done
```
Expected per mode:
- `expired` → abort, "intent expired".
- `wrong-dir` → abort (type/hash mismatch).
- `min-out` → abort (hash mismatch from unsigned min_out).
- `replay` → abort (nonce 0 now consumed on-chain by Task 6 → `EReplayed`/hash already used). This mode is meaningful ONLY after the real happy-path; confirm it no longer "skips".
- `zero-deep` → logs DeepBook's actual policy (success or abort).
- `tamper` → abort (recipient hash mismatch).

- [ ] **Step 2 GATE:** every mode behaves as listed. Any deviation → investigate before claiming done (fail loud; do not rationalize a wrong abort code).

- [ ] **Step 3: No commit** (no file changes). Record the matrix outcome in move-notes in Task 8.

---

## Task 8: Document results + mainnet checklist

**Files:**
- Modify: `move/intentbridge/move-notes.md`
- Modify: `tasks/progress.md`

- [ ] **Step 1: Write the Task 7 result block in move-notes**

Include: PACKAGE_ID + all object IDs, the captured canonical type strings, happy-path tx digest + amount_out + next_seq 0→1, the 6-monkey outcome matrix, observed enclave/TTL timing (OQ-B data point), and the **mainnet checklist**:
- [ ] DELETE `register_enclave_demo` + `debug_type_names` + their tests — FRESH mainnet publish, NOT upgrade (upgrade can't remove a public fn).
- [ ] mainnet trust root via real `register_enclave` (attestation).
- [ ] AdminCap → Sui native multisig; `rotation_delay_ms` > 0.

- [ ] **Step 2: Update `tasks/progress.md`** — mark Task 7 done, note the demo-trust-root caveat, deferred real-Nautilus item.

- [ ] **Step 3: Commit**

```bash
git add move/intentbridge/move-notes.md tasks/progress.md
git commit -m "docs(notes): Task 7 testnet results + mainnet-delete checklist"
```
(Note: `tasks/` is gitignored — if so, only `move-notes.md` commits; progress stays local.)

---

## Self-Review notes

- **Spec coverage:** Component 1 → Task 1; type-name gate → Task 2 + Task 5 Step 2; Component 2 setup → Tasks 3-5; Component 3 gen_all → Task 5; Component 4 A2 submit → Task 6; monkeys → Task 7; mainnet checklist + notes → Task 8. All covered.
- **Genuine runtime unknowns (not placeholders):** exact `sui keytool sign`/`execute-signed-tx` JSON field names (Task 6 Step 2); `sui client ptb` witness type-arg syntax (Task 4); `policy::create` exact params (Task 5 Step 1, read source); devInspect method name on `SuiGrpcClient@2.19.0` (Task 5 Step 2); whether DeepBook accepts zero DEEP for this pool (Task 6 Step 4 fallback). Each has an explicit verify-and-adjust instruction at its step.
- **Irreversible gate:** Task 3 publish is the point of no return — once published, schemas are frozen and the demo fn is on-chain (deletable only via fresh mainnet publish).
```
