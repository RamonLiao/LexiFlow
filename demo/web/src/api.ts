// demo/web/src/api.ts
import type { Cfg, Verdict, IntentParams, Mode } from './buildTx';

const BASE = import.meta.env.VITE_GUARDIAN_URL ?? 'http://localhost:8787';

export type Effects = {
  success: boolean; digest: string | null; balanceChanges: unknown[]; events: unknown[];
  intentExecuted: { amount_in: string; amount_out: string } | null; abort: string | null;
};
export type RiskCard = {
  decision: string; severity: string; direction: string; amountIn: string; recipient: string;
  maxSlippage: string; oracle: string; pool: string; nonce: string; enclaveSigned: boolean;
};
export type AgentInfo = { reasoning: string; feedText: string };

export async function getConfig(): Promise<Cfg> {
  const r = await fetch(`${BASE}/config`).then((x) => x.json());
  return {
    PACKAGE_ID: r.packageId, REGISTRY_ID: r.registryId, ENCLAVE_ID: r.enclaveId,
    POLICY_ID: r.policyId, POOL_ID: r.poolId,
    BASE_TYPE: r.baseType, QUOTE_TYPE: r.quoteType, DEEP_TYPE: r.quoteType,
    SENDER: r.sender, RECIPIENT: r.sender,
    AMOUNT_IN: BigInt(r.amountIn), MAX_SLIPPAGE_BPS: r.maxSlippageBps,
  };
}

export async function postVerdict(mode: Mode): Promise<{ verdict: Verdict; riskCard: RiskCard; intentParams: IntentParams; agent: AgentInfo }> {
  const serverMode = mode === 'tamper' ? 'happy' : mode; // tamper signs the honest intent
  return fetch(`${BASE}/verdict`, {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ mode: serverMode }),
  }).then((x) => x.json());
}

export async function postBroadcast(body: {
  txBytes: string; signature: string; verdict?: Verdict; intentParams?: IntentParams;
}): Promise<Effects> {
  return fetch(`${BASE}/broadcast`, {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body),
  }).then((x) => x.json());
}
