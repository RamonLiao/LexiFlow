// move/intentbridge/scripts/lib/buildSwapTx.mjs
// Browser-safe: only @mysten/sui/transactions. This is the ONE verified PTB
// construction proven to produce a real fill (digest CEbD1nv…Pajq). Do not rewrite
// arg order / BCS pure types — they mirror router_deepbook::swap_base_to_quote.
import { Transaction } from '@mysten/sui/transactions';

const SUI_FRAMEWORK = '0x0000000000000000000000000000000000000000000000000000000000000002';
const CLOCK = '0x0000000000000000000000000000000000000000000000000000000000000006';

// Pure-JS hex decode (no Node Buffer) so this stays browser-safe under Vite.
export function hexToBytes(hex) {
  const h = hex.replace(/^0x/, '');
  const out = new Uint8Array(h.length >> 1);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(h.slice(i * 2, i * 2 + 2), 16);
  return out;
}

export function buildSwapTx({ cfg, verdict, params }) {
  const { minOut, recipient, intentExpiryMs, amountIn } = params;
  const amt = amountIn ?? cfg.AMOUNT_IN;
  const tx = new Transaction();
  tx.setSender(cfg.SENDER);
  tx.setGasBudget(50_000_000);

  const policy = tx.object(cfg.POLICY_ID);                                  // owned, &mut
  const [coinIn] = tx.splitCoins(tx.gas, [tx.pure.u64(amt)]);               // Coin<SUI> exact
  const deepCoin = tx.moveCall({                                           // zero Coin<DEEP>
    target: `${SUI_FRAMEWORK}::coin::zero`,
    typeArguments: [`0x${cfg.DEEP_TYPE}`],
  });
  const reg = tx.object(cfg.REGISTRY_ID);
  const enclave = tx.object(cfg.ENCLAVE_ID);
  const pool = tx.object(cfg.POOL_ID);
  const clock = tx.object(CLOCK);

  tx.moveCall({
    target: `${cfg.PACKAGE_ID}::router_deepbook::swap_base_to_quote`,
    typeArguments: [`0x${cfg.BASE_TYPE}`, `0x${cfg.QUOTE_TYPE}`],
    arguments: [
      policy, reg, enclave, pool, coinIn, deepCoin,
      tx.pure.vector('u8', Array.from(hexToBytes(verdict.intentHash))),
      tx.pure.u8(verdict.decision),
      tx.pure.u8(verdict.severity),
      tx.pure.vector('u8', Array.from(hexToBytes(verdict.riskCardHash))),
      tx.pure.u16(verdict.checksBitmap),
      tx.pure.u64(BigInt(verdict.issuedMs)),
      tx.pure.u64(BigInt(verdict.expiryMs)),
      tx.pure.u64(BigInt(verdict.enclaveVer)),
      tx.pure.vector('u8', Array.from(hexToBytes(verdict.signature))),
      tx.pure.u64(minOut),
      tx.pure.address(recipient),
      tx.pure.u16(cfg.MAX_SLIPPAGE_BPS),
      tx.pure.u64(intentExpiryMs),
      clock,
    ],
  });
  return tx;
}
