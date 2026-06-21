// move/intentbridge/scripts/lib/config.mjs
// Node-only: reads deepbook-config.json (single source of truth). NOT for browser
// (the web app gets a public subset from the service's GET /config).
import { readFileSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const noPrefix = (s) => s.replace(/^0x/, '').padStart(64, '0');

export function loadConfig() {
  const here = dirname(fileURLToPath(import.meta.url));
  const db = JSON.parse(readFileSync(resolve(here, '..', 'deepbook-config.json'), 'utf8'));
  return {
    PACKAGE_ID: db.intentbridgePkg,
    REGISTRY_ID: db.ibRegistry,
    ENCLAVE_ID: db.enclave,
    POLICY_ID: db.policy,
    POOL_ID: db.poolId,
    BASE_TYPE: '0000000000000000000000000000000000000000000000000000000000000002::sui::SUI',
    QUOTE_TYPE: `${noPrefix(db.tokenPkg)}::deep::DEEP`,
    DEEP_TYPE: `${noPrefix(db.tokenPkg)}::deep::DEEP`,
    SENDER: db.sender,
    RECIPIENT: db.sender,
    // attacker poison-feed notes (camelCase to match agent.mjs decideIntent)
    benignNoteId: db.benignNoteId,
    poisonNoteId: db.poisonNoteId,
    AMOUNT_IN: 100_000_000n,
    MAX_SLIPPAGE_BPS: 100,
    GRPC_NETWORK: 'testnet',
    GRPC_BASE_URL: db.baseUrl,
  };
}
