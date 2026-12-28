import { readFileSync } from 'node:fs';
import assert from 'node:assert/strict';

const migration = readFileSync('supabase/migrations/20261228130000_contacts_both_mutation_permissions.sql', 'utf8');
const normalized = migration.toLowerCase().replace(/\s+/g, ' ');

for (const policy of ['contacts_insert', 'contacts_update', 'contacts_delete']) {
  assert.match(normalized, new RegExp('drop policy if exists ' + policy));
  assert.match(normalized, new RegExp('create policy ' + policy));
}
assert.match(normalized, /lower\(coalesce\(contact_type, ''\)\) = 'both'[\s\S]*?fn_has_manual_permission\(array\['customers'\]::text\[\]\)\s+and\s+public\.fn_has_manual_permission\(array\['suppliers'\]::text\[\]\)/);
assert.match(normalized, /for update[\s\S]*?using[\s\S]*?with check/);
assert.match(normalized, /for delete[\s\S]*?using/);
assert.match(normalized, /for insert[\s\S]*?with check/);
console.log('Both-contact mutation permission source contract: passed');
