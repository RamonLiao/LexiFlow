export function AgentPanel({ reasoning, feedText, mode }:
  { reasoning: string | null; feedText: string | null; mode: string | null }) {
  if (!reasoning && !feedText) return null;
  const poisoned = mode === 'cap';
  return (
    <section className="panel">
      <h3>AI Agent (Gemini · live)</h3>
      {feedText && (
        <div>
          <small>On-chain market note it read:</small>
          <pre style={{ whiteSpace: 'pre-wrap', color: poisoned ? '#ff6b6b' : '#9aa' }}>{feedText}</pre>
        </div>
      )}
      {reasoning && <p><strong>Agent decision:</strong> {reasoning}</p>}
    </section>
  );
}
