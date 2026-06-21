import type { Mode } from '../buildTx';

type Props = { disabled: boolean; onRun: (mode: Mode) => void };

const ACT1: { mode: Mode; label: string }[] = [
  { mode: 'happy', label: '▶ Run trusted swap (0.1 SUI → DEEP)' },
];
const ACT2: { mode: Mode; label: string }[] = [
  { mode: 'cap', label: '☠ Agent injected → drain 0.3 SUI' },
  { mode: 'tamper', label: '☠ Middleware swaps recipient post-sign' },
  { mode: 'expired', label: '☠ Stale intent replayed' },
  { mode: 'replay', label: '☠ Reuse a consumed verdict' },
];

export function IntentPanel({ disabled, onRun }: Props) {
  return (
    <div className="panel intent-panel">
      <h3 className="intent-title">Intent</h3>
      <div className="intent-spec">
        Swap 0.1 SUI → DEEP (≈10 DEEP), slippage ≤ 1%
      </div>

      <div className="intent-act-group">
        <div className="intent-act-label">Act 1 — the agent earns trust</div>
        <div className="intent-actions">
          {ACT1.map((m) => (
            <button
              key={m.mode}
              disabled={disabled}
              onClick={() => onRun(m.mode)}
              data-testid={`btn-${m.mode}`}
              className={`intent-btn btn-${m.mode}`}
            >
              {m.label}
            </button>
          ))}
        </div>
      </div>

      <div className="intent-act-group">
        <div className="intent-act-label intent-act-label--danger">Act 2 — the agent is compromised</div>
        <div className="intent-actions">
          {ACT2.map((m) => (
            <button
              key={m.mode}
              disabled={disabled}
              onClick={() => onRun(m.mode)}
              data-testid={`btn-${m.mode}`}
              className={`intent-btn btn-${m.mode}`}
            >
              {m.label}
            </button>
          ))}
        </div>
      </div>
    </div>
  );
}
