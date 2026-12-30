import "jsr:@supabase/functions-js/edge-runtime.d.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") || "";
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") || "";
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const encoder = new TextEncoder();

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json; charset=utf-8",
};

function reply(status: number, payload: unknown) {
  return new Response(JSON.stringify(payload), { status, headers: corsHeaders });
}

function decodeBase64(value: string): Uint8Array<ArrayBuffer> {
  const binary = atob(value);
  const bytes = new Uint8Array(binary.length);
  for (let index = 0; index < binary.length; index++) {
    bytes[index] = binary.charCodeAt(index);
  }
  return bytes;
}

function toHex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

async function sha256Hex(value: string | Uint8Array): Promise<string> {
  // Copy into an owned ArrayBuffer so WebCrypto receives an unambiguous BufferSource.
  const bytes: Uint8Array<ArrayBuffer> = typeof value === "string"
    ? encoder.encode(value)
    : new Uint8Array(value);
  return toHex(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes)));
}

function normalizePairingCode(value: unknown): string | null {
  const normalized = String(value ?? "").replace(/[\s-]/g, "").toUpperCase();
  return /^[A-F0-9]{20}$/.test(normalized) ? normalized : null;
}

function normalizeAmount(value: unknown): string | null {
  const raw = String(value ?? "").trim().replace(",", ".");
  if (!/^\d+(?:\.\d{1,2})?$/.test(raw)) return null;
  const amount = Number(raw);
  if (!Number.isFinite(amount) || amount <= 0) return null;
  return amount.toFixed(2);
}

function normalizePhone(value: unknown): string | null {
  const digits = String(value ?? "").replace(/\D/g, "");
  const national = digits.startsWith("53") && digits.length === 10 ? digits.slice(2) : digits;
  return /^[56]\d{7}$/.test(national) ? national : null;
}

function isUuid(value: unknown): value is string {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(String(value ?? ""));
}

async function rpc(name: string, body: Record<string, unknown>) {
  if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) {
    throw Object.assign(new Error("La conexión interna no está configurada."), { status: 503 });
  }
  const response = await fetch(SUPABASE_URL + "/rest/v1/rpc/" + name, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
    },
    body: JSON.stringify(body),
    signal: AbortSignal.timeout(15000),
  });
  const raw = await response.text();
  let data: any = null;
  try { data = raw ? JSON.parse(raw) : null; } catch { data = null; }
  if (!response.ok) {
    const message = typeof data?.message === "string" ? data.message
      : typeof data?.details === "string" ? data.details
      : "Error interno HTTP " + response.status;
    throw Object.assign(new Error(message), { status: response.status >= 500 ? 503 : 400 });
  }
  return data;
}

async function readLinkedOrderCode(orderId: unknown): Promise<string | null> {
  const id = String(orderId ?? "");
  if (!isUuid(id) || !SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) return null;
  try {
    const response = await fetch(
      SUPABASE_URL + "/rest/v1/orders?id=eq." + encodeURIComponent(id) + "&select=order_code&limit=1",
      {
        headers: {
          apikey: SUPABASE_SERVICE_ROLE_KEY,
          Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
        },
        signal: AbortSignal.timeout(8000),
      },
    );
    if (!response.ok) return null;
    const rows = await response.json();
    const code = String(rows?.[0]?.order_code ?? "").trim();
    return code ? code.slice(0, 80) : null;
  } catch {
    // Reconciliation and payment confirmation must not be rolled back merely
    // because this optional display lookup is temporarily unavailable.
    return null;
  }
}

async function adminContext(req: Request) {
  const token = (req.headers.get("Authorization") || "").match(/^Bearer\s+(.+)$/i)?.[1];
  if (!token || !SUPABASE_ANON_KEY) {
    throw Object.assign(new Error("Debes iniciar sesión como administrador."), { status: 401 });
  }
  const userResponse = await fetch(SUPABASE_URL + "/auth/v1/user", {
    headers: { apikey: SUPABASE_ANON_KEY, Authorization: "Bearer " + token },
    signal: AbortSignal.timeout(10000),
  });
  if (!userResponse.ok) throw Object.assign(new Error("La sesión no es válida. Vuelve a entrar."), { status: 401 });
  const user = await userResponse.json();
  if (!user?.id || !isUuid(user.id)) throw Object.assign(new Error("La sesión no es válida."), { status: 401 });

  const profileResponse = await fetch(
    SUPABASE_URL + "/rest/v1/profiles?id=eq." + encodeURIComponent(user.id) + "&select=role&limit=1",
    {
      headers: { apikey: SUPABASE_ANON_KEY, Authorization: "Bearer " + token },
      signal: AbortSignal.timeout(10000),
    },
  );
  if (!profileResponse.ok) throw Object.assign(new Error("No se pudo comprobar el rol de administrador."), { status: 503 });
  const profiles = await profileResponse.json();
  if (profiles?.[0]?.role !== "admin") {
    throw Object.assign(new Error("Solo el administrador puede gestionar el lector ETECSA."), { status: 403 });
  }
  return { userId: user.id as string };
}

async function issuePairingCode(adminId: string) {
  const random = crypto.getRandomValues(new Uint8Array(10));
  const raw = toHex(random).toUpperCase();
  const code = raw.match(/.{1,4}/g)!.join("-");
  const codeHash = await sha256Hex(raw);
  const expiresAt = await rpc("ete_cubacel_issue_pairing_code", {
    p_code_hash: codeHash,
    p_admin_id: adminId,
  });
  return { code, expires_at: expiresAt };
}

async function verifyPublicKey(publicKeyBase64: string) {
  if (publicKeyBase64.length > 4096) throw new Error("La clave pública supera el tamaño permitido.");
  const der = decodeBase64(publicKeyBase64);
  if (der.length < 200 || der.length > 2048) throw new Error("La clave pública no tiene un tamaño válido.");
  const key = await crypto.subtle.importKey(
    "spki",
    der,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const keyInfo = key.algorithm as RsaHashedKeyAlgorithm;
  if (keyInfo.modulusLength !== 2048) throw new Error("El lector debe utilizar una clave RSA de 2048 bits.");
  return { fingerprint: await sha256Hex(der) };
}

async function pairDevice(body: any) {
  const deviceId = String(body?.device_id ?? "");
  const pairingCode = normalizePairingCode(body?.pairing_code);
  const publicKeyBase64 = String(body?.public_key_base64 ?? "");
  if (!isUuid(deviceId) || !pairingCode || !publicKeyBase64) {
    throw Object.assign(new Error("Faltan datos válidos para emparejar este teléfono."), { status: 400 });
  }

  const key = await verifyPublicKey(publicKeyBase64);
  const result = await rpc("ete_cubacel_pair_device", {
    p_code_hash: await sha256Hex(pairingCode),
    p_device_id: deviceId,
    p_public_key_b64: publicKeyBase64,
    p_fingerprint: key.fingerprint,
  });
  return { ...result, message: "Lector emparejado. La clave privada permanece en Android Keystore." };
}

async function verifyDeviceHeartbeat(envelope: any) {
  const deviceId = String(envelope?.deviceId ?? "");
  const nonce = String(envelope?.nonce ?? "");
  const createdAt = String(envelope?.createdAt ?? "");
  const signature = String(envelope?.signature ?? "");

  if (!isUuid(deviceId) || !isUuid(nonce) || !/^\d{13}$/.test(createdAt) ||
      envelope?.signatureAlgorithm !== "SHA256withRSA" ||
      !/^[A-Za-z0-9+/]+={0,2}$/.test(signature) || signature.length > 2048) {
    throw Object.assign(new Error("La comprobación firmada del lector contiene datos no válidos."), { status: 400 });
  }

  const requestTime = Number(createdAt);
  if (!Number.isSafeInteger(requestTime) || Math.abs(Date.now() - requestTime) > 5 * 60 * 1000) {
    throw Object.assign(new Error("La comprobación del lector caducó. Vuelve a sincronizar."), { status: 401 });
  }

  const device = await rpc("ete_cubacel_get_device_key", { p_device_id: deviceId });
  if (device?.found !== true || device?.status !== "active" || typeof device?.public_key_b64 !== "string") {
    throw Object.assign(new Error("El lector no está emparejado o fue revocado."), { status: 401 });
  }

  const publicKey = await crypto.subtle.importKey(
    "spki",
    decodeBase64(device.public_key_b64),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const canonical = [
    "ETE_CUBACEL_DEVICE_HEARTBEAT_V1",
    deviceId,
    nonce,
    createdAt,
  ].join("\n");
  let signatureBytes: Uint8Array<ArrayBuffer>;
  try { signatureBytes = decodeBase64(signature); }
  catch { throw Object.assign(new Error("La firma del lector no es válida."), { status: 400 }); }
  const valid = await crypto.subtle.verify(
    { name: "RSASSA-PKCS1-v1_5" },
    publicKey,
    signatureBytes,
    encoder.encode(canonical),
  );
  if (!valid) throw Object.assign(new Error("No se pudo verificar la identidad del lector."), { status: 401 });

  const result = await rpc("ete_cubacel_device_heartbeat", {
    p_device_id: deviceId,
    p_nonce: nonce,
    p_fingerprint: await sha256Hex(canonical),
    p_created_at: new Date(requestTime).toISOString(),
  });
  return {
    ...result,
    message: "Conexión del lector verificada por el servidor. No se ha enviado ni confirmado ningún pago.",
  };
}

async function verifyAndReadFinancialSummary(envelope: any) {
  const deviceId = String(envelope?.deviceId ?? "");
  const nonce = String(envelope?.nonce ?? "");
  const createdAt = String(envelope?.createdAt ?? "");
  const fromMs = String(envelope?.fromMs ?? "");
  const toMs = String(envelope?.toMs ?? "");
  const limit = Number(envelope?.limit ?? 100);
  const signature = String(envelope?.signature ?? "");

  if (!isUuid(deviceId) || !isUuid(nonce) || !/^\d{13}$/.test(createdAt) ||
      !/^\d{1,13}$/.test(fromMs) || !/^\d{13}$/.test(toMs) ||
      !Number.isSafeInteger(limit) || limit < 1 || limit > 200 ||
      envelope?.signatureAlgorithm !== "SHA256withRSA" ||
      !/^[A-Za-z0-9+/]+={0,2}$/.test(signature) || signature.length > 2048) {
    throw Object.assign(new Error("La consulta financiera firmada contiene datos no válidos."), { status: 400 });
  }

  const requestTime = Number(createdAt);
  const fromValue = Number(fromMs);
  const toValue = Number(toMs);
  if (!Number.isSafeInteger(requestTime) || Math.abs(Date.now() - requestTime) > 5 * 60 * 1000 ||
      !Number.isSafeInteger(fromValue) || fromValue < 0 ||
      !Number.isSafeInteger(toValue) || toValue <= fromValue ||
      toValue > Date.now() + 5 * 60 * 1000) {
    throw Object.assign(new Error("El período o la firma de la consulta financiera caducaron."), { status: 401 });
  }

  const device = await rpc("ete_cubacel_get_device_key", { p_device_id: deviceId });
  if (device?.found !== true || device?.status !== "active" || typeof device?.public_key_b64 !== "string") {
    throw Object.assign(new Error("El lector no está emparejado o fue revocado."), { status: 401 });
  }

  const publicKey = await crypto.subtle.importKey(
    "spki",
    decodeBase64(device.public_key_b64),
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const canonical = [
    "ETE_CUBACEL_FINANCIAL_SUMMARY_V1", deviceId, nonce, createdAt, fromMs, toMs, String(limit),
  ].join("\n");
  let signatureBytes: Uint8Array<ArrayBuffer>;
  try { signatureBytes = decodeBase64(signature); }
  catch { throw Object.assign(new Error("La firma de la consulta financiera no es válida."), { status: 400 }); }
  const valid = await crypto.subtle.verify(
    { name: "RSASSA-PKCS1-v1_5" }, publicKey, signatureBytes, encoder.encode(canonical),
  );
  if (!valid) {
    throw Object.assign(new Error("No se pudo verificar la identidad del lector para consultar sus ingresos."), { status: 401 });
  }

  // The signed heartbeat records the nonce and rechecks active device status.
  const heartbeat = await rpc("ete_cubacel_device_heartbeat", {
    p_device_id: deviceId,
    p_nonce: nonce,
    p_fingerprint: await sha256Hex(canonical),
    p_created_at: new Date(requestTime).toISOString(),
  });
  if (heartbeat?.active !== true) {
    throw Object.assign(new Error("El lector no tiene autorización activa para consultar el resumen."), { status: 401 });
  }

  const summary = await rpc("ete_cubacel_device_financial_summary", {
    p_device_id: deviceId, p_from_ms: fromValue, p_to_ms: toValue, p_limit: limit,
  });
  return {
    summary,
    message: "Resumen calculado en el servidor. Solo se muestran datos pertenecientes a este lector; los avisos sin pedido vinculado no se clasifican como ventas externas.",
  };
}

async function verifyAndStoreTransferEvent(envelope: any) {
  const deviceId = String(envelope?.deviceId ?? "");
  const nonce = String(envelope?.nonce ?? "");
  const createdAt = String(envelope?.createdAt ?? "");
  const event = envelope?.event ?? {};
  const eventId = String(event?.eventId ?? "").toLowerCase();
  const sender = String(event?.sender ?? "");
  const amount = normalizeAmount(event?.amount);
  const currency = String(event?.currency ?? "");
  const senderPhoneRaw = event?.senderPhone == null ? "" : String(event.senderPhone);
  const senderPhone = senderPhoneRaw ? normalizePhone(senderPhoneRaw) : null;
  const accountHash = String(event?.recipientAccountHash ?? "").toLowerCase();
  const accountLast4 = String(event?.recipientAccountLast4 ?? "");
  const reference = String(event?.transactionReference ?? "").toUpperCase();
  const operationDate = String(event?.operationDate ?? "");
  const packageName = String(event?.packageName ?? "");
  const messageTime = String(event?.messageTime ?? "");
  const postedAt = String(event?.postedAt ?? "");
  const signatureVersion = Number(envelope?.signatureVersion ?? 1);
  const messageTimeSource = signatureVersion === 2
    ? String(event?.messageTimeSource ?? "")
    : "legacy_unknown";
  const signature = String(envelope?.signature ?? "");

  if (!isUuid(deviceId) || !isUuid(nonce) || !/^\d{13}$/.test(createdAt) ||
      !/^[a-f0-9]{64}$/.test(eventId) || event?.eventType !== "transfer_cup" ||
      sender !== "PAGOxMOVIL" || !amount || currency !== "CUP" ||
      (senderPhoneRaw && !senderPhone) ||
      !/^[a-f0-9]{64}$/.test(accountHash) || !/^\d{4}$/.test(accountLast4) ||
      !/^[A-Z0-9]{8,32}$/.test(reference) ||
      !/^\d{4}-\d{2}-\d{2}$/.test(operationDate) ||
      !/^[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+$/.test(packageName) || packageName.length > 255 ||
      !/^\d{13}$/.test(messageTime) || !/^\d{13}$/.test(postedAt) ||
      ![1, 2].includes(signatureVersion) ||
      (signatureVersion === 2 && !["messaging_style_arrival","notification_when","notification_posted"].includes(messageTimeSource)) ||
      envelope?.signatureAlgorithm !== "SHA256withRSA" ||
      !/^[A-Za-z0-9+/]+={0,2}$/.test(signature) || signature.length > 2048) {
    throw Object.assign(new Error("El aviso PAGOxMOVIL firmado contiene datos incompletos o no válidos."), { status: 400 });
  }

  const date = new Date(operationDate + "T00:00:00.000Z");
  if (!Number.isFinite(date.getTime()) || date.toISOString().slice(0, 10) !== operationDate) {
    throw Object.assign(new Error("La fecha de la transferencia no es válida."), { status: 400 });
  }

  const requestTime = Number(createdAt);
  if (!Number.isSafeInteger(requestTime) || Math.abs(Date.now() - requestTime) > 5 * 60 * 1000) {
    throw Object.assign(new Error("La firma caducó. La app debe volver a firmar el aviso antes de sincronizarlo."), { status: 401 });
  }

  // Accept the previous installed reader during rollout, but always persist the
  // server-derived operation fingerprint. New readers use this full identity locally.
  const legacyFingerprint = await sha256Hex([packageName, accountHash, reference].join("|"));
  const v1Fingerprint = await sha256Hex([
    packageName, accountHash, operationDate, reference, amount, senderPhone || "", String(Number(messageTime)),
  ].join("|"));
  const v2Fingerprint = await sha256Hex([
    packageName, accountHash, operationDate, reference, amount, senderPhone || "",
    String(Number(messageTime)), messageTimeSource,
  ].join("|"));
  const recomputedFingerprint = signatureVersion === 2 ? v2Fingerprint : v1Fingerprint;
  if (eventId !== recomputedFingerprint && !(signatureVersion === 1 && eventId === legacyFingerprint)) {
    throw Object.assign(new Error("La huella no coincide con los datos completos del aviso bancario."), { status: 400 });
  }

  const device = await rpc("ete_cubacel_get_device_key", { p_device_id: deviceId });
  if (device?.found !== true || device?.status !== "active" || typeof device?.public_key_b64 !== "string") {
    throw Object.assign(new Error("El lector no está emparejado o fue revocado."), { status: 401 });
  }

  const publicKeyBytes = decodeBase64(device.public_key_b64);
  const publicKey = await crypto.subtle.importKey(
    "spki",
    publicKeyBytes,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const canonical = signatureVersion === 2
    ? [
        "TRANSFER_CUP_EVENT_V2",
        deviceId, nonce, createdAt, eventId, sender, amount, currency,
        senderPhone || "", accountHash, accountLast4, reference, operationDate,
        packageName, messageTimeSource, messageTime, postedAt,
      ].join("\n")
    : [
        "TRANSFER_CUP_EVENT_V1",
        deviceId, nonce, createdAt, eventId, sender, amount, currency,
        senderPhone || "", accountHash, accountLast4, reference, operationDate,
        packageName, messageTime, postedAt,
      ].join("\n");

  const signatureBytes = decodeBase64(signature);
  const valid = await crypto.subtle.verify(
    { name: "RSASSA-PKCS1-v1_5" },
    publicKey,
    signatureBytes,
    encoder.encode(canonical),
  );
  if (!valid) throw Object.assign(new Error("No se pudo verificar la firma del aviso PAGOxMOVIL."), { status: 401 });

  const result = await rpc("transfer_cup_ingest_event", {
    p_device_id: deviceId,
    p_nonce: nonce,
    p_fingerprint: recomputedFingerprint,
    p_amount: amount,
    p_currency: currency,
    p_sender_phone: senderPhone,
    p_recipient_account_hash: accountHash,
    p_recipient_account_last4: accountLast4,
    p_transaction_reference: reference,
    p_operation_date: operationDate,
    p_package_name: packageName,
    p_message_time_ms: Number(messageTime),
    ...(signatureVersion === 2 ? { p_message_time_source: messageTimeSource } : {}),
    p_posted_at: new Date(Number(postedAt)).toISOString(),
  });

  const linkedOrderCode = await readLinkedOrderCode(result?.order_id);
  return {
    ...result,
    ...(linkedOrderCode ? { order_code: linkedOrderCode } : {}),
    message: result?.status === "matched" && result?.credit_verified === true
      ? "Transferencia CUP por Transfermóvil confirmada: el aviso PAGOxMOVIL coincide exactamente con la tarjeta receptora, el importe, el número de operación y el móvil remitente que el cliente escribió. El pedido pasó a la cola protegida de recarga."
      : result?.status === "manual_review_missing_sender_phone"
      ? "Aviso PAGOxMOVIL recibido sin móvil remitente. Como el checkout exige ese dato, no se acreditó el pedido ni se enviará una recarga automática. El evento quedó guardado para revisión manual y se avisó al administrador."
      : result?.reason === "payer_sender_phone_mismatch"
      ? "El aviso PAGOxMOVIL no coincide con el móvil remitente escrito en el pedido. No se acreditó ni se enviará una recarga. El caso quedó señalado para revisión manual y se avisó al administrador."
      : result?.status === "manual_review_recipient_mismatch"
      ? "La tarjeta destinataria del aviso no coincide con la tarjeta BANDEC configurada actualmente en la web. No se acreditó ningún pedido ni se enviará una recarga."
      : result?.status === "manual_review_unknown_recipient"
      ? "La tarjeta destinataria no está registrada como receptora BANDEC autorizada. No se acreditó ningún pedido."
      : result?.status === "awaiting_credit_verification"
      ? "Aviso anterior pendiente de conciliación. No se enviará ninguna recarga hasta comprobar los datos."
      : result?.status === "ambiguous"
      ? "Hay varios pedidos compatibles con el aviso. No se acreditó ninguno y no se enviará una recarga."
      : result?.status === "pending"
      ? "Aviso PAGOxMOVIL recibido y guardado. Solo se confirmará cuando coincidan exactamente la tarjeta receptora, el importe, el número de operación y el móvil remitente que el cliente indicó en el checkout."
      : "Aviso Transfermóvil recibido y guardado. Todavía no se ha confirmado ningún pedido."

  };
}

async function addTransferRecipientAccount(body: any, adminId: string) {
  const rawAccount = String(body?.account_number ?? "").replace(/\D/g, "");
  const label = String(body?.label ?? "").trim();
  if (!/^\d{12,20}$/.test(rawAccount) || !label || label.length > 80) {
    throw Object.assign(new Error("Indica una cuenta receptora válida y un nombre interno."), { status: 400 });
  }
  const accountHash = await sha256Hex(rawAccount);
  const result = await rpc("transfer_cup_add_recipient_account", {
    p_account_hash: accountHash,
    p_last_four: rawAccount.slice(-4),
    p_label: label,
    p_admin_id: adminId,
  });
  return {
    account_hash: result?.account_hash,
    last_four: result?.last_four,
    bank_code: result?.bank_code,
    label: result?.label,
    status: result?.status,
    message: "Tarjeta BANDEC registrada. El número completo no se guarda; solo se conserva su hash y los últimos cuatro dígitos.",
  };
}

async function verifyAndStoreEnzonaEvent(envelope: any) {
  const deviceId = String(envelope?.deviceId ?? "");
  const nonce = String(envelope?.nonce ?? "");
  const createdAt = String(envelope?.createdAt ?? "");
  const event = envelope?.event ?? {};
  const eventId = String(event?.eventId ?? "").toLowerCase();
  const sender = String(event?.sender ?? "");
  const amount = normalizeAmount(event?.amount);
  const currency = String(event?.currency ?? "");
  const reference = String(event?.transactionReference ?? "").toUpperCase();
  const packageName = String(event?.packageName ?? "");
  const messageTime = String(event?.messageTime ?? "");
  const postedAt = String(event?.postedAt ?? "");
  const signature = String(envelope?.signature ?? "");

  if (!isUuid(deviceId) || !isUuid(nonce) || !/^\d{13}$/.test(createdAt) ||
      !/^[a-f0-9]{64}$/.test(eventId) || event?.eventType !== "enzona_cup" ||
      sender !== "EnZona" || !amount || currency !== "CUP" ||
      !/^[A-Z0-9]{8,32}$/.test(reference) ||
      !/^[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+$/.test(packageName) || packageName.length > 255 ||
      !/^\d{13}$/.test(messageTime) || !/^\d{13}$/.test(postedAt) ||
      envelope?.signatureAlgorithm !== "SHA256withRSA" ||
      !/^[A-Za-z0-9+/]+={0,2}$/.test(signature) || signature.length > 2048) {
    throw Object.assign(new Error("El aviso EnZona firmado contiene datos incompletos o no válidos."), { status: 400 });
  }

  const requestTime = Number(createdAt);
  if (!Number.isSafeInteger(requestTime) || Math.abs(Date.now() - requestTime) > 5 * 60 * 1000) {
    throw Object.assign(new Error("La firma del aviso EnZona caducó. La app debe volver a firmarlo antes de sincronizarlo."), { status: 401 });
  }

  const recomputedFingerprint = await sha256Hex([packageName, reference].join("|"));
  if (recomputedFingerprint !== eventId) {
    throw Object.assign(new Error("La huella del aviso no coincide con la referencia EnZona."), { status: 400 });
  }

  const date = new Date(Number(postedAt));
  if (!Number.isFinite(date.getTime())) {
    throw Object.assign(new Error("La hora del aviso EnZona no es válida."), { status: 400 });
  }

  const device = await rpc("ete_cubacel_get_device_key", { p_device_id: deviceId });
  if (device?.found !== true || device?.status !== "active" || typeof device?.public_key_b64 !== "string") {
    throw Object.assign(new Error("El lector no está emparejado o fue revocado."), { status: 401 });
  }

  const publicKeyBytes = decodeBase64(device.public_key_b64);
  const publicKey = await crypto.subtle.importKey(
    "spki",
    publicKeyBytes,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const canonical = [
    "ENZONA_CUP_EVENT_V1",
    deviceId,
    nonce,
    createdAt,
    eventId,
    sender,
    amount,
    currency,
    reference,
    packageName,
    messageTime,
    postedAt,
  ].join("\n");

  const signatureBytes = decodeBase64(signature);
  const valid = await crypto.subtle.verify(
    { name: "RSASSA-PKCS1-v1_5" },
    publicKey,
    signatureBytes,
    encoder.encode(canonical),
  );
  if (!valid) throw Object.assign(new Error("No se pudo verificar la firma del aviso EnZona."), { status: 401 });

  const result = await rpc("enzona_cup_ingest_event", {
    p_device_id: deviceId,
    p_nonce: nonce,
    p_fingerprint: eventId,
    p_source_sender: sender,
    p_amount: amount,
    p_currency: currency,
    p_transaction_reference: reference,
    p_package_name: packageName,
    p_message_time_ms: Number(messageTime),
    p_posted_at: date.toISOString(),
  });

  return {
    ...result,
    message: result?.status === "matched" && result?.credit_verified === true
      ? "Pago EnZona confirmado por importe y número de operación. El pedido pasó a la cola protegida de recarga."
      : result?.status === "ambiguous"
      ? "El número de operación coincide con varios pedidos. No se autorizó ninguna recarga y el caso requiere revisión."
      : result?.status === "conflict"
      ? "El aviso EnZona no coincide de forma segura con el pedido o se reutilizó la referencia. No se autorizó ninguna recarga."
      : result?.reason === "awaiting_independent_bank_credit_confirmation"
      ? "Aviso EnZona recibido y guardado para revisión. El SMS no identifica la cuenta bancaria destinataria; hace falta comprobar el abono por una vía independiente. No se confirmó el pago ni se enviará ninguna recarga."
      : "Aviso EnZona recibido y guardado. No se confirmó el pago ni se enviará ninguna recarga hasta comprobar el abono a la cuenta de la tienda.",
  };
}

async function verifyAndStoreEvent(envelope: any) {
  const deviceId = String(envelope?.deviceId ?? "");
  const nonce = String(envelope?.nonce ?? "");
  const createdAt = String(envelope?.createdAt ?? "");
  const event = envelope?.event ?? {};
  const eventId = String(event?.eventId ?? "").toLowerCase();
  const sender = String(event?.sender ?? "");
  const amount = normalizeAmount(event?.amount);
  const currency = String(event?.currency ?? "");
  const senderPhone = normalizePhone(event?.senderPhone);
  const packageName = String(event?.packageName ?? "");
  const messageTime = String(event?.messageTime ?? "");
  const postedAt = String(event?.postedAt ?? "");
  const signatureVersion = Number(envelope?.signatureVersion ?? 1);
  const messageTimeSource = signatureVersion === 2
    ? String(event?.messageTimeSource ?? "")
    : "legacy_unknown";
  const signature = String(envelope?.signature ?? "");

  if (!isUuid(deviceId) || !isUuid(nonce) || !/^\d{13}$/.test(createdAt) ||
      !/^[a-f0-9]{64}$/.test(eventId) || sender !== "ETECSA" || !amount ||
      currency !== "CUP" || !senderPhone ||
      !/^[A-Za-z0-9_]+(?:\.[A-Za-z0-9_]+)+$/.test(packageName) || packageName.length > 255 ||
      !/^\d{13}$/.test(messageTime) || !/^\d{13}$/.test(postedAt) ||
      ![1, 2].includes(signatureVersion) ||
      (signatureVersion === 2 && !["messaging_style_arrival","notification_when","notification_posted"].includes(messageTimeSource)) ||
      envelope?.signatureAlgorithm !== "SHA256withRSA" ||
      !/^[A-Za-z0-9+/]+={0,2}$/.test(signature) || signature.length > 2048) {
    throw Object.assign(new Error("El evento firmado contiene datos incompletos o no válidos."), { status: 400 });
  }

  const requestTime = Number(createdAt);
  if (!Number.isSafeInteger(requestTime) || Math.abs(Date.now() - requestTime) > 5 * 60 * 1000) {
    throw Object.assign(new Error("La firma caducó. La app debe volver a firmar el evento antes de sincronizarlo."), { status: 401 });
  }

  const recomputedFingerprint = signatureVersion === 2
    ? await sha256Hex([packageName, amount, senderPhone, messageTime, messageTimeSource].join("|"))
    : await sha256Hex([packageName, amount, senderPhone, messageTime].join("|"));
  if (recomputedFingerprint !== eventId) {
    throw Object.assign(new Error("La huella del mensaje no coincide con los campos firmados."), { status: 400 });
  }

  const device = await rpc("ete_cubacel_get_device_key", { p_device_id: deviceId });
  if (device?.found !== true || device?.status !== "active" || typeof device?.public_key_b64 !== "string") {
    throw Object.assign(new Error("El lector no está emparejado o fue revocado."), { status: 401 });
  }

  const publicKeyBytes = decodeBase64(device.public_key_b64);
  const publicKey = await crypto.subtle.importKey(
    "spki",
    publicKeyBytes,
    { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const canonical = signatureVersion === 2
    ? [
        "ETE_CUBACEL_EVENT_V2",
        deviceId,
        nonce,
        createdAt,
        eventId,
        sender,
        amount,
        currency,
        senderPhone,
        packageName,
        messageTimeSource,
        messageTime,
        postedAt,
      ].join("\n")
    : [
        "ETE_CUBACEL_EVENT_V1",
        deviceId,
        nonce,
        createdAt,
        eventId,
        sender,
        amount,
        currency,
        senderPhone,
        packageName,
        messageTime,
        postedAt,
      ].join("\n");
  let signatureBytes: Uint8Array<ArrayBuffer>;
  try { signatureBytes = decodeBase64(signature); }
  catch { throw Object.assign(new Error("La firma del evento no es válida."), { status: 400 }); }
  const valid = await crypto.subtle.verify(
    { name: "RSASSA-PKCS1-v1_5" },
    publicKey,
    signatureBytes,
    encoder.encode(canonical),
  );
  if (!valid) throw Object.assign(new Error("No se pudo verificar la firma del lector."), { status: 401 });

  const result = await rpc("ete_cubacel_ingest_event", {
    p_device_id: deviceId,
    p_nonce: nonce,
    p_fingerprint: recomputedFingerprint,
    p_sender: sender,
    p_amount: amount,
    p_currency: currency,
    p_sender_phone: senderPhone,
    p_package_name: packageName,
    p_message_time_ms: Number(messageTime),
    ...(signatureVersion === 2 ? { p_message_time_source: messageTimeSource } : {}),
    p_posted_at: new Date(Number(postedAt)).toISOString(),
  });
  const linkedOrderCode = await readLinkedOrderCode(result?.order_id);
  return {
    ...result,
    ...(linkedOrderCode ? { order_code: linkedOrderCode } : {}),
    message: result?.status === "matched"
      ? "Pago conciliado de forma única. El servidor lo dejó listo para el despacho protegido."
      : result?.status === "manual_review_untrusted_message_timestamp"
      ? "Aviso recibido y conservado, pero la hora original del mensaje no es fiable. No se acreditó ningún pedido ni se envió una recarga; requiere revisión manual."
      : result?.status === "manual_review_possible_delayed_delivery"
      ? "El aviso podría corresponder a un pedido anterior con el mismo móvil e importe. Se conservó para revisión manual y no se acreditó ninguna recarga."
      : result?.status === "ambiguous"
      ? "Hay más de un pedido que coincide. El pago quedó en revisión y no se realizará ninguna recarga automática."
      : "Evento recibido de forma segura. El servidor lo conservará y volverá a conciliarlo cuando exista un pedido compatible.",
  };
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return reply(405, { error: "method_not_allowed" });
  if (!SUPABASE_URL || !SUPABASE_ANON_KEY || !SUPABASE_SERVICE_ROLE_KEY) {
    return reply(503, { error: "backend_not_configured", message: "El backend de pagos móviles no está configurado." });
  }

  try {
    const raw = await req.text();
    if (raw.length > 16384) return reply(413, { error: "payload_too_large" });
    const body = JSON.parse(raw || "{}");
    switch (body?.action) {
      case "create_pairing_code": {
        const admin = await adminContext(req);
        return reply(200, { ok: true, ...(await issuePairingCode(admin.userId)) });
      }
      case "pair_device":
        return reply(200, { ok: true, ...(await pairDevice(body)) });
      case "device_heartbeat":
        return reply(200, { ok: true, ...(await verifyDeviceHeartbeat(body?.envelope)) });
      case "device_financial_summary":
        return reply(200, { ok: true, ...(await verifyAndReadFinancialSummary(body?.envelope)) });
      case "sync_event":
        return reply(200, { ok: true, ...(await verifyAndStoreEvent(body?.envelope)) });
      case "sync_transfer_event":
        return reply(200, { ok: true, ...(await verifyAndStoreTransferEvent(body?.envelope)) });
      case "sync_enzona_event":
        return reply(200, { ok: true, ...(await verifyAndStoreEnzonaEvent(body?.envelope)) });
      case "add_transfer_account": {
        const admin = await adminContext(req);
        return reply(200, { ok: true, ...(await addTransferRecipientAccount(body, admin.userId)) });
      }
      case "list_transfer_accounts": {
        const admin = await adminContext(req);
        const accounts = await rpc("transfer_cup_list_recipient_accounts", { p_admin_id: admin.userId });
        return reply(200, { ok: true, accounts: Array.isArray(accounts) ? accounts : [] });
      }
      case "revoke_transfer_account": {
        const admin = await adminContext(req);
        const accountHash = String(body?.account_hash ?? "").toLowerCase();
        if (!/^[a-f0-9]{64}$/.test(accountHash)) return reply(400, { error: "invalid_account_hash" });
        const revoked = await rpc("transfer_cup_revoke_recipient_account", {
          p_account_hash: accountHash,
          p_admin_id: admin.userId,
        });
        return reply(200, { ok: true, revoked });
      }
      case "list_payment_events": {
        const admin = await adminContext(req);
        const [eteEvents, transferEvents] = await Promise.all([
          rpc("ete_cubacel_list_events", { p_admin_id: admin.userId }),
          rpc("transfer_cup_list_events", { p_admin_id: admin.userId }),
        ]);
        const safeTransferEvents = Array.isArray(transferEvents) ? transferEvents.slice(0, 100).map((event: any) => ({
          event_id: event?.event_id ?? null,
          amount: event?.amount ?? null,
          currency: event?.currency ?? null,
          sender_last4: String(event?.sender_phone ?? "").replace(/\D/g, "").slice(-4),
          recipient_last_four: event?.recipient_last_four ?? null,
          recipient_bank: event?.recipient_bank ?? null,
          transaction_reference: event?.transaction_reference ?? null,
          operation_date: event?.operation_date ?? null,
          posted_at: event?.posted_at ?? null,
          status: event?.status ?? null,
          match_reason: event?.match_reason ?? null,
          candidate_order_id: event?.candidate_order_id ?? null,
          credit_verified: event?.credit_verified === true,
        })) : [];
        return reply(200, {
          ok: true,
          ete_events: Array.isArray(eteEvents) ? eteEvents.slice(0, 100) : [],
          transfer_events: safeTransferEvents,
        });
      }
      case "list_transfer_events": {
        const admin = await adminContext(req);
        const events = await rpc("transfer_cup_list_events", { p_admin_id: admin.userId });
        return reply(200, { ok: true, events: Array.isArray(events) ? events : [] });
      }
      case "list_devices": {
        const admin = await adminContext(req);
        const devices = await rpc("ete_cubacel_list_devices", { p_admin_id: admin.userId });
        return reply(200, { ok: true, devices: Array.isArray(devices) ? devices : [] });
      }
      case "revoke_device": {
        const admin = await adminContext(req);
        const deviceId = String(body?.device_id ?? "");
        if (!isUuid(deviceId)) return reply(400, { error: "invalid_device_id" });
        const revoked = await rpc("ete_cubacel_revoke_device", {
          p_device_id: deviceId,
          p_admin_id: admin.userId,
        });
        return reply(200, { ok: true, revoked });
      }
      default:
        return reply(400, {
          error: "unsupported_action",
          allowed_actions: ["create_pairing_code", "pair_device", "device_heartbeat", "device_financial_summary", "sync_event", "sync_transfer_event", "sync_enzona_event", "list_devices", "revoke_device", "add_transfer_account", "list_transfer_accounts", "revoke_transfer_account", "list_transfer_events", "list_payment_events"],
        });
    }
  } catch (error) {
    const status = Number((error as any)?.status) || 400;
    return reply(status, {
      error: "ete_cubacel_api_failed",
      message: error instanceof Error ? error.message : "No se pudo procesar el aviso de pago.",
    });
  }
});
