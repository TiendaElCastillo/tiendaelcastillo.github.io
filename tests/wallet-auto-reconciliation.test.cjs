const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const migrationsDir = path.join(root, "supabase", "migrations");
const migrationNames = fs.readdirSync(migrationsDir)
  .filter(name => /wallet_auto_reconciliation\.sql$/.test(name));
const migration = migrationNames.length === 1
  ? fs.readFileSync(path.join(migrationsDir, migrationNames[0]), "utf8")
  : "";
const storefront = fs.readFileSync(path.join(root, "index.html"), "utf8");
const readerRoot = path.join(root, "android", "ete-cubacel-reader", "app", "src", "main", "java", "cu", "tiendaelcastillo", "etecsa");
const localStore = fs.readFileSync(path.join(readerRoot, "CubacelLocalStore.kt"), "utf8");
const paymentSearch = fs.readFileSync(path.join(readerRoot, "PaymentEventSearch.kt"), "utf8");
const financialSummary = fs.readFileSync(path.join(readerRoot, "PaymentFinancialSummary.kt"), "utf8");

test("existe una única migración aditiva para las recargas automáticas de Coronas", () => {
  assert.equal(migrationNames.length, 1, "Debe existir exactamente una migración con nombre wallet_auto_reconciliation");
  assert.match(migration, /ADD COLUMN IF NOT EXISTS payment_submethod/);
  assert.match(migration, /matched_deposit_id/);
  assert.match(migration, /candidate_deposit_id/);
  assert.match(migration, /payment_confirmation_ete_event_id/);
  assert.match(migration, /payment_confirmation_transfer_event_id/);
  assert.doesNotMatch(migration, /DROP TABLE|TRUNCATE|DELETE\s+FROM/i);
});

test("solo ETECSA y Transfermóvil tienen rutas de acreditación automática de Coronas", () => {
  assert.match(migration, /private\.ete_cubacel_reconcile_wallet_deposit/);
  assert.match(migration, /private\.transfer_cup_reconcile_wallet_deposit/);
  assert.match(migration, /service_role/);
  assert.match(migration, /wallet_transactions/);
  assert.match(migration, /welcome_bonus_amount/);
  assert.match(migration, /castle-wallet-first-deposit:/);
  assert.match(migration, /ambiguous/);
});

test("los métodos CUP manuales se distinguen sin reinterpretar depósitos históricos", () => {
  assert.match(migration, /transfermovil/);
  assert.match(migration, /enzona/);
  assert.match(migration, /mitransfer/);
  assert.match(migration, /banca_remota/);
  assert.match(migration, /IS NULL/);
  assert.match(migration, /payment_submethod/);
});

test("la recarga de Coronas explica qué métodos son automáticos y cuáles manuales", () => {
  assert.match(storefront, /walletDepositSubmethod/);
  assert.match(storefront, /Transfermóvil/);
  assert.match(storefront, /EnZona/);
  assert.match(storefront, /MiTransfer/);
  assert.match(storefront, /iPhone/);
  assert.match(storefront, /revisión manual/i);
  assert.match(storefront, /automátic[ao]/i);
});

test("el historial local permite buscar el pedido vinculado sin ocultar ingresos externos", () => {
  assert.match(localStore, /serverOrderCode/);
  assert.match(localStore, /serverOrderId/);
  assert.match(localStore, /"serverOrderCode"/);
  assert.match(localStore, /"serverOrderId"/);
  assert.match(localStore, /"serverDepositId"/);
  assert.match(paymentSearch, /fun matches/);
  assert.match(financialSummary, /order_code/);
  assert.match(financialSummary, /sin pedido web vinculado/i);
  assert.match(financialSummary, /Recarga de Coronas acreditada en la cartera/);
});

test("el aviso de seguridad de la cartera explica la conciliación automática y su revisión manual de respaldo", () => {
  const safetyNote = storefront.match(/<div class="notice checkout-safety-note wallet-deposit-safety-note"[^>]*>([\\s\\S]*?)<\\/div>/i)?.[1] || "";
  assert.match(safetyNote, /aviso firmado/i);
  assert.match(safetyNote, /única solicitud/i);
  assert.match(safetyNote, /revisión manual/i);
  assert.doesNotMatch(safetyNote, /después aprobará la recarga de Coronas/i);
});
