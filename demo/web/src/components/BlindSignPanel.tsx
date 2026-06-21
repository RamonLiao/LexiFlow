export function BlindSignPanel({ rawBytes }: { rawBytes: string | null }) {
  const content = rawBytes 
    ? (rawBytes.length > 600 ? `${rawBytes.slice(0, 600)}…` : rawBytes)
    : "0x0000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000";

  return (
    <div className="panel blindsign">
      <div className="blindsign-header">
        <h3 className="blindsign-title">What a wallet shows you today</h3>
      </div>
      <pre className="blindsign-pre">
        {content}
      </pre>
      <div className="blindsign-footer">
        <em>Can you read this? Neither can 95% of users.</em>
      </div>
    </div>
  );
}
