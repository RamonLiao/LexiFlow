# IntentBridge — System Architecture Specification

> Version: 0.1 (draft) · Date: 2026-05-28 · Source: derived from `BUSINESS_SPEC.md`
> Target: Sui testnet v1.72.2 (Protocol 124) → mainnet (Protocol 123)
> Scope: MVP (4 weeks) + v1 (3 months) architecture; v2 outlined but deferred.

---

## 0. Document Conventions

- **[推測]** — design choice not pinned by business spec; reviewer should confirm.
- **[OQ-n]** — links to Open Question n at end of doc.
- All Move code targets **Move 2024 Edition**.
- TS SDK names use post-rename forms: `@mysten/sui`, `Transaction` (not `TransactionBlock`).

---

## 1. Executive Summary

IntentBridge is a **two-layer trust architecture**:

```
┌──────────────────────────────────────────────────────────────┐
│  UNTRUSTED ZONE (LLM)                                        │
│  natural language ──► LLM Compiler ──► Intent IR (typed JSON)│
└────────────────────────────────┬─────────────────────────────┘
                                 │ IR crosses validation gate
┌────────────────────────────────▼─────────────────────────────┐
│  TRUSTED ZONE (deterministic)                                │
│  IR ─► Validator ─► PTB Builder ─► Simulator ─► Guardian     │
│  ──► Risk Card ─► User Confirm ─► zkLogin ─► PTB submit      │
└────────────────────────────────┬─────────────────────────────┘
                                 │
┌────────────────────────────────▼─────────────────────────────┐
│  ON-CHAIN ENFORCEMENT (Move)                                 │
│  IntentPolicy (caps) ─► route calls (DeepBook/Scallop/...)   │
│  ─► IntentReceipt event (intent hash + risk hash + walrus)   │
└──────────────────────────────────────────────────────────────┘
```

**Invariant the architecture must enforce:** the LLM's output is never executed without (a) re-grounding token symbols against the canonical on-chain registry, (b) Guardian re-deriving semantic claims from the *built PTB*, and (c) an on-chain `IntentPolicy` check as the first PTB call.

---

## 2. System Context Diagram

```
                  ┌────────────────┐
                  │  End user / SDK│
                  │  consumer app  │
                  └───────┬────────┘
                          │ natural-language intent OR SDK call
        ┌─────────────────▼─────────────────────────────┐
        │            Frontend (Next.js)                 │
        │  • zkLogin OAuth start                        │
        │  • Risk-card UI                               │
        │  • PTB preview + sign                         │
        └──────┬──────────────────────────┬─────────────┘
               │ /compile                  │ /execute (signed)
        ┌──────▼──────────┐         ┌──────▼─────────┐
        │  Compiler API   │         │  Submit API    │
        │  (LLM + IR)     │         │ (RPC publish)  │
        └──────┬──────────┘         └──────┬─────────┘
               │                            │
        ┌──────▼──────────┐                 │
        │  Builder + Sim  │                 │
        │  + Guardian     │                 │
        └──────┬──────────┘                 │
               │ canonical                  │
       ┌───────▼─────────┐                  │
       │ Token Registry  │                  │
       │ (on-chain read) │                  │
       └───────┬─────────┘                  │
               │                            │
        ┌──────▼────────────────────────────▼────────┐
        │              Sui (testnet / mainnet)       │
        │  IntentPolicy · GuardianRegistry           │
        │  IntentReceipt · DeepBook · Scallop · Navi │
        └────────────────────┬───────────────────────┘
                             │ blob_id ref
                       ┌─────▼─────┐
                       │  Walrus   │  (risk-card archive, v1)
                       └───────────┘
```

---

## 3. Component Inventory

### 3.1 Off-chain services

| Component | Language | Purpose | MVP / v1 |
|---|---|---|---|
| `compiler-api` | TypeScript (Next.js route or Fastify) | NL → Intent IR via Claude/GPT; hallucination defenses | MVP |
| `builder` | TypeScript (`@mysten/sui` Transaction) | IR → PTB bytes | MVP |
| `simulator` | TypeScript | `sui_dryRunTransactionBlock` wrapper, balance-change extraction | MVP |
| `guardian` | TypeScript **[推測]** (Rust deferred to v2) | Deterministic rule engine, risk-card emit | MVP |
| `registry-svc` | TypeScript | Canonical token list (symbol → address + decimals), cached from on-chain `CoinMetadata` | MVP |
| `risk-archiver` | TypeScript | Pushes full risk-card JSON to Walrus, returns `blob_id` | v1 |
| `sdk` | TypeScript (`intentbridge`) | `compile() / simulate() / execute()` for Maya's persona | v1 |
| `policy-admin` | TypeScript CLI | Creates `IntentPolicy` objects for B2B tenants | v1 |

**[推測] Why all-TS for MVP, not Rust:** team velocity for 4-week hackathon; deterministic rules are simple comparisons (slippage diff, oracle age, LP share). Rust port becomes worthwhile when guardian becomes a public solver-arbitration service (v2). See [OQ-1].

### 3.2 On-chain Move modules

```
intentbridge::policy        // IntentPolicy object + cap enforcement
intentbridge::guardian      // GuardianRegistry shared object + version pinning
intentbridge::receipt       // IntentReceipt events
intentbridge::registry      // Token allowlist (governed) — alt to off-chain reg
intentbridge::router_swap   // Thin wrapper that calls policy::assert_within() then DeepBook
intentbridge::errors        // Error code constants
```

### 3.3 External dependencies (Move)

| Package | Use | Notes |
|---|---|---|
| `Sui` framework | core | std `coin`, `clock`, `event` |
| `DeepBook v3` | swap routing | explicit dep in `Move.toml` since v1.47 |
| `Pyth` (`pyth-network/pyth-crosschain`) | oracle freshness check | testnet feed addrs |
| `Scallop` / `Navi` adapters | v1 lend/borrow | v1 only |
| `Wormhole NTT` | v2 cross-chain | v2 only |

---

## 4. Intent IR — the contract between LLM and Trusted Zone

This is the **single most important schema** in the system: it's the only LLM output the rest of the stack consumes.

```ts
// packages/shared/src/ir.ts
export type IntentIR =
  | { kind: "swap"; in: TokenRef; out: TokenRef; amountIn: U64Decimal; maxSlippageBps: number; deadline?: UnixMs }
  | { kind: "pay"; to: SuiAddress; token: TokenRef; amount: U64Decimal; memo?: string }
  | { kind: "lend"; protocol: "scallop"|"navi"; token: TokenRef; amount: U64Decimal }   // v1
  | { kind: "rebalance"; legs: RebalanceLeg[]; constraints: PortfolioConstraints };       // v1

export interface TokenRef {
  symbol: string;         // raw LLM output
  resolvedType?: string;  // filled by Validator from canonical registry; NEVER trust LLM here
  decimals?: number;      // filled by Validator
}
```

**Validator rules (Trusted Zone, runs *before* PTB build):**
1. Every `TokenRef.symbol` → look up canonical type via `registry-svc`. Reject if unknown. **LLM-supplied `resolvedType` is always discarded.**
2. Amounts are normalized to `u64` base units using on-chain `CoinMetadata.decimals`, never LLM-claimed decimals.
3. `maxSlippageBps` defaulted to **50 (0.5%)** if absent; capped at 1000 (10%) hard ceiling.
4. `to` addresses must pass checksum + bech32-like validation; if absent → reject (no LLM-inferred recipients).

**[Red Team] LLM prompt-injection via token metadata:** registry-svc treats all on-chain strings as **data with HTML-escape-style sanitization** before the LLM ever sees them, and never interpolates raw strings into the system prompt. Defense detailed in §10.

---

## 5. Module Architecture (Move)

### 5.1 `policy` — the heart of guardian enforcement

```move
module intentbridge::policy {
    public struct IntentPolicy has key, store {
        id: UID,
        owner: address,                  // who can update
        max_per_tx: u64,                 // in USD-equivalent base units [推測] or per-coin map
        max_per_day: u64,
        used_today: u64,
        day_epoch: u64,                  // sui::clock-derived day index
        recipient_whitelist: vector<address>,   // empty = allow all
        expiry_ms: u64,                  // policy invalidates after this
        version: u64,                    // guardian version pinning
    }

    public struct PolicyCap has key, store { id: UID, policy_id: ID }

    public fun assert_within(
        policy: &mut IntentPolicy,
        value_base_units: u64,
        recipient: address,
        clock: &Clock,
        guardian_version: u64,
    ) { /* abort codes in §7 */ }
}
```

**Design decisions:**
- `IntentPolicy` is **owned by the user** (not shared) for retail; **shared** for B2B treasuries so multiple signers can route under one cap. **[推測]** Two object variants or a single shared one with `owner`-gated mutation? Lean shared+owner-gated to avoid duplicating logic. [OQ-2]
- `used_today` rolls over via `day_epoch` comparison against `clock::timestamp_ms / 86_400_000`.
- `version` field forces every `assert_within` call to also check `GuardianRegistry::is_approved(version)`. Lets us hard-deprecate buggy guardian versions without a package upgrade.

### 5.2 `guardian` — version registry

```move
module intentbridge::guardian {
    public struct GuardianRegistry has key { id: UID, approved: VecSet<u64>, admin: address }
    public entry fun approve(reg: &mut GuardianRegistry, version: u64, _: &AdminCap) { ... }
    public entry fun revoke(reg: &mut GuardianRegistry, version: u64, _: &AdminCap) { ... }
    public fun is_approved(reg: &GuardianRegistry, version: u64): bool { ... }
}
```

Shared object, single instance per deployment. Admin is multi-sig **[推測]** [OQ-3].

### 5.3 `router_swap` — the thin wrapper

```move
public entry fun swap_exact_in<TIn, TOut>(
    policy: &mut IntentPolicy,
    guardian_reg: &GuardianRegistry,
    pool: &mut deepbook::pool::Pool<TIn, TOut>,
    coin_in: Coin<TIn>,
    min_out: u64,
    risk_card_hash: vector<u8>,        // 32-byte commit
    walrus_blob_id: Option<vector<u8>>,
    clock: &Clock,
    ctx: &mut TxContext,
): Coin<TOut> {
    let amt = coin::value(&coin_in);
    policy::assert_within(policy, amt, @0x0 /* swap = no recipient */, clock, GUARDIAN_VERSION);
    assert!(guardian::is_approved(guardian_reg, GUARDIAN_VERSION), E_GUARDIAN_VERSION);
    let out = deepbook::pool::swap_exact_amount_in(pool, coin_in, min_out, clock, ctx);
    receipt::emit_swap(tx_context::sender(ctx), risk_card_hash, walrus_blob_id, amt, coin::value(&out));
    out
}
```

**Why thin:** all routing math lives in DeepBook; we only attach the policy/guardian/receipt envelope.

### 5.4 `receipt` — auditable event log

```move
public struct IntentExecuted has copy, drop {
    sender: address,
    intent_hash: vector<u8>,    // hash(IR canonical JSON)
    risk_card_hash: vector<u8>, // hash(risk card)
    walrus_blob_id: Option<vector<u8>>,
    kind: u8,
    amount_in: u64,
    amount_out: u64,
    timestamp_ms: u64,
}
```

Indexed by Persona C (compliance) via gRPC subscription.

---

## 6. Data Flow — Swap Happy Path

```
1. User types: "swap 100 USDC to SUI under 1% slippage"
2. compiler-api → LLM with sanitized prompt → IR { kind: swap, in: {symbol: "USDC"}, out: {symbol:"SUI"}, amountIn: "100", maxSlippageBps: 100 }
3. Validator: resolve "USDC" → 0x...::usdc::USDC, decimals=6 → amountIn becomes 100_000_000 u64
4. builder: PTB =
     [0] policy::assert_within(&mut policy, 100_000_000, @0x0, &clock, V)
     [1] split coin from gas / balance
     [2] router_swap::swap_exact_in<USDC, SUI>(policy, guardian_reg, pool, coin, min_out, h, blob?, &clock)
     [3] transfer result to sender
5. simulator: dryRun → expected out = 32.4 SUI, oracle age = 12s, top-LP share = 18%
6. guardian rules (deterministic):
     R1 slippage: |32.4 - market(32.7)| / 32.7 = 0.92% → ≤ 1% PASS
     R2 oracle freshness: 12s ≤ 60s PASS
     R3 concentration: 18% ≤ 50% PASS                 (v1)
     R4 fee anomaly: within 1σ PASS                   (v1)
7. risk-card rendered → UI shows plain English
8. user signs (zkLogin) → submit
9. on-chain policy::assert_within re-validates → swap executes → IntentExecuted event
```

**Failure branches:**
- Validator reject (unknown token) → return 400 with reason.
- Simulator revert → parse `MoveAbort` code, surface human message.
- Guardian CRITICAL flag → sign button disabled; offer "alternate route" if builder can produce one.
- On-chain `assert_within` abort → rare (means client and chain disagree on `used_today`); UI shows "policy cap hit; refresh".

---

## 7. Error Code Convention

```move
// intentbridge::errors
const E_POLICY_EXPIRED: u64 = 1;
const E_TX_CAP_EXCEEDED: u64 = 2;
const E_DAY_CAP_EXCEEDED: u64 = 3;
const E_RECIPIENT_NOT_WHITELISTED: u64 = 4;
const E_GUARDIAN_VERSION: u64 = 5;
const E_ORACLE_STALE: u64 = 6;     // if we add on-chain oracle check in v1
const E_ZERO_AMOUNT: u64 = 7;
```

Off-chain layer translates each into a UI-friendly message + suggested action.

---

## 8. Capability & Permission Model

| Capability | Held by | Grants |
|---|---|---|
| `AdminCap` (guardian) | multi-sig of project ops | approve/revoke guardian versions |
| `PolicyCap` | individual user OR B2B tenant owner | update caps, recipients, expiry on their `IntentPolicy` |
| `TokenRegistryCap` | project ops **[推測]** | add/remove canonical tokens (if on-chain registry chosen) [OQ-4] |

**No `mint`-like capabilities.** IntentBridge doesn't custody funds; everything is non-custodial routing.

---

## 9. Storage Strategy

| Data | Where | Why |
|---|---|---|
| `IntentPolicy` state | on-chain Move object | must be atomic with execution |
| Risk-card hash | on-chain event | cheap, lets indexer prove a given card preceded a tx |
| Full risk-card JSON | Walrus blob (v1) | audit trail without bloating Sui state |
| Canonical token list | hybrid: source-of-truth on-chain `CoinMetadata` + off-chain hot cache | LLM never sees raw on-chain strings; cache rebuilt on TTL |
| Indexer state (events) | Postgres via custom indexer (v1) | gRPC streaming → `sui-indexer` skill |
| Conversation / IR history | off-chain (Postgres) | not consensus-critical |

**Walrus binding pattern:** `IntentExecuted.walrus_blob_id` carries the blob ID; verifier fetches blob, recomputes hash, compares to `risk_card_hash`.

---

## 10. Security Threat Model (condensed; see also §13)

Maps to BUSINESS_SPEC §13 red team. Architectural defenses:

| Threat | Defense in this architecture |
|---|---|
| **T1 Policy bypass via PTB reorder** | `policy::assert_within` is the **first command** in every PTB; builder enforces ordering; on-chain code aborts before any token movement |
| **T2 Stale oracle exploit** | Off-chain guardian rejects > 60s; v1 adds on-chain `pyth::get_price_no_older_than` check inside the route wrapper |
| **T3 LP concentration spoofing** | Guardian requires ≥ 100-block LP age before classifying "safe" (off-chain query against DeepBook history via indexer) |
| **T4 LLM prompt injection via token metadata** | (a) registry-svc sanitizes all on-chain strings (strip control chars, length-cap 64, escape backticks/newlines); (b) prompt template treats token names as **data inside tagged delimiters**, never as instructions; (c) Validator re-resolves symbols regardless of LLM output |
| **T5 zkLogin replay** | Standard nonce/epoch binding; `IntentPolicy.expiry_ms` adds defense-in-depth |
| **T6 Hallucinated address** | Validator rejects any `resolvedType` not in canonical registry; LLM cannot inject new addresses period |
| **T7 Guardian rule tampering** | `GuardianRegistry.is_approved(version)` checked on-chain at every route call; bad version → abort |
| **T8 SDK consumer policy escalation** | `IntentPolicy` is owner-gated; SDK cannot raise caps without `PolicyCap` held by tenant admin |

---

## 11. Tool Integration Plan (SUI ecosystem)

| Tool | Use | When |
|---|---|---|
| **DeepBook v3** | Swap routing + concentration data | MVP |
| **zkLogin** | Web2 onboarding for SDK consumers + retail | MVP |
| **Pyth** | Oracle freshness | MVP (off-chain check), v1 (on-chain enforce) |
| **Walrus** | Risk-card archive | v1 |
| **Sui indexer (custom)** | LP history, event compliance log | v1 |
| **Wormhole NTT** | Cross-chain destination intents | v2 |
| **SuiNS** | Resolve human-readable recipient names in `pay` intent | v1 (nice-to-have) |
| **Kiosk** | n/a |  |
| **Seal** | Encrypt B2B compliance logs before Walrus upload | v1 if compliance partner asks |

---

## 12. Data Access Layer

Per Protocol 124 status:
- **Frontend reads** (token balances, policy state): **GraphQL** (beta) primary, gRPC fallback.
- **PTB submit + dryRun**: **gRPC** (GA). Avoid JSON-RPC (deprecated, removed April 2026).
- **Event subscription** (IntentExecuted): gRPC streaming.
- **Historical analytics** (Persona C compliance, LP age): **custom indexer** (see `sui-indexer` skill) writing to Postgres.

JSON-RPC must not appear anywhere in the codebase.

---

## 13. Testing Strategy

| Layer | Approach |
|---|---|
| Move unit tests | `#[test]` for every `policy::*` branch; gas-tracked via `sui-tester` |
| Move integration | Scenario tests: policy + DeepBook mock pool + clock manipulation for day-rollover |
| Off-chain unit | Validator schema tests (reject unknown token, default slippage, etc.); guardian rule tests (boundary at 1.00% slippage) |
| End-to-end | Playwright: type NL → see risk card → sign with zkLogin testnet → verify tx digest |
| **Monkey testing** (project rule) | Fuzz IR with malformed symbols, huge amounts, negative slippage, very long memos; LLM prompt-injection corpus (100+ adversarial token names); replay old policies |
| **Red-team tests** | One adversarial test per T1–T8 above; gated in CI |

---

## 14. Deployment Plan

| Stage | Action | Gate |
|---|---|---|
| Devnet | `sui-deployer` initial publish; `GuardianRegistry` initialized with version 1 | unit + integration green |
| Testnet | Publish; seed `IntentPolicy` for demo accounts; wire Pyth testnet feeds | e2e demo passes both PASS-path and BLOCK-path |
| Mainnet (post-hackathon) | Multi-sig `AdminCap`; freeze guardian version 1; announce | external review of `policy`, `guardian`, `router_swap` |
| Upgrades | Move package upgrade via `UpgradeCap` held in 2-of-3 multi-sig; new guardian version requires `approve()` tx | changelog + threat-model diff posted |

---

## 15. Gas Optimization Notes

- `policy::assert_within` reads/writes `IntentPolicy` once per PTB → unavoidable; minimize field count (current 8 fields, each `u64`/small).
- `IntentExecuted` event keeps `walrus_blob_id` as `Option<vector<u8>>` (32 bytes when present) — small.
- Avoid emitting per-leg events in multi-leg rebalance (v1): emit one summary event at PTB end.

---

## 16. Module Dependency Diagram

```mermaid
graph TD
  router_swap --> policy
  router_swap --> guardian
  router_swap --> receipt
  router_swap --> deepbook[DeepBook v3]
  policy --> errors
  guardian --> errors
  receipt --> walrus_ref[Walrus blob_id]
  lend_adapter[router_lend v1] --> policy
  lend_adapter --> guardian
  lend_adapter --> receipt
  lend_adapter --> scallop[Scallop / Navi]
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
│       ├── receipt.move
│       ├── router_swap.move
│       └── errors.move
├── apps/web/                  # Next.js (compile/sim/risk-card UI)
├── apps/api/                  # Compiler + Builder + Simulator + Guardian (TS)
├── packages/shared/           # IR types, error code map
├── packages/sdk/              # @intentbridge/sdk (v1)
├── packages/indexer/          # Custom indexer (v1)
├── docs/specs/                # this file
├── docs/architecture/
└── tests/redteam/
```

---

## 18. MVP → v1 → v2 Cutlines

**MVP (must-have, 4 weeks):**
- `policy`, `guardian`, `receipt`, `router_swap` Move modules.
- Swap intent only.
- 2 risk classes: slippage + oracle freshness (off-chain).
- zkLogin + Sui testnet demo.
- Demo script: PASS run + BLOCK run.

**v1 (3 months):**
- 4 risk classes (add concentration + fee anomaly).
- Bridge-in (Wormhole), lend/borrow (Scallop, Navi).
- Walrus risk-card archive.
- TS SDK alpha.
- Custom indexer for compliance log.
- On-chain Pyth freshness check.

**v2 (6–12 months):**
- Recurring/subscription intents (clock-driven IntentPolicy).
- Cross-chain destination intents (Wormhole NTT).
- Solver marketplace (guardian arbitrates competing PTBs).
- Rust port of guardian if SLA demands.

---

## 19. Open Questions (need user decision)

- **[OQ-1]** Guardian engine language for MVP: TypeScript only (faster) vs Rust microservice (production-grade)? *Recommendation: TS for MVP, port to Rust at v2 if solver marketplace ships.*
- **[OQ-2]** `IntentPolicy` ownership model: separate owned-vs-shared variants, or single shared object with `owner` field? *Recommendation: single shared with owner-gated mutation; simpler invariants.*
- **[OQ-3]** `AdminCap` for `GuardianRegistry`: single key for hackathon vs 2-of-3 multi-sig from day 1? *Recommendation: single key on testnet, multi-sig before mainnet.*
- **[OQ-4]** Token registry source-of-truth: pure on-chain `CoinMetadata` reads with off-chain cache, or governed `intentbridge::registry` allowlist? *Recommendation: on-chain `CoinMetadata` + off-chain TTL cache; avoid governance overhead.*
- **[OQ-5]** LLM provider for MVP: Claude (better tool-use), GPT-4o (cheaper), or both behind a router? *Recommendation: Claude-only for MVP; abstract behind a `LLMProvider` interface so swap is trivial.*
- **[OQ-6]** Walrus in MVP or v1? *Recommendation: v1. MVP demo uses on-chain risk-card hash only; explicitly call this out as a Sui-stack expansion path during the pitch.*
- **[OQ-7]** Per-tx cap unit: USD-equivalent (needs price oracle) or per-coin u64? *Recommendation: per-coin u64 for MVP (deterministic, no oracle in cap path); USD-cap is a v1 feature using Pyth.*

---

## 20. References

- Business spec: `BUSINESS_SPEC.md` (this repo).
- Sui v1.72.2 release notes / Protocol 124 changes.
- DeepBook v3 docs: `https://docs.sui.io/standards/deepbookv3`.
- Pyth on Sui: `https://docs.pyth.network/price-feeds/use-real-time-data/sui`.
- Walrus: `https://docs.walrus.xyz`.
- Mysten Labs `@mysten/sui` SDK (Transaction API).

---

*End of spec v0.1. Resolve OQs → cut v0.2 → begin `sui-developer` for `policy.move`.*
