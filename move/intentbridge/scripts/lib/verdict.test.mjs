// move/intentbridge/scripts/lib/verdict.test.mjs
import { strict as assert } from 'node:assert';
import { genVerdict } from './verdict.mjs';

// Golden vector: same inputs the testnet path uses, fixed issued/expiry so the
// hash + signature are deterministic. Values mirror gen_all.mjs TESTNET shape.
const o = {
  schemeVer: 1,
  sender: '0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c',
  typeIn: '0000000000000000000000000000000000000000000000000000000000000002::sui::SUI',
  typeOut: '5bebd68fff8042477c4f6d3be8f2eeea0d7251336660f65f36db4337a9a904c8::deep::DEEP',
  amountIn: 100_000_000n, minOut: 0n,
  recipient: '0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c',
  maxSlippageBps: 100, intentExpiryMs: 9_999_999_999n, nonce: 0n,
  issuedMs: 1_000n, expiryMs: 2_000n,
};
const v = genVerdict(o);
assert.equal(typeof v.intentHash, 'string');
assert.equal(v.intentHash.length, 64, '32-byte blake2b hash as hex');
assert.equal(v.signature.length, 128, '64-byte ed25519 sig as hex');
assert.equal(v.decision, 0);
assert.equal(v.enclaveVer, '0');
// Determinism: same input → identical hash + signature.
assert.deepEqual(genVerdict(o), v, 'genVerdict must be pure/deterministic');
console.log('PASS verdict.test.mjs');
