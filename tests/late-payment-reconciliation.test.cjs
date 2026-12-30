"use strict";
const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const read = (p) => fs.readFileSync(path.join(root, p), "utf8");
const migration = read("supabase/migrations/20261229152331_signed_message_arrival_and_late_payment_reconciliation.sql");
const heartbeatMigration = read("supabase/migrations/20261229153445_add_signed_device_heartbeat.sql");
const listener = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/EtecsaNotificationListener.kt");
const manifest = read("android/ete-cubacel-reader/app/src/main/AndroidManifest.xml");
const timestampResolver = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/NotificationMessageTimeResolver.kt");
const identity = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelDeviceIdentity.kt");
const edge = read("supabase/functions/ete-cubacel-api/index.ts");
const order = read("supabase/functions/central-one-order/index.ts");
const html = read("index.html");
const worker = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelSyncWorker.kt");
const localStore = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelLocalStore.kt");
const scheduler = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelSyncScheduler.kt");
const activity = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/MainActivity.kt");

test("the event schema preserves the timestamp source and marks old events as legacy", () => {
  assert.match(migration, /ADD COLUMN IF NOT EXISTS message_time_source text NOT NULL DEFAULT 'legacy_unknown'/);
  assert.match(migration, /message_time_source IN \('messaging_style_arrival','notification_when','notification_posted','legacy_unknown'\)/);
  assert.equal((migration.match(/p_message_time_source IS NULL/g) || []).length, 2);
});

test("only MessagingStyle's app-arrival time is eligible for ETECSA automatic reconciliation", () => {
  assert.match(migration, /p_message_time_source = 'messaging_style_arrival'/);
  assert.match(migration, /messaging_app_arrival_time_not_smsc_sent_time/);
  assert.match(migration, /manual_review_untrusted_message_timestamp/);
  const eteReconcileStart = migration.indexOf("CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_event");
  const eteReconcileEnd = migration.indexOf("CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_order_trigger", eteReconcileStart);
  const eteReconcile = migration.slice(eteReconcileStart, eteReconcileEnd);
  assert.match(eteReconcile, /v_payment_at := private\.ete_cubacel_arrival_match_at/);
  assert.match(eteReconcile, /IF v_payment_at IS NULL THEN/);
  assert.doesNotMatch(migration, /v_event\.posted_at - interval '60 minutes'/);
  assert.doesNotMatch(migration, /v_event\.posted_at \+ interval '60 minutes'/);
  assert.match(migration, /v_payment_at - interval '60 minutes'/);
  assert.match(migration, /v_payment_at \+ interval '60 minutes'/);
});

test("the trusted message time is enforced during ETECSA reconciliation, while matched historical orders remain dispatchable", () => {
  const eteReconcileStart = migration.indexOf("CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_event");
  const eteReconcileEnd = migration.indexOf("CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_order_trigger", eteReconcileStart);
  const eteReconcile = migration.slice(eteReconcileStart, eteReconcileEnd);
  assert.match(eteReconcile, /v_payment_at := private\.ete_cubacel_arrival_match_at/);
  assert.match(eteReconcile, /o\.created_at BETWEEN v_payment_at - interval '60 minutes'/);
  assert.match(eteReconcile, /o\.created_at BETWEEN v_payment_at - interval '60 minutes'[\s\S]*?v_payment_at \+ interval '60 minutes'/);
  assert.match(eteReconcile, /IF v_payment_at IS NULL THEN/);
  assert.match(migration, /private\.ete_cubacel_arrival_match_at\(\s*e\.message_time_ms, e\.message_time_source, e\.posted_at\s*\)/);
  const eteClaimStart = migration.indexOf("CREATE OR REPLACE FUNCTION public.claim_central_one_ete_cubacel_order");
  const eteClaimBodyStart = migration.indexOf("$function$", eteClaimStart) + "$function$".length;
  const eteClaimEnd = migration.indexOf("$function$", eteClaimBodyStart);
  const eteClaim = migration.slice(eteClaimBodyStart, eteClaimEnd);
  assert.match(eteClaim, /status = 'matched'/);
  assert.match(eteClaim, /matched_order_id = p_order_id/);
  assert.doesNotMatch(eteClaim, /ete_cubacel_arrival_match_at/);
});

test("Transfermóvil matching uses operation date plus the unique bank reference, not notification delivery time", () => {
  assert.match(migration, /private\.transfer_cup_order_date_matches/);
  assert.match(migration, /p_operation_date::timestamp - interval '6 hours'/);
  assert.match(migration, /p_operation_date::timestamp \+ interval '1 day 6 hours'/);
  assert.match(migration, /America\/Havana/);
  assert.doesNotMatch(migration, /v_event\.posted_at - interval '60 minutes'/);
  assert.doesNotMatch(migration, /abs\(extract\(epoch FROM \(v_order\.created_at - v_event\.posted_at\)\)\) > 3600/);
});

test("Android keeps original message time and identifies all fallback sources", () => {
  assert.match(listener, /NotificationMessageResolver|NotificationMessageTimeResolver\.resolve/);
  assert.ok(listener.includes('put("messageTimeSource", candidate.messageTime.source)'));
  assert.ok(listener.includes('put("messageTime", candidate.messageTime.timestampMillis)'));
  assert.match(listener, /messageBundles\.mapNotNull/);
  assert.match(listener, /messageTimeSource/);
  assert.match(timestampResolver, /SOURCE_MESSAGING_STYLE_ARRIVAL/);
  assert.match(timestampResolver, /SOURCE_NOTIFICATION_WHEN/);
  assert.match(timestampResolver, /SOURCE_NOTIFICATION_POSTED/);
});

test("the timestamp source is bound to the device signature and the API verifies V2", () => {
  assert.match(identity, /ETE_CUBACEL_EVENT_V2/);
  assert.match(identity, /TRANSFER_CUP_EVENT_V2/);
  assert.match(identity, /messageTimeSource/);
  assert.match(identity, /put\("signatureVersion", signatureVersion\)/);
  assert.match(identity, /LEGACY_ETE_SIGNING_VERSION/);
  assert.match(identity, /LEGACY_TRANSFER_CUP_SIGNING_VERSION/);
  assert.match(edge, /ETE_CUBACEL_EVENT_V2/);
  assert.match(edge, /TRANSFER_CUP_EVENT_V2/);
  assert.match(edge, /p_message_time_source: messageTimeSource/);
  assert.match(edge, /"legacy_unknown"/);
});

test("offline queue remains encrypted, persistent, drains four batches and preserves legacy events", () => {
  assert.match(worker, /readPendingEvents\(BATCH_SIZE\)/);
  assert.match(worker, /store\.markAccepted\(/);
  assert.ok(worker.includes("batchesProcessed < MAX_BATCHES_PER_RUN"));
  assert.ok(worker.includes("SystemClock.elapsedRealtime() - runStartedAt < MAX_RUN_TIME_MS"));
  assert.match(worker, /MAX_BATCHES_PER_RUN = 4/);
  assert.match(worker, /store\.readPendingEvents\(1\)\.length\(\) > 0/);
  assert.match(worker, /if \(morePending\) \{/);
  assert.match(worker, /CubacelSyncScheduler\.enqueueContinuation\(applicationContext\)/);
  assert.match(worker, /Result\.retry\(\)/);
  assert.match(worker, /morePending -> "cola_pendiente_reintento"/);
  assert.match(worker, /Result\.retry\(\)/);
  assert.match(worker, /HttpRetryPolicy\.shouldRetry/);
});

const signer = read("android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelDeviceIdentity.kt");

test("both Android payment signers declare and sign the timestamp source", () => {
  const transferStart = signer.indexOf("fun signTransferEvent");
  const transferEnd = signer.indexOf("fun signEnzonaEvent", transferStart);
  const transferSigner = signer.slice(transferStart, transferEnd);
  const eteStart = signer.indexOf("fun signEvent");
  const eteEnd = signer.indexOf("fun signTransferEvent", eteStart);
  const eteSigner = signer.slice(eteStart, eteEnd);
  assert.ok(eteSigner.includes('storedMessageTimeSource = event.optString("messageTimeSource"'));
  assert.ok(transferSigner.includes('storedMessageTimeSource = event.optString("messageTimeSource"'));
  assert.ok(eteSigner.includes("messageTimeSource,"));
  assert.ok(transferSigner.includes("messageTimeSource,"));
  assert.match(signer, /ETE_CUBACEL_EVENT_V2/);
  assert.match(signer, /TRANSFER_CUP_EVENT_V2/);
  assert.match(signer, /ETE_CUBACEL_EVENT_V1/);
  assert.match(signer, /TRANSFER_CUP_EVENT_V1/);
  assert.match(signer, /val signatureVersion = if \(isLegacyEvent\) 1 else 2/);
  assert.match(signer, /put\("signatureVersion", signatureVersion\)/);
  assert.match(signer, /if \(isLegacyEvent\)/);
});

test("the API keeps V1 compatibility but maps legacy timestamps to manual review", () => {
  assert.ok(edge.includes("Number(envelope?.signatureVersion ?? 1)"));
  assert.ok(edge.includes(': "legacy_unknown"'));
  assert.ok(edge.includes('"ETE_CUBACEL_EVENT_V2"'));
  assert.ok(edge.includes('"TRANSFER_CUP_EVENT_V2"'));
  assert.ok(edge.includes("manual_review_untrusted_message_timestamp"));
  assert.ok(edge.includes("p_message_time_source: messageTimeSource"));
});

test("Transfermóvil still requires exact transaction reference and current BANDEC account", () => {
  const transferReconcile = migration.slice(
    migration.indexOf("CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_event"),
    migration.indexOf("CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_order_trigger")
  );
  assert.match(transferReconcile, /transaction_reference IS DISTINCT FROM v_order_reference|v_order_reference IS DISTINCT FROM v_event\.transaction_reference/);
  assert.match(transferReconcile, /recipient_account_hash IS DISTINCT FROM/);
  assert.match(transferReconcile, /private\.transfer_cup_order_date_matches/);
  assert.match(transferReconcile, /v_count > 1/);
  assert.match(transferReconcile, /same_payment_data_across_different_web_accounts/);
  assert.match(transferReconcile, /payment_duplicate_reason IS NULL/);
});

test("the five-hour and twelve-hour offline scenarios are explicit regression cases", () => {
  const androidTest = read("android/ete-cubacel-reader/app/src/test/java/cu/tiendaelcastillo/etecsa/NotificationMessageTimeResolverTest.kt");
  assert.match(androidTest, /FiveHoursLate/);
  assert.match(androidTest, /TwelveHoursLate/);
  assert.match(androidTest, /SOURCE_MESSAGING_STYLE_ARRIVAL/);
  assert.match(androidTest, /SOURCE_NOTIFICATION_WHEN/);
  assert.match(androidTest, /SOURCE_NOTIFICATION_POSTED/);
});

test("checkout keeps automatic payment methods available when the owner reader is offline", () => {
  const noticeStart = html.indexOf('<div class="notice checkout-safety-note">');
  const noticeEnd = html.indexOf("</div>", noticeStart);
  assert.ok(noticeStart >= 0 && noticeEnd > noticeStart, "Falta el aviso de seguridad del checkout");
  const checkoutNotice = html.slice(noticeStart, noticeEnd);
  assert.ok(checkoutNotice.includes("Saldo móvil y Transfermóvil pueden confirmarse automáticamente"));
  assert.ok(checkoutNotice.includes("la tienda seguirá aceptando pedidos"));
  assert.ok(checkoutNotice.includes("no repitas el pago ni crees otro pedido"));
  assert.ok(!checkoutNotice.includes("no tenemos conexión automática con los SMS"));
  assert.ok(html.includes("Automático en pocos segundos · SMS ETECSA"));
  assert.ok(html.includes('status:"Transfermóvil recomendado"'));\n  assert.ok(html.includes('detail:"Automático en pocos segundos. EnZona, MiTransfer e iPhone: aprobación manual en menos de 10 minutos."'));
});

test("new SMS, backlog continuation and the manual signal-recovery action all schedule safely", () => {
  const automaticStart = scheduler.indexOf("fun enqueue(context: Context)");
  const automaticEnd = scheduler.indexOf("fun enqueueContinuation", automaticStart);
  const automaticEnqueue = scheduler.slice(automaticStart, automaticEnd);
  const continuationStart = automaticEnd;
  const continuationEnd = scheduler.indexOf("fun enqueueNow", continuationStart);
  const continuationEnqueue = scheduler.slice(continuationStart, continuationEnd);
  const manualStart = continuationEnd;
  const manualEnd = scheduler.indexOf("fun ensurePeriodic", manualStart);
  const manualEnqueue = scheduler.slice(manualStart, manualEnd);
  assert.ok(automaticEnqueue.includes("ExistingWorkPolicy.APPEND_OR_REPLACE"));
  assert.ok(continuationEnqueue.includes("ExistingWorkPolicy.APPEND_OR_REPLACE"));
  assert.ok(manualEnqueue.includes("ExistingWorkPolicy.REPLACE"));
  assert.ok(scheduler.includes("ExistingPeriodicWorkPolicy.KEEP"));
  assert.ok(activity.includes("CubacelSyncScheduler.enqueueNow(this@MainActivity)"));
  assert.ok(activity.includes("priorizado la sincronización"));
});

test("the reader exposes remaining queue size and separates received, verified and manual-review states", () => {
  assert.match(localStore, /fun countPendingEvents\(\): Int/);
  assert.match(activity, /Eventos que aún esperan sincronización/);
  assert.match(activity, /Avisos pendientes de envío/);
  assert.match(activity, /[Cc]ola local vacía/);
  assert.match(activity, /Quedan más avisos en cola/);
  assert.match(activity, /private fun etecsaStateLabel/);
  assert.match(activity, /Pago verificado por el servidor/);
  assert.match(activity, /manual_review_untrusted_message_timestamp/);
  assert.match(activity, /Requiere revisión/);
});

test("pending local events never expire or auto-delete before a server acknowledgement", () => {
  const clearStart = localStore.indexOf("fun clear()");
  assert.ok(clearStart > 0);
  const automaticPath = localStore.slice(0, clearStart);
  assert.ok(!automaticPath.includes("delete(TABLE_EVENTS"));
  assert.ok(!automaticPath.includes("DELETE FROM $TABLE_EVENTS"));
  assert.ok(localStore.includes("fun markAccepted("));
  assert.ok(localStore.includes("fun markRetry("));
  assert.ok(localStore.includes("fun markRejected("));
  assert.ok(localStore.includes("fun readPendingEvents("));
});

test("resending after WorkManager replacement is idempotent and returns accepted existing events", () => {
  const eteStart = migration.indexOf("CREATE OR REPLACE FUNCTION public.ete_cubacel_ingest_event");
  const eteEnd = migration.indexOf("CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event", eteStart);
  const eteIngest = migration.slice(eteStart, eteEnd);
  const transferStart = migration.indexOf("CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event");
  const transferEnd = migration.indexOf("CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_event", transferStart);
  const transferIngest = migration.slice(transferStart, transferEnd);
  assert.ok(eteIngest.includes("ON CONFLICT (fingerprint) DO NOTHING"));
  assert.ok(eteIngest.includes("'accepted', true"));
  assert.match(eteIngest, /'duplicate', true/);
  assert.ok(transferIngest.includes("ON CONFLICT DO NOTHING"));
  assert.match(transferIngest, /duplicate_reference_payload_conflict/);
  assert.match(transferIngest, /'accepted',\s*true/);
  assert.ok(transferIngest.includes("'duplicate',true") || transferIngest.includes("'duplicate', true"));
  assert.ok(transferIngest.includes("'credit_verified',false") || transferIngest.includes("'credit_verified', false"));
  assert.match(transferIngest, /credit_verified_at IS NOT NULL/);
  assert.equal(transferIngest.split("INSERT INTO private.transfer_cup_events(").length - 1, 2);
  assert.equal(transferIngest.split("message_time_source, posted_at").length - 1, 2);
  assert.equal(transferIngest.split("p_message_time_source, p_posted_at").length - 1, 2);
  assert.ok(scheduler.includes("ExistingWorkPolicy.REPLACE"));
});

test("signed heartbeat verifies the paired reader without creating any payment event", () => {
  assert.match(identity, /fun signHeartbeat\(\)/);
  assert.match(identity, /DEVICE_HEARTBEAT_SIGNING_VERSION/);
  assert.match(edge, /async function verifyDeviceHeartbeat\(envelope: any\)/);
  assert.match(edge, /case "device_heartbeat"/);
  assert.match(edge, /ete_cubacel_get_device_key/);
  assert.match(edge, /ete_cubacel_device_heartbeat/);
  const heartbeat = edge.slice(
    edge.indexOf("async function verifyDeviceHeartbeat"),
    edge.indexOf("async function verifyAndStoreTransferEvent")
  );
  assert.doesNotMatch(heartbeat, /ete_cubacel_ingest_event|transfer_cup_ingest_event|central_one/);
  assert.match(heartbeatMigration, /CREATE OR REPLACE FUNCTION public\.ete_cubacel_device_heartbeat/);
  assert.match(heartbeatMigration, /UPDATE private\.ete_cubacel_devices[\s\S]*?SET last_seen_at = v_now/);
  assert.match(worker, /"device_heartbeat"/);
  assert.match(worker, /KEY_LAST_HEARTBEAT_AT/);
  assert.match(activity, /Último contacto validado por el servidor/);
});

test("server dispatch rotates priority every 20-second tick so retryable queues cannot starve", () => {
  assert.match(order, /function fairDispatchStatusOrder\(now = Date\.now\(\)\)/);
  assert.equal((order.match(/for \(const expectedStatus of fairDispatchStatusOrder\(now\)\)/g) || []).length, 4);
  assert.match(order, /const tick = Math\.floor\(now \/ 20000\)/);
  assert.match(order, /created_at\.asc/);
  assert.match(order, /MAX_RUN_TIME_MS|AbortSignal\.timeout/);
});

test("a validated network recovery automatically accelerates the queued reader sync", () => {
  assert.ok(manifest.includes("android.permission.ACCESS_NETWORK_STATE"));
  assert.match(listener, /registerDefaultNetworkCallback/);
  assert.match(listener, /NET_CAPABILITY_VALIDATED/);
  assert.match(listener, /scheduleNetworkRecoverySync/);
  assert.match(listener, /CubacelSyncScheduler\.enqueueNow\(this\)/);
  assert.match(listener, /NETWORK_RECOVERY_SETTLE_MS = 5000L/);
  assert.match(listener, /unregisterNetworkRecoveryTrigger\(\)/);
});


test("reader release signing supports one private mobile bundle secret without exposing credentials", () => {
  const signingWorkflow = read(".github/workflows/ete-cubacel-production-debug.yml");
  assert.match(signingWorkflow, /ANDROID_READER_SIGNING_BUNDLE_BASE64/);
  assert.match(signingWorkflow, /zipfile\.ZipFile/);
  assert.match(signingWorkflow, /tienda-el-castillo-reader-signing\.jks/);
  assert.match(signingWorkflow, /steps\.prepare-signing\.outputs\.signing_configured == 'true'/);
  assert.match(signingWorkflow, /SHA256: DA:6C:BB:AF:5F:65:39:08:67:69:01:08:E3:E2:89:5A:0C:C7:01:FA:61:08:C6:F6:8B:86:5C:7B:5F:B3:BB:B9/);
  assert.match(signingWorkflow, /lector-pagos-production-release-firmado/);
  assert.doesNotMatch(signingWorkflow, /echo .*ANDROID_KEYSTORE_PASSWORD/);
});
