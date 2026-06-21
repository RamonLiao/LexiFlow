# IntentBridge Judge Demo — Runbook

The windshield for Agentic DeFi: plain-English risk card vs raw blind-sign hex, with
on-chain enforcement that blocks any tampered/expired/replayed intent. All 4 flows
run live on Sui testnet through the user's own wallet (sign-only) relayed via gRPC.

## One-time setup

1. **Import the demo deployer key into a browser wallet** (Sui Wallet / Slush) and
   select testnet. The connected address MUST equal `deepbook-config.json` `sender`
   (`0x1509…bc4c`) — it owns the IntentPolicy and the intent_hash binds it.
   - Export from CLI: `sui keytool export --key-identity 0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c --json`
2. **Fund it** with a few testnet SUI (happy fills cost gas; tamper/expired/replay are
   real txs that abort on-chain and still cost gas).

## Run

```bash
# terminal 1 — Guardian service (verdict signer + gRPC relay)
cd demo/server && npm install && npm start      # http://localhost:8787

# terminal 2 — web HUD
cd demo/web && npm install && npm run dev        # http://localhost:5173
```

Open http://localhost:5173, connect the deployer wallet (green chip = correct
address; red "not policy owner" = wrong account).

## Demo script (the 4 flows)

1. **happy** → wallet prompt → `✅ FILLED · +10000000 DEEP` + Suiscan link. The risk
   card (right, lit green) shows the plain-English intent; the blind-sign panel (left,
   dim/foggy) shows the opaque bytes a wallet would otherwise make you sign.
2. **tamper** → `❌ BLOCKED · …EIntentHashMismatch`. Same enclave signature, but the
   PTB recipient was swapped to an attacker → on-chain hash re-derivation rejects it.
   *This is the money shot: signing pins the whole intent; post-sign tampering fails.*
3. **expired** → `❌ BLOCKED · …intent expired`. Verdict carries a past expiry.
4. **happy** again (re-arms the replay cache), then **replay** → `❌ BLOCKED ·
   …EIntentHashMismatch`. The reused verdict carries the *old* nonce, but the policy's
   `next_seq` already advanced on the prior fill, so the on-chain hash re-derivation
   (which folds in the current nonce) no longer matches — nonce monotonicity is the
   primary replay defense here; the consumed-hash set is belt-and-suspenders behind it.

## Verification status (as built)

- ✅ Offline: lib unit tests, guardian + broadcast tests, buildTx test, `npm run build`.
- ✅ Live (CLI, read-only sim): `e2e_testnet_swap.mjs` happy simulates a 10 DEEP fill;
  tamper aborts.
- ⏳ Live (browser wallet) — DO THESE BEFORE JUDGING: the 4 flows above. The first
  real end-to-end `/broadcast` relay happens here (deferred from backend Plan 1).

## Fallback if the network/wallet misbehaves on stage

Run the CLI driver instead — same contract logic, no browser:
`cd move/intentbridge && node scripts/e2e_testnet_swap.mjs --mode happy-path`
(add `--execute` for a real fill), and `--mode tamper|expired|replay`.
