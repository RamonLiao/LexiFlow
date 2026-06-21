// demo/web/src/buildTx.test.ts
import { strict as assert } from 'node:assert';
import { buildForMode, ATTACKER_ADDR, type Cfg } from './buildTx';

const cfg: Cfg = {
  PACKAGE_ID: '0x1', REGISTRY_ID: '0x2', ENCLAVE_ID: '0x3', POLICY_ID: '0x4', POOL_ID: '0x5',
  BASE_TYPE: '0000000000000000000000000000000000000000000000000000000000000002::sui::SUI',
  QUOTE_TYPE: 'abc::deep::DEEP', DEEP_TYPE: 'abc::deep::DEEP',
  SENDER: '0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c',
  RECIPIENT: '0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c',
  AMOUNT_IN: 100_000_000n, MAX_SLIPPAGE_BPS: 100,
};
const verdict = { intentHash: 'aa'.repeat(32), decision: 0, severity: 0, riskCardHash: '55'.repeat(32),
  checksBitmap: 0, issuedMs: '1000', expiryMs: '2000', enclaveVer: '0', signature: 'bb'.repeat(64) };
const intentParams = { minOut: '0', recipient: cfg.RECIPIENT, intentExpiryMs: '9999999999', nonce: '0' };

// happy: recipient = honest
const happy = buildForMode({ cfg, mode: 'happy', verdict, intentParams });
const hCall = happy.getData().commands.find((c: any) => c.MoveCall);
assert.ok(hCall, 'happy has move call');

// tamper: recipient = attacker (verdict unchanged). The recipient is a BCS pure
// input (base64 in getData) — decode each pure input and look for the attacker bytes.
const tamper = buildForMode({ cfg, mode: 'tamper', verdict, intentParams });
const attackerHex = ATTACKER_ADDR.replace(/^0x/, '');
const inputs = tamper.getData().inputs as Array<{ Pure?: { bytes: string } }>;
const carriesAttacker = inputs.some(
  (i) => i.Pure && Buffer.from(i.Pure.bytes, 'base64').toString('hex') === attackerHex,
);
assert.ok(carriesAttacker, 'tamper PTB carries attacker recipient as a pure address arg');

// happy with the same verdict must NOT carry the attacker address.
const happy2 = buildForMode({ cfg, mode: 'happy', verdict, intentParams });
const happyInputs = happy2.getData().inputs as Array<{ Pure?: { bytes: string } }>;
assert.ok(
  !happyInputs.some((i) => i.Pure && Buffer.from(i.Pure.bytes, 'base64').toString('hex') === attackerHex),
  'happy PTB must not carry the attacker recipient',
);
console.log('PASS buildTx.test.ts');
