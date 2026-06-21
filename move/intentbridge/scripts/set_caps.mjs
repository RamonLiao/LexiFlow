// One-shot: set policy per-tx / per-day caps via PolicyCap so the Act-2 oversize
// swap (0.3 SUI) exceeds max_per_tx (0.2 SUI) → ETxCapExceeded, while the happy
// swap (0.1 SUI) passes.
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const cfg = JSON.parse(readFileSync(resolve(here, 'deepbook-config.json'), 'utf8'));

const MAX_PER_TX = '200000000';   // 0.2 SUI
const MAX_PER_DAY = '1000000000'; // 1 SUI

const out = execFileSync('sui', ['client', 'call', '--json', '--gas-budget', '20000000',
  '--package', cfg.intentbridgePkg, '--module', 'policy', '--function', 'set_caps',
  '--args', cfg.policyCap, cfg.policy, MAX_PER_TX, MAX_PER_DAY], { encoding: 'utf8' });
const r = JSON.parse(out);
console.log('set_caps status:', r.effects?.status?.status ?? r.effects?.status);
console.log('digest:', r.digest);
