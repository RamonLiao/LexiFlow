// demo/web/src/App.tsx
import { DAppKitProvider, useCurrentAccount } from '@mysten/dapp-kit-react';
import { motion } from 'framer-motion';
import { useEffect, useState } from 'react';
import { dAppKit } from './dapp-kit';
import { useExecute } from './useExecute';
import { getConfig } from './api';
import { WalletBadge } from './components/WalletBadge';
import { IntentPanel } from './components/IntentPanel';
import { BlindSignPanel } from './components/BlindSignPanel';
import { RiskCard } from './components/RiskCard';
import { ResultPanel } from './components/ResultPanel';

function Body() {
  const account = useCurrentAccount();
  const { state, run } = useExecute();
  const [deployer, setDeployer] = useState<string | null>(null);
  useEffect(() => {
    getConfig().then((c) => setDeployer(c.SENDER)).catch(() => {});
  }, []);

  const wrong = !!account && !!deployer && account.address !== deployer;
  const busy = state.phase === 'signing' || state.phase === 'broadcasting';
  const disabled = !account || wrong || busy;

  const reveal = (i: number) => ({
    initial: { opacity: 0, y: 12 },
    animate: { opacity: 1, y: 0 },
    transition: { delay: i * 0.08 },
  });

  return (
    <main style={{ maxWidth: 1080, margin: '0 auto', padding: 28 }}>
      <motion.h1 {...reveal(0)}>IntentBridge — The Windshield for Agentic DeFi</motion.h1>
      <motion.div {...reveal(1)}>
        <WalletBadge address={account?.address} deployer={deployer} />
      </motion.div>
      <motion.div {...reveal(2)}>
        <IntentPanel disabled={disabled} onRun={run} />
      </motion.div>
      <motion.div className="panels" {...reveal(3)}>
        <BlindSignPanel rawBytes={state.rawBytes} />
        <RiskCard card={state.riskCard} />
      </motion.div>
      <motion.div {...reveal(4)}>
        <ResultPanel state={state} />
      </motion.div>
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
