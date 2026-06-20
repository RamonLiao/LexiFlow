/**
 * Self-deployed DeepBook — pool creation + liquidity seeding driver.
 * ================================================================
 * DEMO-ONLY (method B). DELETE before mainnet along with move/deepbook-vendor.
 *
 * Usage:
 *   node scripts/deploy_deepbook.mjs createPool       # Task 3: whitelisted SUI/DEEP pool
 *   node scripts/deploy_deepbook.mjs seedLiquidity    # Task 4: BalanceManager + resting bid
 *   node scripts/deploy_deepbook.mjs verifyDepth      # Task 4 step 3: dry-run fill non-zero
 *
 * Why raw moveCalls (sui-deepbook review): our self-deployed DeepBook is NOT in
 * @mysten/deepbook-v3's testnet maps. DeepBookClient helpers resolve against the
 * live MystenLabs deployment → wrong package. ALL interaction is raw Transaction
 * moveCalls against cfg.deepbookPkg, with ids hardcoded via deepbook-config.json.
 *
 * SDK (verified node_modules): @mysten/sui 2.19.0 — SuiGrpcClient, Transaction,
 * Ed25519Keypair. Signer loaded from `sui keytool export` of the active address.
 */
import { SuiGrpcClient } from '@mysten/sui/grpc';
import { Transaction } from '@mysten/sui/transactions';
import { Ed25519Keypair } from '@mysten/sui/keypairs/ed25519';
import { execFileSync } from 'node:child_process';
import { readFileSync, writeFileSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = dirname(fileURLToPath(import.meta.url));
const CFG_PATH = resolve(__dirname, 'deepbook-config.json');
const cfg = JSON.parse(readFileSync(CFG_PATH, 'utf8'));

const SUI_T = '0x2::sui::SUI';
const DEEP_T = `${cfg.tokenPkg}::deep::DEEP`;
const CLOCK = '0x6';

function saveCfg(patch) {
  Object.assign(cfg, patch);
  writeFileSync(CFG_PATH, JSON.stringify(cfg, null, 2) + '\n');
  console.log('cfg updated:', Object.keys(patch).join(', '));
}

function loadSigner() {
  const out = execFileSync('sui', ['keytool', 'export', '--key-identity', cfg.sender, '--json'], { encoding: 'utf8' });
  const j = JSON.parse(out);
  const k = j.exportedPrivateKey || j.key?.exportedPrivateKey;
  if (!k) throw new Error('could not export private key for ' + cfg.sender);
  return Ed25519Keypair.fromSecretKey(k);
}

function client() {
  return new SuiGrpcClient({ network: 'testnet', baseUrl: cfg.baseUrl });
}

// TransactionResult shape: { $kind, Transaction|FailedTransaction: { digest, status, effects, objectTypes } }
function unwrap(res) {
  const t = res.Transaction || res.FailedTransaction;
  if (!t) throw new Error('no Transaction in result: ' + JSON.stringify(res).slice(0, 300));
  return { kind: res.$kind, t };
}

async function exec(tx, label) {
  const c = client();
  const signer = loadSigner();
  tx.setSender(cfg.sender);
  const res = await c.signAndExecuteTransaction({
    transaction: tx,
    signer,
    include: { effects: true, objectTypes: true },
  });
  const { kind, t } = unwrap(res);
  console.log(`[${label}] digest=${t.digest} kind=${kind} status=${JSON.stringify(t.status)}`);
  if (kind === 'FailedTransaction' || (t.status && t.status.success === false) || t.status?.error) {
    console.error('FAILED:', JSON.stringify(t.status), JSON.stringify(t.effects?.status));
    process.exit(1);
  }
  await c.waitForTransaction({ digest: t.digest });
  return t; // has .effects, .objectTypes (map id->type)
}

// effects.changedObjects carries created ids; objectTypes maps id->type.
function createdOfType(t, typePrefix) {
  const types = t.objectTypes || {};
  for (const [id, ty] of Object.entries(types)) {
    if ((ty || '').startsWith(typePrefix)) return { id, ty };
  }
  return null;
}

// ---------------------------------------------------------------------------
// Task 3: create whitelisted SUI/DEEP pool
// ---------------------------------------------------------------------------
async function createPool() {
  const tick = 1000;       // price granularity (price scaled *1e6 for SUI/DEEP)
  const lot = 1000000;     // 0.001 SUI in MIST base units
  const min = 10000000;    // 0.01 SUI; 0.1 SUI fill = 1e8 > min, %lot==0

  const tx = new Transaction();
  tx.moveCall({
    target: `${cfg.deepbookPkg}::pool::create_pool_admin`,
    typeArguments: [SUI_T, DEEP_T],
    arguments: [
      tx.object(cfg.registry),
      tx.pure.u64(tick),
      tx.pure.u64(lot),
      tx.pure.u64(min),
      tx.pure.bool(true),   // whitelisted_pool → zero fee, no DEEP-price oracle
      tx.pure.bool(false),  // stable_pool
      tx.object(cfg.deepbookAdminCap),
    ],
  });
  const t = await exec(tx, 'createPool');

  // create_pool shares the Pool internally; capture it from objectTypes map.
  const pool = createdOfType(t, `${cfg.deepbookPkg}::pool::Pool<`);
  if (!pool) {
    console.error('Pool not found in objectTypes:', JSON.stringify(t.objectTypes, null, 2));
    process.exit(1);
  }
  console.log('poolId=', pool.id, 'type=', pool.ty);
  saveCfg({ poolId: pool.id, tick, lot, min });
}

// Task 3 step 4: devInspect pool::whitelisted → true
async function verifyWhitelisted() {
  const c = client();
  const tx = new Transaction();
  tx.moveCall({
    target: `${cfg.deepbookPkg}::pool::whitelisted`,
    typeArguments: [SUI_T, DEEP_T],
    arguments: [tx.object(cfg.poolId)],
  });
  tx.setSender(cfg.sender);
  const res = await c.simulateTransaction({ transaction: tx, include: { commandResults: true } });
  const { t } = unwrap(res);
  const cr = res.commandResults || [];
  const bcs = cr[0]?.returnValues?.[0]?.bcs;
  const val = bcs ? bcs[0] === 1 : null; // bool BCS = 1 byte
  console.log('whitelisted=', val, 'status=', JSON.stringify(t.status));
  if (val !== true) { console.error('NOT whitelisted!'); process.exit(1); }
}

// ---------------------------------------------------------------------------
// Task 4 (added later): seedLiquidity, verifyDepth
// ---------------------------------------------------------------------------

const cmd = process.argv[2];
const fns = { createPool, verifyWhitelisted };
if (!fns[cmd]) {
  console.error('usage: node deploy_deepbook.mjs <createPool|seedLiquidity|verifyDepth>');
  process.exit(1);
}
await fns[cmd]();
