// demo/server/guardian.test.mjs
import { strict as assert } from 'node:assert';
import { loadConfig } from '../../move/intentbridge/scripts/lib/config.mjs';
import { buildVerdictFor } from './guardian.mjs';

const cfg = loadConfig();
const now = 1_900_000_000_000n;

// happy: honest verdict, future expiry, risk card PASS
const h = buildVerdictFor({ cfg, mode: 'happy', nonce: 5n, now, lastSuccessful: null });
assert.equal(h.verdict.intentHash.length, 64);
assert.equal(h.riskCard.decision, 'PASS');
assert.ok(BigInt(h.intentParams.intentExpiryMs) > now, 'happy expiry in future');
assert.equal(h.riskCard.nonce, '5');

// expired: intentExpiryMs strictly in the past
const e = buildVerdictFor({ cfg, mode: 'expired', nonce: 5n, now, lastSuccessful: null });
assert.ok(BigInt(e.intentParams.intentExpiryMs) < now, 'expired expiry in past');

// replay: returns the cached last-successful verdict verbatim
const cached = { verdict: h.verdict, intentParams: h.intentParams };
const r = buildVerdictFor({ cfg, mode: 'replay', nonce: 6n, now, lastSuccessful: cached });
assert.equal(r.verdict.intentHash, h.verdict.intentHash, 'replay reuses consumed hash');

console.log('PASS guardian.test.mjs');
