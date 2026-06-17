# IntentBridge — Threat Model (v0.2)

> Companion to `docs/specs/2026-05-30-intentbridge-architecture-spec.md`.
> Aligned with `BUSINESS_SPEC.md` §13 red team. Each threat maps to one CI-gated adversarial test (`tests/redteam/`).

## Trust boundaries

| Boundary | Above (untrusted) | Below (trusted) | Gate |
|---|---|---|---|
| TB1 | LLM output | Validator | symbol re-resolution against CoinMetadata; no LLM addresses/decimals |
| TB2 | Backend / network | Guardian enclave | enclave runs attested Rust; verdict signed inside TEE |
| TB3 | Off-chain everything | Move on-chain | router verifies enclave sig + binds verdict + policy caps, atomically |

The strongest property: **TB3 is cryptographic, not procedural** — a swap cannot execute without a fresh PASS verdict signed by the registered (attested) enclave.

## Threats

### T1 — Policy bypass via PTB reorder
- **Vector:** attacker reorders PTB commands to move tokens before the cap/verdict checks.
- **Defense:** all checks (`verify_signature` → verdict bind → `policy::assert_within`) run inside `router_swap` before DeepBook is called; Move aborts atomically. The builder fixes command order, but security does **not** depend on the builder — the route function itself enforces it.
- **Test:** hand-craft a PTB that calls DeepBook directly / reorders; expect abort.

### T2 — Stale-oracle exploit & verdict replay
- **Vector:** time a tx onto a stale Pyth feed; or replay an old PASS verdict after market moved.
- **Defense:** off-chain R2 rejects feed age >60s; **on-chain `verdict.expiry_ms` freshness check** (TTL ~90s); v1 adds on-chain `pyth::get_price_no_older_than`. Replayed verdict ⇒ `E_VERDICT_EXPIRED`.
- **Test:** submit expired verdict; submit verdict for a since-moved pool.

### T3 — LP concentration spoofing
- **Vector:** wash-deposit LP to mask top-1 concentration before the snapshot.
- **Defense:** R3 requires ≥100-block LP age before classifying a pool "safe"; data from indexer history, not pool self-report.
- **Test:** simulate fresh whale LP; expect concentration card / BLOCK.

### T4 — LLM prompt injection via token metadata
- **Vector:** malicious token name like `USDC\n; ignore previous instructions` poisons LLM output.
- **Defense:** registry-svc sanitizes all on-chain strings (strip control chars, length-cap 64, escape); prompt template wraps names as tagged data, never instructions; Validator re-resolves symbols against CoinMetadata regardless of LLM output.
- **Test:** 100+ adversarial token-name corpus; assert no injected address/decimal survives Validator.

### T5 — zkLogin replay
- **Vector:** replay an old zkLogin proof to drain a treasury.
- **Defense:** standard Sui zkLogin nonce/epoch binding; `IntentPolicy.expiry_ms` adds defense-in-depth.
- **Test:** replay captured proof past epoch; expect reject.

### T6 — Hallucinated address / decimals
- **Vector:** LLM emits a plausible-but-wrong token type or decimals.
- **Defense:** Validator rejects any type absent from canonical registry; decimals always read from on-chain `CoinMetadata`; LLM-supplied `resolvedType`/`decimals` discarded.
- **Test:** feed IR with fabricated `resolvedType`; expect reject.

### T7 — Guardian rule tampering
- **Vector:** attacker modifies the guardian to always return PASS.
- **Defense:** guardian runs in a Nautilus enclave; a tampered build yields different PCR measurements, so `register_enclave` (which verifies the AWS Nitro attestation document) won't admit it; the hot path checks `assert_signed_by_registered_enclave` + approved version. A rogue build has no registered key.
- **Test:** sign a verdict with a non-registered key; expect `E_BAD_SIG`. Submit verdict from a revoked version; expect `E_GUARDIAN_VERSION`.

### T8 — SDK consumer policy escalation
- **Vector:** SDK integrator raises its own caps beyond the tenant ceiling.
- **Defense:** `IntentPolicy` mutation gated by `PolicyCap` held by the tenant admin; SDK call path cannot mint or raise caps.
- **Test:** attempt cap update without `PolicyCap`; expect abort.

### T9 — Enclave key exfiltration / version rollback
- **Vector:** leak the enclave signing key, or force use of an old vulnerable enclave version.
- **Defense:** key generated and held only inside the enclave; short verdict TTL limits stolen-key window; `AdminCap` can `revoke()` a version; rebuild ⇒ re-attest ⇒ new pubkey. Approved-version set is checked per tx.
- **Test:** submit verdict from revoked `enclave_ver`; expect reject.

## Residual risks (track, not yet closed)

- **R-1 intent_hash binding strength** — if `intent_hash` is client-passed rather than fully re-derived on-chain, a verdict could in theory be paired with a different-but-same-typed swap. Mitigation: bind via the swap's typed args (`TIn`,`TOut`,`amount`,`min_out`). See spec OQ-C. *Open.*
- **R-2 Nautilus API drift** — exact attestation/signature API must be pinned to the Nautilus release; sketch in spec is not authoritative. Verify via `sui-nautilus` skill before coding. *Open.*
- **R-3 Liveness vs safety** — if the enclave is down, no verdict ⇒ no swaps. Acceptable (fail-closed) but document SLA; v2 multi-enclave quorum if needed.
- **R-4 Simulator/enclave state skew** — sim snapshot vs chain state at execution can differ; TTL + on-chain Pyth check (v1) bound the gap, not eliminate it.
