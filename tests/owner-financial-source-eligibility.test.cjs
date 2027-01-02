const test = require("node:test");
const assert = require("node:assert/strict");
const {
  evaluateDirectPayment,
  evaluateOrderDelivery,
  evaluateOrderLifecycle,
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
