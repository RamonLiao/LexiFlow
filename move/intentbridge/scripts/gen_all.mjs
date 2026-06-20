// Deterministic IntentBridge test-vector generator.
// Run: cd move/intentbridge && node scripts/gen_all.mjs
// Deps: npm i @mysten/bcs @noble/hashes @noble/curves
//
// Mirrors the on-chain BCS layouts byte-for-byte:
//   - IntentPreimage  (sources/router_swap.move)  -> blake2b256 = intent_hash
//   - GuardianVerdict (sources/guardian.move)      -> verdict payload
//   - IntentMessage{intent:u8, timestamp_ms:u64, payload}  (sources/enclave.move
//     verify_signature) -> ed25519 message
// Enclave key: seed 0x42×32 (== guardian_tests K1, config_version 0).
import { bcs } from '@mysten/bcs';
import { blake2b } from '@noble/hashes/blake2.js';
import { ed25519 } from '@noble/curves/ed25519.js';

// --- fixed scenario (keep in sync with router_swap_tests.move) ---
const SCHEME_VER = 1;
const SENDER = '0x00000000000000000000000000000000000000000000000000000000000000a1';
const RECIPIENT = '0x00000000000000000000000000000000000000000000000000000000000000b2';
// Canonical type_name strings, verbatim from `debug_type_names` (Task 6 Step 1).
const TYPE_IN  = '0000000000000000000000000000000000000000000000000000000000000000::router_swap_tests::TIN';
const TYPE_OUT = '0000000000000000000000000000000000000000000000000000000000000000::router_swap_tests::TOUT';
const AMOUNT_IN = 1_000_000n;
const MIN_OUT = 900_000n;
const MAX_SLIPPAGE_BPS = 100;
const INTENT_EXPIRY_MS = 10_000n;

const SCOPE = 7;          // DEFAULT_INTENT_SCOPE in guardian.move
const ISSUED_MS = 1_000n;
const EXPIRY_MS = 2_000n; // expiry - issued = 1000 <= max_ttl 300000
const ENCLAVE_VER = 0n;   // == approved_config_version (0) in setup()
const SEVERITY = 0;
const CHECKS_BITMAP = 0;
const RISK_CARD_HASH = new Uint8Array(32).fill(0x55);

const ENCLAVE_SEED = new Uint8Array(32).fill(0x42);
const enclavePk = ed25519.getPublicKey(ENCLAVE_SEED);

// --- BCS schemas (mirror the Move struct field order exactly) ---
const Address = bcs.fixedArray(32, bcs.u8()).transform({
  input: (hex) => Array.from(Buffer.from(hex.replace(/^0x/, ''), 'hex')),
  output: (a) => a,
});
const IntentPreimage = bcs.struct('IntentPreimage', {
  scheme_ver: bcs.u8(),
  sender: Address,
  type_in: bcs.string(),
  type_out: bcs.string(),
  amount_in: bcs.u64(),
  min_out: bcs.u64(),
  recipient: Address,
  max_slippage_bps: bcs.u16(),
  intent_expiry_ms: bcs.u64(),
  nonce: bcs.u64(),
});
const GuardianVerdict = bcs.struct('GuardianVerdict', {
  intent_hash: bcs.vector(bcs.u8()),
  decision: bcs.u8(),
  severity: bcs.u8(),
  risk_card_hash: bcs.vector(bcs.u8()),
  checks_bitmap: bcs.u16(),
  issued_ms: bcs.u64(),
  expiry_ms: bcs.u64(),
  enclave_ver: bcs.u64(),
});
const IntentMessage = bcs.struct('IntentMessage', {
  intent: bcs.u8(),
  timestamp_ms: bcs.u64(),
  payload: GuardianVerdict,
});

const hx = (u8) => 'x"' + Buffer.from(u8).toString('hex') + '"';

// Emit one signed scenario. `decision`/`amount_in`/`nonce` vary per test row.
function emit(label, { decision = 0, amountIn = AMOUNT_IN, nonce = 0n } = {}) {
  const preimageBytes = IntentPreimage.serialize({
    scheme_ver: SCHEME_VER, sender: SENDER, type_in: TYPE_IN, type_out: TYPE_OUT,
    amount_in: amountIn, min_out: MIN_OUT, recipient: RECIPIENT,
    max_slippage_bps: MAX_SLIPPAGE_BPS, intent_expiry_ms: INTENT_EXPIRY_MS, nonce,
  }).toBytes();
  const intentHash = blake2b(preimageBytes, { dkLen: 32 });

  const verdict = {
    intent_hash: Array.from(intentHash), decision, severity: SEVERITY,
    risk_card_hash: Array.from(RISK_CARD_HASH), checks_bitmap: CHECKS_BITMAP,
    issued_ms: ISSUED_MS, expiry_ms: EXPIRY_MS, enclave_ver: ENCLAVE_VER,
  };
  const msgBytes = IntentMessage.serialize({
    intent: SCOPE, timestamp_ms: ISSUED_MS, payload: verdict,
  }).toBytes();
  const sig = ed25519.sign(msgBytes, ENCLAVE_SEED);

  console.log(`// --- ${label}: decision=${decision} amount_in=${amountIn} nonce=${nonce} ---`);
  console.log(`intent_hash  = ${hx(intentHash)}`);
  console.log(`signature    = ${hx(sig)}`);
}

// --- Testnet vector ---------------------------------------------------------
// Fill these for the chosen testnet pool. Coin type strings are the canonical
// `type_name` form WITHOUT leading 0x for the std part, matching Move's
// `type_name::with_defining_ids` output (verify by logging it on-chain once).
// Real-time verdict freshness window. guardian.assert_valid_verdict checks
// `now <= expiry_ms` against the on-chain Clock, so issued/expiry MUST be real
// epoch-ms (the old 1000/2000 unit-test values are ancient → EVerdictExpired).
// Window 120s < max_ttl_ms (300000). Recomputed each gen_all invocation.
const _NOW = BigInt(Date.now());
const TESTNET = {
  // Canonical type_name::with_defining_ids strings of the deployed package,
  // captured via devInspect of router_swap::debug_type_names (Task 5). No 0x.
  typeIn:  '0000000000000000000000000000000000000000000000000000000000000002::sui::SUI',                 // SUI (base)
  // Self-deployed DEEP (token pkg 0x5bebd68f…); type_name::with_defining_ids form, no 0x.
  typeOut: '5bebd68fff8042477c4f6d3be8f2eeea0d7251336660f65f36db4337a9a904c8::deep::DEEP',              // DEEP (quote)
  sender:  '0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c',
  recipient: '0x1509b5fdf09296b2cf749a710e36da06f5693ccd5b2144ad643b3a895abcbc4c', // = sender (empty whitelist)
  amountIn: 100_000_000n, // 0.1 SUI; >= pool min_size (1e7) & lot multiple (1e6); coin_in split to exactly this
  minOut: 0n,
  maxSlippageBps: 100,
  intentExpiryMs: 0n,   // overridden by env TESTNET_INTENT_EXPIRY_MS at runtime
  nonce: 0n,            // overridden by env TESTNET_NONCE (= policy.next_seq on-chain)
  schemeVer: 1,
  issuedMs: _NOW,
  expiryMs: _NOW + 120_000n,
};

function bcsIntentPreimage(o) {
  return IntentPreimage.serialize({
    scheme_ver: o.schemeVer,
    sender: o.sender,
    type_in: o.typeIn,
    type_out: o.typeOut,
    amount_in: o.amountIn,
    min_out: o.minOut,
    recipient: o.recipient,
    max_slippage_bps: o.maxSlippageBps,
    intent_expiry_ms: o.intentExpiryMs,
    nonce: o.nonce,
  }).toBytes();
}

function blake2b256(bytes) {
  return blake2b(bytes, { dkLen: 32 });
}

function genTestnetVerdict(o = TESTNET) {
  const hash = blake2b256(bcsIntentPreimage(o)); // same encoder as unit vectors
  const issuedMs = o.issuedMs !== undefined ? o.issuedMs : ISSUED_MS;
  const expiryMs = o.expiryMs !== undefined ? o.expiryMs : EXPIRY_MS;
  const decision = o.decision !== undefined ? o.decision : 0;
  const severity = o.severity !== undefined ? o.severity : SEVERITY;
  const riskCardHash = o.riskCardHash !== undefined ? o.riskCardHash : RISK_CARD_HASH;
  const checksBitmap = o.checksBitmap !== undefined ? o.checksBitmap : CHECKS_BITMAP;
  const enclaveVer = o.enclaveVer !== undefined ? o.enclaveVer : ENCLAVE_VER;

  const verdict = {
    intent_hash: Array.from(hash), decision, severity,
    risk_card_hash: Array.from(riskCardHash), checks_bitmap: checksBitmap,
    issued_ms: issuedMs, expiry_ms: expiryMs, enclave_ver: enclaveVer,
  };
  const msgBytes = IntentMessage.serialize({
    intent: SCOPE, timestamp_ms: issuedMs, payload: verdict,
  }).toBytes();
  const sig = ed25519.sign(msgBytes, ENCLAVE_SEED); // sign the full wrapper

  return {
    intentHash: Buffer.from(hash).toString('hex'), signature: Buffer.from(sig).toString('hex'),
    decision, severity,
    riskCardHash: Buffer.from(riskCardHash).toString('hex'),
    checksBitmap, issuedMs: issuedMs.toString(), expiryMs: expiryMs.toString(), enclaveVer: enclaveVer.toString(),
  };
}

if (process.argv.includes('--testnet')) {
  // Env-var coupling with e2e_testnet_swap.mjs:
  //   TESTNET_NONCE            — on-chain policy.next_seq read by the e2e script
  //   TESTNET_INTENT_EXPIRY_MS — Date.now() + 60_000 set by the e2e script
  // When unset, falls back to the TESTNET placeholder values.
  const overrides = {};
  if (process.env.TESTNET_NONCE !== undefined)
    overrides.nonce = BigInt(process.env.TESTNET_NONCE);
  if (process.env.TESTNET_INTENT_EXPIRY_MS !== undefined)
    overrides.intentExpiryMs = BigInt(process.env.TESTNET_INTENT_EXPIRY_MS);
  console.log(JSON.stringify(genTestnetVerdict({ ...TESTNET, ...overrides }), null, 2));
} else {
  console.log('// --- paste into router_swap_tests.move ---');
  console.log(`enclave_pk     = ${hx(enclavePk)}`);
  console.log(`risk_card_hash = ${hx(RISK_CARD_HASH)}`);
  console.log(`// issued_ms=${ISSUED_MS} expiry_ms=${EXPIRY_MS} enclave_ver=${ENCLAVE_VER}`);
  emit('PASS', {});
  emit('BLOCK', { decision: 1 });
  emit('ZERO_AMOUNT', { amountIn: 0n });
}
