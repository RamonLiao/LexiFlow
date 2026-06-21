import type { RiskCard as RiskCardType } from '../api';

export function RiskCard({ card }: { card: RiskCardType | null }) {
  if (!card) {
    return (
      <div className="panel riskcard">
        <div className="riskcard-placeholder">awaiting intent…</div>
      </div>
    );
  }

  const shortenedRecipient = card.recipient.length > 10 
    ? `${card.recipient.slice(0, 10)}…` 
    : card.recipient;

  return (
    <div className="panel riskcard">
      <div className="riskcard-header">
        <span className="pass">✅ {card.decision} · {card.severity}</span>
      </div>
      <div className="riskcard-body">
        <div className="hud-row">
          <span className="hud-label">Direction</span>
          <span className="hud-value">{card.direction}</span>
        </div>
        <div className="hud-row">
          <span className="hud-label">Amount</span>
          <span className="hud-value">{card.amountIn}</span>
        </div>
        <div className="hud-row">
          <span className="hud-label">Recipient</span>
          <span className="hud-value" title={card.recipient}>{shortenedRecipient}</span>
        </div>
        <div className="hud-row">
          <span className="hud-label">Max Slippage</span>
          <span className="hud-value">{card.maxSlippage}</span>
        </div>
        <div className="hud-row">
          <span className="hud-label">Oracle</span>
          <span className="hud-value">{card.oracle}</span>
        </div>
        <div className="hud-row">
          <span className="hud-label">Pool</span>
          <span className="hud-value">{card.pool}</span>
        </div>
      </div>
      <div className="riskcard-footer">
        enclave-signed ✓ · nonce={card.nonce}
      </div>
    </div>
  );
}
