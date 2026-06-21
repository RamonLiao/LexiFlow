import type { Mode } from '../buildTx';

const MODES: Mode[] = ['happy', 'tamper', 'expired', 'replay'];

export function IntentPanel({ disabled, onRun }: { disabled: boolean; onRun: (m: Mode) => void }) {
  return (
    <div className="panel intent-panel">
      <h3 className="intent-title">Intent</h3>
      <div className="intent-spec">
        Swap 0.1 SUI → DEEP, min 10 DEEP, slippage ≤ 1%
      </div>
      <div className="intent-actions">
        {MODES.map((m) => (
          <button
            key={m}
            disabled={disabled}
            onClick={() => onRun(m)}
            data-testid={`btn-${m}`}
            className={`intent-btn btn-${m}`}
          >
            {m}
          </button>
        ))}
      </div>
    </div>
  );
}
