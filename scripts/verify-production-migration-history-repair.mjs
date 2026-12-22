import { readFileSync, existsSync, readdirSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseMigrationHistory } from './verify-production-migration-history.mjs';

const OLD_VERSION = '20261222164409';
const EXPECTED_VERSION = '20261219180000';
const EXPECTED_LOCAL_ONLY_BEFORE_REPAIR = 32;
const EXPECTED_LOCAL_ONLY_AFTER_REPAIR = 31;

export function inspectHistory(output, expectedVersions = null) {
  const entries = parseMigrationHistory(output);
  const localOnly = entries.filter((entry) => entry.local && !entry.remote).map((entry) => entry.local);
  const remoteOnly = entries.filter((entry) => !entry.local && entry.remote).map((entry) => entry.remote);
  const mismatched = entries.filter((entry) => entry.local && entry.remote && entry.local !== entry.remote);
  const targetMatched = entries.some((entry) => entry.local === EXPECTED_VERSION && entry.remote === EXPECTED_VERSION);

  if (new Set(localOnly).size !== localOnly.length || new Set(remoteOnly).size !== remoteOnly.length) {
    throw new Error('Migration history contains duplicate version rows.');
  }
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
      ...(remoteOnly.includes(OLD_VERSION) ? [OLD_VERSION] : []),
    ].sort();
    if (JSON.stringify(actualLocal) !== JSON.stringify(expected) || JSON.stringify(actualRemote) !== JSON.stringify(allowedRemote)) {
      throw new Error('Migration history does not exactly match the repository migration inventory.');
    }
  }
  if (mismatched.length !== 0) {
    throw new Error('Unexpected local/remote version mismatch: ' + mismatched.map((entry) => entry.local + '/' + entry.remote).join(','));
  }

  if (entries.length === 108 && localOnly.length === EXPECTED_LOCAL_ONLY_AFTER_REPAIR && remoteOnly.length === 0 && targetMatched) {
    return { state: 'complete', entries: entries.length, localOnly: localOnly.length, remoteOnly: remoteOnly.length };
  }

  if (localOnly.length === EXPECTED_LOCAL_ONLY_BEFORE_REPAIR && localOnly.includes(EXPECTED_VERSION)) {
    if (entries.length === 109 && remoteOnly.length === 1 && remoteOnly[0] === OLD_VERSION) {
      return { state: 'initial', entries: entries.length, localOnly: localOnly.length, remoteOnly: remoteOnly.length };
    }
    if (entries.length === 108 && remoteOnly.length === 0) {
      return { state: 'intermediate', entries: entries.length, localOnly: localOnly.length, remoteOnly: 0 };
    }
  }

  throw new Error(
    'Refusing history repair: unexpected state. local-only=' + localOnly.length +
    ', remote-only=[' + remoteOnly.join(',') + '], entries=' + entries.length
  );
}

export function verifyCompletedHistory(output, expectedVersions = null) {
  const state = inspectHistory(output, expectedVersions);
  if (state.state !== 'complete') {
    throw new Error('History repair is not complete; detected state=' + state.state);
  }
  return state;
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const [historyPath, mode = 'preflight'] = process.argv.slice(2);
  if (!historyPath || !['preflight', 'verify'].includes(mode)) {
    throw new Error('Usage: node verify-production-migration-history-repair.mjs <history-file> <preflight|verify>');
  }
  if (!existsSync('supabase/migrations/' + EXPECTED_VERSION + '_shipment_cost_payable_foundation.sql')) {
    throw new Error('Expected Main migration file is missing: ' + EXPECTED_VERSION);
  }
  const output = readFileSync(historyPath, 'utf8');
  const expectedVersions = readdirSync('supabase/migrations')
    .filter((name) => /^\d{14}_.+\.sql$/.test(name))
    .map((name) => name.slice(0, 14));
  if (new Set(expectedVersions).size !== expectedVersions.length) {
    throw new Error('Repository contains duplicate migration version filenames.');
  }
  const result = mode === 'verify' ? verifyCompletedHistory(output, expectedVersions) : inspectHistory(output, expectedVersions);
  process.stdout.write('state=' + result.state + '\n');
  process.stdout.write('entries=' + result.entries + '; local-only=' + result.localOnly + '; remote-only=' + result.remoteOnly + '\n');
}
