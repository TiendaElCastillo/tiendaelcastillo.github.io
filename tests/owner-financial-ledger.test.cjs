const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.join(__dirname, "..");
const read = (relative) => {
  const file = path.join(root, relative);
  return fs.existsSync(file) ? fs.readFileSync(file, "utf8") : "";
};
const financeScript = read("assets/owner-financial-ledger.js");
const migration = read("supabase/migrations/20270101210000_owner_financial_ledger.sql");
const indexMigration = read("supabase/migrations/20270102022500_owner_financial_fk_indexes.sql");
const journalMigration = read("supabase/migrations/20270102032222_financial_journal_v2.sql");
const adminScript = read("assets/admin-panel.js");
const html = read("index.html");
const sw = read("sw.js");
const workflow = read(".github/workflows/checkout-reliability.yml");
const sandbox = { window: {} };
if (financeScript) vm.runInNewContext(financeScript, sandbox, { filename: "owner-financial-ledger.js" });
const utils = sandbox.window.castleOwnerFinanceUtils || {};

test("la entrada decimal acepta coma o punto sin convertir importes a Number", () => {
  assert.equal(typeof utils.normalizeDecimalInput, "function");
  assert.equal(utils.normalizeDecimalInput("1200,50"), "1200.50");
  assert.equal(utils.normalizeDecimalInput("0007.25000000"), "7.25000000");
  assert.equal(utils.normalizeDecimalInput("1.234,56"), null, "No debe adivinar separadores de miles");
  assert.equal(utils.normalizeDecimalInput("-20"), null);
  assert.equal(utils.normalizeDecimalInput("1.123456789"), null, "El ledger usa como máximo ocho decimales");
});

test("los importes grandes se formatean exactamente sin pérdida IEEE-754", () => {
  assert.equal(typeof utils.formatDecimalExact, "function");
  assert.equal(utils.formatDecimalExact("123456789012345.67890000"), "123.456.789.012.345,6789");
  assert.equal(utils.formatDecimalExact("-1200.00000000"), "-1.200");
});

test("la transferencia interna exige dos cuentas de la misma unidad e importes iguales", () => {
  assert.equal(typeof utils.buildEntryPlan, "function");
  const result = utils.buildEntryPlan({
    type: "transfer",
    sourceAccount: { id: "cash-a", asset_code: "CUP", account_kind: "cash" },
    sourceAmount: "1200",
    destinationAccount: { id: "cash-b", asset_code: "CUP", account_kind: "cash" },
    destinationAmount: "1200"
  });
  assert.equal(result.error, null);
  assert.deepEqual(JSON.parse(JSON.stringify(result.entries)), [
    { account_id: "cash-a", direction: "out", amount: "1200", asset_code: "CUP" },
    { account_id: "cash-b", direction: "in", amount: "1200", asset_code: "CUP" }
  ]);
  const invalid = utils.buildEntryPlan({
    type: "transfer",
    sourceAccount: { id: "cash-a", asset_code: "CUP" },
    sourceAmount: "1200",
    destinationAccount: { id: "wallet", asset_code: "USDT" },
    destinationAmount: "1"
  });
  assert.ok(invalid.error);
});

test("una conversión admite cantidades distintas solo cuando las unidades difieren", () => {
  const result = utils.buildEntryPlan({
    type: "conversion",
    sourceAccount: { id: "cash", asset_code: "CUP" },
    sourceAmount: "1200",
    destinationAccount: { id: "qv", asset_code: "QUSD" },
    destinationAmount: "1"
  });
  assert.equal(result.error, null);
  const invalid = utils.buildEntryPlan({
    type: "conversion",
    sourceAccount: { id: "cash-a", asset_code: "CUP" },
    sourceAmount: "1200",
    destinationAccount: { id: "cash-b", asset_code: "CUP" },
    destinationAmount: "1200"
  });
  assert.ok(invalid.error);
});

test("la venta de saldo móvil y los movimientos de Coronas conservan unidades y naturaleza", () => {
  const resale = utils.buildEntryPlan({
    type: "mobile_resale",
    sourceAccount: { id: "mobile", asset_code: "MOBILE", account_kind: "mobile_credit" },
    sourceAmount: "120",
    destinationAccount: { id: "cup", asset_code: "CUP", account_kind: "cash" },
    destinationAmount: "700"
  });
  assert.equal(resale.error, null);
  const liability = utils.buildEntryPlan({
    type: "customer_liability",
    sourceAccount: { id: "cup", asset_code: "CUP", account_kind: "cash" },
    sourceAmount: "1200",
    destinationAccount: { id: "coronas", asset_code: "CORONA", account_kind: "customer_liability" },
    destinationAmount: "1"
  });
  assert.equal(liability.error, null);
  assert.equal(liability.entries[0].direction, "in");
  assert.equal(liability.entries[1].direction, "in");
});

test("el saldo inicial puede documentarse en cero sin inventar un saldo", () => {
  const opening = utils.buildEntryPlan({
    type: "opening_balance",
    destinationAccount: { id: "cash", asset_code: "CUP" },
    destinationAmount: "0"
  });
  assert.equal(opening.error, null);
  assert.equal(opening.entries[0].amount, "0");
});

test("la clave idempotente permanece estable al reintentar el mismo movimiento y cambia al editarlo", () => {
  assert.equal(typeof utils.stableIdempotencyKey, "function");
  assert.equal(typeof utils.clearIdempotencyKey, "function");
  const form = { dataset: {} };
  const firstPayload = { transaction_type: "income", amount: "1200", reference: "abc" };
  const firstKey = utils.stableIdempotencyKey(form, firstPayload);
  const retryKey = utils.stableIdempotencyKey(form, firstPayload);
  assert.equal(retryKey, firstKey, "Un reintento idéntico debe reutilizar la clave");
  const changedKey = utils.stableIdempotencyKey(form, { ...firstPayload, amount: "1300" });
  assert.notEqual(changedKey, firstKey, "Cambiar el movimiento requiere una clave nueva");
  utils.clearIdempotencyKey(form);
  const nextKey = utils.stableIdempotencyKey(form, firstPayload);
  assert.notEqual(nextKey, changedKey, "Tras guardar correctamente debe comenzar un movimiento nuevo");
});

test("el panel administrativo incorpora Libro financiero sin alterar sus ocho paneles originales", () => {
  assert.match(adminScript, /\["finance","Libro financiero"\]/);
  assert.match(adminScript, /window\.initOwnerFinancialLedgerPanel\(admin\)/);
  assert.match(adminScript, /window\.loadOwnerFinancialLedger/);
  assert.match(adminScript, /"finance"/);
});

test("el módulo se carga antes del organizador del panel y nunca se incluye en páginas públicas separadas", () => {
  const financeIndex = html.indexOf("owner-financial-ledger.js");
  const adminIndex = html.indexOf("admin-panel.js?v=35");
  assert.ok(financeIndex >= 0, "index.html debe cargar el nuevo módulo");
  assert.ok(adminIndex > financeIndex, "El módulo financiero debe definirse antes de organizar el panel");
  assert.match(html, /admin-panel\.css\?v=38/);
});

test("la caché PWA incluye el nuevo script y renueva el shell", () => {
  assert.match(sw, /shell-v267/);
  assert.match(sw, /owner-financial-ledger\.js/);
  assert.match(sw, /admin-panel\.js\?v=35/);
  assert.match(sw, /admin-panel\.css\?v=38/);
});

test("el ledger propio usa NUMERIC, RLS, autorización administrativa y privilegios mínimos", () => {
  assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.owner_financial_accounts/i);
  assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.owner_financial_transactions/i);
  assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.owner_financial_entries/i);
  assert.match(migration, /CREATE TABLE IF NOT EXISTS public\.owner_financial_balance_snapshots/i);
  assert.match(migration, /NUMERIC\s*\(\s*24\s*,\s*8\s*\)/i);
  assert.match(migration, /private\.is_admin\(\)/i);
  assert.match(migration, /ENABLE ROW LEVEL SECURITY/i);
  assert.match(migration, /REVOKE ALL ON TABLE/i);
  assert.match(migration, /security_invoker\s*=\s*true/i);
  assert.doesNotMatch(migration, /\b(?:FLOAT|REAL)\b/i);
  assert.doesNotMatch(migration, /ALTER TABLE public\.(?:pricing_settings|orders|wallet_transactions)\b/i);
});

test("los movimientos contabilizados son append-only y se corrigen con reversión", () => {
  assert.match(migration, /owner_financial_reject_mutation/i);
  assert.match(migration, /owner_financial_reverse_transaction/i);
  assert.match(migration, /reversal_of/i);
  assert.match(migration, /owner_financial_post_transaction/i);
  assert.match(migration, /idempotency_key/i);
});

test("las cuatro claves foráneas nuevas del libro tienen índices dedicados", () => {
  assert.match(indexMigration, /owner_financial_accounts_created_by_idx/);
  assert.match(indexMigration, /owner_financial_accounts_updated_by_idx/);
  assert.match(indexMigration, /owner_financial_transactions_created_by_idx/);
  assert.match(indexMigration, /owner_financial_snapshots_created_by_idx/);
  assert.doesNotMatch(indexMigration, /public\\.(?!owner_financial_)/);
});

test("el panel financiero no consulta ni ejecuta operaciones monetarias de proveedores", () => {
  assert.doesNotMatch(financeScript, /central-one-order|central-one-sync|qvapay.*(?:withdraw|transfer|buy)|fetch\s*\(/i);
  assert.match(financeScript, /currentProfile\?\.role\s*!==\s*"admin"/);
});

test("el workflow ejecuta la suite del libro y su integración aislada PostgreSQL", () => {
  assert.match(workflow, /owner-financial-ledger\.test\.cjs/);
  assert.match(workflow, /owner-financial-ledger\.integration\.sh/);
});


test("el diario v2 conserva importe nativo, tasa histórica y equivalente funcional exacto", () => {
  assert.ok(journalMigration.includes("CREATE TABLE IF NOT EXISTS public.owner_financial_journal_entries"));
  assert.ok(journalMigration.includes("native_amount numeric(24,8)"));
  assert.ok(journalMigration.includes("fx_rate_to_usdt numeric(24,12)"));
  assert.ok(journalMigration.includes("GENERATED ALWAYS AS (round(native_amount * fx_rate_to_usdt, 8)) STORED"));
  assert.ok(journalMigration.includes("rate_observed_at timestamptz NOT NULL"));
  assert.ok(journalMigration.includes("functional_currency text NOT NULL DEFAULT 'USDT'"));
  const executableSql = journalMigration.split("\n").filter(line => !line.trimStart().startsWith("--")).join("\n");
  assert.doesNotMatch(executableSql, /\b(?:FLOAT|REAL|DOUBLE PRECISION)\s*(?:\(|,|;|\)|$)/i);
});

test("el diario v2 permite varias partidas pero rechaza asientos desbalanceados", () => {
  assert.ok(journalMigration.includes("v_count NOT BETWEEN 2 AND 32"));
  assert.ok(journalMigration.includes("v_debits IS DISTINCT FROM v_credits"));
  assert.ok(journalMigration.includes("DEFERRABLE INITIALLY DEFERRED"));
  assert.ok(journalMigration.includes("owner_financial_assert_journal_balanced"));
  assert.ok(journalMigration.includes("'payment_received'"));
});

test("los anticipos CUP, Cubacel, QUSD y USDT son pasivos separados de Coronas", () => {
  for (const code of [
    "customer_advance_cup",
    "customer_advance_mobile",
    "customer_advance_qusd",
    "customer_advance_usdt"
  ]) assert.ok(journalMigration.includes(code), `Falta la cuenta ${code}`);
  assert.ok(journalMigration.includes("asset_code <> 'MOBILE' OR account_kind IN ('mobile_credit','customer_liability')"));
  assert.ok(journalMigration.includes("account_kind <> 'customer_liability' OR asset_code IN ('CUP','MOBILE','QUSD','USDT','CORONA')"));
  // Corona liability remains the existing v1 account; v2 deliberately does not seed it twice.
  assert.ok(migration.includes("customer_coronas_liability"));
});

test("la valoración USDT fija la tasa base y conserva la paridad Corona 1:1", () => {
  assert.ok(journalMigration.includes("v_account.asset_code = 'USDT'"));
  assert.ok(journalMigration.includes("v_rate_source <> 'base_currency'"));
  assert.ok(journalMigration.includes("v_account.asset_code = 'CORONA'"));
  assert.ok(journalMigration.includes("v_rate_source <> 'contractual_parity'"));
  assert.ok(journalMigration.includes("rate_quality IN ('confirmed','partial','estimated')"));
  assert.ok(journalMigration.includes("functional_balance_complete"));
});

test("las líneas v2 son privadas, append-only y solo se insertan por RPC de administrador", () => {
  assert.ok(journalMigration.includes("ALTER TABLE public.owner_financial_journal_entries ENABLE ROW LEVEL SECURITY"));
  assert.ok(journalMigration.includes("owner_financial_journal_entries_admin_select"));
  assert.ok(journalMigration.includes("REVOKE ALL ON TABLE public.owner_financial_journal_entries FROM PUBLIC, anon, authenticated"));
  assert.ok(journalMigration.includes("owner_financial_journal_entries_append_only"));
  assert.ok(journalMigration.includes("IF v_uid IS NULL OR NOT private.is_admin()"));
  assert.ok(journalMigration.includes("SECURITY DEFINER"));
  assert.ok(journalMigration.includes("SET search_path = ''"));
  assert.ok(journalMigration.includes("public.owner_financial_post_journal_v2"));
  assert.ok(journalMigration.includes("public.owner_financial_reverse_journal_v2"));
  assert.ok(journalMigration.includes("GRANT EXECUTE ON FUNCTION public.owner_financial_post_journal_v2(jsonb) TO authenticated"));
});

test("la vista financiera v2 combina saldos nativos y marca incompleta la historia legacy sin tasa", () => {
  assert.ok(journalMigration.includes("CREATE OR REPLACE VIEW public.owner_financial_account_balances_v2"));
  assert.ok(journalMigration.includes("WITH (security_invoker = true)"));
  assert.ok(journalMigration.includes("has_unvalued_v1_history"));
  assert.ok(journalMigration.includes("incomplete_v1_unvalued_history"));
  assert.ok(journalMigration.includes("incomplete_missing_opening_balance"));
  assert.ok(journalMigration.includes("calculated_functional_balance_usdt"));
});

test("la migración v2 no modifica pedidos, pagos, precios ni cartera de clientes", () => {
  for (const protectedTable of [
    "ALTER TABLE public.orders",
    "ALTER TABLE public.wallet_transactions",
    "ALTER TABLE public.wallet_deposits",
    "ALTER TABLE public.pricing_settings",
    "ALTER TABLE public.pricing_rate_history",
    "UPDATE public.orders",
    "UPDATE public.wallet_transactions",
    "UPDATE public.wallet_deposits",
    "UPDATE public.pricing_settings",
    "UPDATE public.pricing_rate_history"
  ]) assert.equal(journalMigration.includes(protectedTable), false, `No debe tocar ${protectedTable}`);
  assert.doesNotMatch(journalMigration, /central-one-order|central-one-sync|qvapay.*(?:withdraw|transfer|buy)/i);
});

test("la integración PostgreSQL ejecuta también la migración y escenarios v2", () => {
  const integration = read("tests/owner-financial-ledger.integration.sh");
  assert.ok(integration.includes("20270102032222_financial_journal_v2.sql"));
  assert.ok(integration.includes("owner_financial_post_journal_v2"));
  assert.ok(integration.includes("owner_financial_reverse_journal_v2"));
  assert.ok(integration.includes("Unbalanced v2 journal"));
});
