// move/intentbridge/scripts/lib/buildSwapTx.test.mjs
import { strict as assert } from 'node:assert';
import { buildSwapTx, hexToBytes } from './buildSwapTx.mjs';

assert.deepEqual(Array.from(hexToBytes('0xdead')), [0xde, 0xad]);

const cfg = {
  PACKAGE_ID: '0x1', REGISTRY_ID: '0x2', ENCLAVE_ID: '0x3', POLICY_ID: '0x4', POOL_ID: '0x5',
  BASE_TYPE: '0000000000000000000000000000000000000000000000000000000000000002::sui::SUI',
  QUOTE_TYPE: 'abc::deep::DEEP', DEEP_TYPE: 'abc::deep::DEEP',
  SENDER: '0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c',
  RECIPIENT: '0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c',
  AMOUNT_IN: 100_000_000n, MAX_SLIPPAGE_BPS: 100,
};
const verdict = {
  intentHash: 'aa'.repeat(32), decision: 0, severity: 0, riskCardHash: '55'.repeat(32),
  checksBitmap: 0, issuedMs: '1000', expiryMs: '2000', enclaveVer: '0', signature: 'bb'.repeat(64),
};
const tx = buildSwapTx({ cfg, verdict, params: { minOut: 0n, recipient: cfg.RECIPIENT, intentExpiryMs: 9_999_999_999n } });
// The builder returns a Transaction; serializing it must not throw and must encode
// the moveCall target. (Full shared-version resolution happens at submit time.)
const json = tx.getData();
const calls = json.commands.filter(c => c.MoveCall);
assert.ok(calls.some(c => c.MoveCall.function === 'swap_base_to_quote'), 'has swap call');
console.log('PASS buildSwapTx.test.mjs');
