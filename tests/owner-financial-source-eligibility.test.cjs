const test = require("node:test");
const assert = require("node:assert/strict");
const {
  evaluateDirectPayment,
  evaluateOrderDelivery,
  evaluateOrderLifecycle,
  buildOwnerFinanceDirectPaymentQueue,
} = require("../supabase/functions/_shared/owner-financial-source-eligibility.mjs");

const orderId = "11111111-1111-4111-8111-111111111111";
const eteEventId = "22222222-2222-4222-8222-222222222222";
const transferEventId = "33333333-3333-4333-8333-333333333333";
const completedAt = "2027-01-02T10:15:00.000Z";

function eteOrder(overrides = {}) {
  return {
    id: orderId,
    status: "processing",
    payment_confirmed_at: completedAt,
    payment_confirmed_by: null,
    payment_source: "direct",
    payment_method: "Saldo móvil",
    payment_sender_phone: "55555555",
    payment_reported_amount: null,
    proof_path: "private-proof/ete/fixture.jpg",
    player_id_validated: true,
    player_id_validated_at: completedAt,
    price: "1200.00",
    payment_confirmation_source: "ete_cubacel",
    payment_confirmation_event_id: eteEventId,
    ...overrides,
  };
}
function eteEvidence(overrides = {}) {
  return {
    id: eteEventId,
    status: "matched",
    matched_order_id: orderId,
    sender: "ETECSA",
    amount: "1200.00",
    currency: "CUP",
    posted_at: completedAt,
    received_at: "2027-01-02T10:17:00.000Z",
    sender_phone: "55555555",
    ...overrides,
  };
}
function transferOrder(overrides = {}) {
  return {
    id: orderId,
    status: "processing",
    payment_confirmed_at: completedAt,
    payment_confirmed_by: null,
    payment_source: "direct",
    payment_method: "Transferencia CUP",
    payment_sender_phone: "55555555",
    payment_reference: "ABCD12345678",
    payment_reported_amount: null,
    proof_path: "private-proof/transfer/fixture.jpg",
    player_id_validated: true,
    player_id_validated_at: completedAt,
    price: "1200.00",
    payment_confirmation_source: "transfermovil",
    payment_confirmation_transfer_event_id: transferEventId,
    payment_submethod: "transfermovil",
    ...overrides,
  };
}
function transferEvidence(overrides = {}) {
  return {
    id: transferEventId,
    status: "matched",
    candidate_order_id: orderId,
    source_sender: "PAGOxMOVIL",
    amount: "1200.00",
    currency: "CUP",
    transaction_reference: "ABCD12345678",
    credit_verified_at: completedAt,
    bank_credit_event_ref: "ABCD12345678",
    posted_at: completedAt,
    received_at: "2027-01-02T10:17:00.000Z",
    sender_phone: "55555555",
    recipient_account_hash: "private-hash",
    ...overrides,
  };
}

test("ETECSA solo genera candidato con evento exacto matched y hora original", () => {
  const result = evaluateDirectPayment(eteOrder(), eteEvidence());
  assert.equal(result.eligible, true);
  assert.equal(result.posting.source_table, "private.ete_cubacel_events");
  assert.equal(result.posting.posting_type, "payment_received");
  assert.equal(result.posting.amount, "1200.00");
  assert.equal(result.posting.currency, "CUP");
  assert.equal(result.posting.asset_code, "MOBILE", "El saldo recibido es crédito móvil, no caja CUP");
  assert.equal(result.posting.occurred_at, completedAt);
  assert.match(result.posting.idempotency_key, /ete_cubacel:.*:payment_received$/);
  assert.equal("sender_phone" in result.posting, false, "No debe copiar el teléfono del SMS");
  assert.equal(
    evaluateDirectPayment(eteOrder({ payment_sender_phone: "+53 55555555" }), eteEvidence()).eligible,
    true,
    "Debe normalizar el prefijo internacional cubano sin cambiar la identidad del remitente",
  );
  assert.equal(
    evaluateDirectPayment(eteOrder(), eteEvidence({ posted_at: "2027-01-02T10:18:00.000Z" })).reason,
    "payment_operation_timestamp_untrusted",
    "No debe aceptar una hora de operación posterior a la recepción",
  );
});

test("ETECSA no admite evento diferente, no conciliado, conflictivo ni de otro pedido", () => {
  assert.equal(evaluateDirectPayment(eteOrder(), eteEvidence({ id: transferEventId })).reason, "ete_event_reference_mismatch");
  assert.equal(evaluateDirectPayment(eteOrder(), eteEvidence({ status: "pending" })).eligible, false);
  assert.equal(evaluateDirectPayment(eteOrder(), eteEvidence({ status: "conflict" })).eligible, false);
  assert.equal(evaluateDirectPayment(eteOrder(), eteEvidence({ matched_order_id: transferEventId })).eligible, false);
  assert.equal(evaluateDirectPayment(eteOrder(), eteEvidence({ amount: "1199.99" })).reason, "payment_amount_no_longer_matches_order");
  assert.equal(evaluateDirectPayment(eteOrder(), eteEvidence({ sender_phone: "55555556" })).reason, "ete_sender_phone_no_longer_matches_order");
  assert.equal(evaluateDirectPayment(eteOrder({ payment_source: "wallet" }), eteEvidence()).reason, "not_a_direct_external_payment");
  assert.equal(evaluateDirectPayment(eteOrder({ payment_confirmed_by: "admin-user" }), eteEvidence()).reason, "payment_was_not_confirmed_by_automatic_source");
});

test("un pago sin captura almacenada o sin validación vigente de jugador no pasa a finanzas", () => {
  assert.equal(
    evaluateDirectPayment(eteOrder({proof_path:null}),eteEvidence()).reason,
    "stored_payment_proof_missing",
  );
  assert.equal(
    evaluateDirectPayment(eteOrder({player_id_validated:false}),eteEvidence()).reason,
    "player_validation_missing_or_stale",
  );
  assert.equal(
    evaluateDirectPayment(transferOrder({player_id_validated_at:null}),transferEvidence()).reason,
    "player_validation_missing_or_stale",
  );
});

test("no usa received_at como sustituto de posted_at en SMS tardíos", () => {
  const result = evaluateDirectPayment(eteOrder(), eteEvidence({ posted_at: null }));
  assert.equal(result.eligible, false);
  assert.equal(result.reason, "payment_operation_timestamp_untrusted");
});

test("Transfermóvil exige referencia y marcadores del match PAGOxMOVIL aprobado", () => {
  const accepted = evaluateDirectPayment(transferOrder(), transferEvidence());
  assert.equal(accepted.eligible, true);
  assert.equal(accepted.posting.asset_code, "CUP", "Una transferencia BANDEC aumenta el activo CUP");
    assert.equal(accepted.posting.evidence_quality, "pago_x_movil_operational_match_owner_approved");
  assert.equal(accepted.posting.verification_policy, "exact_recipient_amount_reference_and_unique_order_with_periodic_audit");
  assert.equal(
    evaluateDirectPayment(transferOrder({ payment_reference: "abcd 1234 5678" }), transferEvidence()).eligible,
    true,
    "Debe normalizar mayúsculas y espacios de la referencia bancaria del pedido",
  );
  assert.equal(evaluateDirectPayment(transferOrder(), transferEvidence({ credit_verified_at: null })).reason, "transfer_operational_match_markers_missing");
  assert.equal(evaluateDirectPayment(transferOrder(), transferEvidence({ bank_credit_event_ref: "OTHER-REF" })).reason, "transfer_operational_match_markers_missing");
  assert.equal(evaluateDirectPayment(transferOrder(), transferEvidence({ bank_credit_event_ref: null })).eligible, false);
  assert.equal(evaluateDirectPayment(transferOrder(), transferEvidence({ transaction_reference: null })).eligible, false);
  assert.equal(evaluateDirectPayment(transferOrder(), transferEvidence({ amount: "1000" })).reason, "payment_amount_no_longer_matches_order");
  assert.equal(evaluateDirectPayment(transferOrder({ payment_reference: "OTHER-REF" }), transferEvidence()).reason, "transfer_transaction_reference_no_longer_matches_order");
  assert.equal(evaluateDirectPayment(transferOrder({ payment_reported_amount: "1000" }), transferEvidence()).reason, "customer_reported_amount_requires_manual_review");
  assert.equal(evaluateDirectPayment(transferOrder(), transferEvidence({ sender_phone: "55555556" })).reason, "transfer_sender_phone_no_longer_matches_order");
  assert.equal(
    evaluateDirectPayment(transferOrder({ payment_sender_phone: null }), transferEvidence({ sender_phone: null })).eligible,
    true,
    "El remitente puede faltar cuando PAGOxMOVIL no lo proporciona",
  );
  assert.equal(evaluateDirectPayment(transferOrder({ payment_method: "Saldo móvil" }), transferEvidence()).reason, "transfer_submethod_mismatch");
});

test("Transfermóvil rechaza submétodo distinto, referencia cruzada y evento ambiguo", () => {
  assert.equal(evaluateDirectPayment(transferOrder({ payment_submethod: null }), transferEvidence()).reason, "transfer_submethod_mismatch");
  assert.equal(evaluateDirectPayment(transferOrder({ payment_submethod: "enzona" }), transferEvidence()).eligible, false);
  assert.equal(evaluateDirectPayment(transferOrder(), transferEvidence({ candidate_order_id: transferEventId })).eligible, false);
  assert.equal(evaluateDirectPayment(transferOrder({ payment_confirmation_event_id: eteEventId }), transferEvidence()).reason, "multiple_payment_evidence_links");
});

test("EnZona y confirmaciones manuales nunca se convierten en posting automático", () => {
  const enzona = evaluateDirectPayment({
    id: orderId,
    payment_confirmed_at: completedAt,
    payment_confirmation_source: "enzona",
    payment_confirmation_enzona_event_id: eteEventId,
  }, eteEvidence());
  assert.equal(enzona.eligible, false);
  assert.equal(enzona.reason, "enzona_requires_independent_credit_confirmation");
  const manual = evaluateDirectPayment({
    id: orderId,
    payment_confirmed_at: completedAt,
    payment_confirmed_by: "admin-user",
    payment_confirmation_source: null,
  }, null);
  assert.equal(manual.eligible, false);
  assert.equal(manual.reason, "payment_source_not_automatically_supported");
});

test("un pago no se confunde con entrega; la entrega exige ambos estados terminales", () => {
  const order = eteOrder({
    central_one_status: "completed",
    central_one_order_id: "provider-order-001",
    central_one_checked_at: completedAt,
  });
  const lifecycle = evaluateOrderLifecycle(order, eteEvidence());
  assert.equal(lifecycle.payment.eligible, true);
  assert.equal(lifecycle.delivery.eligible, false, "status del pedido aún no es completed");
  const delivered = evaluateOrderDelivery({
    ...order,
    status: "completed",
  });
  assert.equal(delivered.eligible, true);
  assert.equal(delivered.posting.posting_type, "delivery_completed");
  assert.equal(delivered.posting.time_basis, "provider_completion_observed_at");
});

test("la entrega requiere referencia y hora confirmada de Central One", () => {
  assert.equal(evaluateOrderDelivery({ id: orderId, status: "completed", central_one_status: "completed" }).reason, "provider_completion_reference_missing");
  assert.equal(evaluateOrderDelivery({
    id: orderId,
    status: "completed",
    central_one_status: "completed",
    central_one_order_id: "provider-order-001",
  }).reason, "provider_completion_confirmation_time_missing");
  assert.equal(evaluateOrderDelivery({
    id: orderId,
    status: "processing",
    central_one_status: "completed",
    central_one_order_id: "provider-order-001",
    central_one_checked_at: completedAt,
  }).eligible, false);
});


test("la cola financiera devuelve estados ETECSA y Transfermóvil sin exponer datos personales o de pago", () => {
  const mobileOrder = eteOrder({order_code:"TC-MOBILE-01"});
  const cupOrder = transferOrder({
    order_code:"TC-CUP-01",
    status:"completed",
    central_one_status:"completed",
    central_one_order_id:"44444444-4444-4444-8444-444444444444",
    central_one_checked_at:completedAt,
  });
  const queue = buildOwnerFinanceDirectPaymentQueue({
    orders:[mobileOrder,cupOrder],
    eteEvents:[eteEvidence()],
    transferEvents:[transferEvidence()],
  });
  assert.equal(queue.total,2);
  assert.equal(queue.items.length,2);
  assert.equal(queue.counts.eligible_payment,2);
  assert.equal(queue.counts.delivery_ready,1);
  const mobile = queue.items.find(row => row.order_reference==="TC-MOBILE-01");
  const cup = queue.items.find(row => row.order_reference==="TC-CUP-01");
  assert.equal(mobile.payment_status,"ready_for_accounting_review");
  assert.equal(mobile.asset_code,"MOBILE");
  assert.equal(mobile.payment_reason,null);
  assert.equal(mobile.delivery_status,"not_ready");
  assert.equal(cup.payment_status,"ready_for_accounting_review");
  assert.equal(cup.asset_code,"CUP");
  assert.equal(cup.delivery_status,"ready_for_accounting_review");
  assert.equal(cup.provider_reference,"44444444-4444-4444-8444-444444444444");
  for (const row of queue.items) {
    for (const forbidden of [
      "user_id","sender_phone","payment_sender_phone","payment_reference",
      "recipient_account_hash","recipient_account_last4","proof_path","raw_message",
    ]) assert.equal(forbidden in row,false,"La cola no debe exponer "+forbidden);
  }
});

test("la cola marca evento ausente, duplicado o de otro pedido como revisión manual", () => {
  const order=eteOrder({order_code:"TC-EDGE-01"});
  const duplicate=eteEvidence();
  const queue=buildOwnerFinanceDirectPaymentQueue({
    orders:[
      order,
      eteOrder({id:"55555555-5555-4555-8555-555555555555",order_code:"TC-MISSING-01"}),
    ],
    eteEvents:[duplicate,{...duplicate}],
    transferEvents:[],
  });
  assert.equal(queue.total,2);
  const duplicated=queue.items.find(row=>row.order_reference==="TC-EDGE-01");
  assert.equal(duplicated.payment_status,"manual_review");
  assert.equal(duplicated.payment_reason,"duplicate_canonical_event_reference");

  const missingOrder=eteOrder({
    id:"55555555-5555-4555-8555-555555555555",
    order_code:"TC-MISSING-01",
    payment_confirmation_event_id:"66666666-6666-4666-8666-666666666666",
  });
  const missing=buildOwnerFinanceDirectPaymentQueue({
    orders:[missingOrder],
    eteEvents:[],
    transferEvents:[],
  }).items[0];
  assert.equal(missing.event_status,"missing");
  assert.equal(missing.payment_status,"manual_review");
  assert.equal(missing.payment_reason,"canonical_payment_event_missing");

  const mismatched=buildOwnerFinanceDirectPaymentQueue({
    orders:[order],
    eteEvents:[{...duplicate,matched_order_id:"77777777-7777-4777-8777-777777777777"}],
    transferEvents:[],
  }).items[0];
  assert.equal(mismatched.payment_reason,"ete_event_not_matched_to_this_order");
});

test("la cola omite pagos manuales y limita el resultado sin cambiar los conteos", () => {
  const orders=[
    eteOrder({order_code:"TC-01"}),
    transferOrder({order_code:"TC-02"}),
    {
      id:"88888888-8888-4888-8888-888888888888",
      order_code:"TC-MANUAL",
      payment_confirmation_source:"enzona",
    },
  ];
  const limited=buildOwnerFinanceDirectPaymentQueue({
    orders,
    eteEvents:[eteEvidence()],
    transferEvents:[transferEvidence()],
    limit:1,
  });
  assert.equal(limited.total,2);
  assert.equal(limited.items.length,1);
  assert.equal(limited.truncated,true);
  assert.equal(limited.counts.eligible_payment,2);
  assert.equal(limited.counts.manual_review,0);
  assert.equal(buildOwnerFinanceDirectPaymentQueue({orders:[{payment_confirmation_source:"enzona"}]}).total,0);
  assert.equal(buildOwnerFinanceDirectPaymentQueue({orders,limit:0}).items.length,1,"El límite inferior se normaliza a una fila");
});
