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
const journalV2Script = read("assets/owner-financial-journal-v2.js");
const migration = read("supabase/migrations/20270101210000_owner_financial_ledger.sql");
const indexMigration = read("supabase/migrations/20270102022500_owner_financial_fk_indexes.sql");
const journalMigration = read("supabase/migrations/20270102033039_financial_journal_v2.sql");
const adminScript = read("assets/admin-panel.js");
const html = read("index.html");
const sw = read("sw.js");
const workflow = read(".github/workflows/checkout-reliability.yml");
const sandbox = { window: {} };
if (financeScript) vm.runInNewContext(financeScript, sandbox, { filename: "owner-financial-ledger.js" });
function financeAccountRef(id, asset_code, account_class) {
  return {
    account_id:id,
    asset_code,
    account_class,
    is_active:true,
    is_posting_enabled:true,
  };
}

const utils = sandbox.window.castleOwnerFinanceUtils || {};
const journalSandbox = { window: {} };
if (journalV2Script) vm.runInNewContext(journalV2Script, journalSandbox, { filename: "owner-financial-journal-v2.js" });
const journalV2 = journalSandbox.window.castleOwnerFinancialJournalV2 || {};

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
    sourceAccount: { id: "cash-a", asset_code: "CUP", account_kind: "11111111-1111-4111-8111-111111111111" },
    sourceAmount: "1200",
    destinationAccount: { id: "cash-b", asset_code: "CUP", account_kind: "11111111-1111-4111-8111-111111111111" },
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
    sourceAccount: { id: "11111111-1111-4111-8111-111111111111", asset_code: "CUP" },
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
    destinationAccount: { id: "cup", asset_code: "CUP", account_kind: "11111111-1111-4111-8111-111111111111" },
    destinationAmount: "700"
  });
  assert.equal(resale.error, null);
  const liability = utils.buildEntryPlan({
    type: "customer_liability",
    sourceAccount: { id: "cup", asset_code: "CUP", account_kind: "11111111-1111-4111-8111-111111111111" },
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
    destinationAccount: { id: "11111111-1111-4111-8111-111111111111", asset_code: "CUP" },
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
  assert.match(html, /admin-panel\.css\?v=40/);
});

test("la caché PWA incluye el nuevo script y renueva el shell", () => {
  assert.match(sw, /shell-v269/);
  assert.match(sw, /owner-financial-ledger\.js/);
  assert.match(sw, /admin-panel\.js\?v=35/);
  assert.match(sw, /admin-panel\.css\?v=40/);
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
  assert.ok(integration.includes("20270102033039_financial_journal_v2.sql"));
  assert.ok(integration.includes("owner_financial_post_journal_v2"));
  assert.ok(integration.includes("owner_financial_reverse_journal_v2"));
  assert.ok(integration.includes("Unbalanced v2 journal"));
});


test("el constructor del diario v2 calcula equivalentes funcionales con BigInt y redondeo PostgreSQL", () => {
  assert.equal(typeof journalV2.multiplyToFunctional, "function");
  const amount = journalV2.parseFixed("1200.00", 8, 16);
  const rate = journalV2.parseFixed("0.000833333333", 12, 12);
  assert.equal(journalV2.formatFixed(journalV2.multiplyToFunctional(amount, rate), 8), "1");
  const tie = journalV2.multiplyToFunctional(
    journalV2.parseFixed("1", 8, 16),
    journalV2.parseFixed("0.000000005", 12, 12),
  );
  assert.equal(journalV2.formatFixed(tie, 8), "0.00000001", "Los empates positivos se redondean alejándose de cero");
});

test("el constructor crea un asiento multimoneda equilibrado en USDT funcional", () => {
  const result = journalV2.buildJournalPayload({
    header: {
      transaction_type: "payment_received",
      description: "Pago directo convertido en anticipo",
      occurred_at: "2027-01-02T12:00:00.000Z",
      external_source: "ete_cubacel",
      external_reference: "synthetic-event-001",
      idempotency_key: "test-journal-v2-balanced",
      user_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    },
    lines: [
      {
        account_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", asset_code: "CUP", side: "debit", amount: "1200.00",
        fx_rate_to_usdt: "0.000833333333", rate_source: "actual_transaction",
        rate_quality: "confirmed", rate_observed_at: "2027-01-02T12:00:00.000Z",
      },
      {
        account_id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", asset_code: "CUP", side: "credit", amount: "1200",
        fx_rate_to_usdt: "0.000833333333", rate_source: "actual_transaction",
        rate_quality: "confirmed", rate_observed_at: "2027-01-02T12:00:00.000Z",
      },
    ],
  });
  assert.equal(result.error, null);
  assert.equal(result.debit_usdt, "1");
  assert.equal(result.credit_usdt, "1");
  assert.equal(result.payload.lines.length, 2);
  assert.equal(result.payload.lines[0].amount, "1200");
});

test("el constructor permite venta y coste de proveedor en el mismo asiento equilibrado", () => {
  const observed = "2027-01-02T12:00:00.000Z";
  const result = journalV2.buildJournalPayload({
    header: {
      transaction_type: "sale_recognition",
      description: "Venta, liquidación de anticipo y coste de Central One",
      occurred_at: observed,
      idempotency_key: "test-journal-v2-sale-cogs",
    },
    lines: [
      {
        account_id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb", asset_code: "CUP", side: "debit", amount: "1200",
        fx_rate_to_usdt: "0.000833333333", rate_source: "actual_transaction",
        rate_quality: "confirmed", rate_observed_at: observed,
      },
      {
        account_id: "cccccccc-cccc-4ccc-8ccc-cccccccccccc", asset_code: "USDT", side: "credit", amount: "1",
        fx_rate_to_usdt: "1", rate_source: "base_currency",
        rate_quality: "confirmed", rate_observed_at: observed,
      },
      {
        account_id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd", asset_code: "USDT", side: "debit", amount: "0.40",
        fx_rate_to_usdt: "1", rate_source: "base_currency",
        rate_quality: "confirmed", rate_observed_at: observed,
      },
      {
        account_id: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee", asset_code: "USDT", side: "credit", amount: "0.40",
        fx_rate_to_usdt: "1", rate_source: "base_currency",
        rate_quality: "confirmed", rate_observed_at: observed,
      },
    ],
  });
  assert.equal(result.error, null);
  assert.equal(result.debit_usdt, "1.4");
  assert.equal(result.credit_usdt, "1.4");
  assert.equal(result.payload.lines.length, 4);
});

test("el constructor bloquea asientos desbalanceados antes de llamar a Supabase", () => {
  const result = journalV2.buildJournalPayload({
    header: {
      transaction_type: "payment_received",
      description: "Asiento deliberadamente desbalanceado",
      occurred_at: "2027-01-02T12:00:00.000Z",
      idempotency_key: "test-journal-v2-unbalanced",
    },
    lines: [
      {
        account_id: "11111111-1111-4111-8111-111111111111", asset_code: "CUP", side: "debit", amount: "1200",
        fx_rate_to_usdt: "0.001", rate_source: "actual_transaction",
        rate_quality: "confirmed", rate_observed_at: "2027-01-02T12:00:00.000Z",
      },
      {
        account_id: "22222222-2222-4222-8222-222222222222", asset_code: "CUP", side: "credit", amount: "1000",
        fx_rate_to_usdt: "0.001", rate_source: "actual_transaction",
        rate_quality: "confirmed", rate_observed_at: "2027-01-02T12:00:00.000Z",
      },
    ],
  });
  assert.equal(result.payload, null);
  assert.ok(result.error);
  assert.equal(result.debit_usdt, "1.2");
  assert.equal(result.credit_usdt, "1");
});

test("el constructor fija USDT a uno y respeta la paridad contractual de Corona", () => {
  const observed = "2027-01-02T12:00:00.000Z";
  const buildPair = (asset, rate, source) => journalV2.buildJournalPayload({
    header: {
      transaction_type: "payment_received",
      description: "Prueba tasa de referencia",
      occurred_at: observed,
      idempotency_key: "test-rate-" + asset + "-" + rate.replace(".", "_"),
      user_id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
    },
    lines: [
      {
        account_id: "11111111-1111-4111-8111-111111111111", asset_code: asset, side: "debit", amount: "1",
        fx_rate_to_usdt: rate, rate_source: source, rate_quality: "confirmed",
        rate_observed_at: observed,
      },
      {
        account_id: "33333333-3333-4333-8333-333333333333", asset_code: asset, side: "credit", amount: "1",
        fx_rate_to_usdt: rate, rate_source: source, rate_quality: "confirmed",
        rate_observed_at: observed,
      },
    ],
  });
  assert.equal(buildPair("USDT", "1", "base_currency").error, null);
  assert.equal(buildPair("USDT", "1.01", "base_currency").error, "USDT debe valorarse exactamente a 1 con fuente base_currency.");
  assert.equal(buildPair("CORONA", "1", "contractual_parity").error, null);
  assert.equal(buildPair("CORONA", "1.01", "contractual_parity").error, "Corona debe conservar la paridad contractual 1:1.");
});

test("el constructor conserva tasas estimadas y bloquea tasas observadas después del hecho", () => {
  const header = {
    transaction_type: "conversion",
    description: "Prueba de calidad de tasa",
    occurred_at: "2027-01-02T12:00:00.000Z",
    idempotency_key: "test-journal-v2-quality",
  };
  const line = {
    account_id: "11111111-1111-4111-8111-111111111111", asset_code: "CUP", side: "debit", amount: "1200",
    fx_rate_to_usdt: "0.001", rate_source: "estimated", rate_quality: "estimated",
    rate_observed_at: "2027-01-02T12:00:00.000Z",
  };
  const result = journalV2.buildJournalPayload({
    header,
    lines: [line, { ...line, account_id: "22222222-2222-4222-8222-222222222222", side: "credit" }],
  });
  assert.equal(result.error, null);
  assert.equal(result.payload.lines[0].rate_quality, "estimated");
  const stale = journalV2.buildJournalPayload({
    header: { ...header, idempotency_key: "test-journal-v2-future-rate" },
    lines: [line, { ...line, account_id: "22222222-2222-4222-8222-222222222222", side: "credit", rate_observed_at: "2027-01-02T12:06:00.000Z" }],
  });
  assert.equal(stale.payload, null);
  assert.ok(stale.error);
});

test("el constructor rechaza cuentas repetidas, importes ambiguos y calidad de tasa incoherente", () => {
  const header = {
    transaction_type: "payment_received",
    description: "Prueba de datos inválidos",
    occurred_at: "2027-01-02T12:00:00.000Z",
    idempotency_key: "test-journal-v2-invalid",
  };
  const line = {
    account_id: "44444444-4444-4444-8444-444444444444", asset_code: "CUP", side: "debit", amount: "1",
    fx_rate_to_usdt: "1", rate_source: "actual_transaction", rate_quality: "confirmed",
    rate_observed_at: "2027-01-02T12:00:00.000Z",
  };
  assert.ok(journalV2.buildJournalPayload({header, lines:[line,{...line,side:"credit"}]}).error);
  assert.ok(journalV2.buildJournalPayload({header, lines:[line,{...line,account_id:"55555555-5555-4555-8555-555555555555",side:"credit",amount:"1,00"}]}).error);
  assert.ok(journalV2.buildJournalPayload({header, lines:[line,{...line,account_id:"55555555-5555-4555-8555-555555555555",side:"credit",rate_source:"estimated"}]}).error);
});

test("el constructor genera identidad determinista por fuente, referencia y fase", () => {
  assert.equal(
    journalV2.stableSourceKey("ete_cubacel","event-001","payment_received"),
    "owner-finance:v2:ete_cubacel:event-001:payment_received",
  );
  assert.equal(
    journalV2.stableSourceKey("central_one","order-001","delivery_completed"),
    "owner-finance:v2:central_one:order-001:delivery_completed",
  );
  assert.equal(journalV2.stableSourceKey("bad source","event-001","payment_received"), null);
});

test("el constructor del diario v2 no usa aritmética monetaria de coma flotante", () => {
  assert.match(journalV2Script, /BigInt/);
  assert.doesNotMatch(journalV2Script, /Number\(|parseFloat\(|Math\.round/);
});


test("la recarga CUP aprobada registra activo, obligación Corona, bono y diferencia de conversión", () => {
  const result = journalV2.buildCoronaDepositPayload({
    deposit: {
      id: "11111111-1111-4111-8111-111111111111",
      status: "approved",
      payment_method: "Transferencia CUP",
      currency: "CUP",
      amount: "1000",
      exchange_rate: "1300",
      credited_amount: "0.76",
      welcome_bonus_amount: "0.0228",
      created_at: "2027-01-02T10:00:00.000Z",
      reviewed_at: "2027-01-02T10:10:00.000Z",
      reviewed_by: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
      user_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    },
    walletTransaction: { id:"a1a1a1a1-a1a1-41a1-81a1-a1a1a1a1a1a1", deposit_id: "11111111-1111-4111-8111-111111111111", user_id: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", kind: "deposit", currency: "USD", amount: "0.7828", created_at:"2027-01-02T10:10:00.000Z" },
    accounts: {
      assetAccounts: { CUP: financeAccountRef("66666666-6666-4666-8666-666666666666","CUP","asset") },
      coronaLiabilityAccount: financeAccountRef("77777777-7777-4777-8777-777777777777","CORONA","liability"),
      promotionExpenseAccount: financeAccountRef("88888888-8888-4888-8888-888888888888","USDT","expense"),
      conversionClearingAccount: financeAccountRef("99999999-9999-4999-8999-999999999999","USDT","clearing"),
    },
  });
  assert.equal(result.error, null);
  assert.equal(result.debit_usdt, result.credit_usdt);
  assert.equal(result.debit_usdt, "0.79203077");
  assert.equal(result.payload.transaction_type, "corona_deposit");
  assert.equal(result.payload.external_source, "wallet_deposits");
  assert.match(result.payload.idempotency_key, /wallet_deposit:11111111-1111-4111-8111-111111111111:corona_deposit$/);
  assert.equal(result.payload.metadata.source_currency, "CUP");
  assert.equal(result.payload.lines[0].account_id, "66666666-6666-4666-8666-666666666666");
  assert.equal(result.payload.lines[0].side, "debit");
  assert.equal(result.payload.lines[0].rate_quality, "partial", "La tasa de crédito cliente no confirma FX realizable");
  assert.equal(result.payload.metadata.valuation_basis, "customer_credit_rate_snapshot_partial_fx");
  assert.equal(result.payload.lines[1].account_id, "77777777-7777-4777-8777-777777777777");
  assert.equal(result.payload.lines[1].side, "credit");
  assert.equal(result.payload.lines[1].amount, "0.7828");
  assert.ok(result.payload.lines.some(line => line.account_id === "88888888-8888-4888-8888-888888888888" && line.side === "debit" && line.amount === "0.0228"));
  assert.ok(result.payload.lines.some(line => line.account_id === "99999999-9999-4999-8999-999999999999" && line.side === "credit" && line.amount === "0.00923077"));
  assert.equal(result.payload.lines.some(line => line.account_id === "99999999-9999-4999-8999-999999999999" && line.memo?.includes("no se reconoce como beneficio")), true);
  assert.equal(result.payload.metadata.time_basis, "deposit_approval_observed_at");
  assert.equal("user_id" in result.payload.metadata, false);
});

test("la recarga de saldo móvil aprobada usa unidades MOBILE y no se confunde con CUP", () => {
  const result = journalV2.buildCoronaDepositPayload({
    deposit: {
      id: "22222222-2222-4222-8222-222222222222",
      status: "approved",
      user_id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      payment_method: "Saldo móvil",
      currency: "MOBILE",
      amount: "120",
      exchange_rate: "120",
      credited_amount: "1",
      welcome_bonus_amount: "0.03",
      created_at: "2027-01-02T10:00:00.000Z",
      reviewed_at: "2027-01-02T10:02:00.000Z",
      reviewed_by: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
    },
    walletTransaction: {
      id:"a2a2a2a2-a2a2-42a2-82a2-a2a2a2a2a2a2",
      deposit_id: "22222222-2222-4222-8222-222222222222",
      user_id: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb",
      kind: "deposit",
      currency: "USD",
      amount: "1.03",
      created_at:"2027-01-02T10:02:00.000Z",
    },
    accounts: {
      assetAccounts: { MOBILE: financeAccountRef("acacacac-acac-4cac-8cac-acacacacacac","MOBILE","asset") },
      coronaLiabilityAccount: financeAccountRef("77777777-7777-4777-8777-777777777777","CORONA","liability"),
      promotionExpenseAccount: financeAccountRef("88888888-8888-4888-8888-888888888888","USDT","expense"),
    },
  });
  assert.equal(result.error, null);
  assert.equal(result.debit_usdt, "1.03");
  assert.equal(result.credit_usdt, "1.03");
  assert.equal(result.payload.metadata.source_currency, "MOBILE");
  assert.equal(result.payload.lines[0].account_id, "acacacac-acac-4cac-8cac-acacacacacac");
  assert.equal(result.payload.lines[0].rate_quality, "partial");
  assert.equal(result.payload.metadata.valuation_basis, "customer_credit_rate_snapshot_partial_fx");
  assert.equal(result.payload.lines[0].fx_rate_to_usdt, "0.008333333333");
  assert.equal(result.payload.lines[1].amount, "1.03");
  assert.equal(result.payload.lines[2].account_id, "88888888-8888-4888-8888-888888888888");
});

test("la recarga USDT usa tasa base uno y separa el bono de bienvenida del efectivo", () => {
  const result = journalV2.buildCoronaDepositPayload({
    deposit: {
      id: "33333333-3333-4333-8333-333333333333",
      status: "approved",
      user_id: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
      payment_method: "USDT",
      currency: "USDT",
      amount: "10.1234",
      exchange_rate: "1",
      credited_amount: "10.1234",
      welcome_bonus_amount: "0.3037",
      created_at: "2027-01-02T10:00:00.000Z",
      reviewed_at: "2027-01-02T10:02:00.000Z",
      reviewed_by: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
    },
    walletTransaction: {
      id:"a3a3a3a3-a3a3-43a3-83a3-a3a3a3a3a3a3",
      deposit_id: "33333333-3333-4333-8333-333333333333",
      user_id: "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
      kind: "deposit",
      currency: "USD",
      amount: "10.4271",
      created_at:"2027-01-02T10:02:00.000Z",
    },
    accounts: {
      assetAccounts: { USDT: financeAccountRef("adadadad-adad-4dad-8dad-adadadadadad","USDT","asset") },
      coronaLiabilityAccount: financeAccountRef("77777777-7777-4777-8777-777777777777","CORONA","liability"),
      promotionExpenseAccount: financeAccountRef("88888888-8888-4888-8888-888888888888","USDT","expense"),
      conversionClearingAccount: financeAccountRef("99999999-9999-4999-8999-999999999999","USDT","clearing"),
    },
  });
  assert.equal(result.error, null);
  assert.equal(result.debit_usdt, "10.4271");
  assert.equal(result.credit_usdt, "10.4271");
  assert.equal(result.payload.metadata.source_currency, "USDT");
  assert.equal(result.payload.lines[0].account_id, "adadadad-adad-4dad-8dad-adadadadadad");
  assert.equal(result.payload.lines[0].rate_source, "base_currency");
  assert.equal(result.payload.lines[0].rate_quality, "confirmed");
  assert.equal(result.payload.lines[0].fx_rate_to_usdt, "1");
  assert.equal(result.payload.lines[1].amount, "10.4271");
  assert.equal(result.payload.lines[2].amount, "0.3037");
});

test("la recarga Corona se bloquea si no está aprobada, faltan fechas, tasa o cuentas", () => {
  const base = {
    id: "44444444-4444-4444-8444-444444444444",
    status: "approved",
    payment_method: "Transferencia CUP",
    currency: "CUP",
    amount: "1200",
    exchange_rate: "1200",
    credited_amount: "1",
    welcome_bonus_amount: "0",
    created_at: "2027-01-02T10:00:00.000Z",
    reviewed_at: "2027-01-02T10:02:00.000Z",
      reviewed_by: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
  };
  const walletTransaction = {
    id:"a6a6a6a6-a6a6-46a6-86a6-a6a6a6a6a6a6",
    deposit_id: base.id,
    user_id: "dddddddd-dddd-4ddd-8ddd-dddddddddddd",
    kind: "deposit",
    currency: "USD",
    amount: "1",
    created_at:"2027-01-02T10:02:00.000Z",
  };
  const accounts = {
    assetAccounts: { CUP: financeAccountRef("66666666-6666-4666-8666-666666666666","CUP","asset") },
    coronaLiabilityAccount: financeAccountRef("77777777-7777-4777-8777-777777777777","CORONA","liability"),
    promotionExpenseAccount: financeAccountRef("88888888-8888-4888-8888-888888888888","USDT","expense"),
  };
  assert.ok(journalV2.buildCoronaDepositPayload({deposit:{...base,status:"payment_review",user_id:walletTransaction.user_id},walletTransaction,accounts}).error);
  assert.ok(journalV2.buildCoronaDepositPayload({deposit:{...base,reviewed_at:null,user_id:walletTransaction.user_id},walletTransaction,accounts}).error);
  assert.ok(journalV2.buildCoronaDepositPayload({deposit:{...base,exchange_rate:"0",user_id:walletTransaction.user_id},walletTransaction,accounts}).error);
  assert.ok(journalV2.buildCoronaDepositPayload({deposit:{...base,user_id:walletTransaction.user_id},walletTransaction,accounts:{...accounts,coronaLiabilityAccount:null}}).error);
  assert.ok(journalV2.buildCoronaDepositPayload({deposit:{...base,currency:"MOBILE",user_id:walletTransaction.user_id},walletTransaction,accounts}).error);
  assert.match(journalV2.buildCoronaDepositPayload({
    deposit:{...base,user_id:walletTransaction.user_id,reviewed_by:null},
    walletTransaction,accounts,
  }).error,/administrador/);
  assert.match(journalV2.buildCoronaDepositPayload({
    deposit:{...base,user_id:walletTransaction.user_id},
    walletTransaction:{...walletTransaction,id:null},accounts,
  }).error,/ID o fecha de creación/);
  assert.match(
    journalV2.buildCoronaDepositPayload({
      deposit:{...base,exchange_rate:"1300",credited_amount:"0.76",welcome_bonus_amount:"0.0228",user_id:walletTransaction.user_id},
      walletTransaction:{...walletTransaction,amount:"0.7828"},
      accounts,
    }).error,
    /cuenta puente/,
    "La diferencia de valoración debe ir a clearing, no a beneficio automático",
  );
});


test("el constructor rechaza UUID de cuenta inválido y notas demasiado largas", () => {
  const observed = "2027-01-02T12:00:00.000Z";
  const line = {
    account_id: "11111111-1111-4111-8111-111111111111",
    asset_code: "USDT",
    side: "debit",
    amount: "1",
    fx_rate_to_usdt: "1",
    rate_source: "base_currency",
    rate_quality: "confirmed",
    rate_observed_at: observed,
  };
  const header = {
    transaction_type: "adjustment",
    description: "Prueba UUID",
    occurred_at: observed,
    idempotency_key: "test-journal-v2-uuid",
  };
  assert.match(
    journalV2.buildJournalPayload({header,lines:[{...line,account_id:"not-a-uuid"},{...line,account_id:"22222222-2222-4222-8222-222222222222",side:"credit"}]}).error,
    /UUID válido/,
  );
  assert.match(
    journalV2.buildJournalPayload({header,lines:[{...line,memo:"x".repeat(241)},{...line,account_id:"22222222-2222-4222-8222-222222222222",side:"credit"}]}).error,
    /240 caracteres/,
  );
});

test("la plantilla de recarga Corona registra el bono como gasto y no como efectivo cobrado", () => {
  const result = journalV2.buildCoronaDepositPayload({
    deposit: {
      id: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
      user_id: "abababab-abab-4bab-8bab-abababababab",
      status: "approved",
      payment_method: "USDT",
      currency: "USDT",
      amount: "1",
      exchange_rate: "1",
      credited_amount: "1",
      welcome_bonus_amount: "0.03",
      created_at: "2027-01-02T10:00:00.000Z",
      reviewed_at: "2027-01-02T10:02:00.000Z",
      reviewed_by: "abababab-abab-4bab-8bab-abababababab",
    },
    walletTransaction: {
      id:"a4a4a4a4-a4a4-44a4-84a4-a4a4a4a4a4a4",
      deposit_id: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
      user_id: "abababab-abab-4bab-8bab-abababababab",
      kind: "deposit",
      currency: "USD",
      amount: "1.03",
      created_at:"2027-01-02T10:02:00.000Z",
    },
    accounts: {
      assetAccounts: { USDT: financeAccountRef("adadadad-adad-4dad-8dad-adadadadadad","USDT","asset") },
      coronaLiabilityAccount: financeAccountRef("77777777-7777-4777-8777-777777777777","CORONA","liability"),
      promotionExpenseAccount: financeAccountRef("88888888-8888-4888-8888-888888888888","USDT","expense"),
    },
  });
  assert.equal(result.error, null);
  assert.equal(result.debit_usdt, "1.03");
  assert.equal(result.credit_usdt, "1.03");
  const bonusLine = result.payload.lines.find(line => line.account_id === "88888888-8888-4888-8888-888888888888");
  assert.equal(bonusLine.side, "debit");
  assert.equal(bonusLine.amount, "0.03");
  assert.equal(result.payload.lines.find(line => line.account_id === "adadadad-adad-4dad-8dad-adadadadadad").amount, "1");
});

test("la plantilla Corona exige el movimiento real de cartera exacto y del mismo propietario", () => {
  const deposit = {
    id: "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
    user_id: "abababab-abab-4bab-8bab-abababababab",
    status: "approved",
    payment_method: "USDT",
    currency: "USDT",
    amount: "5",
    exchange_rate: "1",
    credited_amount: "5",
    welcome_bonus_amount: "0",
    created_at: "2027-01-02T10:00:00.000Z",
    reviewed_at: "2027-01-02T10:02:00.000Z",
    reviewed_by: "abababab-abab-4bab-8bab-abababababab",
  };
  const accounts = {
    assetAccounts: { USDT: financeAccountRef("adadadad-adad-4dad-8dad-adadadadadad","USDT","asset") },
    coronaLiabilityAccount: financeAccountRef("77777777-7777-4777-8777-777777777777","CORONA","liability"),
    promotionExpenseAccount: financeAccountRef("88888888-8888-4888-8888-888888888888","USDT","expense"),
  };
  const tx = {
    id:"a5a5a5a5-a5a5-45a5-85a5-a5a5a5a5a5a5",
    deposit_id: deposit.id,
    user_id: deposit.user_id,
    kind: "deposit",
    currency: "USD",
    amount: "5",
    created_at:"2027-01-02T10:02:00.000Z",
  };
  assert.equal(journalV2.buildCoronaDepositPayload({deposit,walletTransaction:tx,accounts}).error, null);
  assert.match(
    journalV2.buildCoronaDepositPayload({deposit,walletTransaction:{...tx,amount:"4.99"},accounts}).error,
    /cartera no coincide/,
  );
  assert.match(
    journalV2.buildCoronaDepositPayload({deposit,walletTransaction:{...tx,user_id:"cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd"},accounts}).error,
    /mismo cliente/,
  );
  assert.match(
    journalV2.buildCoronaDepositPayload({deposit,walletTransaction:{...tx,deposit_id:"dededede-dede-4ede-8ede-dededededede"},accounts}).error,
    /cartera no coincide/,
  );
});


function postedWalletAdvanceFixture(fixture, coronaAccountId, advanceAccountId) {
  const transactionId = "78787878-7878-4878-8878-787878787878";
  const transaction = {
    id: transactionId,
    transaction_type: "customer_advance",
    ledger_version: 2,
    external_source: "wallet_transactions",
    external_reference: fixture.walletTransaction.id,
    metadata: {
      order_reference: String(fixture.order.order_code || fixture.order.id),
    },
  };
  const entries = [
    {
      id: "81818181-8181-4818-8818-818181818181",
      transaction_id: transactionId,
      account_id: coronaAccountId,
      asset_code: "CORONA",
      side: "debit",
      native_amount: fixture.walletTransaction.amount,
      fx_rate_to_usdt: "1",
      functional_amount_usdt: fixture.walletTransaction.amount,
      rate_source: "contractual_parity",
      rate_quality: "confirmed",
    },
    {
      id: "82828282-8282-4828-8828-828282828282",
      transaction_id: transactionId,
      account_id: advanceAccountId,
      asset_code: "USDT",
      side: "credit",
      native_amount: fixture.walletTransaction.amount,
      fx_rate_to_usdt: "1",
      functional_amount_usdt: fixture.walletTransaction.amount,
      rate_source: "base_currency",
      rate_quality: "confirmed",
    },
  ];
  return {
    advanceJournalTransaction: transaction,
    advanceJournalEntries: entries,
    advanceReversalTransactions: [],
  };
}

function walletOrderFixture(overrides = {}) {
  const userId = "12121212-1212-4212-8212-121212121212";
  const orderId = "23232323-2323-4232-8232-232323232323";
  const purchaseId = "34343434-3434-4343-8343-343434343434";
  const paidAt = "2027-01-02T10:01:00.000Z";
  return {
    order: {
      id: orderId,
      user_id: userId,
      order_code: "TC-TEST-01",
      status: "processing",
      central_one_status: "processing",
      payment_source: "wallet",
      payment_method: "Saldo de Tienda El Castillo",
      payment_confirmed_by: userId,
      payment_confirmed_at: paidAt,
      paid_at: paidAt,
      price: "1.00",
      wallet_refund_amount: "1.00",
      created_at: paidAt,
      ...overrides.order,
    },
    walletTransaction: {
      id: purchaseId,
      order_id: orderId,
      user_id: userId,
      kind: "purchase",
      currency: "USD",
      amount: "1.00",
      created_at: paidAt,
      ...overrides.walletTransaction,
    },
    refundTransactions: overrides.refundTransactions ?? [],
  };
}

test("la compra con Coronas reclasifica la obligación a anticipo pendiente, sin reconocer venta", () => {
  const fixture = walletOrderFixture();
  const result = journalV2.buildWalletOrderAdvancePayload({
    ...fixture,
    accounts: {
      coronaLiabilityAccount: financeAccountRef("45454545-4545-4454-8454-454545454545","CORONA","liability"),
      customerAdvanceUsdtAccount: financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability"),
    },
  });
  assert.equal(result.error, null);
  assert.equal(result.debit_usdt, "1");
  assert.equal(result.credit_usdt, "1");
  assert.equal(result.payload.transaction_type, "customer_advance");
  assert.equal(result.payload.external_source, "wallet_transactions");
  assert.match(result.payload.idempotency_key, /wallet_purchase:34343434-3434-4343-8343-343434343434:customer_advance$/);
  assert.equal(result.payload.lines[0].side, "debit");
  assert.equal(result.payload.lines[0].rate_source, "contractual_parity");
  assert.equal(result.payload.lines[1].side, "credit");
  assert.equal(result.payload.lines[1].rate_source, "base_currency");
  assert.equal(result.payload.metadata.cogs_status, "not_available_until_provider_charge_is_verified");
});

test("la venta de una compra con Coronas requiere el anticipo contabilizado y la entrega completa", () => {
  const fixture = walletOrderFixture({
    order: {
      status: "completed",
      central_one_status: "completed",
      central_one_order_id: "67676767-6767-4676-8676-676767676767",
      central_one_reference_code: "CO-TEST-001",
      central_one_checked_at: "2027-01-02T10:05:00.000Z",
    },
  });
  const coronaAccount = financeAccountRef("45454545-4545-4454-8454-454545454545","CORONA","liability");
  const advanceAccount = financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability");
  const postedAdvance = postedWalletAdvanceFixture(fixture,coronaAccount.account_id,advanceAccount.account_id);
  const result = journalV2.buildWalletOrderSaleRecognitionPayload({
    ...fixture,
    ...postedAdvance,
    accounts: {
      coronaLiabilityAccount: coronaAccount,
      customerAdvanceUsdtAccount: advanceAccount,
      salesRevenueAccount: financeAccountRef("89898989-8989-4898-8898-898989898989","USDT","revenue"),
    },
  });
  assert.equal(result.error, null);
  assert.equal(result.debit_usdt, "1");
  assert.equal(result.credit_usdt, "1");
  assert.equal(result.payload.transaction_type, "sale_recognition");
  assert.match(result.payload.idempotency_key, /central_one:23232323-2323-4232-8232-232323232323:delivery_completed$/);
  assert.equal(result.payload.occurred_at, "2027-01-02T10:05:00.000Z");
  assert.equal(result.payload.metadata.cogs_status, "unconfirmed_provider_cost_not_included");
  assert.equal(result.payload.lines[0].side, "debit");
  assert.equal(result.payload.lines[1].side, "credit");
});

test("no se reconoce venta si falta el anticipo o la entrega aún no terminó", () => {
  const fixture = walletOrderFixture({order:{status:"completed",central_one_status:"completed",central_one_reference_code:"CO-001",central_one_checked_at:"2027-01-02T10:05:00.000Z"}});
  const missingAdvance = journalV2.buildWalletOrderSaleRecognitionPayload({
    ...fixture,
    advanceJournalTransaction:{},
    accounts:{
      coronaLiabilityAccount: financeAccountRef("45454545-4545-4454-8454-454545454545","CORONA","liability"),
      customerAdvanceUsdtAccount: financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability"),
      salesRevenueAccount: financeAccountRef("89898989-8989-4898-8898-898989898989","USDT","revenue"),
    },
  });
  assert.match(missingAdvance.error,/anticipo original/);
  const processing = walletOrderFixture({order:{central_one_status:"processing"}});
  const notDelivered = journalV2.buildWalletOrderSaleRecognitionPayload({
    ...processing,
    advanceJournalTransaction:{
      transaction_type:"customer_advance",ledger_version:2,
      external_source:"wallet_transactions",external_reference:processing.walletTransaction.id,
    },
    accounts:{
      customerAdvanceUsdtAccount: financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability"),
      salesRevenueAccount: financeAccountRef("89898989-8989-4898-8898-898989898989","USDT","revenue"),
    },
  });
  assert.match(notDelivered.error,/ambos completados/);
});

test("la reclasificación Corona bloquea importes, propietarios, reembolsos y pagos no-wallet", () => {
  const fixture = walletOrderFixture();
  const accounts = {
    coronaLiabilityAccount: financeAccountRef("45454545-4545-4454-8454-454545454545","CORONA","liability"),
    customerAdvanceUsdtAccount: financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability"),
  };
  assert.match(journalV2.buildWalletOrderAdvancePayload({
    ...fixture,walletTransaction:{...fixture.walletTransaction,amount:"0.99"},accounts,
  }).error,/no coincide exactamente/);
  assert.match(journalV2.buildWalletOrderAdvancePayload({
    ...fixture,walletTransaction:{...fixture.walletTransaction,user_id:"abababab-abab-4bab-8bab-abababababab"},accounts,
  }).error,/no coincide con el pedido/);
  assert.match(journalV2.buildWalletOrderAdvancePayload({
    ...fixture,refundTransactions:[{
      order_id:fixture.order.id,user_id:fixture.order.user_id,kind:"refund",currency:"USD",amount:"1",
    }],accounts,
  }).error,/reembolso registrado/);
  assert.match(journalV2.buildWalletOrderAdvancePayload({
    ...fixture,refundTransactions:undefined,accounts,
  }).error,/ausencia de reembolsos/);
  assert.match(journalV2.buildWalletOrderAdvancePayload({
    ...fixture,order:{...fixture.order,payment_source:"direct"},accounts,
  }).error,/compra con cartera/);
});


function directPaymentCandidateFixture(asset = "MOBILE",sourceSystem = "ete_cubacel") {
  const orderId = "91919191-9191-4919-8919-919191919191";
  const sourceId = asset === "MOBILE"
    ? "92929292-9292-4929-8929-929292929292"
    : "93939393-9393-4939-8939-939393939393";
  const occurredAt = "2027-01-02T10:00:00.000Z";
  return {
    order: {
      id: orderId,
      order_code: "TC-DIRECT-01",
      status: "processing",
      payment_source: "direct",
      payment_confirmed_by: null,
      payment_confirmed_at: occurredAt,
      proof_path: "private-proof/direct-fixture.jpg",
      player_id_validated: true,
      player_id_validated_at: occurredAt,
      payment_confirmation_source: sourceSystem,
      payment_confirmation_event_id: asset === "MOBILE" ? sourceId : null,
      payment_confirmation_transfer_event_id: asset === "CUP" ? sourceId : null,
      payment_method: asset === "MOBILE" ? "Saldo móvil" : "Transferencia CUP",
      payment_submethod: asset === "MOBILE" ? null : "transfermovil",
      price: "1200",
    },
    paymentCandidate: {
      eligible: true,
      status: "ready_for_accounting_review",
      posting: {
        source_system: sourceSystem,
        source_table: asset === "MOBILE" ? "private.ete_cubacel_events" : "private.transfer_cup_events",
        source_id: sourceId,
        posting_type: "payment_received",
        order_id: orderId,
        amount: "1200.00",
        currency: "CUP",
        asset_code: asset,
        occurred_at: occurredAt,
        evidence_quality: asset === "MOBILE" ? "ete_exact_inbound_sms_order_match" : "pago_x_movil_operational_match_owner_approved",
        verification_policy: asset === "MOBILE" ? "exact_sender_phone_amount_and_unique_order_match" : "exact_recipient_amount_reference_and_unique_order_with_periodic_audit",
      },
    },
    fxEvidence: {
      asset_code: asset,
      rate_to_usdt: asset === "MOBILE" ? "0.001" : "0.000833333333",
      rate_source: "owner_observed",
      rate_quality: "confirmed",
      proof_reference: "synthetic-exchange-transaction-001",
      rate_observed_at: occurredAt,
    },
    accounts: {
      assetAccounts: {
        MOBILE: financeAccountRef("aaaaaaa1-aaaa-4aaa-8aaa-aaaaaaaaaaa1","MOBILE","asset"),
        CUP: financeAccountRef("aaaaaaa2-aaaa-4aaa-8aaa-aaaaaaaaaaa2","CUP","asset"),
      },
      customerAdvanceAccounts: {
        MOBILE: financeAccountRef("bbbbbbb1-bbbb-4bbb-8bbb-bbbbbbbbbbb1","MOBILE","liability"),
        CUP: financeAccountRef("bbbbbbb2-bbbb-4bbb-8bbb-bbbbbbbbbbb2","CUP","liability"),
      },
    },
  };
}

test("ETECSA y Transfermóvil crean anticipos usando el activo nativo correcto", () => {
  const mobile = directPaymentCandidateFixture("MOBILE","ete_cubacel");
  const mobileResult = journalV2.buildDirectPaymentAdvancePayload(mobile);
  assert.equal(mobileResult.error, null);
  assert.equal(mobileResult.debit_usdt, "1.2");
  assert.equal(mobileResult.credit_usdt, "1.2");
  assert.equal(mobileResult.payload.lines[0].account_id,mobile.accounts.assetAccounts.MOBILE.account_id);
  assert.equal(mobileResult.payload.lines[1].account_id,mobile.accounts.customerAdvanceAccounts.MOBILE.account_id);
  assert.equal(mobileResult.payload.lines[0].rate_quality,"confirmed");
  assert.equal(mobileResult.payload.metadata.phase,"direct_payment_to_pending_order_advance");

  const cup = directPaymentCandidateFixture("CUP","transfermovil");
  const cupResult = journalV2.buildDirectPaymentAdvancePayload(cup);
  assert.equal(cupResult.error, null);
  assert.equal(cupResult.debit_usdt,"1");
  assert.equal(cupResult.credit_usdt,"1");
  assert.equal(cupResult.payload.lines[0].account_id,cup.accounts.assetAccounts.CUP.account_id);
  assert.equal(cupResult.payload.lines[1].account_id,cup.accounts.customerAdvanceAccounts.CUP.account_id);
  assert.match(cupResult.payload.idempotency_key,/transfermovil:93939393-9393-4939-8939-939393939393:payment_received$/);
});

test("el anticipo directo bloquea tasas faltantes, antiguas o de otra unidad", () => {
  const base = directPaymentCandidateFixture("CUP","transfermovil");
  assert.match(journalV2.buildDirectPaymentAdvancePayload({...base,fxEvidence:null}).error,/tasa histórica/);
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...base,
    fxEvidence:{...base.fxEvidence,rate_observed_at:"2027-01-02T10:06:00.000Z"},
  }).error,/después del pago/);
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...base,
    fxEvidence:{...base.fxEvidence,asset_code:"MOBILE"},
  }).error,/no corresponde a la unidad/);
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...base,
    fxEvidence:{...base.fxEvidence,rate_source:"estimated",rate_quality:"confirmed"},
  }).error,/calidad estimated/);
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...base,
    fxEvidence:{...base.fxEvidence,proof_reference:""},
  }).error,/referencia de evidencia/);
  const partialRate = journalV2.buildDirectPaymentAdvancePayload({
    ...base,
    fxEvidence:{...base.fxEvidence,rate_quality:"partial",proof_reference:""},
  });
  assert.equal(partialRate.error,null);
  assert.equal(partialRate.payload.lines[0].rate_quality,"partial");
  assert.equal(partialRate.payload.metadata.rate_proof_reference,undefined);
});

test("el anticipo directo no acepta un candidato manual o un pedido distinto", () => {
  const base = directPaymentCandidateFixture("MOBILE","ete_cubacel");
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...base,
    paymentCandidate:{...base.paymentCandidate,eligible:false},
  }).error,/no ha superado la conciliación/);
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...base,
    paymentCandidate:{...base.paymentCandidate,posting:{...base.paymentCandidate.posting,order_id:"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"}},
  }).error,/confirmación automática directa/);
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...base,
    order:{...base.order,payment_confirmed_by:"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"},
  }).error,/confirmación automática directa/);
});


test("la devolución a Coronas requiere fallo final, reembolso del proveedor y abono exacto de cartera", () => {
  const fixture = walletOrderFixture({
    order: {
      status:"failed",
      central_one_status:"failed",
      central_one_order_id:"67676767-6767-4676-8676-676767676767",
      central_one_response:{refund:{refunded:true},wallet_refund:{refunded:true,credited_amount:"1.00",currency:"USD"}},
    },
  });
  const refundTransaction = {
    id:"abababab-abab-4bab-8bab-abababababab",
    order_id:fixture.order.id,
    user_id:fixture.order.user_id,
    kind:"refund",
    currency:"USD",
    amount:"1.00",
    created_at:"2027-01-02T10:07:00.000Z",
  };
  const coronaAccount = financeAccountRef("45454545-4545-4454-8454-454545454545","CORONA","liability");
  const advanceAccount = financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability");
  const postedAdvance = postedWalletAdvanceFixture(fixture,coronaAccount.account_id,advanceAccount.account_id);
  const result = journalV2.buildWalletOrderRefundPayload({
    ...fixture,
    refundTransaction,
    ...postedAdvance,
    saleJournalTransactions:[],
    accounts:{
      customerAdvanceUsdtAccount: advanceAccount,
      coronaLiabilityAccount: coronaAccount,
    },
  });
  assert.equal(result.error,null);
  assert.equal(result.debit_usdt,"1");
  assert.equal(result.credit_usdt,"1");
  assert.equal(result.payload.transaction_type,"refund");
  assert.equal(result.payload.lines[0].side,"debit");
  assert.equal(result.payload.lines[0].rate_source,"base_currency");
  assert.equal(result.payload.lines[1].side,"credit");
  assert.equal(result.payload.lines[1].rate_source,"contractual_parity");
  assert.equal(result.payload.metadata.provider_refund_confirmed,true);
  assert.equal(result.payload.metadata.provider_refund_value_not_represented,true);
  assert.match(result.payload.idempotency_key,/wallet_refund:abababab-abab-4bab-8bab-abababababab:advance_refund$/);
});

test("el reembolso bloquea falta de devolución del proveedor, importe incorrecto o venta ya reconocida", () => {
  const fixture=walletOrderFixture({
    order:{
      status:"cancelled",
      central_one_status:"cancelled",
      central_one_order_id:"67676767-6767-4676-8676-676767676767",
      central_one_response:{refund:{refunded:true},wallet_refund:{refunded:true,credited_amount:"1.00",currency:"USD"}},
    },
  });
  const refundTransaction={
    id:"abababab-abab-4bab-8bab-abababababab",
    order_id:fixture.order.id,
    user_id:fixture.order.user_id,
    kind:"refund",
    currency:"USD",
    amount:"1",
    created_at:"2027-01-02T10:07:00.000Z",
  };
  const accounts={
    customerAdvanceUsdtAccount: financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability"),
    coronaLiabilityAccount: financeAccountRef("45454545-4545-4454-8454-454545454545","CORONA","liability"),
  };
  const postedAdvance = postedWalletAdvanceFixture(
    fixture,
    accounts.coronaLiabilityAccount.account_id,
    accounts.customerAdvanceUsdtAccount.account_id,
  );
  const base={
    ...fixture,
    refundTransaction,
    ...postedAdvance,
    saleJournalTransactions:[],
    accounts,
  };
  assert.match(journalV2.buildWalletOrderRefundPayload({
    ...base,order:{...fixture.order,central_one_response:{refund:{refunded:false}}},
  }).error,/no conserva una confirmación/);
  assert.match(journalV2.buildWalletOrderRefundPayload({
    ...base,refundTransaction:{...refundTransaction,amount:"0.99"},
  }).error,/no coincide con el débito original/);
  assert.match(journalV2.buildWalletOrderRefundPayload({
    ...base,order:{...fixture.order,central_one_response:{refund:{refunded:true},wallet_refund:{refunded:false,credited_amount:"1",currency:"USD"}}},
  }).error,/no confirma que la devolución se haya acreditado/);
  assert.match(journalV2.buildWalletOrderRefundPayload({
    ...base,order:{...fixture.order,central_one_response:{refund:{refunded:true},wallet_refund:{refunded:true,credited_amount:"0.99",currency:"USD"}}},
  }).error,/no coincide con el movimiento acreditado/);
  assert.match(journalV2.buildWalletOrderRefundPayload({
    ...base,saleJournalTransactions:[{
      transaction_type:"sale_recognition",ledger_version:2,external_source:"central_one_order",
      external_reference:fixture.order.central_one_order_id,
    }],
  }).error,/venta reconocida/);
  assert.equal(journalV2.buildWalletOrderRefundPayload({
    ...base,
    saleJournalTransactions:[{
      transaction_type:"sale_recognition",ledger_version:2,external_source:"central_one_order",
      external_reference:"99999999-9999-4999-8999-999999999999",
    }],
  }).error,null,"Una venta de otro pedido no debe bloquear este reembolso");
  assert.match(journalV2.buildWalletOrderRefundPayload({
    ...base,advanceJournalTransaction:{},
  }).error,/no coincide con esta orden/);
  assert.match(journalV2.buildWalletOrderRefundPayload({
    ...base,refundTransaction:{...refundTransaction,kind:"adjustment"},
  }).error,/tipo de movimiento/);
  assert.match(journalV2.buildWalletOrderRefundPayload({
    ...base,saleJournalTransactions:undefined,
  }).error,/descartar una venta/);
});


test("las plantillas verifican unidad, clase y estado de las cuentas antes de preparar asientos", () => {
  const direct = directPaymentCandidateFixture("MOBILE","ete_cubacel");
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...direct,
    accounts:{
      ...direct.accounts,
      assetAccounts:{
        ...direct.accounts.assetAccounts,
        MOBILE:financeAccountRef("aaaaaaa1-aaaa-4aaa-8aaa-aaaaaaaaaaa1","CUP","asset"),
      },
    },
  }).error,/unidad MOBILE/);
  assert.match(journalV2.buildDirectPaymentAdvancePayload({
    ...direct,
    accounts:{
      ...direct.accounts,
      customerAdvanceAccounts:{
        ...direct.accounts.customerAdvanceAccounts,
        MOBILE:financeAccountRef("bbbbbbb1-bbbb-4bbb-8bbb-bbbbbbbbbbb1","MOBILE","asset"),
      },
    },
  }).error,/clasificación/);

  const wallet = walletOrderFixture();
  assert.match(journalV2.buildWalletOrderAdvancePayload({
    ...wallet,
    accounts:{
      coronaLiabilityAccount:financeAccountRef("45454545-4545-4454-8454-454545454545","CUP","liability"),
      customerAdvanceUsdtAccount:financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability"),
    },
  }).error,/unidad CORONA/);

  const coronaDeposit = {
    deposit:{
      id:"eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
      user_id:"abababab-abab-4bab-8bab-abababababab",
      status:"approved",
      payment_method:"USDT",
      currency:"USDT",
      amount:"1",
      exchange_rate:"1",
      credited_amount:"1",
      welcome_bonus_amount:"0.03",
      created_at:"2027-01-02T10:00:00.000Z",
      reviewed_at:"2027-01-02T10:02:00.000Z",
      reviewed_by: "abababab-abab-4bab-8bab-abababababab",
    },
    walletTransaction:{
      id:"a7a7a7a7-a7a7-47a7-87a7-a7a7a7a7a7a7",
      deposit_id:"eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee",
      user_id:"abababab-abab-4bab-8bab-abababababab",
      kind:"deposit",
      currency:"USD",
      amount:"1.03",
      created_at:"2027-01-02T10:02:00.000Z",
    },
    accounts:{
      assetAccounts:{USDT:financeAccountRef("adadadad-adad-4dad-8dad-adadadadadad","USDT","asset")},
      coronaLiabilityAccount:financeAccountRef("77777777-7777-4777-8777-777777777777","CORONA","liability"),
      promotionExpenseAccount:financeAccountRef("88888888-8888-4888-8888-888888888888","USDT","revenue"),
    },
  };
  assert.match(journalV2.buildCoronaDepositPayload(coronaDeposit).error,/clasificación/);
});


test("venta y reembolso bloquean anticipos sin partidas completas, con importe distinto o revertidos", () => {
  const fixture = walletOrderFixture({
    order:{
      status:"completed",
      central_one_status:"completed",
      central_one_order_id:"67676767-6767-4676-8676-676767676767",
      central_one_checked_at:"2027-01-02T10:05:00.000Z",
    },
  });
  const coronaAccount = financeAccountRef("45454545-4545-4454-8454-454545454545","CORONA","liability");
  const advanceAccount = financeAccountRef("56565656-5656-4565-8565-565656565656","USDT","liability");
  const accounts = {
    coronaLiabilityAccount:coronaAccount,
    customerAdvanceUsdtAccount:advanceAccount,
    salesRevenueAccount:financeAccountRef("89898989-8989-4898-8898-898989898989","USDT","revenue"),
  };
  const posted = postedWalletAdvanceFixture(fixture,coronaAccount.account_id,advanceAccount.account_id);
  const saleInput = {
    ...fixture,
    ...posted,
    accounts,
  };
  assert.match(journalV2.buildWalletOrderSaleRecognitionPayload({
    ...saleInput,
    advanceJournalEntries:undefined,
  }).error,/exactamente las dos partidas/);
  assert.match(journalV2.buildWalletOrderSaleRecognitionPayload({
    ...saleInput,
    advanceJournalEntries:posted.advanceJournalEntries.map((line,index) =>
      index === 0 ? {...line,native_amount:"0.99"} : line
    ),
  }).error,/no coincide exactamente/);
  assert.match(journalV2.buildWalletOrderSaleRecognitionPayload({
    ...saleInput,
    advanceReversalTransactions:[{reversal_of:posted.advanceJournalTransaction.id}],
  }).error,/ya fue revertido/);
  assert.equal(journalV2.buildWalletOrderSaleRecognitionPayload({
    ...saleInput,
    advanceJournalEntries:posted.advanceJournalEntries,
  }).error,null);
});


function postedDirectAdvanceFixture(fixture) {
  const posting = fixture.paymentCandidate.posting;
  const fx = fixture.fxEvidence;
  const order = fixture.order;
  const amount = posting.amount;
  const rate = fx.rate_to_usdt;
  const amountUnits = journalV2.parseFixed(amount,8,16);
  const rateUnits = journalV2.parseFixed(rate,12,12);
  const functional = journalV2.formatFixed(journalV2.multiplyToFunctional(amountUnits,rateUnits),8);
  const assetAccountId = fixture.accounts.assetAccounts[posting.asset_code].account_id;
  const advanceAccountId = fixture.accounts.customerAdvanceAccounts[posting.asset_code].account_id;
  const transactionId = "abababab-abab-4bab-8bab-abababababab";
  return {
    advanceJournalTransaction:{
      id:transactionId,
      transaction_type:"payment_received",
      ledger_version:2,
      external_source:posting.source_system,
      external_reference:posting.source_id,
      metadata:{
        order_reference:String(order.order_code || order.id),
        phase:"direct_payment_to_pending_order_advance",
      },
    },
    advanceJournalEntries:[
      {
        id:"b1b1b1b1-b1b1-41b1-81b1-b1b1b1b1b1b1",
        transaction_id:transactionId,
        account_id:assetAccountId,
        asset_code:posting.asset_code,
        side:"debit",
        native_amount:amount,
        fx_rate_to_usdt:rate,
        functional_amount_usdt:functional,
        rate_source:fx.rate_source,
        rate_quality:fx.rate_quality,
        rate_observed_at:fx.rate_observed_at,
      },
      {
        id:"b2b2b2b2-b2b2-42b2-82b2-b2b2b2b2b2b2",
        transaction_id:transactionId,
        account_id:advanceAccountId,
        asset_code:posting.asset_code,
        side:"credit",
        native_amount:amount,
        fx_rate_to_usdt:rate,
        functional_amount_usdt:functional,
        rate_source:fx.rate_source,
        rate_quality:fx.rate_quality,
        rate_observed_at:fx.rate_observed_at,
      },
    ],
    advanceReversalTransactions:[],
  };
}

function directDeliveredFixture(asset = "MOBILE",source = "ete_cubacel") {
  const fixture = directPaymentCandidateFixture(asset,source);
  fixture.order.status = "completed";
  fixture.order.central_one_status = "completed";
  fixture.order.central_one_order_id = "67676767-6767-4676-8676-676767676767";
  fixture.order.central_one_reference_code = "CO-DIRECT-001";
  fixture.order.central_one_checked_at = "2027-01-02T10:05:00.000Z";
  const postedAdvance = postedDirectAdvanceFixture(fixture);
  return {
    ...fixture,
    ...postedAdvance,
    accounts:{
      ...fixture.accounts,
      salesRevenueAccount:financeAccountRef(
        "89898989-8989-4898-8898-898989898989","USDT","revenue"
      ),
    },
  };
}

test("la venta ETECSA y Transfermóvil reutiliza el anticipo nativo y reconoce el ingreso funcional al entregar", () => {
  for (const [asset,source,expectedFunctional] of [
    ["MOBILE","ete_cubacel","1.2"],
    ["CUP","transfermovil","1"],
  ]) {
    const fixture = directDeliveredFixture(asset,source);
    const result = journalV2.buildDirectPaymentSaleRecognitionPayload(fixture);
    assert.equal(result.error,null,source + ": " + result.error);
    assert.equal(result.debit_usdt,expectedFunctional);
    assert.equal(result.credit_usdt,expectedFunctional);
    assert.equal(result.payload.transaction_type,"sale_recognition");
    assert.equal(result.payload.external_source,"central_one_order");
    assert.equal(result.payload.metadata.payment_source,"direct");
    assert.equal(result.payload.metadata.original_payment_source,source);
    assert.equal(result.payload.metadata.cogs_status,"unconfirmed_provider_cost_not_included");
    assert.equal(result.payload.lines[0].account_id,fixture.accounts.customerAdvanceAccounts[asset].account_id);
    assert.equal(result.payload.lines[0].side,"debit");
    assert.equal(result.payload.lines[0].rate_source,"owner_observed");
    assert.equal(result.payload.lines[0].rate_quality,"confirmed");
    assert.equal(result.payload.lines[1].account_id,fixture.accounts.salesRevenueAccount.account_id);
    assert.equal(result.payload.lines[1].amount,expectedFunctional);
    assert.equal(result.payload.lines[1].side,"credit");
    assert.equal(result.payload.lines[1].rate_source,"base_currency");
    assert.equal(result.payload.occurred_at,"2027-01-02T10:05:00.000Z");
    assert.match(result.payload.idempotency_key,/central_one:91919191-9191-4919-8919-919191919191:delivery_completed$/);
  }
});

test("la venta directa requiere entrega completa, evento original, captura y validación del jugador", () => {
  const fixture = directDeliveredFixture("MOBILE","ete_cubacel");
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,order:{...fixture.order,status:"processing"},
  }).error,/ambos completados/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,order:{...fixture.order,central_one_status:"processing"},
  }).error,/ambos completados/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,order:{...fixture.order,proof_path:null},
  }).error,/comprobante/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,order:{...fixture.order,player_id_validated:false},
  }).error,/validación vigente/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,paymentCandidate:{...fixture.paymentCandidate,eligible:false},
  }).error,/conciliación exacta/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,
    order:{...fixture.order,payment_confirmation_event_id:"invalid"},
    paymentCandidate:{...fixture.paymentCandidate,posting:{...fixture.paymentCandidate.posting,source_id:"invalid"}},
  }).error,/identificador válido/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,order:{...fixture.order,central_one_checked_at:null},
  }).error,/hora observada/);
});

test("la venta directa requiere las mismas partidas, tasa y calidad del anticipo original", () => {
  const fixture = directDeliveredFixture("MOBILE","ete_cubacel");
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,advanceJournalEntries:undefined,
  }).error,/exactamente las dos partidas/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,
    advanceJournalEntries:fixture.advanceJournalEntries.map((line,index) =>
      index === 0 ? {...line,native_amount:"1199"} : line
    ),
  }).error,/no conserva el importe/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,
    advanceJournalEntries:fixture.advanceJournalEntries.map(line => ({
      ...line,fx_rate_to_usdt:"0.002",
    })),
  }).error,/no conserva el importe/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,advanceReversalTransactions:[{
      reversal_of:fixture.advanceJournalTransaction.id,
    }],
  }).error,/ya fue revertido/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,advanceJournalTransaction:{},
  }).error,/no coincide con el evento/);
  assert.equal(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,advanceJournalEntries:fixture.advanceJournalEntries,
  }).error,null);
});

test("la venta directa conserva valor parcial y bloquea pagos alterados o reembolsados", () => {
  const fixture = directDeliveredFixture("CUP","transfermovil");
  const partial = journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,
    fxEvidence:{...fixture.fxEvidence,rate_quality:"partial",proof_reference:""},
    advanceJournalEntries:fixture.advanceJournalEntries.map(line => ({
      ...line,rate_quality:"partial",
    })),
  });
  assert.equal(partial.error,null);
  assert.equal(partial.payload.lines[0].rate_quality,"partial");
  assert.equal(partial.payload.lines[1].rate_quality,"partial");
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,order:{...fixture.order,payment_source:"wallet"},
  }).error,/pedido directo/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,order:{
      ...fixture.order,
      central_one_response:{external_payment_refund_review:{required:true}},
    },
  }).error,/devolución o revisión de reembolso/);
  assert.match(journalV2.buildDirectPaymentSaleRecognitionPayload({
    ...fixture,fxEvidence:{...fixture.fxEvidence,proof_reference:""},
  }).error,/referencia de evidencia/);
});


test("la presentación de saldos v2 bloquea valoraciones incompletas y diferencia balance de resultados", () => {
  assert.equal(typeof utils.buildBalanceDisplay, "function");
  const missingOpening = utils.buildBalanceDisplay({
    account_class: "asset",
    calculated_native_balance: "1200",
    calculated_functional_balance_usdt: "1",
    functional_balance_complete: false,
    functional_balance_status: "incomplete_missing_opening_balance",
    has_unvalued_v1_history: false,
    all_v2_rates_confirmed: true,
  });
  assert.equal(missingOpening.functionalAmount, null);
  assert.match(missingOpening.functionalStatus, /saldo inicial/i);

  const legacyHistory = utils.buildBalanceDisplay({
    account_class: "asset",
    calculated_native_balance: "1200",
    calculated_functional_balance_usdt: "1",
    functional_balance_complete: false,
    functional_balance_status: "incomplete_v1_unvalued_history",
    has_unvalued_v1_history: true,
    all_v2_rates_confirmed: true,
  });
  assert.equal(legacyHistory.functionalAmount, null);
  assert.match(legacyHistory.functionalStatus, /historial v1/i);

  const estimatedRate = utils.buildBalanceDisplay({
    account_class: "revenue",
    calculated_native_balance: "1",
    calculated_functional_balance_usdt: "1",
    functional_balance_complete: null,
    functional_balance_status: "partial_or_estimated_rate",
    has_unvalued_v1_history: false,
    all_v2_rates_confirmed: false,
  });
  assert.equal(estimatedRate.functionalAmount, null);
  assert.match(estimatedRate.functionalStatus, /tasa.*estimada|parcial/i);

  const completeAsset = utils.buildBalanceDisplay({
    account_class: "asset",
    calculated_native_balance: "1200",
    calculated_functional_balance_usdt: "1",
    functional_balance_complete: true,
    functional_balance_status: "confirmed_v2_history_only",
    has_unvalued_v1_history: false,
    all_v2_rates_confirmed: true,
  });
  assert.equal(completeAsset.functionalAmount, "1");
  assert.match(completeAsset.functionalStatus, /completa/i);

  const confirmedRevenue = utils.buildBalanceDisplay({
    account_class: "revenue",
    calculated_native_balance: "1",
    calculated_functional_balance_usdt: "1",
    functional_balance_complete: null,
    functional_balance_status: "confirmed_v2_history_only",
    has_unvalued_v1_history: false,
    all_v2_rates_confirmed: true,
  });
  assert.equal(confirmedRevenue.functionalAmount, "1");
  assert.match(confirmedRevenue.functionalLabel, /acumulado.*v2/i);
});

test("el panel lee el balance v2 y renderiza las líneas v2 sin perder el historial legacy", () => {
  assert.match(financeScript, /owner_financial_account_balances_v2/);
  assert.match(financeScript, /owner_financial_journal_entries/);
  assert.match(financeScript, /ledger_version/);
  assert.match(financeScript, /owner_financial_reverse_journal_v2/);
  assert.match(financeScript, /owner_financial_reverse_transaction/);
});
