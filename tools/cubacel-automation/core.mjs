const INCOMING_PATTERN = /^usted\s+ha\s+recibido\s+([0-9]+(?:[.,][0-9]{1,2})?)\s+cup\s+del\s+numero\s+(\d{8})(?:\b|\.)/i;
const OUTGOING_PATTERN = /^usted\s+ha\s+transferido\b/i;

export function normalizePhone(value) {
  const digits = String(value ?? "").replace(/\D/g, "");
  const national = digits.startsWith("53") && digits.length === 10 ? digits.slice(2) : digits;
  return /^[56]\d{7}$/.test(national) ? national : null;
}

export function normalizeAmount(value) {
  const normalized = String(value ?? "").trim().replace(",", ".");
  if (!/^\d+(?:\.\d{1,4})?$/.test(normalized)) return null;
  const amount = Number(normalized);
  if (!Number.isFinite(amount) || amount <= 0) return null;
  const cents = Math.round(amount * 100);
  if (Math.abs(amount - cents / 100) > 0.0000001) return null;
  return (cents / 100).toFixed(2);
}

/**
 * Parses only notifications posted by the configured Android default SMS app.
 * This is a local parser: it does not access the SMS inbox or send data anywhere.
 */
export function parseEtecsaNotification({
  packageName,
  defaultSmsPackage,
  title,
  body,
  postedAt,
} = {}) {
  if (!packageName || !defaultSmsPackage || packageName !== defaultSmsPackage) {
    return { accepted: false, reason: "not_default_sms_app" };
  }
  if (String(title ?? "").trim() !== "ETECSA") {
    return { accepted: false, reason: "sender_not_etecsa" };
  }

  const text = String(body ?? "").replace(/\s+/g, " ").trim();
  if (!text) return { accepted: false, reason: "empty_message" };
  if (OUTGOING_PATTERN.test(text)) {
    return { accepted: false, reason: "outgoing_transfer" };
  }

  const match = text.match(INCOMING_PATTERN);
  if (!match) return { accepted: false, reason: "unrecognized_message" };

  const amount = normalizeAmount(match[1]);
  const senderPhone = normalizePhone(match[2]);
  const receivedAt = new Date(postedAt);
  if (!amount || !senderPhone || Number.isNaN(receivedAt.getTime())) {
    return { accepted: false, reason: "invalid_fields" };
  }

  return {
    accepted: true,
    sender: "ETECSA",
    amount,
    currency: "CUP",
    senderPhone,
    postedAt: receivedAt.toISOString(),
  };
}

/**
 * Reconciles an SMS event against orders created around the payment window.
 * The event may arrive before or after the customer submits the order.
 * Only a single exact match may be auto-confirmed; ambiguity is never guessed.
 */
export function findUniqueMobileOrderMatch({
  event,
  orders,
  windowMs = 6 * 60 * 1000,
} = {}) {
  if (!event || !Array.isArray(orders)) {
    return { status: "invalid_input", order: null, candidates: [] };
  }

  const eventTime = new Date(event.postedAt ?? event.notificationPostedAt ?? event.receivedAt).getTime();
  const eventAmount = normalizeAmount(event.amount);
  const eventPhone = normalizePhone(event.senderPhone);
  if (event.sender !== "ETECSA" || event.currency !== "CUP" ||
      !Number.isFinite(eventTime) || !eventAmount || !eventPhone) {
    return { status: "invalid_event", order: null, candidates: [] };
  }

  const candidates = orders.filter((order) => {
    if (order?.payment_method !== "Saldo móvil") return false;
    if (order?.payment_source !== "direct") return false;
    if (order?.status !== "payment_review") return false;
    if (!order?.proof_path) return false;
    if (order?.payment_confirmed_at || order?.payment_confirmed_by || order?.paid_at ||
        order?.central_one_order_id || order?.central_one_submitted_at ||
        order?.central_one_idempotency_key) return false;
    if (order?.player_id_validated !== true || !order?.player_id_validated_at) return false;

    const orderPhone = normalizePhone(order?.payment_sender_phone);
    const orderAmount = normalizeAmount(order?.price);
    const reportedAmount = normalizeAmount(order?.payment_reported_amount);
    const orderTime = new Date(order?.created_at).getTime();
    if (!orderPhone || !orderAmount || !reportedAmount || !Number.isFinite(orderTime)) return false;
    // Require the SMS, the customer's declared transfer amount, and the canonical price to agree.
    if (orderPhone !== eventPhone || orderAmount !== eventAmount || reportedAmount !== eventAmount) return false;
    return Math.abs(orderTime - eventTime) <= windowMs;
  });

  if (candidates.length === 0) {
    return { status: "no_match", order: null, candidates: [] };
  }
  if (candidates.length > 1) {
    return { status: "ambiguous", order: null, candidates };
  }
  return { status: "matched", order: candidates[0], candidates };
}
