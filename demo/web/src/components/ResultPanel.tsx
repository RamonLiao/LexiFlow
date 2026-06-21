import type { ExecState } from '../useExecute';

export function ResultPanel({ state }: { state: ExecState }) {
  if (state.error) {
    return (
      <div className="result-panel">
        <div className="result-abort">{state.error}</div>
      </div>
    );
  }

  const { result } = state;
  if (!result) {
    return (
      <div className="result-panel">
        <div className="result-phase">phase: {state.phase}</div>
      </div>
    );
  }

  if (result.success) {
    const amountOut = result.intentExecuted?.amount_out ?? '0';
    return (
      <div className="result-panel">
        <div className="result-pass">✅ FILLED</div>
        <div className="result-amount">+{amountOut} DEEP</div>
        {result.digest && (
          <a
            href={`https://suiscan.xyz/testnet/tx/${result.digest}`}
            target="_blank"
            rel="noreferrer"
            className="suiscan-link"
          >
            Suiscan
          </a>
        )}
      </div>
    );
  }

  return (
    <div className="result-panel">
      <div className="result-abort glitch">
        ❌ BLOCKED · {result.abort}
      </div>
    </div>
  );
}
