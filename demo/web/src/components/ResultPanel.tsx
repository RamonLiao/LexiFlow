import type { ExecState } from '../useExecute';

const DEEP_DECIMALS = 6;

// base units → human-readable (BigInt-safe; trims trailing zeros)
function formatDeep(base: string): string {
  let n: bigint;
  try {
    n = BigInt(base);
  } catch {
    return base;
  }
  const d = 10n ** BigInt(DEEP_DECIMALS);
  const whole = n / d;
  const frac = (n % d).toString().padStart(DEEP_DECIMALS, '0').replace(/0+$/, '');
  return frac ? `${whole}.${frac}` : `${whole}`;
}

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
        <div className="result-amount">+{formatDeep(amountOut)} DEEP</div>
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
