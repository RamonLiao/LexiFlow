// demo/web/src/buildTx.ts
// Reuses the ONE verified PTB builder (Plan 1). Browser-safe.
// @ts-expect-error — shared .mjs lib outside the web/ root, no types emitted
import { buildSwapTx } from '../../../move/intentbridge/scripts/lib/buildSwapTx.mjs';
import type { Transaction } from '@mysten/sui/transactions';

export const ATTACKER_ADDR =
  '0xdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeefdeadbeef';

export type Cfg = {
  PACKAGE_ID: string; REGISTRY_ID: string; ENCLAVE_ID: string; POLICY_ID: string; POOL_ID: string;
  BASE_TYPE: string; QUOTE_TYPE: string; DEEP_TYPE: string;
  SENDER: string; RECIPIENT: string; AMOUNT_IN: bigint; MAX_SLIPPAGE_BPS: number;
};
export type Verdict = {
  intentHash: string; decision: number; severity: number; riskCardHash: string;
  checksBitmap: number; issuedMs: string; expiryMs: string; enclaveVer: string; signature: string;
};
export type IntentParams = { minOut: string; recipient: string; intentExpiryMs: string; nonce: string; amountIn: string };
export type Mode = 'happy' | 'tamper' | 'expired' | 'replay' | 'cap';

export function buildForMode({ cfg, mode, verdict, intentParams }:
  { cfg: Cfg; mode: Mode; verdict: Verdict; intentParams: IntentParams }): Transaction {
  // tamper: keep the honest verdict, but send to the attacker → on-chain hash mismatch.
  const recipient = mode === 'tamper' ? ATTACKER_ADDR : intentParams.recipient;
  return buildSwapTx({
    cfg,
    verdict,
    params: {
      minOut: BigInt(intentParams.minOut),
      recipient,
      intentExpiryMs: BigInt(intentParams.intentExpiryMs),
      amountIn: BigInt(intentParams.amountIn),
    },
  }) as Transaction;
}
