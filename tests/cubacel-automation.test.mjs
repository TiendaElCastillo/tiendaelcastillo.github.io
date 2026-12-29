import test from "node:test";
import { readFileSync } from "node:fs";
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, sign, verify } from "node:crypto";
import {
  canonicalizeEtecsaEventRequest,
  verifyEtecsaEventSignature,
  findUniqueMobileOrderMatch,
  findUniqueTransferCupOrderMatch,
  compareTransferCupDuplicatePayload,
  normalizeAmount,
  normalizePhone,
  parseEtecsaNotification,
  parseTransfermovilNotification,
  canonicalizeTransferCupEventRequest,
  verifyTransferCupEventSignature,
} from "../tools/cubacel-automation/core.mjs";

const transferCupUnlistedRecipientMigration = readFileSync(
  new URL("../supabase/migrations/20261224214544_transfer_cup_unlisted_recipient_inbox.sql", import.meta.url),
  "utf8"
);

const transferCupIdempotencyMigration = readFileSync(
  new URL("../supabase/migrations/20261224214740_transfer_cup_idempotent_claim_guards.sql", import.meta.url),
  "utf8"
);

const transferCupBandecMigration = readFileSync(
  new URL("../supabase/migrations/20261224223434_transfer_cup_bandec_auto_confirmation_and_dispatch.sql", import.meta.url),
  "utf8"
);

const transferCupBandecResultMigration = readFileSync(
  new URL("../supabase/migrations/20261224223939_transfer_cup_reconcile_checkout_match_result.sql", import.meta.url),
  "utf8"
);

const transferCupOptionalSenderMigration = readFileSync(
  new URL("../supabase/migrations/20261224225508_transfer_cup_allow_exact_match_without_sender_phone.sql", import.meta.url),
  "utf8"
);

const transferCupCheckoutAndEtecsaRetryMigration = readFileSync(
  new URL("../supabase/migrations/20261224230524_transfer_cup_optional_phone_and_ete_cubacel_retry_fixes.sql", import.meta.url),
  "utf8"
);

const transferCupOptionalCheckoutRpcMigration = readFileSync(
  new URL("../supabase/migrations/20261224230907_optional_sender_phone_for_transfer_cup_checkout_rpc.sql", import.meta.url),
  "utf8"
);

const pricingSettingsSecurityMigration = readFileSync(
  new URL("../supabase/migrations/20261224235416_secure_pricing_settings_admin_access.sql", import.meta.url),
  "utf8"
);

const pricingSettingsAlignmentMigration = readFileSync(
  new URL("../supabase/migrations/20261224235515_align_pricing_settings_admin_security.sql", import.meta.url),
  "utf8"
);

const paymentEventOldestMigration = readFileSync(
  new URL("../supabase/migrations/20261225004254_payment_event_oldest_order_and_delayed_notices.sql", import.meta.url),
  "utf8"
);

const ambiguousPaymentMatchMigration = readFileSync(
  new URL("../supabase/migrations/20261226020809_fail_closed_on_ambiguous_payment_matches.sql", import.meta.url),
  "utf8"
);

const pagoxmovilSubmethodIsolationMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261226022040_isolate_pagoxmovil_to_transfermovil_submethod.sql", import.meta.url),
  "utf8"
);

const explicitTransfermovilOnlyMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261226142000_require_explicit_transfermovil_for_auto.sql", import.meta.url),
  "utf8"
);

const eteOpenUnconsumedCandidatesMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261226023340_scope_ete_candidates_to_open_unconsumed_orders.sql", import.meta.url),
  "utf8"
);

const eteLatestConsumptionTimestampMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261226024041_fix_ete_latest_consumption_timestamp.sql", import.meta.url),
  "utf8"
);

const originalPagoxmovilSubmethodGuardsMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225125500_restrict_pagoxmovil_to_transfermovil.sql", import.meta.url),
  "utf8"
);

const centralOneSyncVaultMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261226021156_move_central_one_sync_token_to_vault.sql", import.meta.url),
  "utf8"
);

const duplicateTransferOrderIndexMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261226021223_remove_duplicate_transfer_event_order_index.sql", import.meta.url),
  "utf8"
);

const providerRefundMigration = readFileSync(
  new URL("../supabase/migrations/20261225004216_allow_verified_auto_payment_refunds.sql", import.meta.url),
  "utf8"
);

const transferCupTrustMigration = readFileSync(
  new URL("../supabase/migrations/20261225020844_trust_pagoxmovil_notice_with_periodic_audit.sql", import.meta.url),
  "utf8"
);

const transferCupDuplicatePayloadMigration = readFileSync(
  new URL("../supabase/migrations/20261225024606_harden_pagoxmovil_duplicate_payload_matching.sql", import.meta.url),
  "utf8"
);

const transferCupReconciliationStatesMigration = readFileSync(
  new URL("../supabase/migrations/20261225024930_allow_active_transfer_cup_reconciliation_states.sql", import.meta.url),
  "utf8"
);

const cupSubmethodLedgerMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225123000_create_cup_submethods_and_enzona_event_ledger.sql", import.meta.url),
  "utf8"
);

const cupSubmethodCheckoutMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225124500_add_protected_cup_submethod_checkout_rpc.sql", import.meta.url),
  "utf8"
);

const transferCupSubmethodIsolationMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225125500_restrict_pagoxmovil_to_transfermovil.sql", import.meta.url),
  "utf8"
);

const enzonaEventLedgerMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225130000_add_signed_enzona_event_ingestion_and_reconciliation.sql", import.meta.url),
  "utf8"
);

const enzonaCentralOneClaimMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225130500_add_enzona_central_one_claim_guard.sql", import.meta.url),
  "utf8"
);

const enzonaDuplicateTimestampMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225193000_ignore_enzona_notification_repost_timestamp_drift.sql", import.meta.url),
  "utf8"
);

const enzonaBankCreditHoldMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261226020334_hold_enzona_until_bank_credit_verification.sql", import.meta.url),
  "utf8"
);

const centralOneSyncAuthorizationMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225191000_restore_central_one_sync_authorization_rpc.sql", import.meta.url),
  "utf8"
);

const requireConfiguredCupSubmethodMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225192500_require_configured_cup_submethod_on_server.sql", import.meta.url),
  "utf8"
);

const directOrderSnapshotMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261225194000_snapshot_direct_order_product_and_price.sql", import.meta.url),
  "utf8"
);

const androidNotificationListenerSource = readFileSync(
  new URL("../android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/EtecsaNotificationListener.kt", import.meta.url),
  "utf8"
);

const androidEnzonaParserSource = readFileSync(
  new URL("../android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/EnzonaSmsParser.kt", import.meta.url),
  "utf8"
);

const androidReaderReadme = readFileSync(
  new URL("../android/ete-cubacel-reader/README.md", import.meta.url),
  "utf8"
);

const androidSyncWorkerSource = readFileSync(
  new URL("../android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelSyncWorker.kt", import.meta.url),
  "utf8"
);

const androidDeviceIdentitySource = readFileSync(
  new URL("../android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelDeviceIdentity.kt", import.meta.url),
  "utf8"
);

const androidHttpRetryPolicySource = readFileSync(
  new URL("../android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/HttpRetryPolicy.kt", import.meta.url),
  "utf8"
);

const androidLocalStoreSource = readFileSync(
  new URL("../android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelLocalStore.kt", import.meta.url),
  "utf8"
);

const androidMainActivitySource = readFileSync(
  new URL("../android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/MainActivity.kt", import.meta.url),
  "utf8"
);

const eteCubacelApiSource = readFileSync(
  new URL("../supabase/functions/ete-cubacel-api/index.ts", import.meta.url),
  "utf8"
);

const deviceHeartbeatMigrationSource = readFileSync(
  new URL("../supabase/migrations/20261229155000_signed_device_heartbeat.sql", import.meta.url),
  "utf8"
);

const centralOneOrderSource = readFileSync(
  new URL("../supabase/functions/central-one-order/index.ts", import.meta.url),
  "utf8"
);

const adminPaymentReaderHtml = readFileSync(
  new URL("../admin/ete-cubacel-pruebas.html", import.meta.url),
  "utf8"
);

const checkoutHtml = readFileSync(new URL("../index.html", import.meta.url), "utf8");
const checkoutReliability = readFileSync(new URL("../assets/checkout-reliability.js", import.meta.url), "utf8");


const smsPackage = "com.example.sms";
const sampleBody = "Usted ha recibido 207.0 CUP del numero 50593897.Saldo principal 5247.27 CUP, linea activa hasta 2027-11-18, vence 2028-05-16";

function eventFingerprint(packageName, amount, senderPhone, messageTime) {
  return createHash("sha256")
    .update([packageName, amount, senderPhone, messageTime].join("|"))
    .digest("hex");
}

function order(overrides = {}) {
  return {
    id: "order-1",
    payment_method: "Saldo móvil",
    payment_source: "direct",
    status: "payment_review",
    proof_path: "user/order/proof.webp",
    player_id_validated: true,
    player_id_validated_at: "2026-12-24T15:01:00.000Z",
    payment_sender_phone: "+5350593897",
    price: 207,
    payment_reported_amount: null,
    central_one_status: "not_submitted",
    created_at: "2026-12-24T15:02:00.000Z",
    ...overrides,
  };
}

function event(overrides = {}) {
  return {
    sender: "ETECSA",
    amount: "207.00",
    currency: "CUP",
    senderPhone: "50593897",
    postedAt: "2026-12-24T15:03:00.000Z",
    ...overrides,
  };
}

test("normaliza teléfono Cubacel con y sin prefijo +53", () => {
  assert.equal(normalizePhone("50593897"), "50593897");
  assert.equal(normalizePhone("+53 50593897"), "50593897");
  assert.equal(normalizePhone("12345678"), null);
});

test("normaliza importes decimales sin perder céntimos", () => {
  assert.equal(normalizeAmount("207.0"), "207.00");
  assert.equal(normalizeAmount("207,25"), "207.25");
  assert.equal(normalizeAmount("207.0000"), "207.00");
  assert.equal(normalizeAmount("207.001"), null);
  assert.equal(normalizeAmount("0"), null);
});

test("acepta solo SMS ETECSA de entrada desde la app SMS predeterminada", () => {
  const parsed = parseEtecsaNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "ETECSA",
    body: sampleBody,
    postedAt: "2026-12-24T15:03:00.000Z",
  });
  assert.equal(parsed.accepted, true);
  assert.equal(parsed.amount, "207.00");
  assert.equal(parsed.senderPhone, "50593897");
  assert.equal(parsed.postedAt, "2026-12-24T15:03:00.000Z");
  assert.equal("body" in parsed, false, "no conservar el texto completo del SMS");
});

test("descarta transferencias salientes", () => {
  const parsed = parseEtecsaNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "ETECSA",
    body: "Usted ha transferido 360 CUP al numero 51664918. Saldo principal 4517.27 CUP",
    postedAt: "2026-12-24T15:03:00.000Z",
  });
  assert.deepEqual(parsed, { accepted: false, reason: "outgoing_transfer" });
});

test("descarta remitente falso o aviso publicado por otra aplicación", () => {
  const wrongSender = parseEtecsaNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "ETECSA copia",
    body: sampleBody,
    postedAt: "2026-12-24T15:03:00.000Z",
  });
  const wrongPackage = parseEtecsaNotification({
    packageName: "com.fake.notifications",
    defaultSmsPackage: smsPackage,
    title: "ETECSA",
    body: sampleBody,
    postedAt: "2026-12-24T15:03:00.000Z",
  });
  assert.equal(wrongSender.reason, "sender_not_etecsa");
  assert.equal(wrongPackage.reason, "not_default_sms_app");
});

test("reconcilia cuando el SMS llega antes de que el cliente envíe el pedido", () => {
  const result = findUniqueMobileOrderMatch({
    event: event({ postedAt: "2026-12-24T15:03:00.000Z" }),
    orders: [order({ created_at: "2026-12-24T15:05:00.000Z" })],
  });
  assert.equal(result.status, "matched");
  assert.equal(result.order.id, "order-1");
});

test("reconcilia cuando el pedido llega antes que el SMS retrasado", () => {
  const result = findUniqueMobileOrderMatch({
    event: event({ postedAt: "2026-12-24T15:05:00.000Z" }),
    orders: [order({ created_at: "2026-12-24T15:02:00.000Z" })],
  });
  assert.equal(result.status, "matched");
});

test("conserva el evento si el pedido ya existe pero todavía está en pending", () => {
  const result = findUniqueMobileOrderMatch({
    event: event(),
    orders: [order({
      status: "pending",
      proof_path: null,
      player_id_validated: false,
      player_id_validated_at: null,
    })],
  });
  assert.equal(result.status, "pending_order");
  assert.equal(result.order, null);
  assert.equal(result.candidates.length, 1);
});

test("acepta avisos ETECSA demorados hasta 60 minutos y rechaza el milisegundo siguiente", () => {
  const atBoundary = findUniqueMobileOrderMatch({
    event: event({ postedAt: "2026-12-24T15:03:00.000Z" }),
    orders: [order({ created_at: "2026-12-24T16:03:00.000Z" })],
  });
  const outside = findUniqueMobileOrderMatch({
    event: event({ postedAt: "2026-12-24T15:03:00.000Z" }),
    orders: [order({ created_at: "2026-12-24T16:03:00.001Z" })],
  });
  assert.equal(atBoundary.status, "matched");
  assert.equal(outside.status, "no_match");
});

test("un aviso ETECSA con más de 60 minutos de diferencia queda sin conciliación automática", () => {
  const result = findUniqueMobileOrderMatch({
    event: event({ postedAt: "2026-12-24T15:03:00.000Z" }),
    orders: [order({ created_at: "2026-12-24T16:04:00.000Z" })],
  });
  assert.equal(result.status, "no_match");
});

test("no acepta eventos que no estén identificados como ETECSA/CUP", () => {
  const wrongSender = findUniqueMobileOrderMatch({
    event: event({ sender: "Otro remitente" }),
    orders: [order()],
  });
  const wrongCurrency = findUniqueMobileOrderMatch({
    event: event({ currency: "USD" }),
    orders: [order()],
  });
  assert.equal(wrongSender.status, "invalid_event");
  assert.equal(wrongCurrency.status, "invalid_event");
});

test("no concilia un pedido cuyo ID de jugador no está validado", () => {
  const result = findUniqueMobileOrderMatch({
    event: event(),
    orders: [order({ player_id_validated: false, player_id_validated_at: null })],
  });
  assert.equal(result.status, "pending_order");
});

test("no concilia con número o importe diferente", () => {
  const phoneMismatch = findUniqueMobileOrderMatch({
    event: event(),
    orders: [order({ payment_sender_phone: "+5351111111" })],
  });
  const amountMismatch = findUniqueMobileOrderMatch({
    event: event(),
    orders: [order({ price: 208 })],
  });
  assert.equal(phoneMismatch.status, "no_match");
  assert.equal(amountMismatch.status, "no_match");
});

test("ETECSA no elige automáticamente entre dos pedidos compatibles", () => {
  const newest = order({ id: "order-2", created_at: "2026-12-24T15:04:00.000Z" });
  const oldest = order({ id: "order-1", created_at: "2026-12-24T15:02:00.000Z" });
  const result = findUniqueMobileOrderMatch({
    event: event(),
    orders: [newest, oldest],
  });
  assert.equal(result.status, "ambiguous");
  assert.equal(result.order, null);
  assert.equal(result.candidates.length, 2);
});

test("ignora pedidos que no tienen comprobante o ya están pagados", () => {
  const noProof = order({ proof_path: null });
  const paid = order({ payment_confirmed_at: "2026-12-24T15:03:30.000Z" });
  assert.equal(findUniqueMobileOrderMatch({ event: event(), orders: [noProof] }).status, "pending_order");
  assert.equal(findUniqueMobileOrderMatch({ event: event(), orders: [paid] }).status, "conflict_with_confirmed_order");
});

test("un pedido completado antes del SMS no bloquea una nueva compra abierta del mismo teléfono e importe", () => {
  const olderCompleted = order({
    id: "older-completed",
    status: "processing",
    created_at: "2026-12-24T14:40:00.000Z",
    payment_confirmed_at: "2026-12-24T14:55:00.000Z",
    paid_at: "2026-12-24T14:55:00.000Z",
    central_one_order_id: "provider-old-order",
    central_one_submitted_at: "2026-12-24T14:56:00.000Z",
    central_one_status: "completed",
  });
  const newOrder = order({
    id: "new-open-order",
    created_at: "2026-12-24T15:04:00.000Z",
  });
  const result = findUniqueMobileOrderMatch({
    event: event(),
    orders: [olderCompleted, newOrder],
  });
  assert.equal(result.status, "matched");
  assert.equal(result.order.id, "new-open-order");
  assert.deepEqual(result.candidates.map(order => order.id), ["new-open-order"]);
});

test("un pedido terminado después del SMS sigue bloqueando la reutilización de esa notificación", () => {
  const completedAfterSms = order({
    id: "completed-after-sms",
    status: "processing",
    payment_confirmed_at: "2026-12-24T15:03:30.000Z",
    paid_at: "2026-12-24T15:03:30.000Z",
    central_one_order_id: "provider-order",
    central_one_submitted_at: "2026-12-24T15:04:00.000Z",
    central_one_status: "completed",
  });
  const newOrder = order({ id: "duplicate-new-order", created_at: "2026-12-24T15:05:00.000Z" });
  const result = findUniqueMobileOrderMatch({ event: event(), orders: [completedAfterSms, newOrder] });
  assert.equal(result.status, "conflict_with_confirmed_order");
  assert.equal(result.order, null);
});

test("ETECSA no reutiliza un SMS si central_one_submitted_at es posterior aunque paid_at sea anterior", () => {
  const completedAfterSms = order({
    id: "completed-after-sms-mixed-timestamps",
    status: "processing",
    payment_confirmed_at: null,
    paid_at: "2026-12-24T14:58:00.000Z",
    central_one_submitted_at: "2026-12-24T15:04:00.000Z",
    central_one_order_id: "provider-order",
    central_one_status: "completed",
  });
  const newOrder = order({ id: "new-order-after-prior", created_at: "2026-12-24T15:05:00.000Z" });
  const result = findUniqueMobileOrderMatch({ event: event(), orders: [completedAfterSms, newOrder] });
  assert.equal(result.status, "conflict_with_confirmed_order");
  assert.equal(result.order, null);
});

test("la migración ETECSA solo cuenta pedidos abiertos no consumidos", () => {
  assert.match(eteOpenUnconsumedCandidatesMigrationSource, /o\.status IN \('pending', 'payment_review'\)/);
  assert.match(eteOpenUnconsumedCandidatesMigrationSource, /o\.payment_confirmation_event_id IS NULL/);
  assert.match(eteOpenUnconsumedCandidatesMigrationSource, /o\.central_one_order_id IS NULL/);
  assert.match(eteOpenUnconsumedCandidatesMigrationSource, /event_matches_previously_consumed_order/);
  assert.match(eteLatestConsumptionTimestampMigrationSource, /greatest\(o\.payment_confirmed_at, o\.paid_at, o\.central_one_submitted_at\) >= v_event\.posted_at/);
});

test("usa el precio CUP calculado por el servidor porque el checkout móvil deja payment_reported_amount nulo", () => {
  const result = findUniqueMobileOrderMatch({
    event: event(),
    orders: [order({ payment_reported_amount: null, price: 207 })],
  });
  assert.equal(result.status, "matched");
});

test("rechaza un pedido móvil que tenga payment_reported_amount poblado de forma inesperada", () => {
  const result = findUniqueMobileOrderMatch({
    event: event(),
    orders: [order({ payment_reported_amount: 207 })],
  });
  assert.equal(result.status, "no_match");
});

test("no reutiliza un pedido ya pagado o reclamado por Central One", () => {
  const paid = order({ paid_at: "2026-12-24T15:03:30.000Z" });
  const claimed = order({ central_one_idempotency_key: "EC_ORDER_123" });
  assert.equal(findUniqueMobileOrderMatch({ event: event(), orders: [paid] }).status, "conflict_with_confirmed_order");
  assert.equal(findUniqueMobileOrderMatch({ event: event(), orders: [claimed] }).status, "conflict_with_confirmed_order");
});

test("usa la hora de publicación de la notificación para conciliar", () => {
  const result = findUniqueMobileOrderMatch({
    event: {
      sender: "ETECSA",
      amount: "207.00",
      currency: "CUP",
      senderPhone: "50593897",
      postedAt: "2026-12-24T15:03:00.000Z",
    },
    orders: [order({ created_at: "2026-12-24T15:05:00.000Z" })],
  });
  assert.equal(result.status, "matched");
});

test("acepta teléfonos móviles cubanos que comienzan por 6, igual que la validación del checkout", () => {
  const parsed = parseEtecsaNotification({
    packageName: "com.google.android.apps.messaging",
    defaultSmsPackage: "com.google.android.apps.messaging",
    title: "ETECSA",
    body: "Usted ha recibido 207 CUP del numero 61234567.",
    postedAt: "2026-12-24T15:03:00.000Z",
  });
  assert.equal(parsed.accepted, true);
  assert.equal(parsed.senderPhone, "61234567");
  assert.equal(findUniqueMobileOrderMatch({
    event: {
      sender: "ETECSA",
      amount: "207.00",
      currency: "CUP",
      senderPhone: "61234567",
      postedAt: "2026-12-24T15:03:00.000Z",
    },
    orders: [order({ payment_sender_phone: "+53 61234567" })],
  }).status, "matched");
});

test("el contrato de firma del dispositivo se verifica con RSA y detecta cambios en el evento", () => {
  const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const envelope = {
    deviceId: "11111111-2222-4333-8444-555555555555",
    nonce: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
    createdAt: "1798124580000",
    event: {
      eventId: eventFingerprint("com.example.sms", "207.00", "61234567", "1798124500000"),
      sender: "ETECSA",
      amount: "207.00",
      currency: "CUP",
      senderPhone: "61234567",
      packageName: "com.example.sms",
      messageTime: "1798124500000",
      postedAt: "1798124520000",
    },
  };
  const canonical = canonicalizeEtecsaEventRequest(envelope);
  assert.ok(canonical);
  const signature = sign("RSA-SHA256", Buffer.from(canonical, "utf8"), privateKey);
  assert.equal(verify("RSA-SHA256", Buffer.from(canonical, "utf8"), publicKey, signature), true);

  const modified = canonicalizeEtecsaEventRequest({
    ...envelope,
    event: { ...envelope.event, amount: "208.00" },
  });
  assert.notEqual(modified, canonical);
  assert.equal(verify("RSA-SHA256", Buffer.from(modified, "utf8"), publicKey, signature), false);
});

test("no construye una firma para envelopes incompletos o con números mal formados", () => {
  const invalid = canonicalizeEtecsaEventRequest({
    deviceId: "bad",
    nonce: "bad",
    createdAt: "today",
    event: {},
  });
  assert.equal(invalid, null);
});

test("el verificador WebCrypto acepta la firma Android y rechaza importe alterado", async () => {
  const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const publicKeyBase64 = publicKey.export({ type: "spki", format: "der" }).toString("base64");
  const envelope = {
    deviceId: "11111111-2222-4333-8444-555555555555",
    nonce: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
    createdAt: "1798124580000",
    signatureAlgorithm: "SHA256withRSA",
    event: {
      eventId: eventFingerprint("com.example.sms", "207.00", "61234567", "1798124500000"),
      sender: "ETECSA",
      amount: "207.00",
      currency: "CUP",
      senderPhone: "61234567",
      packageName: "com.example.sms",
      messageTime: "1798124500000",
      postedAt: "1798124520000",
    },
  };
  const canonical = canonicalizeEtecsaEventRequest(envelope);
  envelope.signature = sign("RSA-SHA256", Buffer.from(canonical, "utf8"), privateKey).toString("base64");
  assert.equal(await verifyEtecsaEventSignature({
    envelope,
    publicKeyBase64,
    nowMs: Number(envelope.createdAt),
  }), true);
  assert.equal(await verifyEtecsaEventSignature({
    envelope,
    publicKeyBase64,
    nowMs: Number(envelope.createdAt) + 6 * 60 * 1000,
  }), false, "rechaza una firma demasiado antigua");

  const altered = {
    ...envelope,
    event: { ...envelope.event, amount: "208.00" },
  };
  assert.equal(await verifyEtecsaEventSignature({
    envelope: altered,
    publicKeyBase64,
    nowMs: Number(envelope.createdAt),
  }), false);
  assert.equal(await verifyEtecsaEventSignature({
    envelope: { ...envelope, event: { ...envelope.event, packageName: "com.fake.sms" } },
    publicKeyBase64,
    nowMs: Number(envelope.createdAt),
  }), false, "la huella debe corresponder también al paquete y la hora originales");
  assert.equal(await verifyEtecsaEventSignature({
    envelope,
    publicKeyBase64: "not-base64!",
    nowMs: Number(envelope.createdAt),
  }), false);
});


test("no reutiliza un SMS para otro pedido si ya existe una confirmación manual coincidente", () => {
  const manuallyConfirmed = order({
    id: "order-manual",
    status: "processing",
    payment_confirmed_by: "11111111-2222-4333-8444-555555555555",
    payment_confirmed_at: "2026-12-24T15:03:30.000Z",
    paid_at: "2026-12-24T15:03:30.000Z",
  });
  const pendingDuplicate = order({
    id: "order-pending",
    created_at: "2026-12-24T15:04:00.000Z",
  });
  const result = findUniqueMobileOrderMatch({
    event: event(),
    orders: [manuallyConfirmed, pendingDuplicate],
  });
  assert.equal(result.status, "conflict_with_confirmed_order");
  assert.equal(result.order, null);
});


test("ETECSA deja en revisión una referencia que coincide con dos pedidos aunque uno aún no tenga captura", () => {
  const ready = order({ id: "newer-ready", created_at: "2026-12-24T15:04:00.000Z" });
  const olderPending = order({
    id: "older-pending",
    status: "pending",
    proof_path: null,
    player_id_validated: false,
    player_id_validated_at: null,
    created_at: "2026-12-24T15:02:00.000Z",
  });
  const result = findUniqueMobileOrderMatch({
    event: event(),
    orders: [ready, olderPending],
  });
  assert.equal(result.status, "ambiguous");
  assert.equal(result.order, null);
  assert.equal(result.candidates.length, 2);
});

const transferMovilSampleWithPhone =
  "El titular del telefono 5350000001 le ha realizado una transferencia a la cuenta 0000000000000001 de 4000.00 CUP. Nro. Transaccion TESTCUP00000001. Fecha: 22/12/2026.";
const transferMovilSampleWithoutPhone =
  "Se ha realizado una transferencia a la cuenta 0000000000000001 de 1700.00 CUP. Nro. Transaccion TESTCUP00000002. Fecha: 24/12/2026.";

test("reconoce una notificación entrante PAGOxMOVIL con teléfono, cuenta, importe y referencia", () => {
  const parsed = parseTransfermovilNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "PAGOxMOVIL",
    body: transferMovilSampleWithPhone,
    postedAt: "2026-12-22T13:05:00.000Z",
  });
  assert.equal(parsed.accepted, true);
  assert.equal(parsed.sender, "PAGOxMOVIL");
  assert.equal(parsed.senderPhone, "50000001");
  assert.equal(parsed.amount, "4000.00");
  assert.equal(parsed.recipientAccount, "0000000000000001");
  assert.equal(parsed.recipientAccountLast4, "0001");
  assert.equal(parsed.transactionReference, "TESTCUP00000001");
  assert.equal(parsed.operationDate, "2026-12-22");
  assert.equal(parsed.autoEligible, true);
});

test("acepta un aviso PAGOxMOVIL sin teléfono porque puede conciliarse por tarjeta, importe y referencia", () => {
  const parsed = parseTransfermovilNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "PAGOxMOVIL",
    body: transferMovilSampleWithoutPhone,
    postedAt: "2026-12-24T11:05:00.000Z",
  });
  assert.equal(parsed.accepted, true);
  assert.equal(parsed.senderPhone, null);
  assert.equal(parsed.amount, "1700.00");
  assert.equal(parsed.transactionReference, "TESTCUP00000002");
  assert.equal(parsed.recipientAccountLast4, "0001");
  assert.equal(parsed.autoEligible, true);
  assert.equal(parsed.status, "awaiting_credit_verification");
});

test("rechaza PAGOxMOVIL falso desde otro remitente o aplicación", () => {
  const wrongTitle = parseTransfermovilNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "PAGOxMOVIL 2",
    body: transferMovilSampleWithPhone,
    postedAt: "2026-12-22T13:05:00.000Z",
  });
  const wrongPackage = parseTransfermovilNotification({
    packageName: "com.fake.sms",
    defaultSmsPackage: smsPackage,
    title: "PAGOxMOVIL",
    body: transferMovilSampleWithPhone,
    postedAt: "2026-12-22T13:05:00.000Z",
  });
  assert.equal(wrongTitle.reason, "sender_not_pagoxmovil");
  assert.equal(wrongPackage.reason, "not_default_sms_app");
});

test("rechaza operaciones salientes y avisos PAGOxMOVIL incompletos", () => {
  const outgoing = parseTransfermovilNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "PAGOxMOVIL",
    body: "Usted ha realizado una transferencia a la cuenta 0000000000000001 de 1700.00 CUP. Nro. Transaccion TESTCUP00000002. Fecha: 24/12/2026.",
    postedAt: "2026-12-24T11:05:00.000Z",
  });
  const missingReference = parseTransfermovilNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "PAGOxMOVIL",
    body: "Se ha realizado una transferencia a la cuenta 0000000000000001 de 1700.00 CUP. Fecha: 24/12/2026.",
    postedAt: "2026-12-24T11:05:00.000Z",
  });
  const outgoingTransferido = parseTransfermovilNotification({
    packageName: smsPackage,
    defaultSmsPackage: smsPackage,
    title: "PAGOxMOVIL",
    body: "Usted ha transferido 1700.00 CUP a la cuenta 0000000000000001. Nro. Transaccion TESTCUP00000002. Fecha: 24/12/2026.",
    postedAt: "2026-12-24T11:05:00.000Z",
  });
  assert.equal(outgoing.reason, "outgoing_transfer");
  assert.equal(outgoingTransferido.reason, "outgoing_transfer");
  assert.equal(missingReference.reason, "missing_required_fields");
});


test("la firma RSA de Transfermóvil enlaza cuenta hash, referencia y datos del remitente", async () => {
  const { publicKey, privateKey } = generateKeyPairSync("rsa", { modulusLength: 2048 });
  const publicKeyBase64 = publicKey.export({ type: "spki", format: "der" }).toString("base64");
  const accountHash = createHash("sha256").update("0000000000000001").digest("hex");
  const eventId = createHash("sha256")
    .update(["com.example.sms", accountHash, "TESTCUP00000001"].join("|"))
    .digest("hex");
  const envelope = {
    deviceId: "11111111-2222-4333-8444-555555555555",
    nonce: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee",
    createdAt: "1798124580000",
    signatureAlgorithm: "SHA256withRSA",
    event: {
      eventType: "transfer_cup",
      eventId,
      sender: "PAGOxMOVIL",
      amount: "4000.00",
      currency: "CUP",
      senderPhone: "50000001",
      recipientAccountHash: accountHash,
      recipientAccountLast4: "0001",
      transactionReference: "TESTCUP00000001",
      operationDate: "2026-12-22",
      packageName: "com.example.sms",
      messageTime: "1798124500000",
      postedAt: "1798124520000",
    },
  };
  const canonical = canonicalizeTransferCupEventRequest(envelope);
  assert.ok(canonical);
  const signature = sign("RSA-SHA256", Buffer.from(canonical, "utf8"), privateKey);
  envelope.signature = signature.toString("base64");
  assert.equal(await verifyTransferCupEventSignature({
    envelope, publicKeyBase64, nowMs: Number(envelope.createdAt),
  }), true);

  const altered = {
    ...envelope,
    event: { ...envelope.event, recipientAccountLast4: "9999" },
  };
  assert.equal(await verifyTransferCupEventSignature({
    envelope: altered, publicKeyBase64, nowMs: Number(envelope.createdAt),
  }), false, "la terminación mostrada de la cuenta también debe ir firmada");

  const changedReference = {
    ...envelope,
    event: { ...envelope.event, transactionReference: "TESTCUP00000009" },
  };
  assert.equal(await verifyTransferCupEventSignature({
    envelope: changedReference, publicKeyBase64, nowMs: Number(envelope.createdAt),
  }), false);

  const withoutPhone = {
    ...envelope,
    event: { ...envelope.event, senderPhone: null },
  };
  const noPhoneCanonical = canonicalizeTransferCupEventRequest(withoutPhone);
  assert.ok(noPhoneCanonical);
  const noPhoneSignature = sign("RSA-SHA256", Buffer.from(noPhoneCanonical, "utf8"), privateKey);
  withoutPhone.signature = noPhoneSignature.toString("base64");
  assert.equal(await verifyTransferCupEventSignature({
    envelope: withoutPhone, publicKeyBase64, nowMs: Number(envelope.createdAt),
  }), true);
});

test("conserva avisos PAGOxMOVIL de cuentas no registradas para revisión y conciliación posterior", () => {
  assert.match(transferCupUnlistedRecipientMigration, /DROP CONSTRAINT IF EXISTS transfer_cup_events_recipient_account_hash_fkey/);
  assert.match(transferCupUnlistedRecipientMigration, /manual_review_unknown_recipient/);
  assert.match(transferCupUnlistedRecipientMigration, /recipient_account_now_allowlisted/);
  assert.match(transferCupUnlistedRecipientMigration, /transfer_cup_retry_new_account_events/);
  assert.doesNotMatch(
    transferCupUnlistedRecipientMigration,
    /UPDATE\s+public\.orders\s+SET\s+status\s*=\s*'processing'/i
  );
});


test("Transfermóvil no puede vincular dos avisos diferentes al mismo pedido", () => {
  assert.match(transferCupIdempotencyMigration, /other_event\.candidate_order_id = v_order\.id/);
  assert.match(transferCupIdempotencyMigration, /order_already_linked_to_other_transfer_event/);
  assert.match(transferCupIdempotencyMigration, /event_conflict/);
});

test("una referencia bancaria repetida se deduplica aunque cambie el paquete de notificación", () => {
  assert.match(transferCupIdempotencyMigration, /ON CONFLICT DO NOTHING/);
  assert.match(transferCupIdempotencyMigration, /recipient_account_hash = p_recipient_account_hash/);
  assert.match(transferCupIdempotencyMigration, /transaction_reference = v_reference/);
  assert.match(transferCupIdempotencyMigration, /duplicate', true/);
});

const bandecSyntheticAccountHash = createHash("sha256")
  .update("1111222233334444")
  .digest("hex");

function transferCupEvent(overrides = {}) {
  return {
    sender: "PAGOxMOVIL",
    currency: "CUP",
    amount: "1000.00",
    senderPhone: "50000001",
    recipientAccountHash: bandecSyntheticAccountHash,
    recipientAccountLast4: "4444",
    transactionReference: "TESTBAND0001",
    postedAt: "2026-12-24T15:03:00.000Z",
    ...overrides,
  };
}

function transferCupOrder(overrides = {}) {
  return {
    id: "transfer-order-1",
    payment_method: "Transferencia CUP",
    payment_submethod: "transfermovil",
    payment_source: "direct",
    status: "payment_review",
    payment_reference: "TESTBAND0001",
    payment_sender_phone: "+5350000001",
    payment_reported_amount: null,
    price: 1000,
    proof_path: "user/order/proof.webp",
    player_id_validated: true,
    player_id_validated_at: "2026-12-24T15:01:00.000Z",
    central_one_status: "not_submitted",
    created_at: "2026-12-24T15:02:00.000Z",
    ...overrides,
  };
}

test("un aviso PAGOxMOVIL repetido se acepta como duplicado solo si todo el pago coincide", () => {
  const stored = {
    source_sender: "PAGOxMOVIL",
    amount: "1000.00",
    currency: "CUP",
    sender_phone: "50000001",
    recipient_account_hash: bandecSyntheticAccountHash,
    recipient_account_last4: "4444",
    transaction_reference: "TESTBAND0001",
    operation_date: "2026-12-24",
  };
  const incoming = {
    sender: "PAGOxMOVIL",
    amount: "1000.00",
    currency: "CUP",
    senderPhone: "+5350000001",
    recipientAccountHash: bandecSyntheticAccountHash,
    recipientAccountLast4: "4444",
    transactionReference: "TESTBAND0001",
    operationDate: "2026-12-24",
  };

  assert.deepEqual(compareTransferCupDuplicatePayload(stored, incoming), {
    compatible: true,
    mismatches: [],
  });
});

test("misma referencia con importe, tarjeta, fecha o teléfono distinto no se trata como pago duplicado válido", () => {
  const stored = {
    source_sender: "PAGOxMOVIL",
    amount: "1000.00",
    currency: "CUP",
    sender_phone: "50000001",
    recipient_account_hash: bandecSyntheticAccountHash,
    recipient_account_last4: "4444",
    transaction_reference: "TESTBAND0001",
    operation_date: "2026-12-24",
  };
  const base = {
    sender: "PAGOxMOVIL",
    amount: "1000.00",
    currency: "CUP",
    senderPhone: "50000001",
    recipientAccountHash: bandecSyntheticAccountHash,
    recipientAccountLast4: "4444",
    transactionReference: "TESTBAND0001",
    operationDate: "2026-12-24",
  };

  const differentAmount = compareTransferCupDuplicatePayload(stored, { ...base, amount: "700.00" });
  const differentAccount = compareTransferCupDuplicatePayload(stored, {
    ...base,
    recipientAccountHash: createHash("sha256").update("9999888877776666").digest("hex"),
    recipientAccountLast4: "6666",
  });
  const differentDate = compareTransferCupDuplicatePayload(stored, { ...base, operationDate: "2026-12-23" });
  const differentPhone = compareTransferCupDuplicatePayload(stored, { ...base, senderPhone: "50000002" });
  const differentReference = compareTransferCupDuplicatePayload(stored, { ...base, transactionReference: "TESTBAND9999" });

  assert.ok(differentAmount.mismatches.includes("amount"));
  assert.ok(differentAccount.mismatches.includes("recipient_account_hash"));
  assert.ok(differentDate.mismatches.includes("operation_date"));
  assert.ok(differentPhone.mismatches.includes("sender_phone"));
  assert.ok(differentReference.mismatches.includes("transaction_reference"));
  for (const result of [differentAmount, differentAccount, differentDate, differentPhone, differentReference]) {
    assert.equal(result.compatible, false);
  }
});

test("teléfono ausente en cualquiera de los dos avisos no invalida un duplicado con el resto de datos exactos", () => {
  const stored = {
    source_sender: "PAGOxMOVIL",
    amount: "1000.00",
    currency: "CUP",
    sender_phone: null,
    recipient_account_hash: bandecSyntheticAccountHash,
    recipient_account_last4: "4444",
    transaction_reference: "TESTBAND0001",
    operation_date: "2026-12-24",
  };
  const incoming = {
    sender: "PAGOxMOVIL",
    amount: "1000.00",
    currency: "CUP",
    senderPhone: "50000001",
    recipientAccountHash: bandecSyntheticAccountHash,
    recipientAccountLast4: "4444",
    transactionReference: "TESTBAND0001",
    operationDate: "2026-12-24",
  };
  assert.deepEqual(compareTransferCupDuplicatePayload(stored, incoming), {
    compatible: true,
    mismatches: [],
  });
});


test("el backend no hereda la verificación de una referencia repetida con contenido distinto", () => {
  const ingestStart = transferCupDuplicatePayloadMigration.indexOf(
    "CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event"
  );
  const ingest = ingestStart >= 0
    ? transferCupDuplicatePayloadMigration.slice(ingestStart)
    : "";
  assert.ok(ingest.length > 0);
  assert.ok(ingest.includes("v_payload_compatible"));
  assert.ok(ingest.includes("v_event.amount IS NOT DISTINCT FROM round(p_amount,2)"));
  assert.ok(ingest.includes("v_event.operation_date IS NOT DISTINCT FROM p_operation_date"));
  assert.ok(ingest.includes("v_event.recipient_account_hash IS NOT DISTINCT FROM p_recipient_account_hash"));
  assert.ok(ingest.includes("v_event.recipient_account_last4 IS NOT DISTINCT FROM p_recipient_account_last4"));
  assert.ok(ingest.includes("v_phone_compatible"));
  assert.ok(ingest.includes("duplicate_reference_payload_conflict"));
  assert.ok(ingest.includes("'credit_verified', false"));
  assert.ok(ingest.includes("FOR UPDATE"));
});

test("BANDEC solo confirma cuando tarjeta actual de checkout, allowlist, importe, referencia y remitente coinciden", () => {
  const result = findUniqueTransferCupOrderMatch({
    event: transferCupEvent(),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(result.status, "matched");
  assert.equal(result.creditVerified, true);
  assert.equal(result.order.id, "transfer-order-1");
});

test("un pedido CUP marcado explícitamente como Transfermóvil es elegible para PAGOxMOVIL", () => {
  const result = findUniqueTransferCupOrderMatch({
    event: transferCupEvent(),
    orders: [transferCupOrder({ payment_submethod: "transfermovil" })],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(result.status, "matched");
  assert.equal(result.order.id, "transfer-order-1");
});

test("PAGOxMOVIL solo considera pedidos marcados explícitamente como Transfermóvil", () => {
  const orders = [
    transferCupOrder({ id: "enzona-order", payment_submethod: "enzona" }),
    transferCupOrder({ id: "mitransfer-order", payment_submethod: "mitransfer" }),
    transferCupOrder({ id: "iphone-order", payment_submethod: "banca_remota" }),
    transferCupOrder({ id: "legacy-null-order", payment_submethod: null }),
    transferCupOrder({ id: "transfermovil-order", payment_submethod: "transfermovil" }),
  ];
  const result = findUniqueTransferCupOrderMatch({
    event: transferCupEvent(),
    orders,
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(result.status, "matched");
  assert.equal(result.candidates.length, 1);
  assert.equal(result.order.id, "transfermovil-order");
});

test("un aviso PAGOxMOVIL nunca concilia pedidos EnZona, MiTransfer o iPhone", () => {
  for (const payment_submethod of ["enzona", "mitransfer", "banca_remota"]) {
    const result = findUniqueTransferCupOrderMatch({
      event: transferCupEvent(),
      orders: [transferCupOrder({ payment_submethod })],
      currentRecipientAccountHash: bandecSyntheticAccountHash,
      allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
    });
    assert.equal(result.status, "no_match", payment_submethod);
    assert.equal(result.order, null);
  }
});

test("la cola Central One solo despacha pedidos marcados explícitamente como Transfermóvil", () => {
  const start = centralOneOrderSource.indexOf("async function fetchTransferCupDispatchCandidates");
  const end = centralOneOrderSource.indexOf("async function dispatchPendingTransferCupOrders", start);
  assert.ok(start >= 0 && end > start);
  const transferLookup = centralOneOrderSource.slice(start, end);
  assert.ok(transferLookup.includes('lookup.searchParams.set("payment_submethod", "eq.transfermovil");'));
  assert.ok(!transferLookup.includes("payment_submethod.is.null"));
  assert.ok(transferLookup.includes('lookup.searchParams.set("payment_confirmation_source", "eq.transfermovil");'));
});

test("PAGOxMOVIL mantiene los guards del trigger y claim además del filtro de candidatos", () => {
  assert.ok(
    originalPagoxmovilSubmethodGuardsMigrationSource.includes(
      "coalesce(NEW.payment_submethod,''transfermovil'') <> ''transfermovil''"
    )
  );
  assert.ok(
    originalPagoxmovilSubmethodGuardsMigrationSource.includes(
      "coalesce(v_order.payment_submethod,''transfermovil'') <> ''transfermovil''"
    )
  );
  assert.ok(
    pagoxmovilSubmethodIsolationMigrationSource.includes(
      "coalesce(o.payment_submethod, 'transfermovil') = 'transfermovil'"
    )
  );
  assert.ok(
    pagoxmovilSubmethodIsolationMigrationSource.includes(
      "coalesce(v_order.payment_submethod, 'transfermovil') IS DISTINCT FROM 'transfermovil'"
    )
  );
});

test("la migración final deja los pedidos CUP sin submétodo fuera de la cola automática", () => {
  assert.match(explicitTransfermovilOnlyMigrationSource, /o\.payment_submethod = ''transfermovil''/);
  assert.match(explicitTransfermovilOnlyMigrationSource, /v_order\.payment_submethod IS DISTINCT FROM ''transfermovil''/);
  assert.match(explicitTransfermovilOnlyMigrationSource, /NEW\.payment_submethod IS DISTINCT FROM ''transfermovil''/);
});

test("BANDEC no acredita una transferencia enviada a otra tarjeta aunque llegue el aviso al móvil de la tienda", () => {
  const otherCardHash = createHash("sha256").update("9999888877776666").digest("hex");
  const result = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ recipientAccountHash: otherCardHash }),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash, otherCardHash],
  });
  assert.equal(result.status, "manual_review_recipient_mismatch");
  assert.equal(result.order, null);
});

test("BANDEC exige que la cuenta de destino esté autorizada y sea la configurada ahora en el checkout", () => {
  const notAllowlisted = findUniqueTransferCupOrderMatch({
    event: transferCupEvent(),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [],
  });
  const checkoutChanged = findUniqueTransferCupOrderMatch({
    event: transferCupEvent(),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: createHash("sha256").update("2222333344445555").digest("hex"),
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(notAllowlisted.status, "manual_review_unknown_recipient");
  assert.equal(checkoutChanged.status, "manual_review_recipient_mismatch");
});

test("BANDEC no concilia si importe, referencia o número del ordenante no coinciden", () => {
  const wrongAmount = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ amount: "999.00" }),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  const wrongReference = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ transactionReference: "TESTBAND9999" }),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  const wrongSender = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ senderPhone: "50000002" }),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(wrongAmount.status, "no_match");
  assert.equal(wrongReference.status, "no_match");
  assert.equal(wrongSender.status, "no_match");
});

test("BANDEC acredita sin teléfono cuando tarjeta, importe y referencia identifican un único pedido", () => {
  const missingSender = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ senderPhone: null }),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(missingSender.status, "matched");
  assert.equal(missingSender.creditVerified, true);
  assert.equal(missingSender.senderPhoneChecked, false);
  assert.equal(missingSender.matchBasis, "recipient_amount_reference");
  assert.equal(missingSender.order.id, "transfer-order-1");

  const newest = transferCupOrder({
    id: "transfer-order-2",
    created_at: "2026-12-24T15:04:00.000Z",
  });
  const oldest = transferCupOrder({
    id: "transfer-order-1",
    created_at: "2026-12-24T15:02:00.000Z",
  });
  const duplicateReference = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ senderPhone: null }),
    orders: [newest, oldest],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(duplicateReference.status, "ambiguous");
  assert.equal(duplicateReference.order, null);
  assert.equal(duplicateReference.candidates.length, 2);
});

test("BANDEC comprueba el móvil solo cuando lo aportan tanto el SMS como el pedido", () => {
  const orderWithoutSender = transferCupOrder({ payment_sender_phone: null });
  const eventWithSender = transferCupEvent({ senderPhone: "50000001" });
  const result = findUniqueTransferCupOrderMatch({
    event: eventWithSender,
    orders: [orderWithoutSender],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(result.status, "matched");
  assert.equal(result.senderPhoneChecked, false);
  assert.equal(result.matchBasis, "recipient_amount_reference");
});

test("BANDEC sigue bloqueando si ambos teléfonos existen y no coinciden", () => {
  const result = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ senderPhone: "50000002" }),
    orders: [transferCupOrder({ payment_sender_phone: "50000001" })],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(result.status, "no_match");
});

test("BANDEC no interpreta un teléfono no vacío inválido como si faltara", () => {
  const invalidOrderPhone = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ senderPhone: "50000001" }),
    orders: [transferCupOrder({ payment_sender_phone: "12345678" })],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  const invalidEventPhone = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ senderPhone: "12345678" }),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(invalidOrderPhone.status, "no_match");
  assert.equal(invalidEventPhone.status, "invalid_event");
});

test("el checkout solo exige móvil remitente en Transfermóvil dentro de Transferencia CUP", () => {
  assert.doesNotMatch(checkoutHtml, /transferMovilSenderNumberConsent/);
  assert.doesNotMatch(checkoutHtml, /transferMovilConfirmationAcknowledged/);
  assert.match(checkoutHtml, /\$\("senderPhone"\)\.required=!isWallet&&\(isMobile\|\|\(isTransfer&&submethod==="transfermovil"\)\)/);
  assert.match(checkoutHtml, /Tu móvil desde el que realizaste la transferencia \(obligatorio\)/);
  assert.match(checkoutHtml, /Este método no solicita tu móvil de origen/);
  assert.match(checkoutReliability, /cupSubmethod==="transfermovil"&&!national/);
  assert.match(checkoutReliability, /cupSubmethod!=="transfermovil"&&phone/);
  assert.match(checkoutReliability, /if\(!national\)return fail\("Escribe los 8 dígitos válidos del móvil desde el que enviaste el saldo/);
});


test("la migración mantiene móvil opcional en CUP y reintenta Cubacel con reported_amount NULL", () => {
  assert.match(transferCupCheckoutAndEtecsaRetryMigration, /NEW\.payment_method <> 'Saldo móvil'/);
  assert.match(transferCupCheckoutAndEtecsaRetryMigration, /payment_method = 'Transferencia CUP'/);
  const transferOrderTrigger = transferCupCheckoutAndEtecsaRetryMigration.match(
    /CREATE OR REPLACE FUNCTION private\.transfer_cup_reconcile_order_trigger\(\)[\s\S]*?\$function\$;/
  )?.[0] || "";
  const eteRetryTrigger = transferCupCheckoutAndEtecsaRetryMigration.match(
    /CREATE OR REPLACE FUNCTION private\.ete_cubacel_reconcile_order_trigger\(\)[\s\S]*?\$function\$;/
  )?.[0] || "";
  assert.ok(transferOrderTrigger.length > 0);
  assert.ok(eteRetryTrigger.length > 0);
  assert.doesNotMatch(transferOrderTrigger, /NEW\.payment_sender_phone IS NULL/);
  assert.match(eteRetryTrigger, /NEW\.payment_sender_phone IS NULL/);
  assert.doesNotMatch(eteRetryTrigger, /OR NEW\.payment_reported_amount IS NULL/);
  assert.match(eteRetryTrigger, /AND NEW\.payment_reported_amount IS NULL/);
  assert.doesNotMatch(transferCupCheckoutAndEtecsaRetryMigration, /OR v_order\.payment_sender_phone IS NULL/);
});

test("las funciones de checkout aceptan teléfono opcional en CUP y lo exigen para Saldo móvil", () => {
  assert.match(transferCupOptionalCheckoutRpcMigration, /v_order\.payment_method = 'Saldo móvil'/);
  assert.match(transferCupOptionalCheckoutRpcMigration, /payment_method = 'Transferencia CUP'/);
  assert.match(transferCupOptionalCheckoutRpcMigration, /nullif\(btrim\(coalesce\(p_sender_phone, ''\)\), ''\) IS NOT NULL/);
  assert.match(transferCupOptionalCheckoutRpcMigration, /nullif\(btrim\(coalesce\(NEW\.payment_sender_phone, ''\)\), ''\) IS NOT NULL/);
  assert.match(transferCupOptionalCheckoutRpcMigration, /payment_reported_amount IS NOT NULL/);
});

test("las tablas de configuración de precios usan RLS y acceso exclusivo de administración", () => {
  for (const migration of [pricingSettingsSecurityMigration, pricingSettingsAlignmentMigration]) {
    assert.match(migration, /ALTER TABLE public\.pricing_settings ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /ALTER TABLE public\.pricing_rate_history ENABLE ROW LEVEL SECURITY/);
    assert.match(migration, /REVOKE ALL ON TABLE public\.pricing_settings FROM PUBLIC, anon, authenticated/);
    assert.match(migration, /REVOKE ALL ON TABLE public\.pricing_rate_history FROM PUBLIC, anon, authenticated/);
    assert.match(migration, /private\.is_admin\(\)/);
  }
  assert.match(pricingSettingsAlignmentMigration, /CREATE POLICY "pricing settings admin insert"/);
  assert.match(pricingSettingsAlignmentMigration, /CREATE POLICY "pricing settings admin read"/);
  assert.match(pricingSettingsAlignmentMigration, /CREATE POLICY "pricing settings admin update"/);
  assert.match(pricingSettingsAlignmentMigration, /CREATE POLICY "pricing history admin insert"/);
  assert.match(pricingSettingsAlignmentMigration, /CREATE POLICY "pricing history admin read"/);
});

test("BANDEC sin teléfono sigue exigiendo importe y referencia exactos", () => {
  const wrongAmount = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ senderPhone: null, amount: "999.00" }),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  const wrongReference = findUniqueTransferCupOrderMatch({
    event: transferCupEvent({ senderPhone: null, transactionReference: "TESTBAND9999" }),
    orders: [transferCupOrder()],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(wrongAmount.status, "no_match");
  assert.equal(wrongReference.status, "no_match");
});

test("BANDEC espera captura y validación de jugador, y bloquea referencias ya consumidas", () => {
  const pendingProof = findUniqueTransferCupOrderMatch({
    event: transferCupEvent(),
    orders: [transferCupOrder({
      status: "pending",
      proof_path: null,
      player_id_validated: false,
      player_id_validated_at: null,
    })],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  const usedReference = findUniqueTransferCupOrderMatch({
    event: transferCupEvent(),
    orders: [transferCupOrder({ status: "completed" })],
    currentRecipientAccountHash: bandecSyntheticAccountHash,
    allowlistedRecipientAccountHashes: [bandecSyntheticAccountHash],
  });
  assert.equal(pendingProof.status, "pending_order");
  assert.equal(usedReference.status, "conflict");
});

test("la migración BANDEC compara la cuenta actual del checkout y confirma antes de reclamar Central One", () => {
  assert.match(transferCupBandecMigration, /transfer_cup_current_receiver_account/);
  assert.match(transferCupBandecMigration, /extensions\.digest/);
  assert.match(transferCupBandecMigration, /notification_recipient_does_not_match_current_checkout_bandec_account/);
  assert.match(transferCupBandecMigration, /bandec_exact_recipient_amount_reference_and_sender_match/);
  assert.match(transferCupBandecMigration, /claim_central_one_transfer_cup_order/);
  assert.match(transferCupBandecMigration, /payment_confirmation_transfer_event_id_uidx/);
  assert.doesNotMatch(transferCupBandecMigration, /payment_methods[^;]{0,200}select\s+\*/i);
});

test("PAGOxMOVIL clasifica primero la tarjeta del checkout y devuelve la confirmación real", () => {
  assert.match(transferCupBandecResultMigration, /private\.transfer_cup_current_receiver_account\(\)/);
  assert.match(transferCupBandecResultMigration, /manual_review_recipient_mismatch/);
  assert.match(transferCupBandecResultMigration, /'credit_verified', coalesce\(\(v_reconcile->>'credit_verified'\)::boolean, false\)/);
  assert.doesNotMatch(transferCupBandecResultMigration, /'credit_verified', false/);
  assert.match(transferCupBandecResultMigration, /v_reconcile := private\.transfer_cup_reconcile_event\(v_event\.id\)/);
});

test("la migración permite conciliar BANDEC sin móvil mediante tarjeta, importe y referencia únicos", () => {
  assert.match(transferCupOptionalSenderMigration, /v_event\.sender_phone IS NULL/);
  assert.match(transferCupOptionalSenderMigration, /v_event\.sender_phone IS NOT NULL AND v_order_phone IS DISTINCT FROM v_event\.sender_phone/);
  assert.match(transferCupOptionalSenderMigration, /retry_after_optional_sender_phone_rule/);
  assert.match(transferCupOptionalSenderMigration, /claim_central_one_transfer_cup_order/);
  assert.match(transferCupOptionalSenderMigration, /WHERE status = 'manual_review_missing_sender_phone'/);
});

test("el token de sincronización Central One se guarda en Vault y no queda hardcodeado", () => {
  assert.match(centralOneSyncVaultMigrationSource, /vault\.create_secret/);
  assert.match(centralOneSyncVaultMigrationSource, /extensions\.gen_random_bytes\(32\)/);
  assert.match(centralOneSyncVaultMigrationSource, /vault\.decrypted_secrets/);
  assert.match(centralOneSyncVaultMigrationSource, /central_one_sync_token/);
  assert.doesNotMatch(centralOneSyncVaultMigrationSource, /development-test-only/);
});

test("elimina solo el índice redundante de eventos Transfermóvil y conserva el original", () => {
  assert.match(duplicateTransferOrderIndexMigrationSource, /DROP INDEX IF EXISTS public\.orders_payment_confirmation_transfer_event_unique/);
  assert.doesNotMatch(duplicateTransferOrderIndexMigrationSource, /DROP INDEX[^;]*orders_payment_confirmation_transfer_event_id_uidx/i);
});

test("las conciliaciones Cubacel y PAGOxMOVIL fallan de forma segura si hay varios pedidos", () => {
  assert.match(ambiguousPaymentMatchMigration, /private\.ete_cubacel_reconcile_event/);
  assert.match(ambiguousPaymentMatchMigration, /private\.transfer_cup_reconcile_event/);
  assert.equal((ambiguousPaymentMatchMigration.match(/status = 'ambiguous'/g) || []).length, 2);
  assert.equal((ambiguousPaymentMatchMigration.match(/multiple_exact_orders/g) || []).length >= 4, true);
  assert.doesNotMatch(ambiguousPaymentMatchMigration, /oldest_created_order_selected/);
  assert.match(paymentEventOldestMigration, /interval '60 minutes'/);
  assert.match(paymentEventOldestMigration, /abs\(extract\(epoch FROM \(v_order\.created_at - v_event\.posted_at\)\)\) > 3600/);
});

test("detecta Últimas Operaciones de PAGOxMOVIL solo para diagnóstico", () => {
  assert.match(androidNotificationListenerSource, /historial_págoxmovil_detectado_revision_muestra/);
  const historyStart = androidNotificationListenerSource.indexOf("val bankHistoryCandidates");
  const historyEnd = androidNotificationListenerSource.indexOf("val transferEvents", historyStart);
  const historyBlock = androidNotificationListenerSource.slice(historyStart, historyEnd);
  assert.ok(historyStart >= 0 && historyEnd > historyStart);
  assert.match(historyBlock, /Ultimas Operaciones/);
  assert.match(historyBlock, /Últimas Operaciones/);
  assert.match(historyBlock, /paymentMessageCandidates/);
  assert.match(historyBlock, /filterNot/);
  assert.match(historyBlock, /if \(paymentMessageCandidates.isEmpty\(\)\)/);
});

test("EnZona deduplica reenvíos aunque Android cambie la hora de publicación", () => {
  assert.match(enzonaDuplicateTimestampMigrationSource, /v_existing\.package_name=p_package_name/);
  assert.match(enzonaDuplicateTimestampMigrationSource, /different OS timestamp/);
  assert.match(enzonaDuplicateTimestampMigrationSource, /v_def:=replace\(v_def,v_old/);
  assert.match(enzonaEventLedgerMigrationSource, /same_reference_different_signed_payload/);
  assert.match(enzonaEventLedgerMigrationSource, /v_existing\.amount=round\(p_amount,2\)/);
});

test("la RPC de comprobante crea un pedido con snapshot completo del catálogo", () => {
  assert.match(directOrderSnapshotMigrationSource, /id, user_id, game, package_name, price, payment_source/);
  assert.match(directOrderSnapshotMigrationSource, /p\.game, p\.name/);
  assert.match(directOrderSnapshotMigrationSource, /p\.price_transfer/);
  assert.match(directOrderSnapshotMigrationSource, /p\.price_mobile/);
  assert.match(directOrderSnapshotMigrationSource, /p\.price_usdt/);
  assert.match(directOrderSnapshotMigrationSource, /p\.provider_product_id, p\.provider_region/);
  assert.match(directOrderSnapshotMigrationSource, /payment_submethod/);
  assert.match(directOrderSnapshotMigrationSource, /p\.storefront_visible IS TRUE/);
  assert.match(directOrderSnapshotMigrationSource, /IF NOT FOUND THEN/);
});

test("el servidor exige un submétodo CUP activo y con instrucciones", () => {
  assert.match(requireConfiguredCupSubmethodMigrationSource, /p_payment_submethod IS NULL OR p_payment_submethod NOT IN/);
  assert.match(requireConfiguredCupSubmethodMigrationSource, /pm\.active IS TRUE/);
  assert.match(requireConfiguredCupSubmethodMigrationSource, /length\(btrim\(coalesce\(pm\.instructions/);
  for (const label of ["Transferencia CUP", "EnZona", "Bolsa MiTransfer", "Hipone"]) {
    assert.ok(requireConfiguredCupSubmethodMigrationSource.includes(label));
  }
  assert.match(requireConfiguredCupSubmethodMigrationSource, /El método CUP elegido no está configurado/);
});

test("la sincronización de pedidos exige el token privado del sincronizador", () => {
  assert.match(centralOneOrderSource, /authorize_central_one_sync/);
  assert.match(centralOneSyncAuthorizationMigrationSource, /CREATE OR REPLACE FUNCTION public\.authorize_central_one_sync/);
  assert.match(centralOneSyncAuthorizationMigrationSource, /SECURITY DEFINER/);
  assert.match(centralOneSyncAuthorizationMigrationSource, /REVOKE ALL ON FUNCTION public\.authorize_central_one_sync\(text\) FROM PUBLIC, anon, authenticated/);
  assert.match(centralOneSyncAuthorizationMigrationSource, /GRANT EXECUTE ON FUNCTION public\.authorize_central_one_sync\(text\) TO anon/);
  assert.match(centralOneSyncAuthorizationMigrationSource, /private\.is_central_one_sync_token_valid\(p_token\)/);
  assert.doesNotMatch(centralOneSyncAuthorizationMigrationSource, /CENTRAL_ONE_API_KEY|SUPABASE_SERVICE_ROLE_KEY/);
});

test("EnZona se guarda firmado, pero no confirma ni despacha sin evidencia independiente del abono bancario", () => {
  assert.match(androidNotificationListenerSource, /equals\("EnZona", ignoreCase = true\)/);
  assert.match(androidNotificationListenerSource, /eventType", "enzona_cup"/);
  assert.match(androidNotificationListenerSource, /store\.append\(record\)/);
  assert.match(androidNotificationListenerSource, /CubacelSyncScheduler\.enqueue\(this\)/);
  assert.match(androidEnzonaParserSource, /data class IncomingPayment/);
  assert.match(androidEnzonaParserSource, /transactionReference/);
  assert.match(androidDeviceIdentitySource, /fun signEnzonaEvent/);
  assert.match(androidSyncWorkerSource, /"sync_enzona_event"/);
  assert.match(eteCubacelApiSource, /async function verifyAndStoreEnzonaEvent/);
  assert.match(eteCubacelApiSource, /"enzona_cup_ingest_event"/);
  assert.match(enzonaBankCreditHoldMigrationSource, /awaiting_independent_bank_credit_confirmation/);
  assert.match(enzonaBankCreditHoldMigrationSource, /enzona_sms_does_not_identify_beneficiary_account/);
  assert.match(enzonaBankCreditHoldMigrationSource, /'claim_status', 'blocked'/);
  assert.match(enzonaBankCreditHoldMigrationSource, /enzona_bank_credit_not_verified/);
  assert.doesNotMatch(enzonaBankCreditHoldMigrationSource, /SET status\s*=\s*'matched'/i);
  assert.match(centralOneOrderSource, /enzonaAutoDispatch\s*=\s*\{[^}]*paused:\s*true/s);
  assert.match(androidMainActivitySource, /EnZona no confirma pagos ni autoriza recargas/i);
  assert.match(androidReaderReadme, /no identifica la cuenta beneficiaria; por eso no confirma pagos ni despacha pedidos/i);
});

test("el lector explica la confirmación PAGOxMOVIL por coincidencia exacta y deja la revisión bancaria como control periódico", () => {
  assert.match(eteCubacelApiSource, /result\?\.status === "pending"/);
  assert.match(eteCubacelApiSource, /Aviso PAGOxMOVIL recibido y guardado/);
  assert.match(androidMainActivitySource, /PAGOxMOVIL confirma automáticamente solo cuando coinciden la cuenta receptora configurada, el importe, la referencia única/);
  assert.doesNotMatch(androidMainActivitySource, /awaiting_independent_bank_ledger_credit_confirmation/);
  assert.match(androidMainActivitySource, /Consulta «Últimas Operaciones» PAGOxMOVIL detectada/);
  assert.match(androidMainActivitySource, /Aviso EnZona detectado/);
  assert.match(androidReaderReadme, /revisará periódicamente «Últimas Operaciones»/);
  assert.doesNotMatch(eteCubacelApiSource, /awaiting_independent_bank_ledger_credit_confirmation/);
});

test("el lector y el panel explican por qué un aviso CUP sigue pendiente", () => {
  assert.match(androidMainActivitySource, /order_waiting_for_proof_or_player_validation/);
  assert.match(androidMainActivitySource, /la captura esté almacenada en el servidor y que el ID del jugador esté validado/);
  assert.match(androidMainActivitySource, /no existe un pedido con la misma tarjeta destinataria, importe y referencia/);
  assert.match(adminPaymentReaderHtml, /item\.match_reason/);
  assert.match(adminPaymentReaderHtml, /order_waiting_for_proof_or_player_validation/);
  assert.match(adminPaymentReaderHtml, /no_exact_order_yet/);
});

test("el lector acredita su presencia con un latido firmado independiente de los pagos", () => {
  assert.match(androidDeviceIdentitySource, /fun signHeartbeat\(\)/);
  assert.match(androidDeviceIdentitySource, /ETE_CUBACEL_DEVICE_HEARTBEAT_V1/);
  assert.match(androidSyncWorkerSource, /HEARTBEAT_INTERVAL_MS = 15 \* 60 \* 1000L/);
  assert.match(androidSyncWorkerSource, /"device_heartbeat"/);
  assert.match(androidSyncWorkerSource, /KEY_LAST_HEARTBEAT_AT/);
  assert.match(androidMainActivitySource, /Último pulso firmado con el servidor/);
  assert.match(eteCubacelApiSource, /async function verifyAndRecordDeviceHeartbeat/);
  assert.match(eteCubacelApiSource, /case "device_heartbeat"/);
  assert.match(eteCubacelApiSource, /ETE_CUBACEL_DEVICE_HEARTBEAT_V1/);
  assert.match(deviceHeartbeatMigrationSource, /PRIMARY KEY \(device_id, nonce\)/);
  assert.match(deviceHeartbeatMigrationSource, /ON CONFLICT \(device_id, nonce\) DO NOTHING/);
  assert.match(deviceHeartbeatMigrationSource, /UPDATE private\.ete_cubacel_devices\s+SET last_seen_at = now\(\)/);
  assert.doesNotMatch(deviceHeartbeatMigrationSource, /INSERT INTO private\.ete_cubacel_events|INSERT INTO private\.transfer_cup_events/);
});

test("PAGOxMOVIL confirma automáticamente al coincidir cuenta, importe y referencia con un pedido elegible", () => {
  const reconcileFunction = transferCupTrustMigration.match(
    /CREATE OR REPLACE FUNCTION private\.transfer_cup_reconcile_event\(p_event_id uuid\)[\s\S]*?\$function\$;/
  )?.[0] || "";
  assert.ok(reconcileFunction.length > 0);
  assert.doesNotMatch(reconcileFunction, /awaiting_independent_bank_ledger_credit_confirmation/);
  assert.match(reconcileFunction, /private\.transfer_cup_current_receiver_account\(\)/);
  assert.match(reconcileFunction, /v_event\.recipient_account_hash IS DISTINCT FROM v_current->>'account_hash'/);
  assert.match(reconcileFunction, /round\(coalesce\(o\.price, 0\), 2\) = v_event\.amount/);
  assert.match(reconcileFunction, /v_order_reference IS DISTINCT FROM v_event\.transaction_reference/);
  assert.match(reconcileFunction, /v_event\.sender_phone IS NULL/);
  assert.match(reconcileFunction, /credit_verified_at = coalesce\(credit_verified_at, now\(\)\)/);
  assert.match(reconcileFunction, /SET status = 'matched'/);
  assert.match(reconcileFunction, /SET status = 'processing'/);
  assert.match(reconcileFunction, /'credit_verified', true/);
  assert.match(reconcileFunction, /order_waiting_for_proof_or_player_validation/);
  assert.match(reconcileFunction, /order_already_linked_to_other_transfer_event/);
});

test("solo acredita Coronas cuando Central One confirma el reembolso y el pago está verificado", () => {
  assert.ok(providerRefundMigration.includes("central_one_response->'refund'->>'refunded'"));
  assert.ok(providerRefundMigration.includes("payment_confirmation_source = 'ete_cubacel'"));
  assert.ok(providerRefundMigration.includes("e.status = 'matched'"));
  assert.ok(providerRefundMigration.includes("e.matched_order_id = v_order.id"));
  assert.ok(providerRefundMigration.includes("payment_confirmation_source = 'transfermovil'"));
  assert.ok(providerRefundMigration.includes("e.credit_verified_at IS NOT NULL"));
  assert.ok(providerRefundMigration.includes("e.candidate_order_id = v_order.id"));
  assert.ok(providerRefundMigration.includes("v_order.wallet_refund_amount"));
  assert.ok(providerRefundMigration.includes("ON CONFLICT (order_id)"));
  assert.ok(providerRefundMigration.includes("GRANT EXECUTE ON FUNCTION public.refund_wallet_order_after_provider_refund(uuid,uuid) TO service_role"));
  assert.ok(!providerRefundMigration.includes("ELSEIF v_order.payment_source = 'direct'"));
});

test("el lector reintenta 408, 425, 429 y 5xx sin descartar avisos válidos", () => {
  assert.match(androidHttpRetryPolicySource, /statusCode == 408/);
  assert.match(androidHttpRetryPolicySource, /statusCode == 425/);
  assert.match(androidHttpRetryPolicySource, /statusCode == 429/);
  assert.match(androidHttpRetryPolicySource, /statusCode in 500\.\.599/);
  assert.match(androidSyncWorkerSource, /!HttpRetryPolicy\.shouldRetry\(response\.statusCode\)/);
  assert.match(androidSyncWorkerSource, /store\.markRetry\(eventId\)/);
  assert.match(androidReaderReadme, /HTTP 408.*425.*429.*5xx/);
});

test("la restricción CUP admite los estados que escribe el conciliador y conserva los históricos", () => {
  assert.match(transferCupReconciliationStatesMigration, /DROP CONSTRAINT IF EXISTS transfer_cup_events_status_check/);
  for (const status of [
    "pending",
    "matched",
    "awaiting_credit_verification",
    "manual_review_missing_sender_phone",
    "manual_review_unknown_recipient",
    "manual_review_recipient_mismatch",
    "ambiguous",
    "conflict",
    "rejected",
  ]) {
    assert.ok(
      transferCupReconciliationStatesMigration.includes("'" + status + "'"),
      "Missing permitted CUP event status: " + status
    );
  }
});


test("las únicas colas de acreditación automática son ETECSA para Saldo móvil y PAGOxMOVIL para Transfermóvil", () => {
  const eteStart = centralOneOrderSource.indexOf("async function fetchEtecsaDispatchCandidates");
  const eteEnd = centralOneOrderSource.indexOf("async function dispatchPendingEtecsaOrders", eteStart);
  assert.ok(eteStart >= 0 && eteEnd > eteStart);
  const eteLookup = centralOneOrderSource.slice(eteStart, eteEnd);
  assert.ok(eteLookup.includes('lookup.searchParams.set("payment_method", "eq.Saldo móvil");'));
  assert.ok(eteLookup.includes('lookup.searchParams.set("payment_confirmation_source", "eq.ete_cubacel");'));
  assert.ok(eteLookup.includes('lookup.searchParams.set("payment_confirmation_event_id", "not.is.null");'));

  const cupStart = centralOneOrderSource.indexOf("async function fetchTransferCupDispatchCandidates");
  const cupEnd = centralOneOrderSource.indexOf("async function dispatchPendingTransferCupOrders", cupStart);
  assert.ok(cupStart >= 0 && cupEnd > cupStart);
  const cupLookup = centralOneOrderSource.slice(cupStart, cupEnd);
  assert.ok(cupLookup.includes('lookup.searchParams.set("payment_method", "eq.Transferencia CUP");'));
  assert.ok(cupLookup.includes('lookup.searchParams.set("payment_submethod", "eq.transfermovil");'));
  assert.ok(cupLookup.includes('lookup.searchParams.set("payment_confirmation_source", "eq.transfermovil");'));
  assert.ok(!cupLookup.includes("payment_submethod.is.null"));

  const syncStart = centralOneOrderSource.indexOf("async function syncOpenOrders");
  const syncEnd = centralOneOrderSource.indexOf("\nDeno.serve", syncStart);
  const sync = centralOneOrderSource.slice(syncStart, syncEnd);
  assert.match(sync, /enzonaAutoDispatch[\s\S]*?paused:true/);
  assert.match(sync, /reason:"enzona_bank_credit_not_verified"/);
  assert.doesNotMatch(sync, /dispatchPendingEnzonaOrders\(/);
  assert.match(enzonaBankCreditHoldMigrationSource, /awaiting_independent_bank_credit_confirmation/);
  assert.ok(enzonaBankCreditHoldMigrationSource.includes("'credit_verified', false"));
});
