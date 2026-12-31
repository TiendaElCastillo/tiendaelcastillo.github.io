"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const read = (relative) => fs.readFileSync(path.join(root, relative), "utf8");
const migrationPath = "supabase/migrations/20261227210000_payment_operations_controls.sql";
const migration = fs.existsSync(path.join(root, migrationPath)) ? read(migrationPath) : "";
const order = read("supabase/functions/central-one-order/index.ts");
const api = read("supabase/functions/ete-cubacel-api/index.ts");
const admin = read("assets/admin-panel.js");
const html = read("index.html");
const sw = read("sw.js");

test("la migración crea un control privado de despacho sin cambiar el comportamiento inicial", () => {
  assert.ok(migration, "Falta la migración de control global");
  assert.match(migration, /CREATE TABLE IF NOT EXISTS private\.central_one_dispatch_control/);
  assert.match(migration, /ENABLE ROW LEVEL SECURITY/);
  assert.match(migration, /paused boolean NOT NULL DEFAULT false/);
  assert.match(migration, /INSERT INTO private\.central_one_dispatch_control[\s\S]*?false/);
  assert.match(migration, /REVOKE ALL ON TABLE private\.central_one_dispatch_control FROM PUBLIC, anon, authenticated/);
});

test("las RPC privilegiadas limitan la ejecución a service_role y validan al administrador", () => {
  assert.match(migration, /FUNCTION public\.central_one_dispatch_control_get\(p_admin_id uuid\)/);
  assert.match(migration, /FUNCTION public\.central_one_dispatch_control_set\(\s*p_admin_id uuid,\s*p_paused boolean,\s*p_reason text\s*\)/);
  assert.match(migration, /FUNCTION public\.ete_cubacel_list_events\(p_admin_id uuid\)/);
  assert.ok((migration.match(/SECURITY DEFINER/g) || []).length >= 3);
  assert.ok((migration.match(/coalesce\(auth\.jwt\(\)->>'role', ''\) <> 'service_role'/g) || []).length >= 3);
  assert.match(migration, /p\.role = 'admin'/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.central_one_dispatch_control_get/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public.central_one_dispatch_control_set/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public.ete_cubacel_list_events/);
});

test("ETECSA event history is bounded and does not return raw SMS or full sender phone", () => {
  assert.match(migration, /LIMIT 100/);
  assert.match(migration, /sender_last4/);
  assert.match(migration, /matched_order_id/);
  assert.doesNotMatch(migration, /raw_sms|sms_body|message_body|notification_text/i);
  assert.doesNotMatch(migration, /'sender_phone'\s*,\s*e\.sender_phone/);
});

test("the Central One function exposes admin-only read and write controls", () => {
  assert.match(order, /action\s*===\s*["']dispatch_control_get["']/);
  assert.match(order, /action\s*===\s*["']dispatch_control_set["']/);
  assert.match(order, /central_one_dispatch_control_get/);
  assert.match(order, /central_one_dispatch_control_set/);
  assert.match(order, /adminContext\(req\)/);
});

test("all new dispatches are gated, but status refresh remains outside the pause", () => {
  const syncStart = order.indexOf("async function syncOpenOrders");
  const queueStart = order.indexOf("walletAutoDispatch = await dispatchPendingWalletOrders", syncStart);
  const pauseRead = order.indexOf("readCentralOneDispatchControl()", syncStart);
  assert.ok(syncStart >= 0 && pauseRead > syncStart && pauseRead < queueStart,
    "La pausa debe consultarse antes de iniciar las colas automáticas");
  const submitStart = order.indexOf("async function submitOrder");
  const claimStart = order.indexOf("claim = eteCubacelEventId", submitStart);
  assert.ok(submitStart >= 0 && order.indexOf("readCentralOneDispatchControl()", submitStart) < claimStart,
    "La pausa debe bloquear el pedido antes de reclamarlo");
  const providerPost = order.indexOf('fetch(CENTRAL_ONE_BASE + "/orders"');
  const secondCheck = order.lastIndexOf("readCentralOneDispatchControl()", providerPost);
  assert.ok(secondCheck > submitStart && secondCheck < providerPost,
    "Debe revalidarse la pausa inmediatamente antes de POST /orders");
  assert.match(order, /central_one_dispatch_paused/);
  assert.match(order, /status:\s*["']retryable["']/);
  assert.match(order, /async function refreshOrder/);
  assert.match(order, /refreshOrder\(orderId\)/);
});

test("la API privada lista ambas fuentes de eventos solo para administradores", () => {
  assert.match(api, /case ["']list_payment_events["']/);
  assert.match(api, /ete_cubacel_list_events/);
  assert.match(api, /transfer_cup_list_events/);
  assert.match(api, /adminContext\(req\)/);
  assert.match(api, /list_payment_events/);
});

test("Admin > Pagos permite consultar eventos y pausar o reanudar el despacho", () => {
  assert.match(admin, /setupPaymentOperationsPanel/);
  assert.match(admin, /loadPaymentEventInbox/);
  assert.match(admin, /setCentralOneDispatchPaused/);
  assert.match(admin, /dispatch_control_get/);
  assert.match(admin, /dispatch_control_set/);
  assert.match(admin, /list_payment_events/);
  assert.match(admin, /in-flight|en curso|ya iniciado/i);
  assert.match(admin, /textContent/);
  assert.doesNotMatch(admin, /service_role|SUPABASE_SERVICE_ROLE_KEY/i);
});

test("la caché PWA incluye la versión nueva del panel administrativo", () => {
  assert.match(html, /admin-panel\.js\?v=34/);
  assert.match(sw, /shell-v259/);
  assert.match(sw, /admin-panel\.js\?v=34/);
});

test("el cron valida su token con service_role porque la RPC está cerrada a anon/authenticated", () => {
  const authStart = order.indexOf("async function authorizeScheduledOrderSync");
  const authEnd = order.indexOf("async function fetchWalletDispatchCandidates", authStart);
  assert.ok(authStart >= 0 && authEnd > authStart, "No se encontró el validador del cron");
  const authSource = order.slice(authStart, authEnd);
  assert.match(authSource, /apikey:\s*SUPABASE_SERVICE_ROLE_KEY/);
  assert.match(authSource, /Authorization:\s*["']Bearer ["']\s*\+\s*SUPABASE_SERVICE_ROLE_KEY/);
  assert.doesNotMatch(authSource, /SUPABASE_ANON_KEY/);
});
