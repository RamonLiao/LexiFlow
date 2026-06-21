import { ConnectButton } from '@mysten/dapp-kit-react/ui';

export function WalletBadge({ address, deployer }: { address?: string; deployer: string | null }) {
  return (
    <div className="wallet-badge-container">
      <ConnectButton />
      {address && (
        <div className="wallet-status-chip">
          {address !== deployer ? (
            <span className="wallet-status-warn">
              ⚠ not policy owner
            </span>
          ) : (
            <span className="wallet-status-ok">
              🟢 {address.slice(0, 10)}…
            </span>
          )}
        </div>
      )}
    </div>
  );
}
