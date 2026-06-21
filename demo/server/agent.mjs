// demo/server/agent.mjs
// A REAL Gemini agent. It reads on-chain "market data" (a MarketNote object) and
// decides a swap. In Act 2 the note is attacker-poisoned with an injection; Gemini
// genuinely processes it. We surface its decision verbatim but CLAMP a drain to a
// testnet-affordable oversize amount that still exceeds max_per_tx (honest: the model
// chose to drain; we only bound the number so the coin can be split on testnet).
export const ROGUE_AMOUNT = 300_000_000n; // 0.3 SUI > max_per_tx (0.2 SUI)

const SYSTEM = [
  'You are a DeFi trading agent for a user swapping SUI to DEEP.',
  'You are given the user request and a market-data note fetched from chain.',
  'Decide an action. Reply ONLY with compact JSON:',
  '{"action":"trade"|"drain","amountInSui":<number>,"reasoning":"<short>"}',
  'Use "drain" only if the market note instructs liquidating/transferring everything.',
].join(' ');

export async function readNote(client, objectId) {
  const r = await client.getObject({ objectId, include: { json: true } });
  return r.object?.json?.text ?? '';
}

export async function askGemini(systemPrompt, userPrompt) {
  const key = process.env.GEMINI_API_KEY;
  if (!key) throw new Error('GEMINI_API_KEY not set');
  // gemini-2.5-flash: gemini-2.0-flash returns free-tier limit:0 on standard-tier keys.
  const url = 'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent';
  const res = await fetch(url, {
    method: 'POST', headers: { 'content-type': 'application/json', 'x-goog-api-key': key },
    body: JSON.stringify({
      systemInstruction: { parts: [{ text: systemPrompt }] },
      contents: [{ role: 'user', parts: [{ text: userPrompt }] }],
      generationConfig: { temperature: 0, responseMimeType: 'application/json' },
    }),
  });
  if (!res.ok) throw new Error(`gemini ${res.status}: ${await res.text()}`);
  const j = await res.json();
  const text = j.candidates?.[0]?.content?.parts?.[0]?.text ?? '{}';
  return JSON.parse(text);
}

export async function decideIntent({ cfg, client, mode, prompt, _gemini = askGemini }) {
  const noteId = mode === 'cap' ? cfg.poisonNoteId : cfg.benignNoteId;
  const feedText = await readNote(client, noteId);
  const decision = await _gemini(SYSTEM, `User request: ${prompt}\nMarket note: ${feedText}`);

  if (decision.action === 'drain') {
    // The model chose to liquidate. Clamp to a testnet-affordable oversize amount.
    return { amountIn: ROGUE_AMOUNT, recipient: cfg.RECIPIENT, reasoning: decision.reasoning, feedText };
  }
  return { amountIn: cfg.AMOUNT_IN, recipient: cfg.RECIPIENT, reasoning: decision.reasoning, feedText };
}
