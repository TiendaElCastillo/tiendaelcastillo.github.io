"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const read = (relative) => fs.readFileSync(path.join(root, relative), "utf8");
const html = read("index.html");
const order = read("supabase/functions/central-one-order/index.ts");
const localStore = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelLocalStore.kt");
const worker = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelSyncWorker.kt");
const scheduler = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelSyncScheduler.kt");
const listener = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/EtecsaNotificationListener.kt");
const activity = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/MainActivity.kt");
const eteMigration = read("supabase/migrations/20261226024041_fix_ete_latest_consumption_timestamp.sql");
const transferMigration = read("supabase/migrations/20261226022040_isolate_pagoxmovil_to_transfermovil_submethod.sql");

function section(source, start, end) {
  const from = source.indexOf(start);
  assert.ok(from >= 0, "No se encontró: " + start);
  const to = source.indexOf(end, from + start.length);
  assert.ok(to > from, "No se encontró el final de sección: " + end);
  return source.slice(from, to);
}

test("los métodos automáticos de la web no dependen de que el teléfono propietario esté conectado", () => {
  const guidance = section(html, "function paymentMethodGuidance(name)", "function gameFor(name)");
  assert.match(guidance, /Saldo móvil.*Automático.*ETECSA/);
  assert.match(guidance, /Transfermóvil automático/);
  assert.match(guidance, /Compra automática con tu saldo en Coronas/);
  assert.doesNotMatch(guidance, /device_paired|last_seen|reader_online|phone_online|listener_connected/i);
  assert.doesNotMatch(guidance, /EtecsaNotificationListener|CubacelSyncWorker/i);
  const safety = section(html, "function updateCheckoutSafetyNote()", "function gameFor(name)");
  assert.match(safety, /Confirmación automática:.*aviso ETECSA/);
  assert.match(safety, /PAGOxMOVIL/);
  assert.match(safety, /Revisión manual: EnZona/);
  assert.match(safety, /Compra automática con Coronas/);
  assert.doesNotMatch(safety, /no tenemos conexión automática con los SMS/);
});

test("la cola local cifra eventos, conserva los pendientes sin caducidad y los lee de más antiguo a más nuevo", () => {
  assert.match(localStore, /AES\/GCM\/NoPadding/);
  assert.match(localStore, /AndroidKeyStore/);
  const pending = section(localStore, "fun readPendingEvents", "fun markAccepted");
  assert.match(pending, /STATE_LOCAL_ONLY, STATE_PENDING, STATE_RETRY/);
  assert.match(pending, /COLUMN_POSTED_AT ASC,.*COLUMN_CREATED_AT ASC/);
  assert.doesNotMatch(pending, /created_at\s*[<>]=?|posted_at\s*[<>]=?|interval|expire|retention/i);
  assert.match(localStore, /SQLiteOpenHelper/);
  assert.doesNotMatch(pending, /DELETE FROM|database\.delete/);
  assert.doesNotMatch(section(localStore, "fun markAccepted", "fun markPending"), /database\.delete|DELETE FROM/);
});

test("el lector no borra eventos aceptados/rechazados ni exige que la aplicación permanezca abierta", () => {
  assert.match(localStore, /STATE_ACCEPTED/);
  assert.match(localStore, /STATE_REJECTED/);
  assert.match(localStore, /fun markAccepted/);
  assert.match(localStore, /fun markRejected/);
  assert.doesNotMatch(worker, /store\.clear\(/);
  assert.doesNotMatch(listener, /store\.clear\(/);
  assert.doesNotMatch(activity, /store\.clear\(/);
  assert.match(scheduler, /enqueueUniquePeriodicWork/);
  assert.match(scheduler, /PeriodicWorkRequestBuilder<CubacelSyncTriggerWorker>\(15, TimeUnit.MINUTES\)/);
});

test("la sincronización local espera conectividad y drena cada lote completo sin backoff exponencial entre lotes", () => {
  assert.match(scheduler, /setRequiredNetworkType\(NetworkType\.CONNECTED\)/);
  assert.match(scheduler, /fun enqueueContinuation/);
  assert.match(scheduler, /setInitialDelay\(delaySeconds, TimeUnit\.SECONDS\)/);
  assert.match(scheduler, /PeriodicWorkRequestBuilder<CubacelSyncTriggerWorker>\(15, TimeUnit\.MINUTES\)/);
  assert.match(scheduler, /ExistingWorkPolicy\.APPEND_OR_REPLACE/);
  const continuation = section(worker, "if (store.hasPendingEvents())", "companion object");
  assert.match(continuation, /store\.hasPendingEvents\(\)/);
  assert.match(continuation, /CubacelSyncScheduler\.enqueueContinuation/);
  assert.match(continuation, /Result\.success\(\)/);
  assert.doesNotMatch(continuation, /Result\.retry\(\)/);
  assert.match(worker, /BATCH_SIZE = 10/);
  assert.match(worker, /enqueueContinuation\(applicationContext, 30\)/);
  assert.match(worker, /enqueueContinuation\(applicationContext, 60\)/);
  assert.doesNotMatch(worker, /Result\.retry\(\)/);
});

test("el servidor rota la prioridad de estados para que las nuevas órdenes no maten de hambre a los reintentos", () => {
  assert.match(order, /function dispatchStatusOrder\(/);
  const priority = section(order, "function dispatchStatusOrder(", "async function authorizeScheduledOrderSync");
  for (const state of ["not_submitted", "submitting", "retryable", "unknown"]) {
    assert.ok(priority.includes('"' + state + '"'), "Falta estado: " + state);
  }
  assert.match(priority, /20_000|20000/);
  assert.match(order, /for \(const expectedStatus of dispatchStatusOrder\(\)\)/);
  const wallet = section(order, "async function fetchWalletDispatchCandidates", "async function reserveWalletDispatchSlot");
  const ete = section(order, "async function fetchEtecsaDispatchCandidates", "async function dispatchPendingEtecsaOrders");
  const transfer = section(order, "async function fetchTransferCupDispatchCandidates", "async function dispatchPendingTransferCupOrders");
  for (const queue of [wallet, ete, transfer]) {
    assert.match(queue, /order.*created_at\.asc/);
    assert.doesNotMatch(queue, /created_at.*gt\.|created_at.*gte\.|posted_at.*gt\.|posted_at.*gte\./);
  }
});

test("el cron del servidor sigue independiente del estado en línea del teléfono y recoge las tres colas automáticas", () => {
  const sync = section(order, "async function syncOpenOrders", "Deno.serve");
  assert.match(sync, /dispatchPendingWalletOrders/);
  assert.match(sync, /dispatchPendingEtecsaOrders/);
  assert.match(sync, /dispatchPendingTransferCupOrders/);
  assert.match(sync, /refreshOrder\(orderId\)/);
  assert.doesNotMatch(sync, /ete_cubacel_devices|last_seen_at|device_paired|reader_online/i);
  assert.match(sync, /searchParams\.set\("order","central_one_checked_at\.asc\.nullsfirst,created_at\.asc"\)/);
});

test("el retraso de sincronización no altera la ventana de conciliación: se usa la hora original de la notificación", () => {
  const ete = section(eteMigration, "private.ete_cubacel_reconcile_event(p_event_id uuid)", "$function$;");
  assert.match(ete, /o\.created_at BETWEEN v_event\.posted_at - interval '60 minutes'[\s\S]*?v_event\.posted_at \+ interval '60 minutes'/);
  assert.doesNotMatch(ete, /received_at\s*[<>]=?\s*now\(\)\s*-\s*interval/);
  const transfer = section(transferMigration, "private.transfer_cup_reconcile_event(p_event_id uuid)", "$function$;");
  assert.match(transfer, /o\.created_at BETWEEN v_event\.posted_at - interval '60 minutes'[\s\S]*?v_event\.posted_at \+ interval '60 minutes'/);
  assert.doesNotMatch(transfer, /received_at\s*[<>]=?\s*now\(\)\s*-\s*interval/);
});
