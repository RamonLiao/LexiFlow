/**
 * IntentBridge setup on fresh publish — guardian trust root + policy.
 * ==================================================================
 * Mirrors the Task-7 setup sequence against the self-deployed deployment.
 * AdminCap + GuardianRegistry are created by guardian::init at publish time
 * (captured into deepbook-config.json as ibAdminCap / ibRegistry).
 *
 * Demo trust root: enclave pubkey = 0x42-seed pk (gen_all.mjs). register_enclave_demo
 * bypasses Nitro attestation (DEMO-ONLY, DELETE before mainnet).
 *
 * Usage: node scripts/setup_intentbridge.mjs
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
const PKG = cfg.intentbridgePkg;
const CLOCK = '0x6';

// 0x42-seed enclave pubkey (must match gen_all.mjs enclave_pk).
const ENCLAVE_PK_HEX = '2152f8d19b791d24453242e15f2eab6cb7cffa7b6a5ed30097960e069881db12';
const pkBytes = Array.from(Buffer.from(ENCLAVE_PK_HEX, 'hex'));

function saveCfg(patch) {
  Object.assign(cfg, patch);
  writeFileSync(CFG_PATH, JSON.stringify(cfg, null, 2) + '\n');
  console.log('cfg updated:', Object.keys(patch).join(', '));
}
function loadSigner() {
  const out = execFileSync('sui', ['keytool', 'export', '--key-identity', cfg.sender, '--json'], { encoding: 'utf8' });
  const k = JSON.parse(out).exportedPrivateKey;
  return Ed25519Keypair.fromSecretKey(k);
}
function client() { return new SuiGrpcClient({ network: 'testnet', baseUrl: cfg.baseUrl }); }
function unwrap(res) {
  const t = res.Transaction || res.FailedTransaction;
  if (!t) throw new Error('no Transaction: ' + JSON.stringify(res).slice(0, 300));
  return { kind: res.$kind, t };
}
async function exec(tx, label) {
  const c = client();
  tx.setSender(cfg.sender);
  const res = await c.signAndExecuteTransaction({ transaction: tx, signer: loadSigner(), include: { effects: true, objectTypes: true } });
  const { kind, t } = unwrap(res);
  console.log(`[${label}] digest=${t.digest} status=${JSON.stringify(t.status)}`);
  if (kind === 'FailedTransaction' || t.status?.success === false || t.status?.error) {
    console.error('FAILED:', JSON.stringify(t.status)); process.exit(1);
  }
  await c.waitForTransaction({ digest: t.digest });
  return t;
}
function findType(t, prefix) {
  for (const [id, ty] of Object.entries(t.objectTypes || {})) if ((ty || '').startsWith(prefix)) return id;
  return null;
}

async function main() {
  // TX1: mint Cap<GuardianWitness> + create+share EnclaveConfig
  let tx = new Transaction();
  const cap = tx.moveCall({ target: `${PKG}::guardian::new_guardian_cap`, arguments: [tx.object(cfg.ibAdminCap)] });
  tx.moveCall({
    target: `${PKG}::enclave::create_enclave_config`,
    typeArguments: [`${PKG}::guardian::GuardianWitness`],
    arguments: [cap, tx.pure.string('guardian-demo'),
      tx.pure.vector('u8', []), tx.pure.vector('u8', []), tx.pure.vector('u8', [])],
  });
  tx.transferObjects([cap], tx.pure.address(cfg.sender));
  let t = await exec(tx, 'newCap+createConfig');
  const guardianCap = findType(t, `${PKG}::enclave::Cap<`);
  const enclaveConfig = findType(t, `${PKG}::enclave::EnclaveConfig<`);
  console.log('guardianCap=', guardianCap, 'enclaveConfig=', enclaveConfig);
  saveCfg({ guardianCap, enclaveConfig });

  // TX2: register demo enclave (shares Enclave internally)
  tx = new Transaction();
  tx.moveCall({
    target: `${PKG}::enclave::register_enclave_demo`,
    typeArguments: [`${PKG}::guardian::GuardianWitness`],
    arguments: [tx.object(cfg.enclaveConfig), tx.pure.vector('u8', pkBytes), tx.object(cfg.guardianCap)],
  });
  t = await exec(tx, 'registerEnclaveDemo');
  const enclave = findType(t, `${PKG}::enclave::Enclave<`);
  console.log('enclave=', enclave);
  saveCfg({ enclave });

  // TX3: bootstrap trust root
  tx = new Transaction();
  tx.moveCall({
    target: `${PKG}::guardian::bootstrap_enclave`,
    arguments: [tx.object(cfg.ibAdminCap), tx.object(cfg.ibRegistry), tx.object(cfg.enclave), tx.object(cfg.enclaveConfig)],
  });
  await exec(tx, 'bootstrapEnclave');

  // TX4: create owned IntentPolicy + PolicyCap (empty whitelist = allow-all)
  tx = new Transaction();
  tx.moveCall({
    target: `${PKG}::policy::create`,
    arguments: [
      tx.pure.u64(1_000_000_000_000n),     // max_per_tx (>= 0.1 SUI = 1e8)
      tx.pure.u64(1_000_000_000_000_000n), // max_per_day
      tx.pure.vector('address', []),       // empty whitelist → allow-all
      tx.pure.u64(0n),                     // expiry_ms = perpetual
      tx.object(CLOCK),
    ],
  });
  t = await exec(tx, 'createPolicy');
  const policy = findType(t, `${PKG}::policy::IntentPolicy`);
  const policyCap = findType(t, `${PKG}::policy::PolicyCap`);
  console.log('policy=', policy, 'policyCap=', policyCap);
  saveCfg({ policy, policyCap });

  console.log('\n✅ setup complete');
}
await main();
