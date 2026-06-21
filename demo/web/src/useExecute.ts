// demo/web/src/useExecute.ts
import { useState } from 'react';
import { useDAppKit, useCurrentClient } from '@mysten/dapp-kit-react';
import { getConfig, postVerdict, postBroadcast, type Effects, type RiskCard, type AgentInfo } from './api';
import { buildForMode, type Mode, type Cfg } from './buildTx';

export type ExecState = {
  phase: 'idle' | 'verdict' | 'signing' | 'broadcasting' | 'done' | 'error';
  mode: Mode | null;
  riskCard: RiskCard | null;
  agentReasoning: string | null;
  feedText: string | null;
  rawBytes: string | null;     // base64 of the signed tx (blind-sign panel)
  result: Effects | null;
  error: string | null;
};

let cfgCache: Cfg | null = null;

export function useExecute() {
  const dk = useDAppKit();
  const client = useCurrentClient();
  const [state, setState] = useState<ExecState>({
    phase: 'idle', mode: null, riskCard: null, agentReasoning: null, feedText: null, rawBytes: null, result: null, error: null,
  });

  async function run(mode: Mode) {
    try {
      setState((s) => ({ ...s, phase: 'verdict', mode, result: null, error: null, rawBytes: null }));
      const cfg = (cfgCache ??= await getConfig());
      const { verdict, riskCard, intentParams, agent } = await postVerdict(mode);

      const tx = buildForMode({ cfg, mode, verdict, intentParams });
      // Shared objects (registry/enclave/pool/clock) are referenced by ID only; the
      // proven executeReal path resolved initialSharedVersion via this plugin before
      // signing. If the wallet errors on double-resolution, remove this line (the
      // Plan 2 Task 1 Step 5 probe is the decider).
      tx.addSerializationPlugin(client.resolveTransactionPlugin());

      setState((s) => ({ ...s, phase: 'signing', riskCard, agentReasoning: agent.reasoning, feedText: agent.feedText }));
      const { bytes, signature } = await dk.signTransaction({ transaction: tx });

      setState((s) => ({ ...s, phase: 'broadcasting', rawBytes: bytes }));
      const result = await postBroadcast({
        txBytes: bytes, signature,
        // only arm the replay cache on the honest happy path
        ...(mode === 'happy' ? { verdict, intentParams } : {}),
      });
      setState((s) => ({ ...s, phase: 'done', result }));
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      setState((s) => ({ ...s, phase: 'error', error: msg }));
    }
  }

  return { state, run };
}
