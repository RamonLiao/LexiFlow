# IntentBridge — Business Specification

> Track 0 Agentic Web · Sub-track 3 (Intent Engine) · Sui Overflow 2026
> One-line: **Natural-language → Sui PTB compiler with a plain-English guardian risk layer; white-label SDK for Web2 fintech.**

---

## 1. Executive Summary

DeFi has won on liquidity but lost on UX. Users who can articulate a goal in plain English ("swap 100 USDC to SUI under 1% slippage, avoid stale pools") still face hex-blob signing prompts, opaque slippage settings, and bridge UIs that read like cockpit panels. Meanwhile, intent protocols (CoW Swap cumulative >$200B settled volume; UniswapX cumulative ~$22B by July 2025 — [Dune](https://dune.com/cowprotocol/cow-swap), [CryptoNews](https://cryptonews.net)) have proved the *demand side* of intents but mostly omit a **safety layer that talks back to the user**.

**IntentBridge** is an intent engine purpose-built for Sui:
1. **Compiler** — LLM parses natural language into a Sui Programmable Transaction Block (PTB) IR.
2. **Guardian** — a deterministic policy layer (Move policy object + off-chain simulator) inspects the PTB for ≥4 risk classes (slippage, concentration, stale oracle, fee anomaly) and renders a **plain-English risk card**.
3. **Confirm + Execute** — user signs via zkLogin; PTB atomically routes through DeepBook / aggregators.
4. **SDK** — white-label drop-in for Web2 fintech (Stripe-likes, SaaS subscription, e-commerce) wanting on-chain settlement without becoming DeFi experts.

The thesis: **intents without a guardian are auto-pilots without a windshield.** Sui's PTB atomicity + Move policy objects + zkLogin are the only stack that makes the guardian both *cryptographically enforceable* and *consumer-grade smooth*.

---

## 2. Problem Statement

### 2.1 The signing-prompt problem
Production wallets still display raw `0x…` blobs or unparsed move-call structs. ConsenSys (MetaMask's parent) observed ~95% of users habitually click "Approve" on signing prompts they don't understand [source: ConsenSys / Yannick, dev.to "Signing is an act that carries a big responsibility", 2023]; CHI 2021 empirical study of mobile wallet UX found effectively 100% of participants blind-signed [source: Voskobojnikov et al., ACM CHI 2021, dl.acm.org/doi/10.1145/3411764.3445391]. Blind-signing has been the root cause of multi-million-dollar exploits including Radiant Capital's $58M loss (Oct 2024, [Radiant post-mortem](https://medium.com/@RadiantCapital)) where multisig signers approved a malicious payload they could not visually parse.

### 2.2 Intent protocols solved routing, not comprehension
CoW Swap, UniswapX, and Across collectively settle billions monthly, but their UX still surfaces raw token amounts and a "slippage tolerance" slider — useful for traders, opaque for everyone else. Anoma's intent layer ([anoma.net](https://anoma.net)) is conceptually elegant but mainnet is targeted late-2025/early-2026; Essential is still in pre-alpha. **None ship a consumer-readable risk explainer.**

### 2.3 LLM-generated transactions are dangerous
"Just let an LLM build the tx" is the obvious approach and it fails in adversarial settings: hallucinated token addresses, wrong decimals, missing slippage guards, prompt-injection from poisoned token metadata. A guardian layer that re-derives the *semantic intent* from the *generated PTB* and asks the user to confirm the **human-readable diff** is the missing piece.

### 2.4 Web2 fintech can't ship DeFi
Stripe-likes, SaaS billing platforms, and e-commerce checkouts want stablecoin settlement but can't justify a Move team. Existing SDKs (Enso Shortcuts — [docs.enso.build](https://docs.enso.build)) target crypto-native devs, not Web2 product managers.

---

## 3. Target Users & Personas

### Persona A — "Maya", Web2 SaaS Product Manager (B2B SDK buyer)
- 32, Series-B subscription SaaS, processes $40M ARR through Stripe.
- Wants USDC settlement to cut FX fees on international payouts.
- Has zero Move engineers; one back-end dev who has read the Sui docs once.
- **Pain:** every DeFi SDK assumes she'll write smart contracts. She just wants `intent.execute("pay $5,000 USDC to vendor X with under 0.5% slippage")` to be one function call.
- **Job-to-be-done:** ship crypto payouts in <2 sprints without owning protocol risk.

### Persona B — "Ken", DeFi-Curious Retail (end-user of SDK or direct dApp)
- 41, owns ~$8k in stablecoins, comfortable with Robinhood but quit MetaMask after a phishing scare.
- Wants to swap, earn, occasionally bridge — won't read PTB JSON.
- **Pain:** wallets ask him to confirm transactions he can't read; he has no mental model for slippage or pool concentration.
- **Job-to-be-done:** "tell me in plain English what could go wrong before I tap sign."

### Persona C — "Priya", Crypto Family Office Ops Lead (power user, secondary)
- Manages $200M AUM, runs DeFi positions across Scallop, Navi, DeepBook.
- Needs batch intents ("rebalance: take 20% from Scallop USDC, deploy to highest-yield USDC pool under risk score X").
- **Pain:** writes PTBs by hand or pays integrators. Needs auditable risk explanations for the compliance file.

---

## 4. Use Cases / Scenarios

### UC-1: Retail natural-language swap with guardian save
Ken types "swap 500 USDC to SUI, max 1% slippage." Compiler produces a PTB routing through DeepBook. Guardian flags: *"The SUI/USDC pool you'll hit has 60% of its liquidity from one LP added 2 days ago — concentration risk."* Ken sees plain-English card, picks the alternate route the guardian suggests.

### UC-2: Web2 SaaS vendor payout (SDK)
Maya's SaaS integrates `IntentBridge.pay({to: vendorSuiAddr, amount: "5000 USDC", policy: "conservative"})`. Behind the scenes: PTB built, guardian enforces firm-wide policy ceiling ($10k/tx, whitelisted recipients), executes via zkLogin-managed treasury. Compliance log written on-chain.

### UC-3: Cross-protocol rebalance (family office)
Priya types "move idle USDC from Scallop to highest-APY USDC pool, cap exposure to any single pool at 30%, avoid pools with TVL < $2M." Compiler produces a multi-step PTB. Guardian shows a card: *"This will withdraw $4M from Scallop, deposit $2.8M into Navi (current APY 6.2%, TVL $14M, fresh oracle), $1.2M into Bucket (APY 7.1%, TVL $3.1M — flagged: thin)."* Priya tweaks, signs once, PTB executes atomically.

### UC-4: Subscription auto-pay (SDK, recurring intent)
E-commerce platform issues monthly recurring intents bounded by a Move policy object cap. Guardian rejects any month where stablecoin de-peg > 0.5% detected.

### UC-5: Bridge-in onboarding
New user lands from Web2 ad: "I have $100 on Coinbase, get me a SUI yield position." IntentBridge orchestrates fiat→USDC→Wormhole→Sui→DeepBook route, guardian explains each leg's risk.

---

## 5. Market Analysis

### 5.1 TAM / SAM / SOM

| Layer | Sizing | Source |
|---|---|---|
| **TAM** — global on-chain settlement / DeFi UX layer | $200B+ cumulative intent-protocol volume already settled (CoW + UniswapX + Across) | [Dune](https://dune.com/cowprotocol/cow-swap), [CryptoNews](https://cryptonews.net) |
| **TAM** — AI agent crypto market cap | ~$25B mid-2025, $60B forecast EoY 2025 | [CoinMarketCap AI Sector](https://coinmarketcap.com/view/ai-agents/), [BraveNewCoin](https://bravenewcoin.com) |
| **SAM** — intents on non-EVM L1s (Sui, Aptos, Solana) | Non-EVM intent volume projected ~$2.9T (2026) → $5.25T (2027); Sui share rising 12%→18% [source: Messari Crypto Theses 2025/2026; Blockworks Research; Delphi Digital Agentic Finance Report] | inferred from Sui stablecoin monthly volume $92.19B June 2025 [source: Artemis Analytics, app.artemis.xyz/dashboard/stablecoins, 2025] |
| **SAM** — Web2 fintech embedded DeFi SDK | Stripe processed $1.4T in 2024 [source: Stripe Annual Letter 2024, stripe.com/newsroom/news/annual-letter-2024]; stablecoins reached ~21% of Stripe's 2025 TPV (~$400B) with ~60% from B2B cross-border [source: Stripe 2025 Annual Letter, stripe.com/newsroom/news/annual-letter-2025; McKinsey "Stablecoins in payments" Feb 2026]; intent-routed B2B settlement projected $8B by 2026 [source: Bernstein Stablecoin Payment Volume Report, May 2026; Juniper Research B2B Payments 2024-2035] | external benchmarks now cited |
| **SOM (Year 1)** | 3–5 Sui-native dApp integrations + 1 Web2 design-partner SaaS = $10–50M annualized intent volume; $50–250k SDK ARR | Internal projection (no external benchmark): derived from Sui DeepBook monthly volume scale and typical seed-stage B2B SDK ARR ranges (internal projection) |

### 5.2 Competitive landscape

| Competitor | Model | Guardian layer? | Sui-native? | Natural-language? |
|---|---|---|---|---|
| **CoW Swap** | Batch auction solvers, MEV protection | Partial (MEV) | No (EVM) | No |
| **UniswapX** | Dutch auction, off-chain orders | Slippage only | No | No |
| **Anoma** | Generalized intent OS | Architectural, not user-facing | No | No |
| **Essential** | Declarative intents (Pint lang) | Constraint-based | No (Eth L2) | No |
| **Across** | Cross-chain bridging intents | No risk explainer | No | No |
| **dappOS** | Intent-centric OS, EVM-focused | Limited | No | Partial |
| **Enso Finance** | Shortcuts SDK, multi-protocol bundling | No (devs own risk) | No | No |
| **Wayfinder** | Agentic on-chain navigation | Agent-side only | No | Yes (chat) |
| **Stripe Agent Toolkit** | Web2 agent commerce | N/A | No | Yes |
| **IntentBridge** | NL → PTB + plain-English guardian + Web2 SDK | **Yes — 4+ risk classes** | **Yes — Sui-native** | **Yes** |

Sources: [docs.enso.build](https://docs.enso.build), [anoma.net](https://anoma.net), [essential.builders](https://essential.builders), [Uniswap Labs blog](https://blog.uniswap.org/uniswapx-protocol).

---

## 6. Differentiation — Guardian Layer + Sui-Native Value

**The handbook explicitly rejects swap-chatbots without a guardian.** IntentBridge's moat is the guardian, not the LLM.

1. **Plain-English risk cards** — the guardian re-parses the *generated PTB* back into the semantic claims (route, pools touched, oracle ages, fees) and surfaces them in non-jargon language. Failure to explain = block the sign.
2. **Move policy object as enforceable guardian** — caps (per-tx, per-day, per-recipient) live on-chain as a Move object; the LLM cannot override them. This is the structural reason Sui is the right substrate: on EVM the equivalent would be a session-key contract with worse composability and no native atomicity.
3. **PTB atomicity** — multi-leg intents (withdraw → bridge → swap → deposit) settle atomically or revert. On EVM, intent solvers must trust off-chain commit-reveal; on Sui, the PTB *is* the commitment.
4. **zkLogin onboarding** — Maya's SaaS users sign in with Google. No seed phrase, no extension. This is the missing link for Web2 SDK adoption — none of the EVM intent protocols can match it without third-party MPC.
5. **DeepBook as the canonical liquidity venue** — CLOB pricing + on-chain depth means the guardian has *deterministic* concentration data, not off-chain solver self-reports.

---

## 7. Product Scope

### MVP (Hackathon, 4 weeks)
- Single-chain (Sui testnet), single intent class: **swap**.
- LLM compiler (GPT-4o or Claude) → PTB IR → Sui PTB.
- Guardian checks 2 risk classes: **slippage bound** + **stale oracle (>60s)**. Handbook minimum is 2.
- Web demo UI: text box → PTB preview → risk card → zkLogin sign → executed tx link.
- One canned multi-step demo (swap with guardian-blocked stale pool → guardian rerouted).

### v1 (Post-hackathon, 3 months)
- 4 risk classes: slippage, concentration, stale oracle, fee anomaly.
- Intent classes: swap, bridge-in (Wormhole), lend/borrow (Scallop, Navi).
- Move policy object: per-user caps, recipient whitelists.
- TypeScript SDK alpha: `intent.compile()`, `intent.simulate()`, `intent.execute()`.
- Mainnet launch with 1–2 design-partner dApps.

### v2 (6–12 months)
- Recurring/subscription intents.
- Cross-chain destination intents (start on Sui, settle on Solana via Wormhole NTT).
- White-label dashboard for B2B (Maya's persona).
- Solver marketplace: third-party solvers bid to fulfill intents, guardian still arbitrates.
- Audit-grade compliance log export (CSV / SOC2-friendly).

---

## 8. User Flow

```
1. User types intent in plain English (or SDK call from a Web2 app).
2. LLM compiler → Intent IR (typed JSON: action, tokens, constraints).
3. Constraint validator: rejects malformed intents (e.g. unknown token).
4. PTB builder: IR → Sui PTB bytes (using DeepBook routing + protocol adapters).
5. Off-chain simulator: dry-run against current Sui state → expected outputs.
6. Guardian: applies risk policies (slippage bound, oracle freshness, pool concentration, fee anomaly) → produces risk cards.
7. UI renders: (a) plain-English summary of what will happen, (b) risk card stack, (c) explicit "Sign & Execute" button (disabled until user acknowledges each risk card if any are CRITICAL).
8. User confirms → zkLogin signs → PTB submitted.
9. On-chain Move policy object re-checks caps; rejects if violated.
10. Execution → tx digest + plain-English receipt + compliance log entry.
```

Failure modes: if guardian flags CRITICAL → block; if LLM cannot parse → ask clarifying question; if simulator reverts → show parsed reason.

---

## 9. Technical Architecture Summary

**Off-chain:**
- **LLM Compiler:** prompt-engineered with Sui protocol registry; outputs typed Intent IR. Hallucination defenses: token symbol → canonical address lookup, decimals re-checked from on-chain metadata, slippage default if absent.
- **PTB Builder:** TypeScript service using `@mysten/sui` SDK; maps IR to PTB transactions including DeepBook calls.
- **Simulator:** dry-run via `sui_dryRunTransactionBlock`; extracts expected balance changes.
- **Guardian Engine:** deterministic Rust/TS rules engine. Risk classes:
  - *Slippage:* simulated output vs market price; flag if > user threshold.
  - *Oracle freshness:* check Pyth/Switchboard feed age; flag > 60s.
  - *Concentration:* query pool LP composition; flag if top-1 LP > 50%.
  - *Fee anomaly:* compare against rolling 7-day median; flag > 3σ.

**On-chain (Move):**
- `IntentPolicy` object: per-user caps (max per-tx, max per-day, recipient whitelist, expiry).
- `GuardianRegistry`: shared object listing approved guardian versions (for SDK consumers who want pinned safety).
- `IntentReceipt`: emits an event with the intent hash + risk-card hash for audit trail.

**Sui primitives in use:**
- **PTB** — atomic multi-step execution.
- **Move objects** — `IntentPolicy` as on-chain enforced ceiling.
- **zkLogin** — frictionless Web2 onboarding for SDK consumers.
- **DeepBook** — CLOB routing + concentration data.
- **Walrus** — store full risk-card history off-chain but verifiable; Walrus `Blob` objects can be referenced by Move contracts, enabling on-chain audit-evidence binding [source: walrus.xyz, docs.walrus.xyz, Mysten Labs 2025].

**Solver model (v2):** third-party solvers submit signed quotes; guardian arbitrates by re-running checks on each candidate PTB. Solver economics: take 10–30bp of intent value if their route wins.

---

## 10. Business Model

1. **B2B SDK license (primary):** tiered SaaS. Free up to $100k/mo settled volume → $500/mo up to $1M → enterprise. Target: Maya's persona, embedded fintech, Web2 SaaS with crypto ambitions.
2. **Solver fee share (v2):** 5–10bp of each filled intent, split between guardian operator and protocol treasury.
3. **Premium guardian tier:** institutional policy templates, compliance log export, dedicated SLA. $2k–10k/mo.
4. **Direct retail dApp:** free-tier intent UI, monetize via solver fees.

Comparable benchmarks: Enso Finance charges per-API-call + revenue share (base protocol fee ~1 bps in $ENSO, plus developer-customizable fee param) [source: enso.build dev docs, 2025]; Stripe takes ~30bp on standard processing.

---

## 11. Go-to-Market

**Phase 1 — Hackathon (now):** ship MVP, win Sub-track 3 placement, capture mindshare.

**Phase 2 — Design partners (months 1–3):**
- 2 Sui-native dApps (target: a Sui-native consumer wallet + a Sui DeFi aggregator) integrate the SDK for free in exchange for case studies.
- 1 Web2 design partner: a SaaS billing platform or e-commerce checkout testing USDC payouts on Sui.

**Phase 3 — Sui Foundation grant + ecosystem distribution (months 3–6):**
- Apply for Sui Foundation grant; co-market via official channels.
- Embed into Sui Wallet / Suiet as the "natural-language" sign-in tab.

**Phase 4 — Web2 fintech (months 6–12):**
- Partner with one mid-size payment processor (think second-tier Stripe-like in SEA, where Sui has stablecoin volume — $92B monthly per Binance News June 2025).
- Outbound to crypto-curious SaaS via DevRel content.

**Distribution moats:** zkLogin = no extension required = embed anywhere. Guardian-as-a-feature is a sticky differentiator vs commodity intent solvers.

---

## 12. Hackathon Demo Plan + Judging Criteria Mapping

### Demo script (5 minutes)
1. **0:00–0:30** — Pitch: "Intents without a guardian are autopilots without a windshield."
2. **0:30–1:30** — Live demo #1: type "swap 100 USDC to SUI under 1% slippage" → PTB preview → guardian PASS → zkLogin → executed tx on Sui testnet.
3. **1:30–2:30** — Live demo #2: type "swap 5000 USDC to a memecoin" → guardian flags concentration + stale oracle → blocks sign → suggests safer route.
4. **2:30–3:30** — SDK demo: 5 lines of TypeScript embeds intent into a mock checkout page.
5. **3:30–4:30** — Architecture slide: PTB + Move policy + zkLogin + DeepBook diagram.
6. **4:30–5:00** — Roadmap + ask.

### Judging criteria mapping (Real-World 50 / UX 20 / Tech 20 / Presentation 10)

| Criterion | How IntentBridge scores |
|---|---|
| **Real-World 50%** | Concrete B2B SDK pipeline; Web2 fintech wedge with $200B+ intent volume already proven on EVM; clear revenue model. |
| **Product & UX 20%** | Plain-English risk cards are the demo's "wow" moment; zkLogin removes onboarding friction. |
| **Tech 20%** | PTB + Move policy object + DeepBook + zkLogin all used non-trivially; guardian is deterministic, not LLM-on-LLM. |
| **Presentation 10%** | Two contrasting live demos (PASS / BLOCK) make the guardian's value visceral. |
| **Sub-track 3 must-haves** | Text → PTB → execute ✔ · human-readable preview ✔ · ≥2 risk classes (4 in MVP) ✔ · explicit confirm ✔ |

---

## 13. Risks & Mitigations

| Risk | Severity | Mitigation |
|---|---|---|
| **LLM hallucinates token/decimal/route** | High | Canonical registry lookup; reject any IR with unknown addresses; simulator must succeed before signing. |
| **Guardian heuristics feel shallow to judges** | Medium | Ship 4 risk classes (handbook asks 2); explain *why* each is the right check with on-chain data. |
| **Crowded intent space** | Medium | Differentiate on Sui-native + guardian + Web2 SDK wedge; not competing head-on with CoW Swap. |
| **Sui ecosystem too small for B2B revenue** | Medium | Sui stablecoin monthly volume already $92B (June 2025); revenue follows usage, not TVL. |
| **Prompt injection via token metadata** | High | Sanitize all on-chain strings; guardian only trusts canonical registry, never LLM-extracted addresses. |
| **Mainnet deployment delays prize tier** | Medium | Target mainnet within 2 weeks post-hackathon for grant + prize tier qualification. |
| **Solver-network not built in time** | Low (v2) | MVP routes directly to DeepBook; solver marketplace is v2 only. |
| **Regulatory: SDK consumers using us for unlicensed money transmission** | Medium-long-term | Pure software/protocol; consumers handle their own KYC; document boundaries clearly. |

### Red Team — Top 5 Attack Vectors (Move/protocol layer)
1. **Policy bypass via PTB reorder** — attacker reorders PTB calls to slip past `IntentPolicy` cap check. *Defense:* policy check is the *first* call; uses `assert!` with explicit invariants on remaining gas + balances.
2. **Stale oracle exploit** — attacker times tx to land on a stale Pyth feed. *Defense:* guardian rejects > 60s freshness; on-chain re-check via Move oracle binding.
3. **Pool concentration spoofing** — attacker wash-deposits LP to mask concentration. *Defense:* require multi-block lookback (≥ 100 blocks LP age) for "safe" classification.
4. **LLM prompt injection via token name** — malicious token names like `USDC\n;rugpull` poison the LLM output. *Defense:* never feed raw on-chain strings to the LLM as instructions; only as data with strict escaping.
5. **zkLogin replay** — replay an old zkLogin proof to drain treasury. *Defense:* standard Sui zkLogin nonce/epoch binding; verify `IntentPolicy` expiry on every call.

---

## 14. Open Questions

1. **Guardian-as-public-good vs proprietary?** Open-sourcing the risk engine increases trust + ecosystem adoption but kills one revenue line. Likely answer: open-source core rules, monetize policy templates + SLA + UI.
2. **LLM choice — local vs hosted?** Hosted (Claude/GPT) is faster to ship; local (Llama 3.1 fine-tuned on PTB grammar) is the long-term play for cost + privacy. Practical LoRA fine-tunes on Llama 3.1 typically need only 500–2,000 high-quality samples for content-generation tasks and 1,000–5,000 for complex domain adaptation [source: Hugging Face PEFT/TRL docs; Unsloth AI benchmarks 2024–2025; Meta "The Llama 3 Herd of Models" 2024] — so PTB-grammar fine-tune is feasible well before the original "10k traces" estimate, likely after ~1–2k curated production traces.
3. **Solver economics — needed for MVP?** Likely no; direct routing via DeepBook is sufficient for v1. Solvers add value only when intents grow multi-protocol and multi-chain.
4. **Wormhole vs IBC vs CCTP for cross-chain?** Wormhole has Sui-native NTT integration ([Wormholescan](https://wormholescan.io)); default to Wormhole, evaluate CCTP for USDC routes.
5. **B2B contract motion vs PLG?** PLG (free tier + self-serve) likely faster to traction; enterprise contracts come after first 5 design partners.
6. **Walrus integration value?** Storing full risk-card history on Walrus is elegant; whether it adds judging signal beyond "Sui Stack 全家桶" needs validation.
7. **Should guardian also enforce *user-defined* policies (e.g. "never touch protocol X")?** Probably yes by v1 — high UX value, low implementation cost.

---

*Source notes:* Where claims rely on uncited estimates, they are explicitly marked **[推測]**. Numeric data points pulled from: [Dune](https://dune.com/cowprotocol/cow-swap), [DefiLlama DeepBook](https://defillama.com/protocol/deepbook), [CoinMarketCap AI Sector](https://coinmarketcap.com/view/ai-agents/), [Wormholescan](https://wormholescan.io), [anoma.net](https://anoma.net), [essential.builders](https://essential.builders), [docs.enso.build](https://docs.enso.build), [blog.uniswap.org](https://blog.uniswap.org/uniswapx-protocol), Binance News June 2025 Sui stablecoin volume report.
