# LexiFlow 🌊💬

**Natural-Language to Sui PTB Compiler with a Plain-English Guardian Layer**

*Sui Overflow 2026 Hackathon — Track 0: Agentic Web (Sub-track 3: Intent Engine)*

---

## 🚨 The Pain Point: Blind-Signing and Raw Transaction Complexity

DeFi UX is notoriously complex. Users and Web2 platforms face opaque signature prompts (raw `0x...` hex blobs or unparsed Move call structures) that lead to habituated blind-signing. Empirical studies show that **nearly 95% of users blind-sign** transactions they do not comprehend, which has historically caused millions in exploit losses (e.g. Radiant Capital’s $58M exploit). 

While modern intent engines (such as CoW Swap and UniswapX) optimise routing, they still surface raw token parameters and slippage sliders, completely ignoring user comprehension. Additionally, relying solely on LLMs to generate transactions is highly dangerous due to potential hallucinations, prompt injections, and missing slippage controls. 

**DeFi needs a windshield: an autonomous compiler that translates intents, backed by a safety guardian that talks back to the user.**

---

## 💡 The Solution: LexiFlow

LexiFlow translates natural-language commands (e.g. *"Move my idle USDC from Scallop to Navi, capping exposure to any single pool at 30%"*) into secure, atomic Sui Programmable Transaction Blocks (PTBs). It checks every generated PTB against a strict, on-chain safety policy before execution, presenting users with a **plain-English risk card**.

```mermaid
graph TD
    A[User Natural Language Input] -->|NLP Parser| B[Sui PTB IR Compiler]
    B -->|Generates PTB| C[LexiFlow Guardian]
    C -->|Simulates & Analyses| D{Risk Check: Stale Oracle, Thin Pool, Slippage?}
    D -->|Passed| E[Plain-English Risk Card & Confirm]
    D -->|Failed / Flagged| F[Warn User & Suggest Alternate Route]
    E -->|zkLogin Signing| G[Atomic Execution on Sui]
```

### Key Features:
1. **Natural-Language to PTB Compiler**: Translates user intent into complex, multi-leg transaction blocks atomically.
2. **Deterministic Guardian Layer**: Inspects PTBs for 4+ risk classes:
   * **Oracle Age**: Rejects stale oracle feeds (>60 seconds).
   * **Pool Concentration**: Warns if a routing pool has highly concentrated liquidity from a single LP.
   * **Slippage Tolerances**: Enforces strict boundaries to prevent front-running.
   * **Fee Anomalies**: Detects excessive gas or swap fee spikes.
3. **zkLogin Onboarding**: Eliminates seed phrases and browser extensions. Web2 users can authenticate via Google, making Web2 payouts and retail DeFi accessible in seconds.
4. **White-Label SDK**: A simple developer SDK for Web2 platforms to integrate secure stablecoin and yield settlement with a single line of code: `LexiFlow.execute("pay $100 USDC to address X")`.

---

## 🛠️ Architecture

*   **Compiler (NLP-to-PTB)**: Python service parsing unstructured English text, compiling it into Sui PTB Intermediate Representation (IR).
*   **On-Chain Guardian (Sui Move)**: A Move policy object holding strict execution constraints (per-tx caps, recipient whitelists) that the off-chain compiler cannot bypass.
*   **Off-Chain Simulator**: Simulates proposed PTBs in a local sandbox to verify gas, fees, and state changes before asking for signatures.
*   **User Interface**: Next.js dApp integrating Mysten’s `dapp-kit` and zkLogin, displaying readable risk cards and transaction previews.

---

## 🏆 Hackathon MVP Demo Scope

1.  **Intent Parsing**: User types a swap or cross-protocol rebalance command in plain English.
2.  **Guardian Warning**: The engine simulates the transaction, detecting and highlighting a thin liquidity pool or a stale oracle feed.
3.  **Risk Card Preview**: The user is presented with a non-jargon, plain-English summary of the trade and its risks.
4.  **Atomic Execution**: The user signs using zkLogin, executing the transaction atomically on Sui.

---

## 🚀 Getting Started

*(Detailed guides on running the local parser and deploying the Move package will be added here during the build phase).*
