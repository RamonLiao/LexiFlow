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
import { AgentPanel } from './components/AgentPanel';
import { GuardrailPanel } from './components/GuardrailPanel';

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
      <motion.h1 {...reveal(0)}>IntentBridge — The Windscreen for Agentic DeFi</motion.h1>
      <motion.div {...reveal(1)}>
        <WalletBadge address={account?.address} deployer={deployer} />
      </motion.div>
      <motion.div {...reveal(2)}>
        <GuardrailPanel maxPerTxSui="0.2" owner={deployer} />
      </motion.div>
      <motion.div {...reveal(3)}>
        <IntentPanel disabled={disabled} onRun={run} />
      </motion.div>
      <motion.div className="panels" {...reveal(4)}>
        <BlindSignPanel rawBytes={state.rawBytes} />
        <RiskCard card={state.riskCard} />
        <AgentPanel reasoning={state.agentReasoning} feedText={state.feedText} mode={state.mode} />
      </motion.div>
      <motion.div {...reveal(5)}>
        <ResultPanel state={state} />
      </motion.div>
      <footer style={{ marginTop: 24, opacity: 0.6, fontSize: 12 }}>
        REAL: agent reasoning + injection (Gemini live) · on-chain enforcement (testnet).
        DEMO-ONLY: guardian enclave is not a real Nitro attestation.
      </footer>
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
