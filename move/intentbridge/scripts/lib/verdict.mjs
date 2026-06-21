// move/intentbridge/scripts/lib/verdict.mjs
// Browser-safe (bcs + noble only). SERVER-ONLY BY POLICY: imports the enclave
// seed, so never bundle into the web app. Extracted verbatim from gen_all.mjs —
// BCS field order mirrors router_swap.move / guardian.move / enclave.move.
import { bcs } from '@mysten/bcs';
import { blake2b } from '@noble/hashes/blake2.js';
import { ed25519 } from '@noble/curves/ed25519.js';

export const SCOPE = 7;                 // DEFAULT_INTENT_SCOPE in guardian.move
export const ENCLAVE_SEED = new Uint8Array(32).fill(0x42); // == guardian_tests K1
export const enclavePk = () => ed25519.getPublicKey(ENCLAVE_SEED);

const DEFAULTS = {
  decision: 0, severity: 0,
  riskCardHash: new Uint8Array(32).fill(0x55),
  checksBitmap: 0, enclaveVer: 0n,
};

const Address = bcs.fixedArray(32, bcs.u8()).transform({
  input: (hex) => Array.from(Buffer.from(hex.replace(/^0x/, ''), 'hex')),
  output: (a) => a,
});
const IntentPreimage = bcs.struct('IntentPreimage', {
  scheme_ver: bcs.u8(), sender: Address, type_in: bcs.string(), type_out: bcs.string(),
  amount_in: bcs.u64(), min_out: bcs.u64(), recipient: Address,
  max_slippage_bps: bcs.u16(), intent_expiry_ms: bcs.u64(), nonce: bcs.u64(),
});
const GuardianVerdict = bcs.struct('GuardianVerdict', {
  intent_hash: bcs.vector(bcs.u8()), decision: bcs.u8(), severity: bcs.u8(),
  risk_card_hash: bcs.vector(bcs.u8()), checks_bitmap: bcs.u16(),
  issued_ms: bcs.u64(), expiry_ms: bcs.u64(), enclave_ver: bcs.u64(),
});
const IntentMessage = bcs.struct('IntentMessage', {
  intent: bcs.u8(), timestamp_ms: bcs.u64(), payload: GuardianVerdict,
});

export function genVerdict(o) {
  const decision = o.decision ?? DEFAULTS.decision;
  const severity = o.severity ?? DEFAULTS.severity;
  const riskCardHash = o.riskCardHash ?? DEFAULTS.riskCardHash;
  const checksBitmap = o.checksBitmap ?? DEFAULTS.checksBitmap;
  const enclaveVer = o.enclaveVer ?? DEFAULTS.enclaveVer;

  const preimage = IntentPreimage.serialize({
    scheme_ver: o.schemeVer, sender: o.sender, type_in: o.typeIn, type_out: o.typeOut,
    amount_in: o.amountIn, min_out: o.minOut, recipient: o.recipient,
    max_slippage_bps: o.maxSlippageBps, intent_expiry_ms: o.intentExpiryMs, nonce: o.nonce,
  }).toBytes();
  const hash = blake2b(preimage, { dkLen: 32 });

  const verdict = {
    intent_hash: Array.from(hash), decision, severity,
    risk_card_hash: Array.from(riskCardHash), checks_bitmap: checksBitmap,
    issued_ms: o.issuedMs, expiry_ms: o.expiryMs, enclave_ver: enclaveVer,
  };
  const msgBytes = IntentMessage.serialize({
    intent: SCOPE, timestamp_ms: o.issuedMs, payload: verdict,
  }).toBytes();
  const sig = ed25519.sign(msgBytes, ENCLAVE_SEED);

  return {
    intentHash: Buffer.from(hash).toString('hex'),
    signature: Buffer.from(sig).toString('hex'),
    decision, severity,
    riskCardHash: Buffer.from(riskCardHash).toString('hex'),
    checksBitmap, issuedMs: o.issuedMs.toString(),
    expiryMs: o.expiryMs.toString(), enclaveVer: enclaveVer.toString(),
  };
}
