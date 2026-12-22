import { readFileSync, existsSync, readdirSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseMigrationHistory } from './verify-production-migration-history.mjs';

const FOUNDATION_VERSION = '20261219180000';
const OLD_LIFECYCLE_VERSION = '20261222194205';
const EXPECTED_LIFECYCLE_VERSION = '20261219200000';

export function inspectHistory(output, expectedVersions = null) {
  const entries = parseMigrationHistory(output);
  const localOnly = entries.filter((entry) => entry.local && !entry.remote).map((entry) => entry.local);
  const remoteOnly = entries.filter((entry) => !entry.local && entry.remote).map((entry) => entry.remote);
  const mismatched = entries.filter((entry) => entry.local && entry.remote && entry.local !== entry.remote);

  const localVersions = entries.filter((entry) => entry.local).map((entry) => entry.local);
  const remoteVersions = entries.filter((entry) => entry.remote).map((entry) => entry.remote);
  if (new Set(localVersions).size !== localVersions.length || new Set(remoteVersions).size !== remoteVersions.length) {
    throw new Error('Migration history contains duplicate local or remote version entries.');
  }
  if (expectedVersions) {
    const expected = [...expectedVersions].sort();
    const actualLocal = [...localVersions].sort();
    const actualRemote = [...remoteVersions].sort();
    const allowedRemote = [
      ...expected.filter((version) => !localOnly.includes(version)),
      ...(remoteOnly.includes(OLD_LIFECYCLE_VERSION) ? [OLD_LIFECYCLE_VERSION] : []),
    ].sort();
    if (JSON.stringify(actualLocal) !== JSON.stringify(expected) || JSON.stringify(actualRemote) !== JSON.stringify(allowedRemote)) {
      throw new Error('Migration history does not exactly match the repository migration inventory and the single approved legacy version.');
    }
  }
  if (mismatched.length !== 0) {
    throw new Error('Unexpected local/remote version mismatch: ' + mismatched.map((entry) => entry.local + '/' + entry.remote).join(','));
  }

  const foundationMatched = entries.some((entry) => entry.local === FOUNDATION_VERSION && entry.remote === FOUNDATION_VERSION);
  const lifecycleMatched = entries.some((entry) => entry.local === EXPECTED_LIFECYCLE_VERSION && entry.remote === EXPECTED_LIFECYCLE_VERSION);
  const lifecyclePending = localOnly.includes(EXPECTED_LIFECYCLE_VERSION);

  if (!foundationMatched) {
    throw new Error('Refusing Migration #2 history repair: prerequisite foundation migration is not reconciled.');
  }
  if (remoteOnly.length === 1 && remoteOnly[0] === OLD_LIFECYCLE_VERSION && lifecyclePending) {
    return { state: 'lifecycle_initial', entries: entries.length, localOnly: localOnly.length, remoteOnly: remoteOnly.length };
  }
  if (remoteOnly.length === 0 && lifecyclePending) {
    return { state: 'lifecycle_intermediate', entries: entries.length, localOnly: localOnly.length, remoteOnly: 0 };
  }
  if (remoteOnly.length === 0 && lifecycleMatched) {
    return { state: 'complete', entries: entries.length, localOnly: localOnly.length, remoteOnly: 0 };
  }

  throw new Error(
    'Refusing Migration #2 history repair: unexpected state. local-only=' + localOnly.length +
    ', remote-only=[' + remoteOnly.join(',') + '], entries=' + entries.length
  );
}

export function verifyCompletedHistory(output, expectedVersions = null) {
  const state = inspectHistory(output, expectedVersions);
  if (state.state !== 'complete') {
    throw new Error('Migration #2 history repair is not complete; detected state=' + state.state);
  }
  return state;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [historyPath, mode = 'preflight'] = process.argv.slice(2);
  if (!historyPath || !['preflight', 'verify'].includes(mode)) {
    throw new Error('Usage: node verify-production-migration-history-repair.mjs <history-file> <preflight|verify>');
  }
  if (!existsSync('supabase/migrations/' + FOUNDATION_VERSION + '_shipment_cost_payable_foundation.sql')) {
    throw new Error('Expected foundation migration file is missing: ' + FOUNDATION_VERSION);
  }
  if (!existsSync('supabase/migrations/' + EXPECTED_LIFECYCLE_VERSION + '_shipment_operational_rpc_lifecycle.sql')) {
    throw new Error('Expected Migration #2 file is missing: ' + EXPECTED_LIFECYCLE_VERSION);
  }
  const output = readFileSync(historyPath, 'utf8');
  const expectedVersions = readdirSync('supabase/migrations')
    .filter((name) => /^\\d{14}_.+\\.sql$/.test(name))
    .map((name) => name.slice(0, 14));
  if (new Set(expectedVersions).size !== expectedVersions.length) {
    throw new Error('Repository contains duplicate migration version filenames.');
  }
  const result = mode === 'verify' ? verifyCompletedHistory(output, expectedVersions) : inspectHistory(output, expectedVersions);
  process.stdout.write('state=' + result.state + '\\n');
  process.stdout.write('entries=' + result.entries + '; local-only=' + result.localOnly + '; remote-only=' + result.remoteOnly + '\\n');
}
