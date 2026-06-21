// demo/server/effects.mjs
// Normalize the wrapped gRPC result (res.Transaction | res.FailedTransaction).
export function parseEffects(res) {
  const t = res.Transaction || res.FailedTransaction || {};
  const status = t.effects?.status ?? t.status ?? {};
  const success = status.success === true || status.status === 'success' || status.status === 'Success';
  const executed = (t.events ?? []).find(e => ((e.eventType ?? e.type) ?? '').includes('::receipt::IntentExecuted'));
  const ej = executed?.json ?? executed?.parsedJson ?? null;
  return {
    success,
    digest: t.digest ?? null,
    balanceChanges: t.balanceChanges ?? [],
    events: t.events ?? [],
    intentExecuted: ej,
    abort: success ? null : (status.error ?? JSON.stringify(status)),
  };
}
