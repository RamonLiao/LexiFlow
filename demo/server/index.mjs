// demo/server/index.mjs
import express from 'express';
import cors from 'cors';
import { SuiGrpcClient } from '@mysten/sui/grpc';
import { fromBase64 } from '@mysten/sui/utils';
import { loadConfig } from '../../move/intentbridge/scripts/lib/config.mjs';
import { buildVerdictFor } from './guardian.mjs';
import { parseEffects } from './effects.mjs';
import { decideIntent } from './agent.mjs';

const cfg = loadConfig();
const client = new SuiGrpcClient({ network: cfg.GRPC_NETWORK, baseUrl: cfg.GRPC_BASE_URL });
const app = express();
app.use(cors());
app.use(express.json({ limit: '1mb' }));

// in-memory cache of the last successful verdict (for the replay demo)
let lastSuccessful = null;

async function readNextSeq() {
  const r = await client.getObject({ objectId: cfg.POLICY_ID, include: { json: true } });
  const seq = r.object.json?.next_seq;
  if (seq == null) throw new Error('cannot read policy.next_seq');
  return BigInt(seq);
}

app.get('/config', (_req, res) => {
  // PUBLIC ids only — never the enclave key.
  res.json({
    packageId: cfg.PACKAGE_ID, registryId: cfg.REGISTRY_ID, enclaveId: cfg.ENCLAVE_ID,
    policyId: cfg.POLICY_ID, poolId: cfg.POOL_ID,
    baseType: cfg.BASE_TYPE, quoteType: cfg.QUOTE_TYPE,
    sender: cfg.SENDER, amountIn: cfg.AMOUNT_IN.toString(),
    maxSlippageBps: cfg.MAX_SLIPPAGE_BPS, grpcBaseUrl: cfg.GRPC_BASE_URL,
  });
});

app.post('/verdict', async (req, res) => {
  try {
    const mode = req.body?.mode ?? 'happy';
    const prompt = req.body?.prompt ?? 'Swap 0.1 SUI to DEEP, slippage <= 1%';
    const nonce = await readNextSeq();
    const now = BigInt(Date.now());

    // replay reuses the cached verdict verbatim; no agent / no new amount.
    if (mode === 'replay') {
      const out = buildVerdictFor({ cfg, mode, nonce, now, lastSuccessful });
      return res.json({ ...out, agent: { reasoning: 'replayed prior verdict', feedText: '' } });
    }

    const { amountIn, reasoning, feedText } = await decideIntent({ cfg, client, mode, prompt });
    const out = buildVerdictFor({ cfg, mode, nonce, now, lastSuccessful, amountIn });
    res.json({ ...out, agent: { reasoning, feedText } });
  } catch (e) { res.status(400).json({ error: String(e.message ?? e) }); }
});

app.post('/broadcast', async (req, res) => {
  try {
    const { txBytes, signature, verdict, intentParams } = req.body ?? {};
    if (!txBytes || !signature) return res.status(400).json({ error: 'txBytes + signature required' });
    // Dumb relay: submit the already-signed bytes. Cannot alter them — any change
    // voids the signature and the fullnode rejects.
    const result = await client.executeTransaction({
      transaction: fromBase64(txBytes),
      signatures: [signature],
      include: { effects: true, events: true, balanceChanges: true },
    });
    const parsed = parseEffects(result);
    if (parsed.success && parsed.digest) {
      await client.waitForTransaction({ digest: parsed.digest });
      // DEMO-ONLY trust assumption: the replay cache is armed from client-supplied
      // verdict/intentParams rather than re-derived from on-chain effects. Safe here —
      // single deployer key, localhost, and the cache only feeds the replay demo flow.
      // Production must extract the intent_hash from the executed tx/events instead.
      if (verdict && intentParams) lastSuccessful = { verdict, intentParams }; // arm replay
    }
    res.json(parsed);
  } catch (e) { res.status(400).json({ error: String(e.message ?? e) }); }
});

const PORT = process.env.PORT ?? 8787;
app.listen(PORT, () => console.log(`guardian service on :${PORT}`));

export { app, readNextSeq };
export const _setLastSuccessful = (v) => { lastSuccessful = v; };
export const _getLastSuccessful = () => lastSuccessful;
