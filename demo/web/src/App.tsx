// demo/web/src/App.tsx
import { DAppKitProvider, useCurrentAccount } from '@mysten/dapp-kit-react';
import { ConnectButton } from '@mysten/dapp-kit-react/ui';
import { dAppKit } from './dapp-kit';

function Body() {
  const account = useCurrentAccount();
  return (
    <main style={{ padding: 24 }}>
      <h1>IntentBridge — The Windshield for Agentic DeFi</h1>
      <ConnectButton />
      <p data-testid="addr">{account ? account.address : 'no wallet'}</p>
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
