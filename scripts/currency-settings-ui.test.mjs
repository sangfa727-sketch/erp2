import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const settings = readFileSync("src/app/settings/page.tsx", "utf8");
const panel = readFileSync(
  "src/components/settings/CurrencySettingsPanel.tsx",
  "utf8",
);
const proxy = readFileSync("src/proxy.ts", "utf8");
const sidebar = readFileSync("src/components/layout/Sidebar.tsx", "utf8");
const migration = readFileSync(
  "supabase/migrations/20261219210000_multi_currency_fx_foundation.sql",
  "utf8",
);

test("Currency Settings is exposed only to Owner or Finance-authorized users", () => {
  assert.match(settings, /id: 'currency'.*Currency & Exchange Rates/);
  assert.match(
    settings,
    /if \(tab\.id === 'currency'\) return actorIsOwner \|\| canManageFxRates/,
  );
  assert.match(
    settings,
    /canManageFxRates = actorIsOwner \|\| actorPermissions\.includes\('finance'\)/,
  );
  assert.match(
    settings,
    /canConfigure=\{actorIsOwner\} canManageRates=\{canManageFxRates\}/,
  );
});

test("Finance permission can reach Settings without inheriting unrelated settings tabs", () => {
  assert.ok(
    proxy.includes("permissionKey === 'settings' && (permissions.includes('employees') || permissions.includes('finance'))"),
  );
  assert.ok(
    sidebar.includes("key === 'settings' && isAdmin && (permissions.includes('employees') || permissions.includes('finance'))"),
  );
  assert.match(
    settings,
    /if \(actorIsAdmin && !actorPermissions\.includes\('settings'\)\) return false/,
  );
});

test("Functional currency is configured through the owner-only one-time RPC", () => {
  assert.match(panel, /rpc_owner_set_functional_currency/);
  assert.match(
    migration,
    /Only active Company Owner may configure functional currency/,
  );
  assert.match(
    migration,
    /Functional currency already configured and cannot be changed/,
  );
  assert.doesNotMatch(
    panel,
    /from\(['"]company_currency_settings['"]\)\.(insert|update|upsert|delete)/,
  );
});

test("FX rates are submitted and reviewed only through guarded RPCs", () => {
  assert.match(panel, /rpc_submit_fx_rate/);
  assert.match(panel, /rpc_review_fx_rate/);
  assert.match(panel, /crypto\.randomUUID\(\)/);
  assert.match(panel, /p_reason: reason/);
  assert.match(migration, /Submitter cannot review their own FX rate/);
  assert.match(migration, /Reviewed FX rates are immutable/);
  assert.doesNotMatch(
    panel,
    /from\(['"]fx_rates['"]\)\.(insert|update|upsert|delete)/,
  );
  assert.doesNotMatch(
    panel,
    /from\(['"]fx_rate_events['"]\)\.(insert|update|upsert|delete)/,
  );
});

test("FX reads are explicitly scoped to the active company and bounded", () => {
  assert.match(panel, /eq\(['"]company_id['"], cid\)/);
  assert.match(panel, /\.limit\(100\)/);
  assert.match(
    migration,
    /company_id=\(SELECT public\.current_company_id\(\)\)/,
  );
});

test("FX review actions are hidden for the submitter and fail closed without profile identity", () => {
  assert.match(panel, /item\.submitted_by !== currentProfileId/);
  assert.match(panel, /item\.submitted_by === currentProfileId/);
  assert.match(panel, /!currentProfileId/);
  assert.match(panel, /အခြား Finance အသုံးပြုသူက စစ်ဆေးအတည်ပြုရပါမည်/);
});

test("FX rate input respects numeric(24,12) and preserves decimal text for the RPC", () => {
  assert.match(panel, /\\d\{1,12\}\(\\\.\\d\{1,12\}\)\?/);
  assert.match(panel, /p_rate: rateText/);
  assert.doesNotMatch(panel, /p_rate: Number\(rate\)/);
});

test("Default effective date is calculated in the user's local timezone", () => {
  assert.match(panel, /getTimezoneOffset\(\)/);
  assert.doesNotMatch(panel, /new Date\(\)\.toISOString\(\)\.slice\(0, 10\)/);
});
