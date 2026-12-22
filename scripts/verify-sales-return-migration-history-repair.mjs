import { readFileSync, readdirSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseMigrationHistory } from './verify-production-migration-history.mjs';

const EXPECTED_LOCAL = ['20261222190000', '20261222200000'];
const GENERATED_REMOTE = ['20261222213309', '20261222213344'];
const BASE_PENDING = [
  '20261219210000', '20261219230000', '20261219240000', '20261219250000',
  '20261220200000', '20261220210000', '20261220220000', '20261220230000',
  '20261220233000', '20261220233001', '20261220235900',
  '20261221000000', '20261221010000', '20261221020000',
  '20261221120000', '20261221150000', '20261221170000', '20261221180000',
  '20261221200000', '20261221210000',
  '20261222090000', '20261222100000', '20261222110000', '20261222120000',
  '20261222130000', '20261222140000', '20261222150000', '20261222160000',
  '20261222170000', '20261222180000',
];

const STATES = {
  preflight: { localOnly: [...BASE_PENDING, ...EXPECTED_LOCAL], remoteOnly: GENERATED_REMOTE },
  after_revert_20261222213309: { localOnly: [...BASE_PENDING, ...EXPECTED_LOCAL], remoteOnly: ['20261222213344'] },
  after_apply_20261222190000: { localOnly: [...BASE_PENDING, '20261222200000'], remoteOnly: ['20261222213344'] },
  after_revert_20261222213344: { localOnly: [...BASE_PENDING, '20261222200000'], remoteOnly: [] },
  complete: { localOnly: BASE_PENDING, remoteOnly: [] },
};

function sorted(values) {
  return [...values].sort();
}

export function verifySalesReturnHistory(output, state) {
  const expected = STATES[state];
  if (!expected) throw new Error('Unknown migration-history state: ' + state);

  const entries = parseMigrationHistory(output);
  const localVersions = entries.filter((entry) => entry.local).map((entry) => entry.local);
  const remoteVersions = entries.filter((entry) => entry.remote).map((entry) => entry.remote);
  if (new Set(localVersions).size !== localVersions.length || new Set(remoteVersions).size !== remoteVersions.length) {
    throw new Error('Duplicate local or remote migration version detected.');
  }

  const localOnly = entries.filter((entry) => entry.local && !entry.remote).map((entry) => entry.local);
  const remoteOnly = entries.filter((entry) => !entry.local && entry.remote).map((entry) => entry.remote);
  const mismatched = entries.filter((entry) => entry.local && entry.remote && entry.local !== entry.remote);
  if (mismatched.length) {
    throw new Error('Unexpected mismatched versions: ' + mismatched.map((entry) => entry.local + '/' + entry.remote).join(','));
  }
  if (JSON.stringify(sorted(localOnly)) !== JSON.stringify(sorted(expected.localOnly))) {
    throw new Error('Unexpected local-only versions for ' + state + ': ' + sorted(localOnly).join(','));
  }
  if (JSON.stringify(sorted(remoteOnly)) !== JSON.stringify(sorted(expected.remoteOnly))) {
    throw new Error('Unexpected remote-only versions for ' + state + ': ' + sorted(remoteOnly).join(','));
  }

  const inventory = readdirSync('supabase/migrations')
    .filter((name) => /^\d{14}_.+\.sql$/.test(name))
    .map((name) => name.slice(0, 14));
  if (new Set(inventory).size !== inventory.length) throw new Error('Duplicate migration filename versions in repository.');
  if (JSON.stringify(sorted(localVersions)) !== JSON.stringify(sorted(inventory))) {
    throw new Error('Supabase CLI local migration inventory does not exactly match repository filenames.');
  }
  for (const version of [...EXPECTED_LOCAL, ...BASE_PENDING]) {
    if (!inventory.includes(version)) throw new Error('Expected source migration file is missing: ' + version);
  }
  for (const version of GENERATED_REMOTE) {
    if (inventory.includes(version)) throw new Error('Generated Production-only version unexpectedly exists in repository: ' + version);
  }

  const expectedCount = inventory.length + expected.remoteOnly.length;
  if (entries.length !== expectedCount) {
    throw new Error('Migration inventory count mismatch; expected ' + expectedCount + ' history rows, found ' + entries.length + '.');
  }

  return {
    state,
    rows: entries.length,
    localOnly: localOnly.length,
    remoteOnly: remoteOnly.length,
    matched: entries.length - localOnly.length - remoteOnly.length,
  };
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [historyPath, state = 'preflight'] = process.argv.slice(2);
  if (!historyPath) throw new Error('Usage: node verify-sales-return-migration-history-repair.mjs <history-file> <state>');
  const result = verifySalesReturnHistory(readFileSync(historyPath, 'utf8'), state);
  process.stdout.write('state=' + result.state + '\n');
  process.stdout.write('rows=' + result.rows + '; matched=' + result.matched + '; local-only=' + result.localOnly + '; remote-only=' + result.remoteOnly + '\n');
}
