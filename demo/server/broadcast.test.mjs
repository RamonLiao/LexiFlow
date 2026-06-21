// demo/server/broadcast.test.mjs
import { strict as assert } from 'node:assert';
import { parseEffects } from './effects.mjs';

// success-shaped wrapped gRPC result
const ok = { Transaction: { digest: '0xabc',
  effects: { status: { success: true } },
  balanceChanges: [{ coinType: '0x…::deep::DEEP', amount: '10000000' }],
  events: [{ eventType: 'pkg::receipt::IntentExecuted', json: { amount_in: '100000000', amount_out: '10000000' } }] } };
const a = parseEffects(ok);
assert.equal(a.success, true);
assert.equal(a.digest, '0xabc');
assert.equal(a.abort, null);
assert.equal(a.intentExecuted.amount_out, '10000000');

// abort-shaped result
const bad = { FailedTransaction: { effects: { status: { success: false, error: 'MoveAbort … EIntentHashMismatch …' } } } };
const b = parseEffects(bad);
assert.equal(b.success, false);
assert.ok(b.abort.includes('EIntentHashMismatch'));
console.log('PASS broadcast.test.mjs');
