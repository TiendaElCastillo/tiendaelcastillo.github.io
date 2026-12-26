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
 * Compares a repeated PAGOxMOVIL transaction reference with its already stored
 * event. A stable fingerprint intentionally excludes the amount and operation
 * date so Android can deduplicate notification reposts; therefore the server
 * must compare the rest of the signed payload before reporting a duplicate as
 * previously verified.
 *
 * Sender phone is an optional extra signal: it conflicts only when both the
 * stored event and the repeated notice contain a phone and they differ.
 */
export function compareTransferCupDuplicatePayload(existing, incoming) {
  const get = (obj, ...keys) => {
    for (const key of keys) {
      if (obj?.[key] != null) return obj[key];
    }
    return null;
  };

  const existingPhoneRaw = get(existing, "sender_phone", "senderPhone");
  const incomingPhoneRaw = get(incoming, "sender_phone", "senderPhone");
  const existingPhone = existingPhoneRaw == null || String(existingPhoneRaw).trim() === ""
    ? null
    : normalizePhone(existingPhoneRaw);
  const incomingPhone = incomingPhoneRaw == null || String(incomingPhoneRaw).trim() === ""
    ? null
    : normalizePhone(incomingPhoneRaw);

  const mismatches = [];
  if (get(existing, "source_sender", "sender") !== "PAGOxMOVIL" ||
      get(incoming, "sender", "source_sender") !== "PAGOxMOVIL") mismatches.push("sender");
  if (normalizeAmount(get(existing, "amount")) !== normalizeAmount(get(incoming, "amount"))) mismatches.push("amount");
  if (String(get(existing, "currency") ?? "") !== String(get(incoming, "currency") ?? "")) mismatches.push("currency");
  if (String(get(existing, "recipient_account_hash", "recipientAccountHash") ?? "").toLowerCase() !==
      String(get(incoming, "recipient_account_hash", "recipientAccountHash") ?? "").toLowerCase()) mismatches.push("recipient_account_hash");
  if (String(get(existing, "recipient_account_last4", "recipientAccountLast4") ?? "") !==
      String(get(incoming, "recipient_account_last4", "recipientAccountLast4") ?? "")) mismatches.push("recipient_account_last4");
  if (String(get(existing, "transaction_reference", "transactionReference") ?? "").trim().toUpperCase() !==
      String(get(incoming, "transaction_reference", "transactionReference") ?? "").trim().toUpperCase()) mismatches.push("transaction_reference");
  if (String(get(existing, "operation_date", "operationDate") ?? "") !==
      String(get(incoming, "operation_date", "operationDate") ?? "")) mismatches.push("operation_date");
  if ((existingPhoneRaw != null && String(existingPhoneRaw).trim() !== "" && !existingPhone) ||
      (incomingPhoneRaw != null && String(incomingPhoneRaw).trim() !== "" && !incomingPhone)) mismatches.push("invalid_sender_phone");
  if (existingPhone && incomingPhone && existingPhone !== incomingPhone) mismatches.push("sender_phone");

  return { compatible: mismatches.length === 0, mismatches };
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

const TRANSFER_CUP_SENDER = "PAGOxMOVIL";
const TRANSFER_CUP_WITH_PHONE =
  /^el titular del tel[eé]fono\s+(\+?53[56]\d{7})\s+le ha realizado una transferencia a la cuenta\s+(\d{12,20})\s+de\s+([0-9]+(?:[.,][0-9]{1,2})?)\s+CUP\b/i;
const TRANSFER_CUP_WITHOUT_PHONE =
  /^se ha realizado una transferencia a la cuenta\s+(\d{12,20})\s+de\s+([0-9]+(?:[.,][0-9]{1,2})?)\s+CUP\b/i;
const TRANSFER_CUP_OUTGOING =
  /^(?:usted\s+ha\s+(?:transferido|realizado|hecho|enviado)|ha\s+realizado\s+una\s+transferencia\s+desde)\b/i;

/**
 * Parses only PAGOxMOVIL recipient notifications from the configured default SMS app.
 * The sender phone is optional: exact recipient-account, amount and transaction-reference
 * matching remains possible without it; when both sides contain a phone, it is an extra check.
 * The recipient account is returned transiently so Android can hash it before local persistence.
 */
export function parseTransfermovilNotification({
  packageName,
  defaultSmsPackage,
  title,
  body,
  postedAt,
} = {}) {
  if (!packageName || !defaultSmsPackage || packageName !== defaultSmsPackage) {
    return { accepted: false, reason: "not_default_sms_app" };
  }
  if (String(title ?? "").trim().toUpperCase() !== TRANSFER_CUP_SENDER.toUpperCase()) {
    return { accepted: false, reason: "sender_not_pagoxmovil" };
  }

  const text = String(body ?? "").replace(/\s+/g, " ").trim();
  if (!text) return { accepted: false, reason: "empty_message" };
  if (TRANSFER_CUP_OUTGOING.test(text)) {
    return { accepted: false, reason: "outgoing_transfer" };
  }

  let senderPhone = null;
  let recipientAccount = null;
  let amountRaw = null;
  let reference = null;

  const withPhone = text.match(TRANSFER_CUP_WITH_PHONE);
  if (withPhone) {
    senderPhone = normalizePhone(withPhone[1]);
    recipientAccount = withPhone[2];
    amountRaw = withPhone[3];
  } else {
    const withoutPhone = text.match(TRANSFER_CUP_WITHOUT_PHONE);
    if (withoutPhone) {
      recipientAccount = withoutPhone[1];
      amountRaw = withoutPhone[2];
    } else {
      return { accepted: false, reason: "unrecognized_message" };
    }
  }

  const referenceMatch = text.match(/nro\.?\s*transacci[oó]n\s*:?\s*([a-z0-9]{8,32})\b/i);
  const dateMatch = text.match(/fecha\s*:?\s*(\d{1,2})\/(\d{1,2})\/(\d{4})\b/i);
  reference = referenceMatch?.[1]?.toUpperCase() || null;

  if (!senderPhone && withPhone) return { accepted: false, reason: "invalid_sender_phone" };
  if (!recipientAccount || !/^\d{12,20}$/.test(recipientAccount) ||
      !reference || !dateMatch) {
    return { accepted: false, reason: "missing_required_fields" };
  }

  const amount = normalizeAmount(amountRaw);
  if (!amount) return { accepted: false, reason: "invalid_amount" };

  const day = Number(dateMatch[1]);
  const month = Number(dateMatch[2]);
  const year = Number(dateMatch[3]);
  const operationDate = new Date(Date.UTC(year, month - 1, day));
  if (operationDate.getUTCFullYear() !== year ||
      operationDate.getUTCMonth() !== month - 1 ||
      operationDate.getUTCDate() !== day) {
    return { accepted: false, reason: "invalid_operation_date" };
  }

  const receivedAt = new Date(postedAt);
  if (Number.isNaN(receivedAt.getTime())) {
    return { accepted: false, reason: "invalid_notification_time" };
  }

  return {
    accepted: true,
    sender: TRANSFER_CUP_SENDER,
    currency: "CUP",
    amount,
    senderPhone,
    recipientAccount,
    recipientAccountLast4: recipientAccount.slice(-4),
    transactionReference: reference,
    operationDate: operationDate.toISOString().slice(0, 10),
    postedAt: receivedAt.toISOString(),
    // Sender phone is optional in PAGOxMOVIL. A signed notice without it
    // can still be matched by exact recipient card, amount and unique reference.
    // When present, the phone is an additional check.
    autoEligible: true,
    status: "awaiting_credit_verification",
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
  windowMs = 60 * 60 * 1000,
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

  const sameTransfer = orders.filter((order) => {
    if (order?.payment_method !== "Saldo móvil" || order?.payment_source !== "direct") return false;
    const orderPhone = normalizePhone(order?.payment_sender_phone);
    const orderAmount = normalizeAmount(order?.price);
    const orderTime = new Date(order?.created_at).getTime();
    if (!orderPhone || !orderAmount || order?.payment_reported_amount != null || !Number.isFinite(orderTime)) return false;
    if (orderPhone !== eventPhone || orderAmount !== eventAmount) return false;
    return Math.abs(orderTime - eventTime) <= windowMs;
  });

  const isConsumed = (order) => Boolean(
    order?.payment_confirmation_source ||
    order?.payment_confirmation_event_id ||
    order?.payment_confirmation_transfer_event_id ||
    order?.payment_confirmed_at ||
    order?.payment_confirmed_by ||
    order?.paid_at ||
    order?.central_one_order_id ||
    order?.central_one_submitted_at ||
    order?.central_one_idempotency_key ||
    order?.central_one_status != null && order.central_one_status !== "not_submitted"
  );

  // If this notification was already used to confirm an order after the SMS
  // arrived (for example, a manual review), do not reassign it to a duplicate.
  // Older completed orders predate this new notification and must not block a
  // separate payment by the same customer for the same amount.
  const consumedAfterNotification = sameTransfer.filter((order) => {
    if (!isConsumed(order)) return false;
    const consumedAtValues = [
      order?.payment_confirmed_at,
      order?.paid_at,
      order?.central_one_submitted_at,
    ].filter(value => value != null);
    if (consumedAtValues.length === 0) return true;
    const consumedTimes = consumedAtValues.map(value => new Date(value).getTime());
    if (consumedTimes.some(value => !Number.isFinite(value))) return true;
    return Math.max(...consumedTimes) >= eventTime;
  });
  if (consumedAfterNotification.length > 0) {
    return {
      status: "conflict_with_confirmed_order",
      order: null,
      candidates: consumedAfterNotification,
    };
  }

  const candidates = sameTransfer
    .filter((order) =>
      ["pending", "payment_review"].includes(String(order?.status || "")) &&
      !isConsumed(order) &&
      order?.central_one_status === "not_submitted"
    )
    .sort((a, b) => {
      const timeDifference = new Date(a?.created_at).getTime() - new Date(b?.created_at).getTime();
      if (timeDifference !== 0) return timeDifference;
      return String(a?.id || "").localeCompare(String(b?.id || ""));
    });

  if (candidates.length === 0) {
    return { status: "no_match", order: null, candidates: [] };
  }

  // A payment event must identify exactly one eligible order. Never guess
  // which customer/order was intended when multiple candidates match.
  if (candidates.length > 1) {
    return { status: "ambiguous", order: null, candidates };
  }

  const candidate = candidates[0];
  if (candidate?.status === "pending") {
    return { status: "pending_order", order: null, candidates };
  }
  if (
    candidate?.status !== "payment_review" ||
    !candidate?.proof_path ||
    candidate?.player_id_validated !== true ||
    !candidate?.player_id_validated_at
  ) {
    return { status: "pending_order", order: null, candidates };
  }

  return { status: "matched", order: candidate, candidates };
}/**
 * Canonical request string signed by CubacelDeviceIdentity.kt.
 * The Edge Function verifies this exact UTF-8 sequence with the registered RSA public key.
 */
export function canonicalizeEtecsaEventRequest({ deviceId, nonce, createdAt, event } = {}) {
  const eventId = String(event?.eventId ?? "");
  const sender = String(event?.sender ?? "");
  const amount = normalizeAmount(event?.amount);
  const currency = String(event?.currency ?? "");
  const senderPhone = normalizePhone(event?.senderPhone);
  const packageName = String(event?.packageName ?? "");
  const messageTime = String(event?.messageTime ?? "");
  const postedAt = String(event?.postedAt ?? "");

  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(String(deviceId ?? "")) ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(String(nonce ?? "")) ||
      !/^\d{13}$/.test(String(createdAt ?? "")) ||
      !/^[a-f0-9]{64}$/i.test(eventId) ||
      sender !== "ETECSA" || currency !== "CUP" || !amount || !senderPhone ||
      !/^[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+$/.test(packageName) || packageName.length > 255 ||
      !/^\d{13}$/.test(messageTime) || !/^\d{13}$/.test(postedAt)) {
    return null;
  }

  return [
    "ETE_CUBACEL_EVENT_V1",
    String(deviceId),
    String(nonce),
    String(createdAt),
    eventId,
    sender,
    amount,
    currency,
    senderPhone,
    packageName,
    messageTime,
    postedAt,
  ].join("\n");
}


/**
 * Verifies the Android Keystore RSA signature using WebCrypto.
 * Compatible with Deno Edge Functions and modern Node runtimes.
 */
export async function verifyEtecsaEventSignature({
  envelope,
  publicKeyBase64,
  subtle = globalThis.crypto?.subtle,
  nowMs = Date.now(),
  maxRequestAgeMs = 5 * 60 * 1000,
} = {}) {
  if (!subtle || !envelope || envelope.signatureAlgorithm !== "SHA256withRSA" ||
      typeof publicKeyBase64 !== "string" || publicKeyBase64.length > 4096 ||
      typeof envelope.signature !== "string" || envelope.signature.length > 2048) {
    return false;
  }

  const canonical = canonicalizeEtecsaEventRequest(envelope);
  if (!canonical || !Number.isFinite(nowMs) || !Number.isFinite(maxRequestAgeMs) || maxRequestAgeMs < 0) {
    return false;
  }
  const signedAt = Number(envelope.createdAt);
  if (!Number.isSafeInteger(signedAt) || Math.abs(nowMs - signedAt) > maxRequestAgeMs) {
    return false;
  }

  try {
    const decodeBase64 = (value) => {
      if (typeof atob === "function") {
        const binary = atob(value);
        return Uint8Array.from(binary, (character) => character.charCodeAt(0));
      }
      return new Uint8Array(Buffer.from(value, "base64"));
    };

    const keyBytes = decodeBase64(publicKeyBase64);
    const signatureBytes = decodeBase64(envelope.signature);
    if (keyBytes.length > 2048 || signatureBytes.length > 1024) return false;

    const event = envelope.event;
    const fingerprintInput = [
      event.packageName,
      normalizeAmount(event.amount),
      normalizePhone(event.senderPhone),
      String(event.messageTime),
    ].join("|");
    const fingerprintBytes = new Uint8Array(await subtle.digest(
      "SHA-256",
      new TextEncoder().encode(fingerprintInput),
    ));
    const expectedEventId = Array.from(fingerprintBytes, (byte) =>
      byte.toString(16).padStart(2, "0")
    ).join("");
    if (expectedEventId !== String(event.eventId).toLowerCase()) return false;

    const publicKey = await subtle.importKey(
      "spki",
      keyBytes,
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"],
    );
    return await subtle.verify(
      { name: "RSASSA-PKCS1-v1_5" },
      publicKey,
      signatureBytes,
      new TextEncoder().encode(canonical),
    );
  } catch {
    return false;
  }
}


/**
 * Canonical Transfermóvil PAGOxMOVIL envelope signed by the Android reader.
 * The recipient account is represented only by its SHA-256 digest.
 */
export function canonicalizeTransferCupEventRequest({ deviceId, nonce, createdAt, event } = {}) {
  const eventId = String(event?.eventId ?? "").toLowerCase();
  const sender = String(event?.sender ?? "");
  const amount = normalizeAmount(event?.amount);
  const currency = String(event?.currency ?? "");
  const senderPhone = event?.senderPhone == null ? "" : normalizePhone(event.senderPhone);
  const accountHash = String(event?.recipientAccountHash ?? "").toLowerCase();
  const reference = String(event?.transactionReference ?? "").toUpperCase();
  const operationDate = String(event?.operationDate ?? "");
  const packageName = String(event?.packageName ?? "");
  const messageTime = String(event?.messageTime ?? "");
  const postedAt = String(event?.postedAt ?? "");

  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(String(deviceId ?? "")) ||
      !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(String(nonce ?? "")) ||
      !/^\d{13}$/.test(String(createdAt ?? "")) ||
      !/^[a-f0-9]{64}$/.test(eventId) ||
      sender !== "PAGOxMOVIL" || currency !== "CUP" || !amount ||
      (event?.senderPhone != null && !senderPhone) ||
      !/^[a-f0-9]{64}$/.test(accountHash) ||
      !/^[A-Z0-9]{8,32}$/.test(reference) ||
      !/^\d{4}-\d{2}-\d{2}$/.test(operationDate) ||
      !/^[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+$/.test(packageName) || packageName.length > 255 ||
      !/^\d{13}$/.test(messageTime) || !/^\d{13}$/.test(postedAt)) {
    return null;
  }

  const operation = new Date(operationDate + "T00:00:00.000Z");
  if (!Number.isFinite(operation.getTime()) || operation.toISOString().slice(0, 10) !== operationDate) {
    return null;
  }

  return [
    "TRANSFER_CUP_EVENT_V1",
    String(deviceId),
    String(nonce),
    String(createdAt),
    eventId,
    sender,
    amount,
    currency,
    senderPhone || "",
    accountHash,
    String(event?.recipientAccountLast4 ?? ""),
    reference,
    operationDate,
    packageName,
    messageTime,
    postedAt,
  ].join("\n");
}

export async function verifyTransferCupEventSignature({
  envelope,
  publicKeyBase64,
  subtle = globalThis.crypto?.subtle,
  nowMs = Date.now(),
  maxRequestAgeMs = 5 * 60 * 1000,
} = {}) {
  if (!subtle || !envelope || envelope.signatureAlgorithm !== "SHA256withRSA" ||
      typeof publicKeyBase64 !== "string" || publicKeyBase64.length > 4096 ||
      typeof envelope.signature !== "string" || envelope.signature.length > 2048) {
    return false;
  }

  const canonical = canonicalizeTransferCupEventRequest(envelope);
  if (!canonical || !Number.isFinite(nowMs) || !Number.isFinite(maxRequestAgeMs) || maxRequestAgeMs < 0) {
    return false;
  }
  const signedAt = Number(envelope.createdAt);
  if (!Number.isSafeInteger(signedAt) || Math.abs(nowMs - signedAt) > maxRequestAgeMs) return false;

  try {
    const decodeBase64 = (value) => {
      if (typeof atob === "function") {
        const binary = atob(value);
        return Uint8Array.from(binary, (character) => character.charCodeAt(0));
      }
      return new Uint8Array(Buffer.from(value, "base64"));
    };
    const keyBytes = decodeBase64(publicKeyBase64);
    const signatureBytes = decodeBase64(envelope.signature);
    if (keyBytes.length > 2048 || signatureBytes.length > 1024) return false;

    const event = envelope.event;
    const fingerprintBytes = new Uint8Array(await subtle.digest(
      "SHA-256",
      new TextEncoder().encode([
        event.packageName,
        String(event.recipientAccountHash).toLowerCase(),
        String(event.transactionReference).toUpperCase(),
      ].join("|")),
    ));
    const expectedEventId = Array.from(fingerprintBytes, (byte) =>
      byte.toString(16).padStart(2, "0")
    ).join("");
    if (expectedEventId !== String(event.eventId).toLowerCase()) return false;

    const publicKey = await subtle.importKey(
      "spki",
      keyBytes,
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["verify"],
    );
    return await subtle.verify(
      { name: "RSASSA-PKCS1-v1_5" },
      publicKey,
      signatureBytes,
      new TextEncoder().encode(canonical),
    );
  } catch {
    return false;
  }
}

/**
 * Mirrors the BANDEC server-side reconciliation rules for deterministic tests.
 * A PAGOxMOVIL notice is eligible only when its destination account matches both
 * the active checkout account hash and the administrator allowlist.
 */
export function findUniqueTransferCupOrderMatch({
  event,
  orders,
  currentRecipientAccountHash,
  allowlistedRecipientAccountHashes = [],
  windowMs = 60 * 60 * 1000,
} = {}) {
  if (!event || !Array.isArray(orders) || !Array.isArray(allowlistedRecipientAccountHashes)) {
    return { status: "invalid_input", order: null, candidates: [] };
  }

  const amount = normalizeAmount(event.amount);
  const eventTime = new Date(event.postedAt ?? event.posted_at ?? "").getTime();
  const rawEventPhone = event.senderPhone ?? event.sender_phone;
  const eventPhoneProvided = rawEventPhone != null && String(rawEventPhone).trim() !== "";
  const senderPhone = eventPhoneProvided ? normalizePhone(rawEventPhone) : null;
  const recipientHash = String(event.recipientAccountHash ?? event.recipient_account_hash ?? "").toLowerCase();
  const reference = String(event.transactionReference ?? event.transaction_reference ?? "")
    .trim().replace(/\s+/g, "").toUpperCase();

  if (event.sender !== "PAGOxMOVIL" || event.currency !== "CUP" ||
      !amount || !Number.isFinite(eventTime) ||
      (eventPhoneProvided && senderPhone === null) ||
      !/^[a-f0-9]{64}$/.test(recipientHash) ||
      !/^[A-Z0-9]{8,32}$/.test(reference)) {
    return { status: "invalid_event", order: null, candidates: [] };
  }

  const currentHash = String(currentRecipientAccountHash ?? "").toLowerCase();
  if (!/^[a-f0-9]{64}$/.test(currentHash) || recipientHash !== currentHash) {
    return { status: "manual_review_recipient_mismatch", order: null, candidates: [] };
  }

  const allowlisted = allowlistedRecipientAccountHashes
    .map((value) => String(value ?? "").toLowerCase());
  if (!allowlisted.includes(recipientHash)) {
    return { status: "manual_review_unknown_recipient", order: null, candidates: [] };
  }

  const sameReference = orders.filter((order) =>
    order?.payment_method === "Transferencia CUP" &&
    order?.payment_source === "direct" &&
    (order?.payment_submethod == null || order.payment_submethod === "transfermovil") &&
    String(order?.payment_reference ?? "").trim().replace(/\s+/g, "").toUpperCase() === reference
  );
  const previouslyConsumed = sameReference.filter((order) =>
    !["pending", "payment_review"].includes(String(order?.status || ""))
  );
  if (previouslyConsumed.length > 0) {
    return { status: "conflict", order: null, candidates: previouslyConsumed };
  }

  const candidates = sameReference
    .filter((order) => {
      const rawOrderPhone = order?.payment_sender_phone;
      const orderPhoneProvided = rawOrderPhone != null && String(rawOrderPhone).trim() !== "";
      const orderPhone = orderPhoneProvided ? normalizePhone(rawOrderPhone) : null;
      const orderAmount = normalizeAmount(order?.price);
      const orderTime = new Date(order?.created_at ?? "").getTime();
      const phoneMatches = senderPhone === null ||
        !orderPhoneProvided ||
        (orderPhone !== null && orderPhone === senderPhone);
      return phoneMatches &&
        orderAmount === amount &&
        order?.payment_reported_amount == null &&
        Number.isFinite(orderTime) &&
        Math.abs(orderTime - eventTime) <= windowMs &&
        ["pending", "payment_review"].includes(String(order?.status || ""));
    })
    .sort((a, b) => {
      const timeDifference = new Date(a?.created_at).getTime() - new Date(b?.created_at).getTime();
      if (timeDifference !== 0) return timeDifference;
      return String(a?.id || "").localeCompare(String(b?.id || ""));
    });

  if (candidates.length === 0) {
    return { status: "no_match", order: null, candidates: [] };
  }

  // A bank transaction reference must resolve to exactly one eligible order.
  // If multiple open orders reuse it, keep the event for manual review.
  if (candidates.length > 1) {
    return { status: "ambiguous", order: null, candidates };
  }

  const candidate = candidates[0];
  if (candidate.status === "pending" || !candidate.proof_path ||
      candidate.player_id_validated !== true || !candidate.player_id_validated_at) {
    return { status: "pending_order", order: null, candidates };
  }

  if (candidate.status !== "payment_review" ||
      candidate.payment_confirmation_source != null ||
      candidate.payment_confirmation_transfer_event_id != null ||
      candidate.payment_confirmation_event_id != null ||
      candidate.payment_confirmed_at != null ||
      candidate.payment_confirmed_by != null ||
      candidate.paid_at != null ||
      candidate.central_one_order_id != null ||
      candidate.central_one_submitted_at != null ||
      candidate.central_one_idempotency_key != null ||
      candidate.central_one_status !== "not_submitted") {
    return { status: "conflict", order: null, candidates };
  }

  return {
    status: "matched",
    order: candidate,
    candidates,
    creditVerified: true,
    recipientAccountHash: recipientHash,
    transactionReference: reference,
    senderPhoneChecked: senderPhone !== null && normalizePhone(candidate.payment_sender_phone) !== null,
    matchBasis: senderPhone === null || normalizePhone(candidate.payment_sender_phone) === null
      ? "recipient_amount_reference"
      : "recipient_amount_reference_sender",
  };
}
