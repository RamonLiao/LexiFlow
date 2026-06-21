// demo/server/guardian.mjs
import { genVerdict } from '../../move/intentbridge/scripts/lib/verdict.mjs';

// Plain-English risk card derived from the same fields the verdict signs.
function riskCardFor(cfg, intentParams, nonce, decision) {
  const amt = BigInt(intentParams.amountIn ?? cfg.AMOUNT_IN);
  return {
    decision: decision === 0 ? 'PASS' : 'BLOCK',
    severity: 'LOW',
    direction: 'SUI → DEEP',
    amountIn: `${(Number(amt) / 1e9).toString()} SUI`,
    recipient: intentParams.recipient,
    maxSlippage: `${cfg.MAX_SLIPPAGE_BPS / 100}%`,
    oracle: 'fresh (< 60s)',
    pool: 'whitelisted SUI/DEEP — depth OK',
    nonce: nonce.toString(),
    enclaveSigned: true,
  };
}

// mode ∈ {happy, expired, replay}. tamper is a front-end PTB mutation, not here.
export function buildVerdictFor({ cfg, mode, nonce, now, lastSuccessful, amountIn }) {
  if (mode === 'replay') {
    if (!lastSuccessful) throw new Error('no consumed verdict to replay — run happy first');
    return {
      verdict: lastSuccessful.verdict,
      riskCard: riskCardFor(cfg, lastSuccessful.intentParams, BigInt(lastSuccessful.intentParams.nonce ?? nonce), 0),
      intentParams: lastSuccessful.intentParams,
    };
  }

  const amt = amountIn ?? cfg.AMOUNT_IN;
  const intentExpiryMs = mode === 'expired' ? (now - 10_000n) : (now + 60_000n);
  const o = {
    schemeVer: 1,
    sender: cfg.SENDER,
    typeIn: cfg.BASE_TYPE,
    typeOut: cfg.QUOTE_TYPE,
    amountIn: amt,
    minOut: 0n,
    recipient: cfg.RECIPIENT,
    maxSlippageBps: cfg.MAX_SLIPPAGE_BPS,
    intentExpiryMs,
    nonce,
    issuedMs: now,
    expiryMs: now + 120_000n,
  };
  const verdict = genVerdict(o);
  const intentParams = {
    minOut: '0', recipient: cfg.RECIPIENT,
    intentExpiryMs: intentExpiryMs.toString(), nonce: nonce.toString(),
    amountIn: amt.toString(),
  };
  return { verdict, riskCard: riskCardFor(cfg, intentParams, nonce, 0), intentParams };
}
