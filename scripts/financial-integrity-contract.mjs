import { readFileSync } from 'node:fs'

const migration = readFileSync('supabase/migrations/20261207120000_fix_pos_reversal_bank_integrity.sql', 'utf8').toLowerCase()
const contract = readFileSync('supabase/tests/pos_reversal_financial_integrity_contract.sql', 'utf8').toLowerCase()
const moneyFlow = readFileSync('src/app/finance/money-flow/page.tsx', 'utf8')
const checks = [
  ['reversal copies bank account dimension', migration.includes('reversal_reason,bank_account_id') && migration.includes('coalesce(l.bank_account_id')],
  ['reversal adjusts bank balance', migration.includes('update public.bank_accounts') && migration.includes('current_balance=coalesce(current_balance,0)-v_bank_flow.net_amount')],
  ['reversal preserves one-time row lock', migration.includes('for update') && migration.includes('is_reversed=true')],
  ['reversal rejects missing source ledger', migration.includes('original pos ledger group is missing') && migration.includes('v_original_ledger_rows')], 
  ['reversal rejects unbalanced source ledger', migration.includes('original pos ledger group is unbalanced') && migration.includes('abs(v_original_debit-v_original_credit)>0.01')],
  ['reversal requires valid stock item rows', migration.includes('v_transaction_item_rows') && migration.includes('v_invalid_item_rows') && migration.includes('pos sale has no transaction items')],
  ['reversal copies every source journal row', migration.includes('get diagnostics v_reversal_rows = row_count') && migration.includes('v_reversal_rows<>v_original_ledger_rows')],
  ['database contract checks missing source guards', contract.includes('source ledger existence and balance must be validated') && contract.includes('stock restoration requires valid transaction item rows')],

  ['database contract asserts bank accounting', contract.includes('update public.bank_accounts') && contract.includes('bank_account_id')],
  ['money flow selects reversal state', moneyFlow.includes('is_reversed')],
  ['money flow reports reversal separately', moneyFlow.includes('POS Sale Reversal') && moneyFlow.includes("direction:'out'")],
  ['reconciliation no longer exempts reversal groups', migration.includes('unbalanced_ledger_groups') && !migration.includes("not like 'reversal:%'")],
  ['money flow audits every ledger group', moneyFlow.includes('Math.abs(g.debit - g.credit) > 0.005) issues.push')],
]
const failed = checks.filter(([, ok]) => !ok)
for (const [name, ok] of checks) process.stdout.write(`${ok ? 'PASS' : 'FAIL'} ${name}\n`)
if (failed.length) process.exit(1)
