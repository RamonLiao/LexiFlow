export function GuardrailPanel({ maxPerTxSui, owner }:
  { maxPerTxSui: string; owner: string | null }) {
  return (
    <section className="panel">
      <h3>On-chain policy (enforced by the chain, not the agent)</h3>
      <ul>
        <li>Per-tx cap: <strong>{maxPerTxSui} SUI</strong> → oversize swap aborts <code>ETxCapExceeded</code></li>
        <li>Recipient whitelist: <strong>{owner ? `${owner.slice(0, 10)}… (you only)` : '—'}</strong> → off-list recipient rejected</li>
        <li>Intent-hash binding → any post-sign edit aborts <code>EIntentHashMismatch</code></li>
      </ul>
    </section>
  );
}
