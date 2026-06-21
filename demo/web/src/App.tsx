// demo/web/src/App.tsx
import { DAppKitProvider, useCurrentAccount } from '@mysten/dapp-kit-react';
import { ConnectButton } from '@mysten/dapp-kit-react/ui';
import { useEffect, useState } from 'react';
import { dAppKit } from './dapp-kit';
import { useExecute } from './useExecute';
import { getConfig } from './api';
import type { Mode } from './buildTx';

const MODES: Mode[] = ['happy', 'tamper', 'expired', 'replay'];

function Body() {
  const account = useCurrentAccount();
  const { state, run } = useExecute();
  const [deployer, setDeployer] = useState<string | null>(null);
  useEffect(() => { getConfig().then((c) => setDeployer(c.SENDER)).catch(() => {}); }, []);

  const wrongAddr = !!account && !!deployer && account.address !== deployer;
  const busy = state.phase === 'signing' || state.phase === 'broadcasting';
  const canRun = !!account && !wrongAddr && !busy;

  return (
    <main style={{ padding: 24 }}>
      <h1>IntentBridge — The Windshield for Agentic DeFi</h1>
      <ConnectButton />
      {wrongAddr && (
        <p data-testid="warn" style={{ color: '#FF5C5C' }}>
          Connected address is not the demo policy owner — import the deployer key.
        </p>
      )}
      <div>
        {MODES.map((m) => (
          <button key={m} disabled={!canRun} onClick={() => run(m)} data-testid={`btn-${m}`}>
            {m}
          </button>
        ))}
      </div>
      <p data-testid="phase">phase: {state.phase}</p>
      {state.result && (
        <pre data-testid="result">
          {state.result.success
            ? `OK digest=${state.result.digest} out=${state.result.intentExecuted?.amount_out}`
            : `ABORT ${state.result.abort}`}
        </pre>
      )}
      {state.error && <pre data-testid="error">{state.error}</pre>}
    </main>
  );
}

export default function App() {
  return (
    <DAppKitProvider dAppKit={dAppKit}>
      <Body />
    </DAppKitProvider>
  );
}
