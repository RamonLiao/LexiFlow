// demo/server/guardian.test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { loadConfig } from '../../move/intentbridge/scripts/lib/config.mjs';
import { buildVerdictFor } from './guardian.mjs';

const cfg = loadConfig();
const now = 1_900_000_000_000n;

test('happy: honest verdict, future expiry, risk card PASS', () => {
  const h = buildVerdictFor({ cfg, mode: 'happy', nonce: 5n, now, lastSuccessful: null });
  assert.equal(h.verdict.intentHash.length, 64);
  assert.equal(h.riskCard.decision, 'PASS');
  assert.ok(BigInt(h.intentParams.intentExpiryMs) > now, 'happy expiry in future');
  assert.equal(h.riskCard.nonce, '5');
});

test('expired: intentExpiryMs strictly in the past', () => {
  const e = buildVerdictFor({ cfg, mode: 'expired', nonce: 5n, now, lastSuccessful: null });
  assert.ok(BigInt(e.intentParams.intentExpiryMs) < now, 'expired expiry in past');
});

test('replay: returns the cached last-successful verdict verbatim', () => {
  const h = buildVerdictFor({ cfg, mode: 'happy', nonce: 5n, now, lastSuccessful: null });
  const cached = { verdict: h.verdict, intentParams: h.intentParams };
  const r = buildVerdictFor({ cfg, mode: 'replay', nonce: 6n, now, lastSuccessful: cached });
  assert.equal(r.verdict.intentHash, h.verdict.intentHash, 'replay reuses consumed hash');
});

test('amountIn override flows into intentParams and changes intent_hash', () => {
  const base = { cfg, mode: 'happy', nonce: 1n, now: 1_000_000n, lastSuccessful: null };
  const normal = buildVerdictFor(base);
  const rogue = buildVerdictFor({ ...base, amountIn: 300_000_000n });
  assert.equal(normal.intentParams.amountIn, cfg.AMOUNT_IN.toString());
  assert.equal(rogue.intentParams.amountIn, '300000000');
  assert.notEqual(normal.verdict.intentHash, rogue.verdict.intentHash); // amount is bound
});
