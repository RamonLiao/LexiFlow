# IntentBridge

**One-line pitch:** Natural-language → Sui PTB compiler with a plain-English guardian risk layer; white-label SDK for Web2 fintech.

**Problem it solves:** Users can't read PTBs; Web2 platforms can't ship DeFi safely. Existing intent engines lack a guardian check.

**Core mechanism:** Text → LLM → PTB IR → guardian inspects slippage, concentration, stale pool, fee → plain-language risk card → explicit confirm → sign via zkLogin.

**Why this track:** Hits Sub-track 3 Intent Engine must-haves (text→PTB→execution, human-readable preview, ≥2 risk classes, explicit confirm). Handbook explicitly rejects swap-bots without guardian — this is the guardian.

**Win probability:** 78
- Strong UX score, clear "why Sui" via PTB atomicity + zkLogin. SDK angle gives Real-World moat. Demoability excellent.

**Key risks:** LLM hallucination in PTB generation; guardian heuristics may feel shallow to judges; intent-engine space is crowded (Enso, Wayfinder).

**Required Sui primitives:** PTBs, zkLogin, Move objects for guardian policy, DeepBook for routing.

**MVP scope:** Web demo: type "swap 100 USDC to SUI under 1% slippage" → preview PTB → guardian flags stale oracle / thin pool → confirm → execute on testnet.
