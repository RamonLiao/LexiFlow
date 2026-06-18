# Task 7 — Testnet Real On-Chain Swap (Demo Trust Root)

> Date: 2026-06-18 · Status: design (pending user review)
> Supersedes the dry-run-only assumption in `e2e_testnet_swap.mjs`.

## Goal

Execute IntentBridge end-to-end on **Sui testnet** with a **real signed** happy-path
swap through real DeepBook liquidity, plus the 6-mode monkey matrix via simulation.
The guardian trust root is registered through a **demo-only** path (no real Nitro
enclave) so the deterministic `0x42` verdict key can be approved on-chain.

## Scope decisions (user-confirmed)

1. **Trust root = demo registration** (not a real Nautilus enclave). The off-chain
   verdict is signed by the fixed `seed 0x42` ed25519 key in `gen_all.mjs`. A new
   `Cap`-gated function in the vendored `enclave.move` builds an `Enclave<T>` object
   from a raw pubkey, skipping attestation. **DELETE BEFORE MAINNET.**
2. **Happy-path = real signed submit**; monkeys stay `simulateTransaction`.
3. **Signing = A2 (CLI-signed)** — private key never enters the node process.
4. **DEEP fee = `coin::zero<DEEP>()`** built in the PTB (input-fee path); wallet
   does not need to hold a DEEP coin.
5. **Pool = SUI/DBUSDC testnet**, direction base→quote (`swap_base_to_quote`).

## The blocker this resolves

`guardian::assert_valid_verdict` asserts `enclave.pk() == reg.approved_pubkey`.
`reg.approved_pubkey` is set from a real `Enclave<GuardianWitness>` object via
`bootstrap_enclave`. That object can only be minted by `enclave::register_enclave`,
which calls native `load_nitro_attestation` (real AWS cert-chain verification) —
the `0x42` key cannot produce a valid attestation. Even the dry-run happy-path
would abort. The demo registration path is the minimal unblock.

## Component 1 — `enclave.move` demo registration (Move, trust-root change)

Add ONE function to the vendored `sources/enclave.move`:

```move
// ⚠️⚠️⚠️ DEMO-ONLY — DELETE BEFORE MAINNET PUBLISH ⚠️⚠️⚠️
// Builds an Enclave<T> from a raw pubkey, bypassing Nitro attestation.
// Trust assumption collapses to "whoever holds Cap<T> chooses the key" —
// acceptable on testnet where the admin is the developer. On mainnet the
// real register_enclave (attestation-gated) is the only legitimate path.
public fun register_enclave_demo<T>(
    config: &EnclaveConfig<T>,
    pubkey: vector<u8>,
    cap: &Cap<T>,
    ctx: &mut TxContext,
): Enclave<T> { /* assert_is_valid_for_config(cap, config) FIRST, then mirror
                   register_enclave's object construction: pk = pubkey,
                   config_version = config.version, owner = ctx.sender() */ }
```

- **🔴 (architect) MUST call `assert_is_valid_for_config(cap, config)`** — the `cap`
  must be named (not `_cap`) and validated against `config.capability_id`, else ANY
  `Cap<T>` is accepted, a real (testnet-only) escalation vs the stated trust
  assumption. The private helper is reachable since the demo fn is in-module.
- `config_version` taken from `config.version` so it matches what `bootstrap_enclave`
  pins (`bootstrap` asserts `enclave.config_version() == config.version()`,
  guardian.move:179) AND what the verdict carries (`assert_valid_verdict` asserts
  `verdict.enclave_ver == reg.approved_config_version`, guardian.move:294). Fresh
  config (version 0) + `enclaveVer = 0` line up. **Load-bearing — document it.**
- No struct/schema change → upgrade-safe; pure additive function.
- Loud banner + entry in `move-notes.md` mainnet checklist.
- Returns the `Enclave<T>` (caller `transfer::share_object`s it, like upstream
  `register_enclave`). **Confirm upstream sharing convention before mirroring.**

### Test
One Move unit test: `register_enclave_demo` with a known pubkey → assert
`enclave.pk()` and `config_version()` match inputs. Reuses existing test scaffold.
`sui move test` must stay green (was 49/49).

## Component 2 — On-chain setup sequence (CLI / deploy steps)

Run once against testnet with the active wallet (`0x1509…bc4c`, ~22 SUI):

1. `sui move build` — confirm builds against current CLI + pinned DeepBook rev.
2. `sui client publish` — capture `PACKAGE_ID` + created object IDs from effects.
   - `guardian::init` auto-creates shared `GuardianRegistry` + transfers `AdminCap`
     to publisher. `enclave` has no `init` (config created explicitly).
3. **🔴 Mint the Cap via guardian, NOT `new_cap`** (architect, verified):
   `enclave::new_cap<T: drop>(_: T, ctx)` needs a `drop` witness of `T`, but
   `GuardianWitness` is constructible only inside guardian → call
   `guardian::new_guardian_cap(&AdminCap, ctx)` (guardian.move:162) → owned
   `Cap<GuardianWitness>`.
4. `enclave::create_enclave_config<GuardianWitness>(&cap, name, pcr0, pcr1, pcr2, ctx)`
   — takes Cap **by reference**, **returns nothing** (shares `EnclaveConfig`
   internally, version 0, dummy PCRs ok for demo). Capture config ID from effects.
5. `enclave::register_enclave_demo<GuardianWitness>(&config, 0x42_pubkey, &cap, ctx)`
   → PTB shares the returned `Enclave` → capture `ENCLAVE_ID`. (Note: divergence
   from upstream `register_enclave`, which shares internally; returning-and-
   PTB-shares is the deliberate, accepted convention for this `public fun`.)
   - `0x42_pubkey` = `gen_all.mjs` prints `enclave_pk` (run without `--testnet`).
   - Pass `config` and `cap` **by reference** so both survive for reuse.
6. **🔴 `guardian::bootstrap_enclave` takes 4 args** (architect, verified):
   `(&AdminCap, &mut GuardianRegistry, &Enclave<GuardianWitness>,
   &EnclaveConfig<GuardianWitness>)` — the `config` arg is REQUIRED (asserts
   `config_version == config.version()`). Pins `approved_pubkey = 0x42 pk`,
   `approved_config_version = 0`.
7. `policy::create(...)` transfers `IntentPolicy` + `PolicyCap` to sender
   (policy.move:97-109). Capture `POLICY_ID`, `POLICY_CAP_ID`.
   - **🟡 Recipient whitelist:** `assert_within` skips the whitelist when it is
     **empty** OR recipient is `@0x0` (policy.move:157). For a 0.001 SUI demo swap
     use an **empty whitelist** → no recipient constraint. Don't over-constrain.
8. Record all IDs into `e2e_testnet_swap.mjs` CONFIG + `gen_all.mjs` TESTNET.

These IDs are **deploy artifacts** — record them in `move-notes.md`, not committed
into source as the canonical truth (CONFIG fill is operational, not schema).

## Component 3 — `gen_all.mjs` TESTNET vector

Fill `TESTNET` to match the real pool + sender:

- `typeIn` = `0x2::sui::SUI` canonical `type_name::with_defining_ids` form.
- `typeOut` = DBUSDC canonical form.
- **Critical:** these strings must byte-match what the chain's
  `type_name::with_defining_ids<TIn/TOut>()` produces (the router re-derives the
  hash on-chain). The `gen_all.mjs` header already warns "verify by logging on-chain
  once." **Verification step required** (see Risks).
- `sender` = active address; `recipient` = whitelisted recipient (may = sender).
- `enclaveVer` = 0; `issuedMs`/`expiryMs` within `max_ttl` (300s); `nonce` +
  `intentExpiryMs` injected via env vars by the e2e script (already wired).

## Component 4 — `e2e_testnet_swap.mjs` real-submit path (A2)

- Keep all existing simulate-based modes unchanged.
- Add a `--submit` flag (or `happy-path` defaults to real submit) that, instead of
  `simulateTransaction`:
  1. `tx.build({ client })` → unsigned tx bytes (base64).
  2. `execFileSync('sui', ['keytool','sign','--address',SENDER,'--data',b64])` →
     parse signature from CLI output.
  3. `execFileSync('sui',['client','execute-signed-tx','--tx-bytes',b64,
     '--signatures',sig])` → parse digest + effects.
  - Private key never read by node. **Verify exact CLI flag names + output parsing
    on first run** (`sui keytool sign` / `execute-signed-tx` output shape).
- After a successful happy-path submit: re-read `policy.next_seq`, assert it
  incremented by 1; assert recipient `Coin<DBUSDC>` balance increased; assert
  `IntentExecuted` event present in effects.
- Execution order: **happy (real submit) first** so nonce 0 is consumed on-chain,
  **then replay monkey (simulate)** can exercise the consumed-set abort.

## Monkey matrix (unchanged behaviour, real on-chain objects, simulate)

expired · wrong-dir · min-out · replay · zero-deep · tamper — all
`simulateTransaction` against the real published objects + real pool state. Each
asserts the expected abort (or, for zero-deep, logs DeepBook's actual policy).

## Error handling

- All placeholder sentinels already guard startup (`checkPlaceholders`).
- CLI signing steps: non-zero exit → surface stderr, abort the run (fail loud).
- `next_seq` read failure → explicit error (already coded).
- TOCTOU on nonce (documented, fail-closed): if a concurrent tx bumps seq between
  read and submit, the on-chain re-derived hash mismatches → abort → re-run.

## Out of scope / deferred

- Real Nautilus enclave + attestation (separate infra task).
- OQ-B TTL numeric tuning (record observed round-trip; don't block).
- Mainnet multisig AdminCap + non-zero `rotation_delay_ms`.
- `quote_to_base` direction e2e (base→quote validates the path; quote→base is the
  asymmetric footgun, test later if time permits).

## Mainnet checklist (add to move-notes)

- [ ] DELETE `enclave::register_enclave_demo` + its test before mainnet publish.
      **🔴 Must be a FRESH mainnet publish, NOT a `sui client upgrade`** — Sui upgrade
      compatibility forbids removing a `public fun`, so an upgrade-delete fails. The
      testnet package and the mainnet package are separate first-publishes (mainnet
      uses the real attestation-gated `register_enclave`). Architect-verified.
- [ ] Register the real attestation-backed enclave via `register_enclave`.
- [ ] AdminCap → Sui native multisig; `rotation_delay_ms` > 0.

## Risks / verification gates (must confirm during execution)

1. **Type-name byte-match** (highest risk): on-chain `type_name::with_defining_ids`
   output for SUI/DBUSDC must equal `gen_all.mjs` `typeIn/typeOut`. Mismatch →
   silent hash mismatch → happy-path abort (`EIntentHashMismatch`). **Mitigation
   (architect-corrected):** capture the exact `with_defining_ids` string from the
   **deployed testnet package via on-chain dry-run** (`devInspect`/simulate returning
   `into_string` bytes), NOT a local-only Move `#[test]`. `with_defining_ids` embeds
   the *defining package address*; for DBUSDC that is the on-chain testnet package,
   which a locally-compiled test may resolve differently → false green. SUI side
   (`0x2::sui::SUI`) is low-risk (fixed framework address); DBUSDC `typeOut` is the
   real risk.
2. **`create_enclave_config` / `new_cap` / `policy` constructor signatures** —
   unverified; read source during planning, don't assume.
3. **Pool liquidity / direction** — confirm SUI/DBUSDC testnet pool has liquidity
   for a 0.001 SUI base→quote swap; adjust `AMOUNT_IN` if needed.
4. **CLI signing flag/output shapes** — `sui keytool sign` + `execute-signed-tx`
   argument names and stdout format; verify on first invocation.
5. **`coin::zero<DEEP>` resolution** — confirm no double-`0x` and DeepBook accepts
   zero DEEP on the input-fee path for this pool.
6. **DeepBook pinned rev `published-at`** — confirm the pinned rev corresponds to
   the package actually deployed on testnet (else type/address mismatch).

## Success criteria

- `sui move test` green after the demo fn add (≥ 49 + 1 new test).
- Package published to testnet; all setup objects created; IDs recorded.
- Happy-path: real tx executed, `IntentExecuted` emitted, recipient balance ↑,
  `policy.next_seq` 0 → 1, on real DeepBook liquidity.
- All 6 monkeys abort/behave as expected via simulate against real objects.
- move-notes updated with deploy IDs + mainnet-delete checklist.
