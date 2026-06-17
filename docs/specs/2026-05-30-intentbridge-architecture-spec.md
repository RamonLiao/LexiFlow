# IntentBridge — System Architecture Specification

> Version: **0.2** · Date: 2026-05-30 · Source: `BUSINESS_SPEC.md` + 2026-05-30 design session
> Supersedes: `2026-05-28-intentbridge-architecture-spec.md` (v0.1)
> Target: Sui testnet v1.72.2 (Protocol 124) → mainnet (Protocol 123)
> Scope: full **MVP + v1 + v2**; cutlines in §19.

---

## 0. Document Conventions

- **[推測]** — design choice inferred, not pinned by business spec; flag for reviewer.
- **[OQ-n]** — open question, see §20.
- All Move code targets **Move 2024 Edition**.
- TS SDK names use post-rename forms: `@mysten/sui`, `Transaction` (not `TransactionBlock`).
- Code blocks are **illustrative signatures**, not final implementations.

### 0.1 Decisions locked in v0.2 (vs v0.1 open questions)

| # | Decision | Rationale |
|---|---|---|
| Scope | Full v1+v2 architected, MVP is the build target | Demo needs full Sui-stack story; modules designed once to avoid rewrite |
| Guardian runtime | **Rust, inside an AWS Nitro Enclave via Nautilus** — in MVP, not deferred | Verifiable off-chain compute is a core Sui-stack differentiator and a prize signal; turns guardian from advisory → cryptographically enforced |
| `IntentPolicy` model | **Owned per-principal** (retail user / B2B treasury); shared variant only for multi-signer treasuries | Owned objects = parallel exec, no consensus, cheaper; shared only where concurrent mutation of one counter is genuinely required |
| LLM provider | **Hosted, behind `LLMProvider` interface** (Claude default); local Llama 3.1 is a v2 swap | Ship speed now, no lock-in; interface contract documented |
| Token registry | On-chain `CoinMetadata` as source of truth + off-chain TTL cache | Avoids governance overhead; LLM never sees raw chain strings |
| Cap unit (MVP) | Per-coin `u64` base units | Deterministic, no oracle in the cap path; USD-cap is v1 (Pyth) |

---

## 1. Executive Summary — Three-Layer Trust Architecture

The defining property of IntentBridge is that **no layer trusts the layer above it**, and the boundary between "advice" and "enforcement" is cryptographic, not procedural.

```
┌──────────────────────────────────────────────────────────────────┐
│  LAYER 1 — UNTRUSTED (LLM)                                         │
│  natural language ──► LLMProvider ──► Intent IR (typed JSON)       │
│  output is DATA, never executed directly                          │
└──────────────────────────────────┬─────────────────────────────────┘
                                    │ IR crosses the validation gate
┌──────────────────────────────────▼─────────────────────────────────┐
│  LAYER 2 — ATTESTED DETERMINISTIC (Nautilus TEE)                   │
│  Validator ─► PTB Builder ─► Simulator                             │
│      │                                                             │
│      └──► Guardian Enclave (Rust, AWS Nitro)                       │
│           • runs 4 deterministic risk checks                       │
│           • emits GuardianVerdict{intent_hash, PASS/BLOCK, expiry} │
│           • SIGNS verdict with enclave key                         │
│  reproducible build ⇒ known PCRs ⇒ on-chain-verifiable identity   │
└──────────────────────────────────┬─────────────────────────────────┘
                                    │ signed verdict + zkLogin sig
┌──────────────────────────────────▼─────────────────────────────────┐
│  LAYER 3 — ON-CHAIN ENFORCEMENT (Move)                            │
│  enclave::verify_signature(registry, verdict)  ◄── Nautilus       │
│  assert verdict.intent_hash == this intent                        │
│  assert verdict.decision == PASS && now <= verdict.expiry         │
│  policy::assert_within(caps)  ─► DeepBook route                   │
│  ─► IntentReceipt event (intent_hash + risk_card_hash + blob_id)  │
└──────────────────────────────────────────────────────────────────┘
```

**Core invariant:** a swap executes on-chain **only if** all four hold simultaneously, checked inside one atomic PTB:
1. The LLM's tokens were re-grounded against canonical on-chain `CoinMetadata` (LLM never supplies addresses).
2. A **fresh, unexpired `GuardianVerdict` with `decision == PASS`**, bound to *this exact* intent hash, signed by the **registered enclave** (whose code is attested via Nautilus), is present.
3. `IntentPolicy` caps (per-tx / per-day / recipient / expiry) pass.
4. The user authorized via zkLogin.

Remove any one and the PTB aborts. The guardian is therefore not a UI suggestion — it is an on-chain gate whose integrity is rooted in TEE attestation.

---

## 2. System Context Diagram

```
                     ┌─────────────────────┐
                     │  End user / SDK      │
                     │  consumer app (Maya) │
                     └──────────┬───────────┘
                                │ NL intent OR intent.execute(...)
        ┌───────────────────────▼────────────────────────────┐
        │                Frontend (Next.js)                   │
        │  zkLogin OAuth · Risk-card UI · PTB preview + sign  │
        └─────┬───────────────────────────────────┬──────────┘
              │ /compile                           │ /execute(signed)
        ┌─────▼──────────┐                   ┌─────▼─────────┐
        │  Compiler API  │                   │  Submit API   │
        │  LLMProvider   │                   │  (gRPC publish)│
        └─────┬──────────┘                   └─────┬─────────┘
              │ Intent IR                          │
        ┌─────▼──────────────────────┐             │
        │ Validator → Builder → Sim  │             │
        └─────┬──────────────────────┘             │
              │ {intent_hash, ptb_summary,         │
              │  sim_result, market_snapshot}      │
        ┌─────▼───────────────────────────┐        │
        │  Guardian Enclave (Nautilus)    │        │
        │  Rust · AWS Nitro · signs verdict│       │
        └─────┬───────────────────────────┘        │
              │ GuardianVerdict + signature         │
              ▼ (returned to client for PTB)        │
        ┌──────────────────────────────────────────▼────────┐
        │              Sui (testnet / mainnet)               │
        │  enclave/GuardianRegistry · IntentPolicy           │
        │  router_swap · IntentReceipt · DeepBook v3 · Pyth  │
        └──────────────────────┬─────────────────────────────┘
                               │ blob_id ref
                         ┌─────▼─────┐
                         │  Walrus   │  risk-card archive (v1)
                         └───────────┘

   Enclave registration (one-time / per-version):
   Guardian Enclave ──attestation doc(PCRs,pubkey)──► enclave::register ──► Sui
```

---

## 3. Component Inventory

### 3.1 Off-chain services

| Component | Language | Purpose | Stage |
|---|---|---|---|
| `compiler-api` | TypeScript | NL → Intent IR via `LLMProvider`; hallucination defenses | MVP |
| `builder` | TypeScript (`@mysten/sui` `Transaction`) | IR → PTB bytes; deterministic `intent_hash` | MVP |
| `simulator` | TypeScript | `dryRun` via gRPC; balance-change + oracle-age extraction | MVP |
| **`guardian-enclave`** | **Rust** | **Deterministic risk engine inside AWS Nitro Enclave; signs `GuardianVerdict`** | **MVP** |
| `enclave-host` | Rust (vsock proxy) + TS shim | Forwards requests to enclave, returns verdict+sig; serves attestation doc at registration | MVP |
| `registry-svc` | TypeScript | Canonical token list (symbol → type + decimals) cached from on-chain `CoinMetadata` | MVP |
| `risk-archiver` | TypeScript | Pushes full risk-card JSON to Walrus, returns `blob_id` | v1 |
| `sdk` | TypeScript (`@intentbridge/sdk`) | `compile() / simulate() / execute()` for Maya | v1 |
| `policy-admin` | TypeScript CLI | Creates `IntentPolicy` objects for B2B tenants | v1 |
| `indexer` | TypeScript / Rust | LP-history + `IntentExecuted` compliance log → Postgres | v1 |

> **Why Rust for the enclave specifically (and only there):** Nautilus's reproducible-build path and the AWS Nitro reference tooling are Rust-first; a deterministic build is what makes the PCR measurement meaningful. The rest of the off-chain stack stays TypeScript and talks to the enclave over a thin host shim. The guardian rule set is specified language-neutrally (§4.3) so the Rust enclave and any TS test-double evaluate identically.

### 3.2 On-chain Move modules

```
intentbridge::policy        // IntentPolicy (owned) + cap enforcement
intentbridge::guardian      // GuardianRegistry: registered enclave (PCRs, pubkey, version)
intentbridge::enclave       // Nautilus attestation verify + per-message signature verify
                            //   (vendored/derived from Nautilus framework) [推測 on exact API]
intentbridge::receipt       // IntentExecuted events
intentbridge::router_swap   // verdict-verify + policy-check + DeepBook route
intentbridge::router_lend   // v1: Scallop/Navi adapter, same envelope
intentbridge::errors        // error code constants
```

### 3.3 External Move dependencies

| Package | Use | Notes |
|---|---|---|
| `Sui` framework | core | `coin`, `clock`, `event`, `ecdsa_k1`/`ed25519` for sig verify |
| **Nautilus `enclave`** | TEE attestation + signature verification | API surface per Nautilus release — pin version, verify in code [推測] |
| `DeepBook v3` | swap routing + on-chain depth | explicit `Move.toml` dep since v1.47 |
| `Pyth` | oracle freshness (v1 on-chain enforce) | testnet feed addrs |
| `Scallop` / `Navi` | v1 lend/borrow adapters | v1 |
| `Wormhole NTT` | v2 cross-chain | v2 |

---

## 4. The Two Contracts That Hold the System Together

### 4.1 Intent IR (LLM → Layer 2)

The only LLM output the rest of the stack consumes. **The LLM never produces addresses, decimals, or executable bytes.**

```ts
// packages/shared/src/ir.ts
export type IntentIR =
  | { kind: "swap"; in: TokenRef; out: TokenRef; amountIn: U64Decimal; maxSlippageBps: number; deadline?: UnixMs }
  | { kind: "pay"; to: SuiAddress; token: TokenRef; amount: U64Decimal; memo?: string }
  | { kind: "lend"; protocol: "scallop"|"navi"; token: TokenRef; amount: U64Decimal }   // v1
  | { kind: "rebalance"; legs: RebalanceLeg[]; constraints: PortfolioConstraints };      // v1

export interface TokenRef {
  symbol: string;        // raw LLM output — treated as untrusted data
  resolvedType?: string; // filled ONLY by Validator from CoinMetadata; LLM value discarded
  decimals?: number;     // filled ONLY by Validator
}
```

**Validator rules (run before PTB build):**
1. Every `symbol` → canonical type via `registry-svc`; unknown ⇒ reject. LLM `resolvedType` always discarded.
2. Amounts normalized to `u64` base units using on-chain `CoinMetadata.decimals`.
3. `maxSlippageBps` default **50 (0.5%)** if absent; hard ceiling **1000 (10%)**.
4. `to` must pass address validation; absent ⇒ reject (no LLM-inferred recipients).

### 4.2 GuardianVerdict (Layer 2 enclave → Layer 3 Move)

The new structural piece in v0.2. Produced inside the enclave, signed, and verified on-chain.

```rust
// guardian-enclave/src/verdict.rs  (BCS-serialized, byte-identical to Move struct)
struct GuardianVerdict {
    intent_hash:    [u8; 32],   // = hash(canonical IR ‖ ptb_summary)
    decision:       u8,         // 0 = PASS, 1 = BLOCK
    severity:       u8,         // 0 none .. 3 critical
    risk_card_hash: [u8; 32],   // hash of the full plain-English card
    checks_bitmap:  u16,        // which checks ran / fired
    issued_ms:      u64,
    expiry_ms:      u64,        // issued + Δ (e.g. 90s) — bounds replay
    enclave_ver:    u64,
}
```

```move
// intentbridge::router_swap — verdict is a precondition, not a hint
public entry fun swap_exact_in<TIn, TOut>(
    policy: &mut IntentPolicy,
    registry: &GuardianRegistry,          // holds approved enclave pubkey + PCRs + version
    pool: &mut deepbook::pool::Pool<TIn, TOut>,
    coin_in: Coin<TIn>,
    min_out: u64,
    verdict_bytes: vector<u8>,            // BCS(GuardianVerdict)
    verdict_sig: vector<u8>,              // enclave signature over verdict_bytes
    intent_hash_expected: vector<u8>,     // recomputed client-side, re-derived on-chain where feasible
    clock: &Clock,
    ctx: &mut TxContext,
): Coin<TOut> {
    // 1. Nautilus: verify the enclave actually signed this verdict
    guardian::assert_signed_by_registered_enclave(registry, verdict_bytes, verdict_sig);
    let v = guardian::parse_verdict(verdict_bytes);
    // 2. bind verdict to THIS intent + freshness + PASS
    assert!(v.intent_hash == intent_hash_expected, E_VERDICT_MISMATCH);
    assert!(v.decision == DECISION_PASS, E_GUARDIAN_BLOCK);
    assert!(clock::timestamp_ms(clock) <= v.expiry_ms, E_VERDICT_EXPIRED);
    assert!(guardian::is_approved_version(registry, v.enclave_ver), E_GUARDIAN_VERSION);
    // 3. on-chain caps (owned object)
    policy::assert_within(policy, coin::value(&coin_in), @0x0, clock);
    // 4. route
    let out = deepbook::pool::swap_exact_amount_in(pool, coin_in, min_out, clock, ctx);
    receipt::emit_swap(tx_context::sender(ctx), v.intent_hash, v.risk_card_hash, amount_in, coin::value(&out));
    out
}
```

### 4.3 Guardian risk rules (language-neutral spec)

Same definitions evaluated by the Rust enclave and TS test-doubles. Pure functions of `(sim_result, market_snapshot, user_thresholds)`.

| ID | Check | Fire condition | Stage |
|---|---|---|---|
| R1 | Slippage | `|sim_out − mkt_out| / mkt_out > maxSlippageBps` | MVP |
| R2 | Oracle freshness | `now − feed.publish_time > 60s` | MVP |
| R3 | Concentration | top-1 LP share `> 50%` **and** LP age `< 100 blocks` | v1 |
| R4 | Fee anomaly | effective fee `> rolling_7d_median + 3σ` | v1 |

`decision = BLOCK` if any check at `severity ≥ CRITICAL` fires; else `PASS` with non-critical cards attached.

---

## 5. Move Module Architecture

### 5.1 `policy` — owned per-principal caps

```move
module intentbridge::policy {
    public struct IntentPolicy has key, store {
        id: UID,
        owner: address,
        max_per_tx: u64,                 // per-coin base units (MVP); USD-equiv via Pyth (v1)
        max_per_day: u64,
        used_today: u64,
        day_index: u64,                  // clock::timestamp_ms / 86_400_000
        recipient_whitelist: vector<address>,   // empty = allow all
        expiry_ms: u64,
    }
    public struct PolicyCap has key, store { id: UID, policy_id: ID }

    public fun assert_within(
        policy: &mut IntentPolicy, value: u64, recipient: address, clock: &Clock,
    ) { /* roll day, check caps + whitelist + expiry; abort codes §7 */ }
}
```

**Ownership decision (resolves v0.1 OQ-2):** `IntentPolicy` is **owned**, default model.
- *Retail (Ken):* user owns their policy; mutated only in their own txs ⇒ no shared-object consensus, parallel-executable, cheapest.
- *B2B treasury (Maya):* tenant owns one treasury policy; `PolicyCap` (separate transferable object) is what their backend signers hold. If a tenant genuinely needs **concurrent** signers mutating one `used_today` counter, deploy the **shared** variant (`SharedTreasuryPolicy`) — same fields, behind a single `assert_within` entry, accepting the consensus cost. Default stays owned; shared is opt-in per tenant. *Conflict with v0.1 (which leaned shared+owner-gated) resolved in favor of owned per Sui object-model best practice; shared kept only for the narrow concurrent-signer case.*

### 5.2 `guardian` + `enclave` — Nautilus-rooted identity

```move
module intentbridge::guardian {
    public struct GuardianRegistry has key {
        id: UID,
        enclave_pubkey: vector<u8>,      // set after attestation verify
        enclave_pcrs: vector<vector<u8>>,// PCR0..PCR2 measurements of approved build
        approved_versions: VecSet<u64>,
        admin: address,                  // multi-sig before mainnet
    }

    // one-time per enclave build: verify Nitro attestation doc, then record pubkey+PCRs
    public entry fun register_enclave(
        reg: &mut GuardianRegistry, attestation_doc: vector<u8>, version: u64, _: &AdminCap,
    ) { /* enclave::verify_attestation(attestation_doc) → extract pubkey, PCRs → store */ }

    // per-tx: cheap signature check against the registered pubkey
    public fun assert_signed_by_registered_enclave(
        reg: &GuardianRegistry, msg: vector<u8>, sig: vector<u8>,
    ) { /* ecdsa_k1/ed25519 verify(sig, msg, reg.enclave_pubkey) else abort E_BAD_SIG [推測 scheme] */ }

    public fun is_approved_version(reg: &GuardianRegistry, v: u64): bool { /* ... */ }
}
```

**Two-phase trust (the gas-conscious part):**
- **Registration (rare):** the full AWS Nitro attestation document — cert chain to the AWS root + PCR measurements — is verified **once** per enclave build, binding the enclave's pubkey into `GuardianRegistry`. This is the expensive verification.
- **Per-transaction (hot path):** only an `ecdsa`/`ed25519` signature check against the stored pubkey. Cheap, fast, no attestation parsing per swap.

> [推測] The exact Nautilus Move API (`enclave::verify_attestation`, signature scheme) must be pinned against the Nautilus release in use — verify in source, do not trust this sketch. See `sui-nautilus` skill before implementing.

### 5.3 `receipt` — auditable event

```move
public struct IntentExecuted has copy, drop {
    sender: address,
    intent_hash: vector<u8>,
    risk_card_hash: vector<u8>,
    walrus_blob_id: Option<vector<u8>>,
    enclave_ver: u64,
    kind: u8, amount_in: u64, amount_out: u64, timestamp_ms: u64,
}
```

Indexed by Persona C (compliance) via gRPC subscription. `enclave_ver` lets auditors prove *which attested guardian build* cleared each tx.

---

## 6. Data Flow — Swap Happy Path (Nautilus-integrated)

```
1. Ken: "swap 100 USDC to SUI under 1% slippage"
2. compiler-api → LLMProvider (sanitized prompt) → IR{swap, USDC→SUI, 100, 100bps}
3. Validator: "USDC" → 0x..::usdc::USDC, decimals=6 → amountIn = 100_000_000
4. builder: PTB sketch + intent_hash = hash(canonical IR ‖ ptb_summary)
5. simulator (gRPC dryRun): out≈32.4 SUI, oracle_age=12s, top-LP=18%, fee within band
6. guardian-enclave (Rust/Nitro):
     R1 slippage 0.92% ≤ 1%  PASS
     R2 oracle 12s ≤ 60s     PASS
     R3 concentration 18%    PASS (v1)
     R4 fee within 1σ        PASS (v1)
   → GuardianVerdict{intent_hash, PASS, expiry=now+90s, ver} ── enclave-SIGNS ──► (verdict, sig)
7. UI renders plain-English card from verdict + risk_card detail
8. Ken signs PTB via zkLogin; PTB carries (verdict_bytes, sig)
9. on-chain router_swap:
     guardian::assert_signed_by_registered_enclave   ✓
     intent_hash match ✓ · decision PASS ✓ · now ≤ expiry ✓ · version approved ✓
     policy::assert_within ✓
     DeepBook swap → IntentExecuted event
10. UI: tx digest + plain-English receipt; (v1) full card pushed to Walrus, blob_id in event
```

**Failure branches:**
- Validator reject (unknown token) → 400 + reason.
- Simulator revert → parse `MoveAbort`, surface human message.
- Enclave returns `BLOCK` → no PASS verdict exists ⇒ sign button disabled; offer alternate route (builder re-runs with safer params, new verdict requested).
- Verdict expired before submit → client re-requests a fresh verdict (re-simulate); guards against stale-oracle replay (T2).
- On-chain `assert_within` abort → "policy cap hit; refresh".

---

## 7. Error Codes

```move
// intentbridge::errors
const E_POLICY_EXPIRED: u64 = 1;
const E_TX_CAP_EXCEEDED: u64 = 2;
const E_DAY_CAP_EXCEEDED: u64 = 3;
const E_RECIPIENT_NOT_WHITELISTED: u64 = 4;
const E_GUARDIAN_VERSION: u64 = 5;
const E_VERDICT_MISMATCH: u64 = 6;   // verdict.intent_hash ≠ this intent
const E_GUARDIAN_BLOCK: u64 = 7;     // decision == BLOCK reached chain (should be rare)
const E_VERDICT_EXPIRED: u64 = 8;
const E_BAD_SIG: u64 = 9;            // enclave signature invalid
const E_ZERO_AMOUNT: u64 = 10;
```

Off-chain layer maps each to a UI message + suggested action.

---

## 8. Capability & Permission Model

| Capability | Held by | Grants |
|---|---|---|
| `AdminCap` (guardian) | multi-sig of project ops (single key on testnet) | `register_enclave`, approve/revoke versions |
| `PolicyCap` | retail user OR B2B tenant admin | update caps/recipients/expiry on their `IntentPolicy` |
| `TokenRegistryCap` | project ops [推測] | only if on-chain registry chosen (default: off-chain cache, no cap) |

**No `mint`/custody capabilities.** IntentBridge is non-custodial routing only.

---

## 9. Storage Strategy

| Data | Where | Why |
|---|---|---|
| `IntentPolicy` state | on-chain owned object | atomic with execution |
| Registered enclave pubkey/PCRs | on-chain `GuardianRegistry` | root of guardian trust |
| Risk-card hash + intent hash | on-chain event | cheap proof a verdict preceded the tx |
| Full risk-card JSON | Walrus blob (v1) | audit trail without bloating Sui state |
| Canonical token list | on-chain `CoinMetadata` + off-chain TTL cache | LLM never sees raw chain strings |
| LP history / events | Postgres via custom indexer (v1) | historical analytics, compliance |
| Conversation / IR history | off-chain Postgres | not consensus-critical |

**Walrus binding:** `IntentExecuted.walrus_blob_id` → fetch blob → recompute hash → compare to `risk_card_hash`. (v1; Seal-encrypt before upload if a compliance partner requires confidentiality.)

---

## 10. Security Threat Model (condensed; full file in `docs/security/threat-model.md`)

| Threat | Architectural defense |
|---|---|
| **T1 Policy bypass via PTB reorder** | `policy::assert_within` + verdict checks execute before any token movement inside `router_swap`; builder fixes ordering; Move aborts atomically |
| **T2 Stale-oracle exploit / verdict replay** | Off-chain R2 (>60s) **+** on-chain `verdict.expiry_ms` freshness check **+** (v1) on-chain `pyth::get_price_no_older_than` in route |
| **T3 LP concentration spoofing** | R3 requires ≥100-block LP age before "safe"; indexer-sourced history, not self-report |
| **T4 LLM prompt injection via token metadata** | registry-svc sanitizes all chain strings (strip ctrl chars, len-cap 64, escape); prompt treats names as tagged data; Validator re-resolves symbols regardless of LLM |
| **T5 zkLogin replay** | standard nonce/epoch binding + `IntentPolicy.expiry_ms` |
| **T6 Hallucinated address** | Validator rejects any type not in canonical registry |
| **T7 Guardian rule tampering** | guardian runs in attested enclave; on-chain `assert_signed_by_registered_enclave` + version pin; tampered build ⇒ different PCRs ⇒ registration rejected |
| **T8 SDK consumer policy escalation** | `IntentPolicy` owner-gated via `PolicyCap`; SDK can't raise caps |
| **T9 Enclave key exfiltration / rollback** | short verdict TTL; key lives only in enclave; `register_enclave` re-attests on rebuild; revoke old version via `AdminCap` |

---

## 11. SUI Ecosystem Tool Integration

| Tool | Use | When |
|---|---|---|
| **Nautilus** | Attested guardian enclave; on-chain verdict verification | **MVP** |
| **DeepBook v3** | Swap routing + concentration data | MVP |
| **zkLogin** | Web2 onboarding (retail + SDK) | MVP |
| **Pyth** | Oracle freshness | MVP off-chain, v1 on-chain |
| **Walrus** | Risk-card archive | v1 |
| **Custom indexer** | LP history + compliance log | v1 |
| **Seal** | Encrypt B2B compliance logs pre-Walrus | v1 if asked |
| **SuiNS** | Resolve human-readable recipients in `pay` | v1 nice-to-have |
| **Wormhole NTT** | Cross-chain destination intents | v2 |

---

## 12. Data Access Layer (Protocol 124)

- Frontend reads (balances, policy state): **GraphQL** (beta) primary, gRPC fallback.
- PTB submit + dryRun: **gRPC** (GA).
- Event subscription (`IntentExecuted`): gRPC streaming.
- Historical analytics (LP age, compliance): **custom indexer** → Postgres (`sui-indexer` skill).
- **JSON-RPC must not appear anywhere** (deprecated, removal April 2026).

---

## 13. Testing Strategy

| Layer | Approach |
|---|---|
| Move unit | `#[test]` per `policy::*` and `guardian::*` branch; gas-tracked (`sui-tester`) |
| Verdict verify | Test-vectors: valid sig PASS, tampered bytes reject, expired reject, wrong intent_hash reject, revoked version reject |
| Enclave determinism | Same input ⇒ Rust enclave and TS double produce identical verdict bytes (golden tests) |
| Move integration | policy + mock DeepBook pool + clock manipulation (day-rollover, expiry edges) |
| Off-chain unit | Validator schema (unknown token, default/ceiling slippage); guardian rule boundaries (exactly 1.00% slippage, exactly 60s) |
| E2E | Playwright: NL → risk card → zkLogin testnet sign → verify digest |
| **Monkey testing** (project rule) | Fuzz IR (malformed symbols, huge/negative amounts, 10k-char memos); 100+ prompt-injection token-name corpus; replay expired verdicts; resubmit BLOCK verdict |
| **Red-team** | One adversarial test per T1–T9; CI-gated |

---

## 14. Deployment Plan

| Stage | Action | Gate |
|---|---|---|
| Devnet | publish; init `GuardianRegistry`; register dev enclave build | unit + integration green |
| Testnet | publish; register prod-candidate enclave (attestation verified on-chain); seed demo `IntentPolicy`; wire Pyth testnet | E2E PASS-path **and** BLOCK-path demo green |
| Mainnet (post-hackathon) | multi-sig `AdminCap`; freeze enclave v1; external review of `policy`/`guardian`/`enclave`/`router_swap` | review sign-off |
| Upgrades | package upgrade via `UpgradeCap` (2-of-3 multi-sig); new enclave build ⇒ re-attest + `approve()`; old version `revoke()` | changelog + threat-model diff |

---

## 15. Gas Optimization

- Hot path verifies an **enclave signature**, not an attestation document — keep it that way (attestation only at registration).
- `policy::assert_within` touches `IntentPolicy` once; keep fields small (`u64`).
- `IntentExecuted.walrus_blob_id` as `Option<vector<u8>>` (~32B).
- Multi-leg rebalance (v1): one summary event at PTB end, not per-leg.
- BCS verdict struct kept compact (fixed-size fields) so on-chain parse is cheap.

---

## 16. Module Dependency Diagram

See `docs/architecture/module-dependency.mmd`. Summary:

```mermaid
graph TD
  router_swap --> policy
  router_swap --> guardian
  router_swap --> receipt
  router_swap --> deepbook[DeepBook v3]
  guardian --> enclave[Nautilus enclave verify]
  guardian --> errors
  policy --> errors
  receipt --> walrus_ref[Walrus blob_id]
  router_lend[router_lend v1] --> policy
  router_lend --> guardian
  router_lend --> receipt
  router_lend --> scallop[Scallop / Navi]
```

---

## 17. Repo Layout (proposed)

```
intentbridge/
├── move/intentbridge/
│   ├── Move.toml
│   └── sources/
│       ├── policy.move
│       ├── guardian.move
│       ├── enclave.move        # Nautilus-derived verify (pin version)
│       ├── receipt.move
│       ├── router_swap.move
│       └── errors.move
├── enclave/                    # Rust guardian (Nautilus / Nitro reproducible build)
│   ├── src/{main.rs,rules.rs,verdict.rs}
│   └── Dockerfile              # reproducible → PCR measurement
├── apps/web/                   # Next.js (compile/sim/risk-card UI, zkLogin)
├── apps/api/                   # Compiler + Builder + Simulator + enclave-host (TS)
├── packages/shared/            # IR types, verdict BCS schema, error map
├── packages/sdk/               # @intentbridge/sdk (v1)
├── packages/indexer/           # custom indexer (v1)
├── docs/specs/                 # this file
├── docs/architecture/          # *.mmd diagrams
├── docs/security/              # threat-model.md
└── tests/redteam/
```

---

## 18. MVP → v1 → v2 Cutlines

**MVP (4 weeks):**
- Move: `policy`, `guardian`, `enclave`, `receipt`, `router_swap`.
- Swap intent only.
- 2 risk classes: slippage + oracle freshness, **evaluated in the Nautilus enclave**, verdict enforced on-chain.
- zkLogin + Sui testnet.
- Demo: PASS run + BLOCK run; show attestation/registration step in the architecture slide.

**v1 (3 months):**
- 4 risk classes (add concentration + fee anomaly).
- Bridge-in (Wormhole), lend/borrow (Scallop, Navi) via `router_lend`.
- Walrus risk-card archive; on-chain Pyth freshness; USD-equiv caps.
- TS SDK alpha; custom indexer; SuiNS recipient resolution.

**v2 (6–12 months):**
- Recurring/subscription intents (clock-driven policy).
- Cross-chain destination intents (Wormhole NTT).
- **Solver marketplace** — the architectural payoff of Nautilus: untrusted third-party solvers submit competing PTBs; the **attested guardian arbitrates**, and its verdict is on-chain-verifiable, so solvers cannot collude with a fake guardian.
- Local Llama 3.1 `LLMProvider` for cost/privacy.

---

## 19. Why This Architecture Wins on "Why Sui" (pitch ammo)

1. **PTB atomicity** makes "verify guardian verdict → check policy → route" a single revert-or-commit unit. On EVM this is multi-tx commit-reveal with trust gaps.
2. **Nautilus** gives a verifiable guardian — the differentiator vs every EVM intent protocol (none ship an attested, on-chain-verifiable risk arbiter).
3. **Owned Move objects** as enforced caps — LLM-uncircumventable, parallel-executable.
4. **zkLogin** — Web2 onboarding with no extension; the wedge for Maya's SDK.
5. **DeepBook CLOB** — deterministic concentration data, not solver self-reports.

---

## 20. Open Questions (remaining)

- **[OQ-A]** Enclave signature scheme: confirm against Nautilus release — `ecdsa_k1` (secp256k1) vs `ed25519` for `assert_signed_by_registered_enclave`. *Action: verify in Nautilus source via `sui-nautilus` skill before coding `guardian.move`.*
- **[OQ-B]** Verdict TTL value: 90s assumed — tune against testnet enclave round-trip + block time so honest users rarely hit `E_VERDICT_EXPIRED`.
- **[OQ-C]** `intent_hash` re-derivation on-chain: fully re-derive from PTB args (strongest binding, more gas) vs trust client-passed `intent_hash_expected` bound by the swap's own typed args? *Lean: bind via typed args (`TIn`,`TOut`,`amount`,`min_out`) so a mismatched verdict can't apply; document residual gap.*
- **[OQ-D]** `AdminCap`: single key (testnet) → 2-of-3 multi-sig (before mainnet). Confirm signer set.
- **[OQ-E]** Does MVP demo register the enclave live on stage, or pre-register and show the recorded attestation? *Lean: pre-register; show attestation artifact in slide to keep the 5-min demo tight.*

---

## 21. References

- Business spec: `BUSINESS_SPEC.md`.
- Prior draft: `docs/specs/2026-05-28-intentbridge-architecture-spec.md` (v0.1, superseded).
- Sui v1.72.2 / Protocol 124 release notes.
- Nautilus (verifiable off-chain compute on Sui) — pin release; verify Move API.
- DeepBook v3: `https://docs.sui.io/standards/deepbookv3`.
- Pyth on Sui: `https://docs.pyth.network/price-feeds/use-real-time-data/sui`.
- Walrus: `https://docs.walrus.xyz`.
- `@mysten/sui` SDK (Transaction API).

---

*End of spec v0.2. Next: resolve OQ-A/C via `sui-nautilus` skill → begin `sui-developer` on `guardian.move` + `policy.move`.*
