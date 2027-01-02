/**
 * Deterministic, read-only eligibility gates for owner-finance source postings.
 * This module never writes to the database, confirms payments, or dispatches orders.
 * Inputs are canonical rows already read from the payment engine's existing tables.
 */

const isNonEmpty = (value) => typeof value === "string" && value.trim().length > 0;
const isUuid = (value) => typeof value === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
const isTimestamp = (value) => isNonEmpty(value) && Number.isFinite(Date.parse(value));
const normalizeCubanPhone = (value) => {
  const digits = String(value ?? "").replace(/[^0-9]/g, "");
  return digits.length === 10 && digits.startsWith("53") ? digits.slice(2) : digits;
};
const normalizeTransferReference = (value) =>
  String(value ?? "").trim().replace(/[\s]+/g, "").toUpperCase();

const normalizeDecimal = (value) => {
  if (value === null || value === undefined || value === "") return null;
  const raw = String(value).trim();
  if (!/^(?:0|[1-9][0-9]*)(?:\.[0-9]+)?$/.test(raw)) return null;
  const [integer, fraction = ""] = raw.split(".");
  const cleanFraction = fraction.replace(/0+$/, "");
  return cleanFraction ? `${integer}.${cleanFraction}` : integer;
};
const decimalsEqual = (left, right) => {
  const a = normalizeDecimal(left);
  const b = normalizeDecimal(right);
  return a !== null && b !== null && a === b;
};

const isPositiveAmount = (value) => {
  if (value === null || value === undefined || value === "") return false;
  const normalized = String(value).trim();
  return /^(?:0|[1-9][0-9]*)(?:\.[0-9]+)?$/.test(normalized) && /[1-9]/.test(normalized);
};

const blocked = (reason, details = {}) => ({
  eligible: false,
  status: "manual_review",
  reason,
  ...details,
});

const ready = (posting) => ({
  eligible: true,
  status: "ready_for_accounting_review",
  posting,
});

function hasOnePaymentEvidenceLink(order) {
  const ids = [
    order?.payment_confirmation_event_id,
    order?.payment_confirmation_transfer_event_id,
    order?.payment_confirmation_enzona_event_id,
  ].filter(isNonEmpty);
  return ids.length <= 1;
}

/**
 * Classify an already-confirmed direct payment against its exact canonical event.
 * No raw SMS, sender phone, bank account, proof path, or customer data is copied.
 */
export function evaluateDirectPayment(order, evidence) {
  if (!order || !isUuid(order.id)) return blocked("invalid_order_reference");
  if (!isTimestamp(order.payment_confirmed_at)) return blocked("payment_not_confirmed");
  if (!hasOnePaymentEvidenceLink(order)) return blocked("multiple_payment_evidence_links");

  const source = order.payment_confirmation_source;
  if (source === "enzona") {
    return blocked("enzona_requires_independent_credit_confirmation");
  }
  if (source !== "ete_cubacel" && source !== "transfermovil") {
    return blocked("payment_source_not_automatically_supported");
  }
  if (order.payment_source !== "direct") return blocked("not_a_direct_external_payment");
  if (order.payment_confirmed_by !== null && order.payment_confirmed_by !== undefined) {
    return blocked("payment_was_not_confirmed_by_automatic_source");
  }
  if (!isNonEmpty(order.proof_path)) return blocked("stored_payment_proof_missing");
  if (order.player_id_validated !== true || !isTimestamp(order.player_id_validated_at)) {
    return blocked("player_validation_missing_or_stale");
  }
  if (order.payment_reported_amount !== null && order.payment_reported_amount !== undefined) {
    return blocked("customer_reported_amount_requires_manual_review");
  }
  if (!evidence || !isUuid(evidence.id)) return blocked("canonical_payment_event_missing");

  let sourceTable;
  let sourceId;
  let sourceSystem;
  let expectedOrderId;
  let paymentEventLink;

  if (source === "ete_cubacel") {
    sourceTable = "private.ete_cubacel_events";
    sourceSystem = "ete_cubacel";
    sourceId = order.payment_confirmation_event_id;
    paymentEventLink = sourceId;
    expectedOrderId = evidence.matched_order_id;
    if (!isNonEmpty(paymentEventLink) || paymentEventLink !== evidence.id) {
      return blocked("ete_event_reference_mismatch");
    }
    if (evidence.status !== "matched" || expectedOrderId !== order.id) {
      return blocked("ete_event_not_matched_to_this_order");
    }
    if (evidence.sender !== "ETECSA" || evidence.currency !== "CUP" ||
        order.payment_method !== "Saldo móvil") {
      return blocked("ete_event_source_or_currency_invalid");
    }
    if (!isNonEmpty(evidence.sender_phone) || !isNonEmpty(order.payment_sender_phone) ||
        normalizeCubanPhone(evidence.sender_phone) !== normalizeCubanPhone(order.payment_sender_phone)) {
      return blocked("ete_sender_phone_no_longer_matches_order");
    }
  } else {
    sourceTable = "private.transfer_cup_events";
    sourceSystem = "transfermovil";
    sourceId = order.payment_confirmation_transfer_event_id;
    paymentEventLink = sourceId;
    expectedOrderId = evidence.candidate_order_id;
    if (!isNonEmpty(paymentEventLink) || paymentEventLink !== evidence.id) {
      return blocked("transfer_event_reference_mismatch");
    }
    if (order.payment_method !== "Transferencia CUP" ||
        order.payment_submethod !== "transfermovil") {
      return blocked("transfer_submethod_mismatch");
    }
    if (evidence.status !== "matched" || expectedOrderId !== order.id) {
      return blocked("transfer_event_not_matched_to_this_order");
    }
    if (evidence.source_sender !== "PAGOxMOVIL" || evidence.currency !== "CUP") {
      return blocked("transfer_event_source_or_currency_invalid");
    }
    // The current payment contract stamps these fields after the approved exact
    // PAGOxMOVIL match; they are not evidence from a separate bank statement API.
    if (!isTimestamp(evidence.credit_verified_at) ||
        !isNonEmpty(evidence.bank_credit_event_ref) ||
        !isNonEmpty(evidence.transaction_reference) ||
        evidence.bank_credit_event_ref !== evidence.transaction_reference) {
      return blocked("transfer_operational_match_markers_missing");
    }
    if (!isNonEmpty(order.payment_reference) ||
        normalizeTransferReference(order.payment_reference) !== evidence.transaction_reference) {
      return blocked("transfer_transaction_reference_no_longer_matches_order");
    }
    if (evidence.sender_phone && order.payment_sender_phone &&
        normalizeCubanPhone(evidence.sender_phone) !== normalizeCubanPhone(order.payment_sender_phone)) {
      return blocked("transfer_sender_phone_no_longer_matches_order");
    }
  }

  if (!isPositiveAmount(evidence.amount)) return blocked("payment_event_amount_invalid");
  if (!decimalsEqual(evidence.amount, order.price)) return blocked("payment_amount_no_longer_matches_order");
  // Never substitute received_at for the original operation timestamp: SMS can arrive late.
  if (!isTimestamp(evidence.posted_at) || !isTimestamp(evidence.received_at) ||
      Date.parse(evidence.posted_at) > Date.parse(evidence.received_at)) {
    return blocked("payment_operation_timestamp_untrusted");
  }

  return ready({
    source_system: sourceSystem,
    source_table: sourceTable,
    source_id: sourceId,
    posting_type: "payment_received",
    order_id: order.id,
    idempotency_key: `owner-finance:v1:${sourceSystem}:${sourceId}:payment_received`,
    amount: String(evidence.amount),
    currency: "CUP",
    asset_code: source === "ete_cubacel" ? "MOBILE" : "CUP",
    occurred_at: evidence.posted_at,
    confirmed_at: order.payment_confirmed_at,
    evidence_quality: source === "transfermovil"
      ? "pago_x_movil_operational_match_owner_approved"
      : "ete_exact_inbound_sms_order_match",
    verification_policy: source === "transfermovil"
      ? "exact_recipient_amount_reference_and_unique_order_with_periodic_audit"
      : "exact_sender_phone_amount_and_unique_order_match",
  });
}

/**
 * Delivery is a separate lifecycle posting, not a second payment receipt.
 * The provider's terminal status is required; a mere paid/processing order is not enough.
 */
export function evaluateOrderDelivery(order) {
  if (!order || !isUuid(order.id)) return blocked("invalid_order_reference");
  if (order.status !== "completed" || order.central_one_status !== "completed") {
    return blocked("provider_delivery_not_completed");
  }
  if (!isNonEmpty(order.central_one_order_id) &&
      !isNonEmpty(order.central_one_reference_code) &&
      !isNonEmpty(order.central_one_request_id)) {
    return blocked("provider_completion_reference_missing");
  }
  if (!isTimestamp(order.central_one_checked_at)) {
    return blocked("provider_completion_confirmation_time_missing");
  }

  return ready({
    source_system: "central_one",
    source_table: "public.orders",
    source_id: order.id,
    posting_type: "delivery_completed",
    order_id: order.id,
    idempotency_key: `owner-finance:v1:central_one:${order.id}:delivery_completed`,
    provider_reference: order.central_one_order_id || order.central_one_reference_code || order.central_one_request_id,
    // This is when the completed state was confirmed, not a claim about the provider's exact fulfilment instant.
    occurred_at: order.central_one_checked_at,
    time_basis: "provider_completion_observed_at",
  });
}

export function evaluateOrderLifecycle(order, paymentEvidence) {
  return {
    payment: evaluateDirectPayment(order, paymentEvidence),
    delivery: evaluateOrderDelivery(order),
  };
}

export function buildOwnerFinanceDirectPaymentQueue(input = {}) {
  const orders = Array.isArray(input.orders) ? input.orders : [];
  const eteEvents = Array.isArray(input.eteEvents) ? input.eteEvents : [];
  const transferEvents = Array.isArray(input.transferEvents) ? input.transferEvents : [];
  const requestedLimit = Number.isInteger(input.limit) ? input.limit : 100;
  const limit = Math.min(200,Math.max(1,requestedLimit));

  const eligibleOrders = orders.filter((order) =>
    order && ["ete_cubacel","transfermovil"].includes(order.payment_confirmation_source)
  );
  const rows = eligibleOrders.map((order) => {
    const source = order.payment_confirmation_source;
    const eventId = source === "ete_cubacel"
      ? order.payment_confirmation_event_id
      : order.payment_confirmation_transfer_event_id;
    const events = source === "ete_cubacel" ? eteEvents : transferEvents;
    const matches = isNonEmpty(eventId) ? events.filter((event) => event && event.id === eventId) : [];
    const duplicate = matches.length > 1;
    const evidence = matches.length === 1 ? matches[0] : null;
    const payment = duplicate
      ? blocked("duplicate_canonical_event_reference")
      : evaluateDirectPayment(order,evidence);
    const delivery = evaluateOrderDelivery(order);
    const nativeAsset = source === "ete_cubacel" ? "MOBILE" : "CUP";
    const displayAmount = evidence && isPositiveAmount(evidence.amount)
      ? String(evidence.amount)
      : normalizeDecimal(order.price);
    const occurredAt = evidence && isTimestamp(evidence.posted_at)
      ? evidence.posted_at
      : (isTimestamp(order.payment_confirmed_at) ? order.payment_confirmed_at : null);

    return {
      order_id:order.id,
      order_reference:isNonEmpty(order.order_code) ? order.order_code : order.id,
      payment_source:source,
      payment_method:order.payment_method,
      asset_code:nativeAsset,
      amount:displayAmount,
      payment_event_id:isUuid(eventId) ? eventId : null,
      event_status:evidence && isNonEmpty(evidence.status) ? evidence.status : "missing",
      payment_occurred_at:occurredAt,
      payment_received_at:evidence && isTimestamp(evidence.received_at) ? evidence.received_at : null,
      payment_status:payment.eligible ? "ready_for_accounting_review" : "manual_review",
      payment_reason:payment.eligible ? null : payment.reason,
      delivery_status:delivery.eligible ? "ready_for_accounting_review" : "not_ready",
      delivery_reason:delivery.eligible ? null : delivery.reason,
      provider_reference:delivery.eligible ? delivery.posting.provider_reference : null,
      proof_present:isNonEmpty(order.proof_path),
      player_validated:order.player_id_validated === true && isTimestamp(order.player_id_validated_at),
      review_phase:delivery.eligible
        ? "delivery_ready"
        : (payment.eligible ? "payment_ready_delivery_pending" : "manual_review"),
    };
  });

  rows.sort((left,right) => {
    const leftTime = left.payment_occurred_at ? Date.parse(left.payment_occurred_at) : 0;
    const rightTime = right.payment_occurred_at ? Date.parse(right.payment_occurred_at) : 0;
    return rightTime-leftTime || left.order_reference.localeCompare(right.order_reference);
  });

  const items = rows.slice(0,limit);
  return {
    items,
    total:rows.length,
    truncated:rows.length>limit,
    counts:{
      eligible_payment:rows.filter((row) => row.payment_status==="ready_for_accounting_review").length,
      manual_review:rows.filter((row) => row.payment_status==="manual_review").length,
      delivery_ready:rows.filter((row) => row.delivery_status==="ready_for_accounting_review").length,
      delivery_pending:rows.filter((row) => row.delivery_status!=="ready_for_accounting_review").length,
    },
  };
}
