import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { resolveCentralOneBase } from "../_shared/central-one-endpoint.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") || "";
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") || "";
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const CENTRAL_ONE_API_KEY = Deno.env.get("CENTRAL_ONE_API_KEY") || "";
const CENTRAL_ONE_BASE = resolveCentralOneBase(
  SUPABASE_URL,
  Deno.env.get("CENTRAL_ONE_BASE_URL"),
);

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info, x-sync-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json; charset=utf-8",
};
function reply(status: number, payload: unknown) {
  return new Response(JSON.stringify(payload), { status, headers: corsHeaders });
}
function providerTargetConfig(fields: unknown, schema: unknown): {ok:boolean;playerKey:string|null;zoneKey:string|null} {
  if (!Array.isArray(fields) || !Array.isArray(schema)) return {ok:false,playerKey:null,zoneKey:null};
  if (fields.length === 1 && ["player_id","game_user_id"].includes(String(fields[0])) &&
      (schema.length === 0 || (schema.length === 1 && schema[0]?.key === fields[0] && schema[0]?.type === "text"))) {
    return {ok:true,playerKey:String(fields[0]),zoneKey:null};
  }
  if (fields.length !== 2 || schema.length !== 2) return {ok:false,playerKey:null,zoneKey:null};
  let playerKey: string | null = null;
  let zoneKey: string | null = null;
  for (const rawKey of fields) {
    if (typeof rawKey !== "string" || !/^[A-Za-z][A-Za-z0-9_]{0,39}$/.test(rawKey)) {
      return {ok:false,playerKey:null,zoneKey:null};
    }
    const descriptor = schema.find((item: any) => item && item.key === rawKey);
    if (!descriptor || String(descriptor.type || "text").toLowerCase() !== "text") {
      return {ok:false,playerKey:null,zoneKey:null};
    }
    const semantic = (rawKey + " " + String(descriptor.label || "")).toLowerCase();
    if (/zone|server/.test(semantic)) zoneKey = rawKey;
    else if (/player|user|account|game.?id|uid/.test(semantic)) playerKey = rawKey;
    else return {ok:false,playerKey:null,zoneKey:null};
  }
  return playerKey && zoneKey && playerKey !== zoneKey
    ? {ok:true,playerKey,zoneKey}
    : {ok:false,playerKey:null,zoneKey:null};
}

function safeProviderSnapshot(order: any) {
  const items = Array.isArray(order?.items) ? order.items.map((item: any) => ({
    status: typeof item?.status === "string" ? item.status : null,
    delivered_count: Number.isInteger(item?.delivered_count) ? item.delivered_count : null,
    failure: item?.failure && typeof item.failure === "object" ? {
      code: typeof item.failure.code === "string" ? item.failure.code : null,
      message_es: typeof item.failure.message_es === "string" ? item.failure.message_es.slice(0, 400) : null,
      action: typeof item.failure.action === "string" ? item.failure.action : null,
    } : null,
    refund: item?.refund && typeof item.refund === "object" ? {
      refunded: item.refund.refunded === true,
      refunded_at: typeof item.refund.refunded_at === "string" ? item.refund.refunded_at : null,
    } : null,
  })) : [];
  return {
    status: typeof order?.status === "string" ? order.status : "unknown",
    reference_code: typeof order?.reference_code === "string" ? order.reference_code : null,
    updated_at: typeof order?.updated_at === "string" ? order.updated_at : null,
    refund: order?.refund && typeof order.refund === "object" ? {
      refunded: order.refund.refunded === true,
      refunded_at: typeof order.refund.refunded_at === "string" ? order.refund.refunded_at : null,
    } : null,
    failure: order?.failure && typeof order.failure === "object" ? {
      code: typeof order.failure.code === "string" ? order.failure.code : null,
      message_es: typeof order.failure.message_es === "string" ? order.failure.message_es.slice(0, 400) : null,
      action: typeof order.failure.action === "string" ? order.failure.action : null,
    } : null,
    items,
  };
}
function providerError(data: any) {
  const e = data?.error && typeof data.error === "object" ? data.error : data;
  return {
    code: typeof e?.code === "string" ? e.code.slice(0, 100) : "provider_error",
    message: typeof e?.message_es === "string" ? e.message_es.slice(0, 500)
      : typeof e?.message === "string" ? e.message.slice(0, 500)
      : "Central One no pudo aceptar la solicitud.",
    request_id: typeof e?.request_id === "string" ? e.request_id.slice(0, 150) : null,
  };
}

function parseBalanceAmount(candidate: any): number | null {
  if (candidate === null || candidate === undefined || typeof candidate === "boolean") return null;
  let value = candidate;
  if (value && typeof value === "object" && !Array.isArray(value)) {
    for (const key of ["amount", "value", "available_amount", "availableAmount", "balance_amount"]) {
      if (value[key] !== undefined && value[key] !== null) { value = value[key]; break; }
    }
  }
  if (typeof value === "string") {
    value = value.trim().replace(/,/g, "").replace(/[^0-9.-]/g, "");
    if (!value) return null;
  }
  const amount = typeof value === "number" ? value : Number(value);
  return Number.isFinite(amount) && amount >= 0 ? amount : null;
}

function extractProviderAvailableBalance(payload: any): {available:number;currency:string} | null {
  const balanceKeys = new Set([
    "available", "available_balance", "availableBalance", "available_balance_usdt",
    "available_usdt", "balance_available", "balanceAvailable", "spendable",
    "spendable_balance", "available_amount", "availableAmount", "available_funds",
    "funds_available"
  ]);
  const root = payload && typeof payload === "object" ? payload : {};
  const seen = new Set<any>();
  function visit(node: any, depth: number, inheritedCurrency: string): {available:number;currency:string} | null {
    if (!node || typeof node !== "object" || depth > 5 || seen.has(node)) return null;
    seen.add(node);
    const localCurrency = String(
      node.currency || node.balance_currency || node.asset || node.unit || inheritedCurrency || "USDT"
    ).trim().toUpperCase();
    for (const [key, value] of Object.entries(node)) {
      if (balanceKeys.has(key)) {
        const amount = parseBalanceAmount(value);
        if (amount !== null) {
          const candidateCurrency = value && typeof value === "object"
            ? String((value as any).currency || (value as any).asset || (value as any).unit || localCurrency).toUpperCase()
            : localCurrency;
          return { available: amount, currency: candidateCurrency || "USDT" };
        }
      }
    }
    for (const value of Object.values(node)) {
      if (value && typeof value === "object") {
        const found = visit(value, depth + 1, localCurrency);
        if (found) return found;
      }
    }
    return null;
  }
  return visit(root, 0, String(root.currency || root.balance_currency || "USDT"));
}

async function checkProviderAvailableBalance(requiredAmount: number) {
  let upstream: Response;
  try {
    upstream = await fetch(CENTRAL_ONE_BASE + "/balance", {
      headers: { Authorization: "Bearer " + CENTRAL_ONE_API_KEY },
      signal: AbortSignal.timeout(15000),
    });
  } catch {
    return {
      ok:false, code:"provider_balance_unavailable",
      message:"No pudimos consultar el saldo disponible de Central One. Por seguridad, el pedido no se enviará hasta poder verificarlo."
    };
  }
  const raw = await upstream.text();
  let data: any = null;
  try { data = raw ? JSON.parse(raw) : null; } catch { data = null; }
  if (!upstream.ok) {
    const err = providerError(data);
    if (upstream.status === 401 || upstream.status === 403) {
      return {
        ok:false, code:"provider_balance_scope_missing",
        message:"Central One no permitió consultar el saldo. Comprueba que la llave API tenga el permiso balance:read. No se ha enviado el pedido."
      };
    }
    return {
      ok:false, code:"provider_balance_unavailable",
      message:"No pudimos comprobar el saldo de Central One: " + err.message + " No se ha enviado el pedido."
    };
  }
  const balance = extractProviderAvailableBalance(data);
  if (!balance) {
    return {
      ok:false, code:"provider_balance_unreadable",
      message:"Central One respondió al consultar el saldo, pero no pudimos identificar el campo de saldo disponible. El pedido quedó bloqueado para evitar un envío sin fondos."
    };
  }
  if (!["USDT","USD"].includes(balance.currency)) {
    return {
      ok:false, code:"provider_balance_currency_unsupported",
      message:"Central One devolvió el saldo en una moneda no reconocida (" + balance.currency + "). No se enviará el pedido hasta verificar la equivalencia."
    };
  }
  const roundedAvailable = Number(balance.available.toFixed(6));
  const roundedRequired = Number(requiredAmount.toFixed(6));
  if (roundedAvailable + 0.000001 < roundedRequired) {
    return {
      ok:false, code:"central_one_insufficient_balance",
      available:roundedAvailable, required:roundedRequired, currency:balance.currency,
      message:"Saldo insuficiente en Central One: disponible " + roundedAvailable.toFixed(4) + " " +
        balance.currency + " y este pedido necesita " + roundedRequired.toFixed(4) + " " +
        balance.currency + ". No se envió la orden ni se descontó saldo por este intento. Recarga el saldo del proveedor y reintenta el mismo pedido."
    };
  }
  return {ok:true,available:roundedAvailable,required:roundedRequired,currency:balance.currency};
}

function providerRefundInfo(order: any) {
  const topRefund = order?.refund && typeof order.refund === "object" ? order.refund : null;
  const items = Array.isArray(order?.items) ? order.items : [];
  const itemRefunds = items.map((item: any) => item?.refund).filter((refund: any) => refund && typeof refund === "object");
  const allItemsRefunded = items.length > 0 && itemRefunds.length === items.length &&
    itemRefunds.every((refund: any) => refund.refunded === true);
  const refunded = topRefund?.refunded === true || allItemsRefunded;
  const refundedAt = typeof topRefund?.refunded_at === "string"
    ? topRefund.refunded_at
    : itemRefunds.find((refund: any) => typeof refund.refunded_at === "string")?.refunded_at || null;
  return {refunded,refunded_at:refundedAt};
}

async function applyConfirmedWalletRefund(orderId: string, providerOrderId: string, status: string, refund: any) {
  if (!["failed","cancelled","rejected"].includes(status) || refund?.refunded !== true) return null;
  return await serviceRpc("refund_wallet_order_after_provider_refund", {
    p_order_id: orderId,
    p_provider_order_id: providerOrderId
  });
}

async function adminContext(req: Request) {
  const match = (req.headers.get("Authorization") || "").match(/^Bearer\s+(.+)$/i);
  if (!match) throw Object.assign(new Error("Debes iniciar sesión como administrador."), { status: 401 });
  const accessToken = match[1];
  const userResponse = await fetch(SUPABASE_URL + "/auth/v1/user", {
    headers: { apikey: SUPABASE_ANON_KEY, Authorization: "Bearer " + accessToken },
    signal: AbortSignal.timeout(10000),
  });
  if (!userResponse.ok) throw Object.assign(new Error("La sesión no es válida. Vuelve a entrar."), { status: 401 });
  const user = await userResponse.json();
  if (!user?.id) throw Object.assign(new Error("La sesión no es válida."), { status: 401 });
  const profileResponse = await fetch(
    SUPABASE_URL + "/rest/v1/profiles?id=eq." + encodeURIComponent(user.id) + "&select=role&limit=1",
    { headers: { apikey: SUPABASE_ANON_KEY, Authorization: "Bearer " + accessToken },
      signal: AbortSignal.timeout(10000) },
  );
  if (!profileResponse.ok) throw Object.assign(new Error("No se pudo comprobar el rol de administrador."), { status: 503 });
  const profiles = await profileResponse.json();
  if (profiles?.[0]?.role !== "admin") throw Object.assign(new Error("Solo el administrador puede autorizar recargas."), { status: 403 });
  return { userId: user.id };
}
async function customerContext(req: Request) {
  const match = (req.headers.get("Authorization") || "").match(/^Bearer\s+(.+)$/i);
  if (!match) throw Object.assign(new Error("Debes iniciar sesión."), { status: 401 });
  const accessToken = match[1];
  const userResponse = await fetch(SUPABASE_URL + "/auth/v1/user", {
    headers: { apikey: SUPABASE_ANON_KEY, Authorization: "Bearer " + accessToken },
    signal: AbortSignal.timeout(10000),
  });
  if (!userResponse.ok) throw Object.assign(new Error("La sesión no es válida. Vuelve a entrar."), { status: 401 });
  const user = await userResponse.json();
  if (!user?.id) throw Object.assign(new Error("La sesión no es válida."), { status: 401 });
  return { userId: user.id };
}
async function serviceRpc(name: string, body: Record<string, unknown>) {
  if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY) throw new Error("La conexión interna de Supabase no está configurada.");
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
      : typeof data?.details === "string" ? data.details : "Error interno HTTP " + response.status;
    throw new Error(message);
  }
  return data;
}
async function readCentralOneDispatchControl() {
  const control = await serviceRpc("central_one_dispatch_control_get", { p_admin_id: null });
  if (!control || typeof control.paused !== "boolean") {
    throw new Error("El control global de despacho no devolvió un estado válido.");
  }
  return control as { paused: boolean; reason?: string | null; updated_by?: string | null; updated_at?: string | null };
}
async function finishOrder(args: {
  orderId: string; status: string; providerOrderId?: string | null;
  referenceCode?: string | null; requestId?: string | null;
  response?: unknown; errorCode?: string | null; errorMessage?: string | null;
}) {
  return await serviceRpc("finish_central_one_order", {
    p_order_id: args.orderId,
    p_provider_status: args.status,
    p_provider_order_id: args.providerOrderId ?? null,
    p_reference_code: args.referenceCode ?? null,
    p_request_id: args.requestId ?? null,
    p_response: args.response ?? null,
    p_error_code: args.errorCode ?? null,
    p_error_message: args.errorMessage ?? null,
  });
}
async function preflightPriceAndStock(claim: any) {
  // The claim RPC locks the order and returns its exact price/payment method.
  // Reuse those values instead of making a second PostgREST request.
  if (claim.order_price === null || claim.order_price === undefined || !claim.payment_method) {
    return { ok:false, code:"order_price_data_missing", message:"La autorización no recibió el precio y método de pago del pedido. No se enviará la recarga." };
  }

  const settingsUrl = new URL(SUPABASE_URL + "/rest/v1/pricing_settings");
  settingsUrl.searchParams.set("id", "eq.1");
  settingsUrl.searchParams.set("select", "usdt_cup_rate,mobile_credit_units,mobile_cost_cup,markup_percent");
  settingsUrl.searchParams.set("limit", "1");
  const settingsResponse = await fetch(settingsUrl, {
    headers: { apikey: SUPABASE_SERVICE_ROLE_KEY, Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY },
    signal: AbortSignal.timeout(10000),
  });
  if (!settingsResponse.ok) return { ok:false, code:"pricing_settings_unavailable", message:"No pudimos leer las reglas de precios guardadas." };
  const settingsRows = await settingsResponse.json();
  const settings = Array.isArray(settingsRows) ? settingsRows[0] : null;
  if (!settings) return { ok:false, code:"pricing_settings_missing", message:"No existen reglas de precios para comprobar el margen." };

  const catalogResponse = await fetch(CENTRAL_ONE_BASE + "/catalog", {
    headers: { Authorization: "Bearer " + CENTRAL_ONE_API_KEY },
    signal: AbortSignal.timeout(20000),
  });
  const catalogRaw = await catalogResponse.text();
  let catalogData: any = null;
  try { catalogData = catalogRaw ? JSON.parse(catalogRaw) : null; } catch { catalogData = null; }
  if (!catalogResponse.ok) {
    const err = providerError(catalogData);
    return { ok:false, code:err.code, message:"No pudimos actualizar el catálogo de Central One: " + err.message };
  }
  // Accept both documented response envelopes used by Central One integrations.
  // The catalog sync already normalizes these two shapes; the order preflight must
  // use the same normalization or it could falsely reject a product that is present.
  const catalogItems = Array.isArray(catalogData?.items)
    ? catalogData.items
    : Array.isArray(catalogData?.data?.items)
      ? catalogData.data.items
      : [];
  const item = catalogItems.find((x: any) => x?.product_id === claim.provider_product_id);
  if (!item || item.status !== "active" || item.in_stock !== true) {
    return { ok:false, code:"provider_product_unavailable", message:"Central One no tiene este paquete disponible ahora. No se ha enviado ni cobrado la recarga." };
  }
  if (String(item.region || "").toUpperCase() !== String(claim.provider_region || "").toUpperCase()) {
    return { ok:false, code:"provider_region_changed", message:"La región del paquete cambió en Central One. La recarga quedó bloqueada." };
  }
  const liveFields = item.target_fields;
  const liveSchema = item.target_schema;
  const liveTarget = providerTargetConfig(liveFields, liveSchema);
  const storedTarget = providerTargetConfig(claim.provider_target_fields, claim.provider_target_schema);
  // Validate the live provider schema against the saved product schema.
  // Mobile Legends requires both player ID and Zone ID; Free Fire keeps player_id only.
  if (item.requires_target !== true || !liveTarget.ok || !storedTarget.ok ||
      liveTarget.playerKey !== storedTarget.playerKey ||
      liveTarget.zoneKey !== storedTarget.zoneKey) {
    return { ok:false, code:"provider_target_schema_changed", message:"Los datos obligatorios del paquete cambiaron en Central One. La compra quedó bloqueada para evitar una recarga equivocada." };
  }

  const wholesale = Number(item.reseller_price);
  const rate = Number(settings.usdt_cup_rate);
  const mobileUnits = Number(settings.mobile_credit_units);
  const mobileCost = Number(settings.mobile_cost_cup);
  const markup = Number(settings.markup_percent);
  const salePrice = Number(claim.order_price);
  if (!Number.isFinite(wholesale) || wholesale <= 0 || !Number.isFinite(rate) || rate <= 0 ||
      !Number.isFinite(mobileUnits) || mobileUnits <= 0 || !Number.isFinite(mobileCost) || mobileCost <= 0 ||
      !Number.isFinite(markup) || markup < 0 || !Number.isFinite(salePrice) || salePrice <= 0) {
    return { ok:false, code:"invalid_price_data", message:"Faltan datos válidos para comprobar el margen. No se enviará la recarga." };
  }
  if (String(item.currency || "").toUpperCase() !== "USD") {
    return { ok:false, code:"unsupported_provider_currency", message:"La moneda del coste mayorista cambió. Se bloqueó la recarga para evitar un cálculo incorrecto." };
  }

  let retailCup: number;
  const method = String(claim.payment_method || "");
  if (method === "Transferencia CUP" || method === "Billetera CUP") retailCup = salePrice;
  else if (method === "Saldo móvil") retailCup = salePrice * mobileCost / mobileUnits;
  else if (method === "USDT" || method === "Saldo de Tienda El Castillo") retailCup = salePrice * rate;
  else return { ok:false, code:"unsupported_payment_method", message:"No reconocemos la moneda de cobro del pedido. No se enviará la recarga." };

  const wholesaleCup = wholesale * rate;
  const grossProfitCup = retailCup - wholesaleCup;
  const roundedProfitCup = Number(grossProfitCup.toFixed(2));
  const actualMarkup = (grossProfitCup / wholesaleCup) * 100;
  const requiredRetailCup = wholesaleCup * (1 + markup / 100);
  const priceCheck = {
    payment_method: method,
    customer_retail_cup: Number(retailCup.toFixed(2)),
    provider_wholesale_usd: Number(wholesale.toFixed(4)),
    usdt_cup_rate: Number(rate.toFixed(2)),
    provider_cost_cup: Number(wholesaleCup.toFixed(2)),
    gross_profit_cup: roundedProfitCup,
    margin_percent: Number(actualMarkup.toFixed(2)),
    target_markup_percent: Number(markup.toFixed(2)),
    target_retail_cup: Number(requiredRetailCup.toFixed(2)),
    is_profitable: roundedProfitCup > 0,
    below_target_margin: actualMarkup < markup,
  };

  // Hard stop at zero or negative profit after rounding to the smallest CUP precision.
  if (roundedProfitCup <= 0) {
    const resultMessage = roundedProfitCup < 0
      ? "Resultado: pérdida de " + Math.abs(roundedProfitCup).toFixed(2) + " CUP."
      : "Resultado: el cliente pagó exactamente lo que cuesta la recarga; no hay beneficio (0.00 CUP).";
    return {
      ok:false,
      code:"provider_cost_not_covered",
      message:"ALERTA: operación no rentable. El cliente pagó " + retailCup.toFixed(2) +
        " CUP y Central One cobra " + wholesaleCup.toFixed(2) +
        " CUP al cambio de " + rate.toFixed(2) + " CUP/USDT. " +
        resultMessage + " La recarga NO se enviará a Central One.",
      wholesale_price: String(item.reseller_price),
      required_retail_cup: Number(requiredRetailCup.toFixed(2)),
      actual_retail_cup: Number(retailCup.toFixed(2)),
      price_check: priceCheck,
    };
  }

  // The configured markup is used to calculate storefront prices, not as a
  // retroactive cancellation threshold after a customer has paid.
  // A live provider price increase may reduce the expected markup; continue
  // whenever the order still produces positive gross profit. The zero/negative
  // profit hard stop above remains in force.


  const balanceCheck = await checkProviderAvailableBalance(wholesale);
  const auditedPriceCheck = {
    ...priceCheck,
    provider_balance_available: balanceCheck.available ?? null,
    provider_balance_required: balanceCheck.required ?? Number(wholesale.toFixed(4)),
    provider_balance_currency: balanceCheck.currency ?? "USDT",
    provider_balance_sufficient: balanceCheck.ok === true,
  };
  if (!balanceCheck.ok) {
    return {
      ok:false,
      code:balanceCheck.code,
      message:balanceCheck.message,
      wholesale_price:String(item.reseller_price),
      required_retail_cup:Number(requiredRetailCup.toFixed(2)),
      actual_retail_cup:Number(retailCup.toFixed(2)),
      price_check:auditedPriceCheck,
      balance_check:balanceCheck,
    };
  }
  return {
    ok:true,
    wholesale_price: String(item.reseller_price),
    currency: String(item.currency),
    retail_cup: Number(retailCup.toFixed(2)),
    margin_percent: Number(actualMarkup.toFixed(2)),
    price_check: auditedPriceCheck,
    balance_check: balanceCheck,
    warning: priceCheck.below_target_margin
      ? "El pedido deja beneficio, pero el margen está por debajo del objetivo configurado de " + markup.toFixed(2) + " %."
      : null,
  };
}

async function submitOrder(orderId: string, adminId: string, walletUserId: string | null = null, allowWalletAutoRefund = true, eteCubacelEventId: string | null = null, transferCupEventId: string | null = null, enzonaEventId: string | null = null) {
  const refundBlockedWallet = async () => {
    if (!walletUserId || !allowWalletAutoRefund) return null;
    try {
      return await serviceRpc("refund_wallet_order_before_provider", {
        p_order_id: orderId,
        p_user_id: walletUserId,
      });
    } catch (error) {
      return {
        refunded: false,
        error: error instanceof Error ? error.message : "No se pudo acreditar la devolución automática.",
      };
    }
  };
  let dispatchControl: { paused: boolean; reason?: string | null; updated_by?: string | null; updated_at?: string | null };
  try {
    dispatchControl = await readCentralOneDispatchControl();
  } catch (_) {
    return reply(503, {
      error: "central_one_dispatch_control_unavailable",
      message: "No se pudo comprobar el control de seguridad del despacho. El pedido no se enviará; inténtalo de nuevo cuando vuelva la conexión.",
    });
  }
  if (dispatchControl.paused) {
    return reply(423, {
      error: "central_one_dispatch_paused",
      dispatch_paused: true,
      message: "Las recargas automáticas están temporalmente pausadas por el administrador. El pedido no se ha enviado al proveedor.",
    });
  }

  let claim: any;
  try {
    claim = eteCubacelEventId
      ? await serviceRpc("claim_central_one_ete_cubacel_order", { p_order_id: orderId, p_event_id: eteCubacelEventId })
      : transferCupEventId
      ? await serviceRpc("claim_central_one_transfer_cup_order", { p_order_id: orderId, p_event_id: transferCupEventId })
      : enzonaEventId
      ? await serviceRpc("claim_central_one_enzona_order", { p_order_id: orderId, p_event_id: enzonaEventId })
      : walletUserId
      ? await serviceRpc("claim_central_one_wallet_order", { p_order_id: orderId, p_user_id: walletUserId })
      : await serviceRpc("claim_central_one_order", { p_order_id: orderId, p_admin_id: adminId });
  } catch (claimError) {
    const walletRefund = await refundBlockedWallet();
    if (walletRefund?.refunded === true) {
      return reply(409, {
        error:"wallet_auto_preflight_refunded",
        message:"La comprobación inicial bloqueó el pedido antes de iniciar la recarga. El saldo se devolvió automáticamente.",
        wallet_refund:walletRefund,
      });
    }
    throw claimError;
  }
  if (claim?.claim_status === "already_submitted") {
    return reply(200, {
      ok: true, already_submitted: true,
      provider_order_id: claim.provider_order_id,
      reference_code: claim.reference_code,
      provider_status: claim.provider_status,
      message: "Este pedido ya fue enviado a Central One. No se creó una segunda recarga.",
    });
  }
  if (claim?.claim_status === "in_progress") {
    return reply(409, { error: "submission_in_progress", message: "La solicitud anterior todavía se está procesando. No vuelvas a autorizarla ahora." });
  }
  if (claim?.claim_status === "blocked" && claim?.code === "enzona_bank_credit_not_verified") {
    return reply(409, {
      error: "enzona_bank_credit_not_verified",
      message: claim.message || "EnZona requiere una señal independiente del abono bancario antes de autorizar la recarga.",
      retryable: false,
      no_provider_order_created: true,
    });
  }
  if (claim?.claim_status !== "claimed") {
    const walletRefund = await refundBlockedWallet();
    if (walletRefund?.refunded === true) {
      return reply(409, {
        error:"wallet_auto_preflight_refunded",
        message:"La comprobación inicial bloqueó el pedido antes de iniciar la recarga. El saldo se devolvió automáticamente.",
        wallet_refund:walletRefund,
      });
    }
    return reply(409, {
      error: "order_not_claimed",
      message: "No se pudo reservar la autorización de este pedido. Si el saldo no aparece actualizado, revisa el historial de tu billetera.",
      wallet_refund:walletRefund,
    });
  }
  if (!CENTRAL_ONE_API_KEY || !CENTRAL_ONE_BASE) {
    const missingCode = !CENTRAL_ONE_API_KEY ? "api_key_missing" : "provider_endpoint_missing";
    const missingMessage = !CENTRAL_ONE_API_KEY
      ? "Falta CENTRAL_ONE_API_KEY en los secretos de Supabase."
      : "Este entorno no tiene un endpoint aislado de Central One configurado. No se realizó ninguna solicitud al proveedor.";
    await finishOrder({
      orderId,status:"rejected",
      errorCode:missingCode,
      errorMessage:missingMessage,
      response:{preflight:"blocked",no_provider_order_created:true,blocked_reason:missingCode},
    });
    const walletRefund = await refundBlockedWallet();
    return reply(503, {
      error:!CENTRAL_ONE_API_KEY ? "central_one_not_configured" : "central_one_endpoint_not_configured",
      message:missingMessage + " No se creó una orden del proveedor.",
      wallet_refund:walletRefund,
    });
  }
  const fields = claim.provider_target_fields;
  const schema = claim.provider_target_schema;
  const target = providerTargetConfig(fields, schema);
  if (!target.ok || !target.playerKey) {
    await finishOrder({
      orderId,status:"rejected",
      errorCode:"unsupported_target_schema",
      errorMessage:"El proveedor cambió los datos obligatorios del producto. La compra fue bloqueada.",
      response:{preflight:"blocked",no_provider_order_created:true,blocked_reason:"unsupported_target_schema"},
    });
    const walletRefund = await refundBlockedWallet();
    return reply(409, {
      error:"unsupported_target_schema",
      message:"Los datos requeridos del paquete cambiaron. La compra quedó bloqueada para evitar una recarga incorrecta.",
      wallet_refund:walletRefund,
    });
  }
  const targetId = String(claim.player_id || "").trim();
  const targetParts = target.zoneKey ? targetId.split("::") : [targetId];
  const playerId = String(targetParts[0] || "").trim();
  const zoneId = target.zoneKey ? String(targetParts[1] || "").trim() : "";
  if (targetParts.length !== (target.zoneKey ? 2 : 1) ||
      playerId.length < 3 || playerId.length > 64 ||
      (target.zoneKey && (!zoneId || zoneId.length > 24))) {
    await finishOrder({
      orderId,status:"rejected",
      errorCode:"invalid_player_target",
      errorMessage:"El ID y el Zone ID no cumplen el formato esperado.",
      response:{preflight:"blocked",no_provider_order_created:true,blocked_reason:"invalid_player_target"},
    });
    const walletRefund = await refundBlockedWallet();
    return reply(400, {
      error:"invalid_player_target",
      message:"El ID del jugador o el Zone ID no son válidos. No se creó una orden del proveedor.",
      wallet_refund:walletRefund,
    });
  }
  const targetPayload: Record<string,string> = { [target.playerKey]: playerId };
  if (target.zoneKey) targetPayload[target.zoneKey] = zoneId;
  let preflight: any;
  try {
    preflight = await preflightPriceAndStock(claim);
  } catch {
    preflight = {ok:false,code:"preflight_unavailable",message:"No pudimos comprobar el catálogo, el margen o el saldo de Central One. No se ha enviado la recarga; puedes intentarlo de nuevo."};
  }
  if (!preflight.ok) {
    await finishOrder({
      orderId, status:"retryable",
      errorCode:preflight.code,
      errorMessage:preflight.message,
      response:{
        preflight:"blocked",
        no_provider_order_created:true,
        required_retail_cup:preflight.required_retail_cup??null,
        actual_retail_cup:preflight.actual_retail_cup??null,
        price_check:preflight.price_check??null,
        balance_check:preflight.balance_check??null,
        warning:preflight.warning??null,
      },
    });
    const walletRefund = await refundBlockedWallet();
    return reply(409, {
      error:preflight.code, message:preflight.message,
      retryable:true, no_provider_order_created:true,
      price_check:preflight.price_check??null,
      balance_check:preflight.balance_check??null,
      warning:preflight.warning??null,
      wallet_refund:walletRefund,
    });
  }
  const requestBody = {
    items: [{
      catalog_item_id: claim.provider_product_id,
      quantity: 1,
      target_payload: targetPayload,
    }],
    note: "Tienda El Castillo " + String(claim.order_code || orderId),
  };
  let dispatchControlBeforePost: { paused: boolean; reason?: string | null; updated_by?: string | null; updated_at?: string | null };
  try {
    dispatchControlBeforePost = await readCentralOneDispatchControl();
  } catch (_) {
    try {
      await finishOrder({
        orderId,
        status: "retryable",
        errorCode: "central_one_dispatch_control_unavailable",
        errorMessage: "No se pudo comprobar el control de seguridad justo antes del envío. El pedido quedó pendiente para reintento.",
        response: { dispatch: "blocked", provider_request_created: false, reason: "control_unavailable" },
      });
    } catch (finishError) {
      console.error("Could not persist retryable state after dispatch-control read failure:", finishError);
    }
    return reply(503, {
      error: "central_one_dispatch_control_unavailable",
      message: "No se pudo volver a comprobar la seguridad del despacho. No se envió la recarga; el pedido queda pendiente de reintento.",
    });
  }
  if (dispatchControlBeforePost.paused) {
    try {
      await finishOrder({
        orderId,
        status: "retryable",
        errorCode: "central_one_dispatch_paused",
        errorMessage: "El despacho se pausó antes de enviar la solicitud al proveedor. El pedido conserva su clave de idempotencia para reintentar sin duplicarse.",
        response: { dispatch: "blocked", provider_request_created: false, reason: "global_pause" },
      });
    } catch (finishError) {
      console.error("Could not persist retryable state after dispatch pause:", finishError);
    }
    return reply(409, {
      error: "central_one_dispatch_paused",
      dispatch_paused: true,
      message: "El despacho se pausó antes de enviar la recarga. El pedido queda pendiente y no se ha enviado al proveedor.",
    });
  }

  try {
    const upstream = await fetch(CENTRAL_ONE_BASE + "/orders", {
      method: "POST",
      headers: {
        Authorization: "Bearer " + CENTRAL_ONE_API_KEY,
        "Content-Type": "application/json",
        "Idempotency-Key": claim.idempotency_key,
      },
      body: JSON.stringify(requestBody),
      signal: AbortSignal.timeout(25000),
    });
    const raw = await upstream.text();
    let data: any = null;
    try { data = raw ? JSON.parse(raw) : null; } catch { data = null; }
    const requestId = upstream.headers.get("X-Request-Id") ||
      data?.request_id || data?.order?.request_id || data?.error?.request_id || null;
    if (!upstream.ok) {
      const err = providerError(data);
      const errorText = (String(err.code || "") + " " + String(err.message || "")).toLowerCase();
      const insufficientBalance =
        /insufficient.{0,40}(balance|funds)|(?:balance|funds).{0,40}insufficient|not enough.{0,30}(balance|funds)|saldo.{0,40}(insuficiente|no alcanza|suficiente)|fondos.{0,40}insuficientes|sin saldo suficiente/.test(errorText);
      const retryState = insufficientBalance || upstream.status === 409 || upstream.status === 429 ||
        upstream.status === 500 || upstream.status === 502 || upstream.status === 503 ||
        upstream.status === 504;
      const errorCode = insufficientBalance ? "central_one_insufficient_balance" :
        (upstream.status === 401 || upstream.status === 403 ? "provider_api_permission_denied" : err.code);
      const errorMessage = insufficientBalance
        ? "Central One rechazó el pedido por saldo insuficiente. " + err.message +
          " Recarga el saldo del proveedor y reintenta este mismo pedido; no crees otro ni vuelvas a cobrar al cliente."
        : (upstream.status === 401 || upstream.status === 403
          ? "Central One denegó la operación. Comprueba los permisos orders:write y balance:read de la llave API. " + err.message
          : err.message);
      await finishOrder({
        orderId, status: retryState ? "retryable" : "rejected",
        requestId, errorCode, errorMessage,
        response: {
          http_status: upstream.status,
          error: {code:errorCode,message:errorMessage},
          no_provider_order_created:true,
          price_check: preflight.price_check,
          balance_check: preflight.balance_check,
        },
      });
      return reply(upstream.status >= 500 ? 502 : upstream.status, {
        error: errorCode, message: errorMessage, request_id: requestId,
        retryable: retryState, no_provider_order_created:true,
      });
    }
    const providerOrder = data?.order;
    const providerOrderId = typeof providerOrder?.id === "string" &&
      /^[0-9a-f-]{36}$/i.test(providerOrder.id) ? providerOrder.id : null;
    const providerStatus = typeof providerOrder?.status === "string" &&
      ["created","confirmed","processing","partially_completed","completed","failed","cancelled","rejected"].includes(providerOrder.status)
        ? providerOrder.status : "unknown";
    if (!providerOrderId) {
      await finishOrder({
        orderId, status:"unknown", requestId,
        errorCode:"missing_provider_order_id",
        errorMessage:"Central One respondió sin un ID de orden reconocible. Reintentar es seguro porque se conserva la misma clave de idempotencia.",
        response:{http_status:upstream.status, provider_status:providerStatus, price_check:preflight.price_check},
      });
      return reply(502, {error:"provider_response_incomplete",message:"Central One respondió, pero no pudimos leer el ID de su pedido. No crees otro pedido; reintenta el mismo más tarde.",request_id:requestId});
    }
    const refund = providerRefundInfo(providerOrder);
    const saved = await finishOrder({
      orderId, status:providerStatus, providerOrderId,
      referenceCode:typeof providerOrder.reference_code==="string"?providerOrder.reference_code:null,
      requestId, response:{
        status:providerStatus,
        reference_code:typeof providerOrder.reference_code==="string"?providerOrder.reference_code:null,
        currency:typeof providerOrder.currency==="string"?providerOrder.currency:null,
        price_check:preflight.price_check,
        balance_check:preflight.balance_check,
        warning:preflight.warning,
        refund,
        failure:providerOrder?.failure && typeof providerOrder.failure==="object" ? {
          code:typeof providerOrder.failure.code==="string"?providerOrder.failure.code:null,
          message_es:typeof providerOrder.failure.message_es==="string"?providerOrder.failure.message_es.slice(0,400):null,
          action:typeof providerOrder.failure.action==="string"?providerOrder.failure.action:null,
        } : null,
      },
      errorCode:providerOrder?.failure?.code||null,
      errorMessage:providerOrder?.failure?.message_es||null,
    });
    let walletRefund = null;
    let walletRefundError = null;
    try {
      walletRefund = await applyConfirmedWalletRefund(orderId,providerOrderId,providerStatus,refund);
    } catch (refundError) {
      walletRefundError = refundError instanceof Error ? refundError.message : "No se pudo acreditar la devolución interna.";
    }
    return reply(200, {
      ok:true,provider_order_id:providerOrderId,
      reference_code:providerOrder.reference_code||null,
      provider_status:providerStatus,
      provider_total_sale_amount:typeof providerOrder.total_sale_amount==="string"?providerOrder.total_sale_amount:null,
      provider_currency:typeof providerOrder.currency==="string"?providerOrder.currency:null,
      preflight_margin_percent:preflight.margin_percent,
      price_check:preflight.price_check,
      balance_check:preflight.balance_check,
      refund,
      wallet_refund:walletRefund,
      wallet_refund_error:walletRefundError,
      warning:preflight.warning,local:saved
    });
  } catch (error) {
    const message = error instanceof Error ? error.message : "Fallo de comunicación con Central One.";
    try {
      await finishOrder({orderId,status:"unknown",errorCode:"network_or_timeout",errorMessage:message.slice(0,500),response:{outcome_unknown:true,price_check:preflight.price_check}});
    } catch { /* the stable idempotency key remains stored by the claim operation */ }
    return reply(504, {
      error:"provider_result_unknown",
      message:"No pudimos confirmar la respuesta de Central One. No crees un segundo pedido; la misma clave de idempotencia protege el reintento.",
    });
  }
}
async function refreshOrder(orderId: string) {
  if (!CENTRAL_ONE_API_KEY || !CENTRAL_ONE_BASE) return reply(503,{
    error:!CENTRAL_ONE_API_KEY ? "central_one_not_configured" : "central_one_endpoint_not_configured",
    message:!CENTRAL_ONE_API_KEY
      ? "Falta la clave de Central One."
      : "Este entorno no tiene un endpoint aislado de Central One configurado. No se consultó al proveedor.",
  });
  const lookup = new URL(SUPABASE_URL + "/rest/v1/orders");
  lookup.searchParams.set("id","eq." + orderId);
  lookup.searchParams.set("select","id,central_one_order_id,central_one_reference_code,central_one_status,status,central_one_response,payment_source");
  lookup.searchParams.set("limit","1");
  const localResponse = await fetch(lookup, {
    headers:{apikey:SUPABASE_SERVICE_ROLE_KEY,Authorization:"Bearer " + SUPABASE_SERVICE_ROLE_KEY},
    signal:AbortSignal.timeout(10000),
  });
  if (!localResponse.ok) return reply(503,{error:"local_order_lookup_failed",message:"No se pudo consultar el pedido en la base de datos."});
  const localRows = await localResponse.json();
  const local = Array.isArray(localRows)?localRows[0]:null;
  if (!local?.central_one_order_id) return reply(409,{error:"provider_order_missing",message:"Este pedido todavía no tiene una orden de Central One."});
  const upstream = await fetch(CENTRAL_ONE_BASE + "/orders/" + local.central_one_order_id,{
    headers:{Authorization:"Bearer " + CENTRAL_ONE_API_KEY},
    signal:AbortSignal.timeout(20000),
  });
  const raw = await upstream.text();
  let data: any = null;
  try{data=raw?JSON.parse(raw):null;}catch{data=null;}
  const requestId=upstream.headers.get("X-Request-Id")||data?.request_id||data?.order?.request_id||null;
  if(!upstream.ok){
    const err=providerError(data);
    await finishOrder({orderId,status:local.central_one_status||"unknown",requestId,errorCode:err.code,errorMessage:err.message});
    return reply(upstream.status>=500?502:upstream.status,{error:err.code,message:err.message,request_id:requestId});
  }
  const order=data?.order;
  if(!order || order.id!==local.central_one_order_id || typeof order.status!=="string"){
    return reply(502,{error:"invalid_provider_order_response",message:"Central One devolvió un pedido que no pudimos verificar."});
  }
  const providerStatus=["created","confirmed","processing","partially_completed","completed","failed","cancelled","rejected"].includes(order.status)?order.status:"unknown";
  const refund = providerRefundInfo(order);
  const safe = {
    status:providerStatus,
    reference_code:typeof order.reference_code==="string"?order.reference_code:null,
    updated_at:typeof order.updated_at==="string"?order.updated_at:null,
    refund,
    price_check:local.central_one_response?.price_check??null,
    balance_check:local.central_one_response?.balance_check??null,
    warning:local.central_one_response?.warning??null,
    failure:order?.failure&&typeof order.failure==="object"?{
      code:typeof order.failure.code==="string"?order.failure.code:null,
      message_es:typeof order.failure.message_es==="string"?order.failure.message_es.slice(0,400):null,
      action:typeof order.failure.action==="string"?order.failure.action:null,
    }:null,
    items:Array.isArray(order.items)?order.items.map((item:any)=>({
      status:typeof item?.status==="string"?item.status:null,
      delivered_count:Number.isInteger(item?.delivered_count)?item.delivered_count:null,
      failure:item?.failure&&typeof item.failure==="object"?{
        code:typeof item.failure.code==="string"?item.failure.code:null,
        message_es:typeof item.failure.message_es==="string"?item.failure.message_es.slice(0,400):null,
        action:typeof item.failure.action==="string"?item.failure.action:null,
      }:null,
      refund:item?.refund&&typeof item.refund==="object"?{
        refunded:item.refund.refunded===true,
        refunded_at:typeof item.refund.refunded_at==="string"?item.refund.refunded_at:null,
      }:null,
    })):[],
  };
  const saved=await finishOrder({
    orderId,status:providerStatus,providerOrderId:local.central_one_order_id,
    referenceCode:typeof order.reference_code==="string"?order.reference_code:null,
    requestId,response:safe,
    errorCode:order?.failure?.code||null,
    errorMessage:order?.failure?.message_es||null,
  });
  let walletRefund = null;
  let walletRefundError = null;
  try {
    walletRefund = await applyConfirmedWalletRefund(orderId,local.central_one_order_id,providerStatus,refund);
  } catch (refundError) {
    walletRefundError = refundError instanceof Error ? refundError.message : "No se pudo acreditar la devolución interna.";
  }
  return reply(200,{
    ok:true,provider_status:providerStatus,reference_code:order.reference_code||null,
    wallet_refund:walletRefund,wallet_refund_error:walletRefundError,
    local:saved,details:safe
  });
}
// The scheduler invokes this function every 20 seconds. Rotate queue-state priority
// on each tick so a steady stream of fresh orders cannot starve older retries.
function dispatchStatusOrder(nowMs = Date.now()): string[] {
  const statuses = ["not_submitted", "submitting", "retryable", "unknown"];
  const tick = Math.floor(nowMs / 20_000);
  const offset = ((tick % statuses.length) + statuses.length) % statuses.length;
  return statuses.slice(offset).concat(statuses.slice(0, offset));
}

async function authorizeScheduledOrderSync(req: Request) {
  const token = req.headers.get("x-sync-token") || "";
  if (!token) return false;
  const response = await fetch(SUPABASE_URL + "/rest/v1/rpc/authorize_central_one_sync", {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
    },
    body: JSON.stringify({ p_token: token }),
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) return false;
  return (await response.json().catch(() => false)) === true;
}


async function fetchWalletDispatchCandidates(
  expectedStatus: string,
  limit: number,
  firstAttemptCutoff: string,
  staleSubmissionCutoff: string,
  retryCutoff: string,
) {
  if (!["not_submitted", "submitting", "retryable", "unknown"].includes(expectedStatus)) {
    return [];
  }

  const lookup = new URL(SUPABASE_URL + "/rest/v1/orders");
  lookup.searchParams.set("select", "id,user_id,central_one_status,created_at");
  lookup.searchParams.set("status", "eq.processing");
  lookup.searchParams.set("payment_source", "eq.wallet");
  lookup.searchParams.set("payment_method", "eq.Saldo de Tienda El Castillo");
  lookup.searchParams.set("paid_at", "not.is.null");
  lookup.searchParams.set("payment_confirmed_at", "not.is.null");
  lookup.searchParams.set("player_id_validated", "eq.true");
  lookup.searchParams.set("player_id_validated_at", "not.is.null");
  lookup.searchParams.set("provider_product_id", "not.is.null");
  lookup.searchParams.set("provider_region", "not.is.null");
  lookup.searchParams.set("central_one_order_id", "is.null");
  lookup.searchParams.set("central_one_reference_code", "is.null");
  lookup.searchParams.set("central_one_status", "eq." + expectedStatus);

  if (expectedStatus === "not_submitted") {
    lookup.searchParams.set("central_one_request_id", "is.null");
    lookup.searchParams.set("central_one_idempotency_key", "is.null");
    lookup.searchParams.set("central_one_submitted_at", "is.null");
    lookup.searchParams.set("created_at", "lt." + firstAttemptCutoff);
  } else if (expectedStatus === "submitting") {
    lookup.searchParams.set("central_one_idempotency_key", "not.is.null");
    lookup.searchParams.set("central_one_submitted_at", "lt." + staleSubmissionCutoff);
    lookup.searchParams.set("central_one_checked_at", "lt." + retryCutoff);
  } else {
    lookup.searchParams.set("central_one_idempotency_key", "not.is.null");
    lookup.searchParams.set("central_one_submitted_at", "not.is.null");
    lookup.searchParams.set("central_one_checked_at", "lt." + retryCutoff);
  }

  lookup.searchParams.set("order", "created_at.asc");
  lookup.searchParams.set("limit", String(limit));

  const response = await fetch(lookup, {
    headers: {
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
    },
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) {
    const detail = await response.text().catch(() => "");
    console.error("Wallet dispatch candidate lookup failed:", response.status, detail.slice(0, 300));
    throw new Error("No se pudieron consultar las compras con Coronas pendientes de envío (HTTP " + response.status + ").");
  }
  const rows = await response.json().catch(() => []);
  return Array.isArray(rows) ? rows : [];
}

async function reserveWalletDispatchSlot(
  orderId: string,
  expectedStatus: string,
  retryCutoff: string,
  staleSubmissionCutoff: string,
) {
  if (expectedStatus === "not_submitted") {
    // The atomic claim_central_one_wallet_order RPC takes the row lock and
    // serializes first submissions. No preliminary PATCH is needed here.
    return true;
  }
  if (!["submitting", "retryable", "unknown"].includes(expectedStatus)) {
    return false;
  }

  const update = new URL(SUPABASE_URL + "/rest/v1/orders");
  update.searchParams.set("id", "eq." + orderId);
  update.searchParams.set("status", "eq.processing");
  update.searchParams.set("payment_source", "eq.wallet");
  update.searchParams.set("payment_method", "eq.Saldo de Tienda El Castillo");
  update.searchParams.set("central_one_status", "eq." + expectedStatus);
  update.searchParams.set("central_one_order_id", "is.null");
  update.searchParams.set("central_one_reference_code", "is.null");
  update.searchParams.set("central_one_idempotency_key", "not.is.null");
  update.searchParams.set("central_one_checked_at", "lt." + retryCutoff);
  if (expectedStatus === "submitting") {
    update.searchParams.set("central_one_submitted_at", "lt." + staleSubmissionCutoff);
  } else {
    update.searchParams.set("central_one_submitted_at", "not.is.null");
  }

  const response = await fetch(update, {
    method: "PATCH",
    headers: {
      "Content-Type": "application/json",
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
      Prefer: "return=representation",
    },
    body: JSON.stringify({ central_one_checked_at: new Date().toISOString() }),
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) {
    const detail = await response.text().catch(() => "");
    console.error("Wallet dispatch reservation failed:", response.status, detail.slice(0, 300));
    throw new Error("No se pudo reservar el intento automático de la compra con Coronas.");
  }
  const rows = await response.json().catch(() => []);
  return Array.isArray(rows) && rows.length === 1;
}

async function dispatchPendingWalletOrders(requestedLimit: number) {
  const limit = Math.max(1, Math.min(3, Math.floor(Number(requestedLimit) || 3)));
  const now = Date.now();
  const firstAttemptCutoff = new Date(now - 15000).toISOString();
  const staleSubmissionCutoff = new Date(now - 90000).toISOString();
  const retryCutoff = new Date(now - 120000).toISOString();

  const candidates: any[] = [];
  for (const expectedStatus of dispatchStatusOrder()) {
    const remaining = limit - candidates.length;
    if (remaining <= 0) break;
    const rows = await fetchWalletDispatchCandidates(
      expectedStatus, remaining, firstAttemptCutoff, staleSubmissionCutoff, retryCutoff,
    );
    candidates.push(...rows);
  }

  const stats = {
    checked: candidates.length,
    attempted: 0,
    submitted: 0,
    in_progress: 0,
    refunded: 0,
    retryable: 0,
    skipped: 0,
    errors: 0,
  };

  let cursor = 0;
  const worker = async () => {
    while (cursor < candidates.length) {
      const row = candidates[cursor++];
      const orderId = String(row?.id || "");
      const userId = String(row?.user_id || "");
      const expectedStatus = String(row?.central_one_status || "");

      if (!/^[0-9a-f-]{36}$/i.test(orderId) || !/^[0-9a-f-]{36}$/i.test(userId)) {
        stats.errors++;
        continue;
      }

      try {
        const reserved = await reserveWalletDispatchSlot(
          orderId, expectedStatus, retryCutoff, staleSubmissionCutoff,
        );
        if (!reserved) {
          stats.skipped++;
          continue;
        }

        stats.attempted++;
        // Refund automatically only for a pristine order that demonstrably never
        // entered the provider submission flow. Ambiguous prior attempts must reuse
        // the stable idempotency key and must never be refunded on a preflight error.
        const allowWalletAutoRefund = expectedStatus === "not_submitted";
        const result = await submitOrder(orderId, userId, userId, allowWalletAutoRefund);
        const payload = await result.json().catch(() => ({}));

        if (payload?.wallet_refund?.refunded === true) {
          stats.refunded++;
        } else if (payload?.error === "submission_in_progress") {
          stats.in_progress++;
        } else if (result.ok && payload?.ok === true) {
          stats.submitted++;
        } else if (
          payload?.retryable === true ||
          ["provider_result_unknown", "provider_response_incomplete"].includes(String(payload?.error || ""))
        ) {
          stats.retryable++;
        } else {
          stats.errors++;
        }
      } catch (error) {
        stats.errors++;
        console.error("Wallet auto-dispatch attempt failed:",
          error instanceof Error ? error.message : "unknown error");
      }
    }
  };

  await Promise.all(Array.from({ length: Math.min(2, candidates.length) }, () => worker()));
  return stats;
}

async function fetchEtecsaDispatchCandidates(
  expectedStatus: string,
  limit: number,
  staleSubmissionCutoff: string,
  retryCutoff: string,
) {
  if (!["not_submitted", "submitting", "retryable", "unknown"].includes(expectedStatus)) {
    return [];
  }

  const lookup = new URL(SUPABASE_URL + "/rest/v1/orders");
  lookup.searchParams.set("select", "id,payment_confirmation_event_id,central_one_status");
  lookup.searchParams.set("status", "eq.processing");
  lookup.searchParams.set("payment_source", "eq.direct");
  lookup.searchParams.set("payment_method", "eq.Saldo móvil");
  lookup.searchParams.set("payment_confirmation_source", "eq.ete_cubacel");
  lookup.searchParams.set("payment_confirmation_event_id", "not.is.null");
  lookup.searchParams.set("payment_confirmed_at", "not.is.null");
  lookup.searchParams.set("payment_confirmed_by", "is.null");
  lookup.searchParams.set("paid_at", "not.is.null");
  lookup.searchParams.set("proof_path", "not.is.null");
  lookup.searchParams.set("player_id_validated", "eq.true");
  lookup.searchParams.set("player_id_validated_at", "not.is.null");
  lookup.searchParams.set("provider_product_id", "not.is.null");
  lookup.searchParams.set("provider_region", "not.is.null");
  lookup.searchParams.set("central_one_order_id", "is.null");
  lookup.searchParams.set("central_one_reference_code", "is.null");
  lookup.searchParams.set("central_one_status", "eq." + expectedStatus);

  if (expectedStatus === "not_submitted") {
    lookup.searchParams.set("central_one_idempotency_key", "is.null");
    lookup.searchParams.set("central_one_submitted_at", "is.null");
  } else {
    lookup.searchParams.set("central_one_idempotency_key", "not.is.null");
    lookup.searchParams.set("central_one_submitted_at", "not.is.null");
    lookup.searchParams.set("central_one_checked_at", "lt." + retryCutoff);
    if (expectedStatus === "submitting") {
      lookup.searchParams.set("central_one_submitted_at", "lt." + staleSubmissionCutoff);
    }
  }

  lookup.searchParams.set("order", "created_at.asc");
  lookup.searchParams.set("limit", String(limit));

  const response = await fetch(lookup, {
    headers: {
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
    },
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) {
    const detail = await response.text().catch(() => "");
    console.error("Cubacel dispatch candidate lookup failed:", response.status, detail.slice(0, 300));
    throw new Error("No se pudieron consultar los pagos Cubacel pendientes de recarga.");
  }
  const rows = await response.json().catch(() => []);
  return Array.isArray(rows) ? rows : [];
}

async function dispatchPendingEtecsaOrders(requestedLimit: number) {
  const limit = Math.max(1, Math.min(3, Math.floor(Number(requestedLimit) || 3)));
  const now = Date.now();
  const staleSubmissionCutoff = new Date(now - 90000).toISOString();
  const retryCutoff = new Date(now - 120000).toISOString();
  const candidates: any[] = [];

  for (const expectedStatus of dispatchStatusOrder()) {
    const remaining = limit - candidates.length;
    if (remaining <= 0) break;
    const rows = await fetchEtecsaDispatchCandidates(
      expectedStatus, remaining, staleSubmissionCutoff, retryCutoff,
    );
    candidates.push(...rows);
  }

  const stats = {
    checked: candidates.length,
    attempted: 0,
    submitted: 0,
    in_progress: 0,
    retryable: 0,
    skipped: 0,
    errors: 0,
  };
  let cursor = 0;

  const worker = async () => {
    while (cursor < candidates.length) {
      const row = candidates[cursor++];
      const orderId = String(row?.id || "");
      const eventId = String(row?.payment_confirmation_event_id || "");
      if (!/^[0-9a-f-]{36}$/i.test(orderId) || !/^[0-9a-f-]{36}$/i.test(eventId)) {
        stats.errors++;
        continue;
      }

      try {
        stats.attempted++;
        // Payment is already confirmed by the signed ETECSA event. Never use wallet refunds here.
        const result = await submitOrder(orderId, "", null, false, eventId);
        const payload = await result.json().catch(() => ({}));

        if (payload?.error === "submission_in_progress") {
          stats.in_progress++;
        } else if (result.ok && (payload?.ok === true || payload?.already_submitted === true)) {
          stats.submitted++;
        } else if (
          payload?.retryable === true ||
          ["provider_result_unknown", "provider_response_incomplete"].includes(String(payload?.error || ""))
        ) {
          stats.retryable++;
        } else {
          stats.errors++;
        }
      } catch (error) {
        stats.errors++;
        console.error("Cubacel auto-dispatch attempt failed:",
          error instanceof Error ? error.message : "unknown error");
      }
    }
  };

  await Promise.all(Array.from({ length: Math.min(2, candidates.length) }, () => worker()));
  return stats;
}

async function fetchTransferCupDispatchCandidates(
  expectedStatus: string,
  limit: number,
  staleSubmissionCutoff: string,
  retryCutoff: string,
) {
  if (!["not_submitted", "submitting", "retryable", "unknown"].includes(expectedStatus)) {
    return [];
  }

  const lookup = new URL(SUPABASE_URL + "/rest/v1/orders");
  lookup.searchParams.set("select", "id,payment_confirmation_transfer_event_id,central_one_status");
  lookup.searchParams.set("status", "eq.processing");
  lookup.searchParams.set("payment_source", "eq.direct");
  lookup.searchParams.set("payment_method", "eq.Transferencia CUP");
  // Only explicitly selected Transfermóvil orders may enter the PAGOxMOVIL
  // dispatch queue. Legacy CUP rows with unknown submethod stay in manual review.
  lookup.searchParams.set("payment_submethod", "eq.transfermovil");
  lookup.searchParams.set("payment_confirmation_source", "eq.transfermovil");
  lookup.searchParams.set("payment_confirmation_transfer_event_id", "not.is.null");
  lookup.searchParams.set("payment_confirmed_at", "not.is.null");
  lookup.searchParams.set("payment_confirmed_by", "is.null");
  lookup.searchParams.set("paid_at", "not.is.null");
  lookup.searchParams.set("proof_path", "not.is.null");
  lookup.searchParams.set("player_id_validated", "eq.true");
  lookup.searchParams.set("player_id_validated_at", "not.is.null");
  lookup.searchParams.set("provider_product_id", "not.is.null");
  lookup.searchParams.set("provider_region", "not.is.null");
  lookup.searchParams.set("central_one_order_id", "is.null");
  lookup.searchParams.set("central_one_reference_code", "is.null");
  lookup.searchParams.set("central_one_status", "eq." + expectedStatus);

  if (expectedStatus === "not_submitted") {
    lookup.searchParams.set("central_one_idempotency_key", "is.null");
    lookup.searchParams.set("central_one_submitted_at", "is.null");
  } else {
    lookup.searchParams.set("central_one_idempotency_key", "not.is.null");
    lookup.searchParams.set("central_one_submitted_at", "not.is.null");
    lookup.searchParams.set("central_one_checked_at", "lt." + retryCutoff);
    if (expectedStatus === "submitting") {
      lookup.searchParams.set("central_one_submitted_at", "lt." + staleSubmissionCutoff);
    }
  }

  lookup.searchParams.set("order", "created_at.asc");
  lookup.searchParams.set("limit", String(limit));

  const response = await fetch(lookup, {
    headers: {
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
    },
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) {
    const detail = await response.text().catch(() => "");
    console.error("BANDEC transfer dispatch candidate lookup failed:", response.status, detail.slice(0, 300));
    throw new Error("No se pudieron consultar las transferencias BANDEC pendientes de recarga.");
  }
  const rows = await response.json().catch(() => []);
  return Array.isArray(rows) ? rows : [];
}

async function dispatchPendingTransferCupOrders(requestedLimit: number) {
  const limit = Math.max(1, Math.min(3, Math.floor(Number(requestedLimit) || 3)));
  const now = Date.now();
  const staleSubmissionCutoff = new Date(now - 90000).toISOString();
  const retryCutoff = new Date(now - 120000).toISOString();
  const candidates: any[] = [];

  for (const expectedStatus of dispatchStatusOrder()) {
    const remaining = limit - candidates.length;
    if (remaining <= 0) break;
    const rows = await fetchTransferCupDispatchCandidates(
      expectedStatus, remaining, staleSubmissionCutoff, retryCutoff,
    );
    candidates.push(...rows);
  }

  const stats = {
    checked: candidates.length,
    attempted: 0,
    submitted: 0,
    in_progress: 0,
    retryable: 0,
    skipped: 0,
    errors: 0,
  };
  let cursor = 0;

  const worker = async () => {
    while (cursor < candidates.length) {
      const row = candidates[cursor++];
      const orderId = String(row?.id || "");
      const eventId = String(row?.payment_confirmation_transfer_event_id || "");
      if (!/^[0-9a-f-]{36}$/i.test(orderId) || !/^[0-9a-f-]{36}$/i.test(eventId)) {
        stats.errors++;
        continue;
      }

      try {
        stats.attempted++;
        // BANDEC credit is already confirmed by the signed PAGOxMOVIL event.
        // Never use wallet refunds for a direct bank-transfer purchase.
        const result = await submitOrder(orderId, "", null, false, null, eventId);
        const payload = await result.json().catch(() => ({}));

        if (payload?.error === "submission_in_progress") {
          stats.in_progress++;
        } else if (result.ok && (payload?.ok === true || payload?.already_submitted === true)) {
          stats.submitted++;
        } else if (
          payload?.retryable === true ||
          ["provider_result_unknown", "provider_response_incomplete"].includes(String(payload?.error || ""))
        ) {
          stats.retryable++;
        } else {
          stats.errors++;
        }
      } catch (error) {
        stats.errors++;
        console.error("BANDEC transfer auto-dispatch attempt failed:",
          error instanceof Error ? error.message : "unknown error");
      }
    }
  };

  await Promise.all(Array.from({ length: Math.min(2, candidates.length) }, () => worker()));
  return stats;
}

async function fetchEnzonaDispatchCandidates(
  expectedStatus: string,
  limit: number,
  staleSubmissionCutoff: string,
  retryCutoff: string,
) {
  if (!["not_submitted", "submitting", "retryable", "unknown"].includes(expectedStatus)) {
    return [];
  }

  const lookup = new URL(SUPABASE_URL + "/rest/v1/orders");
  lookup.searchParams.set("select", "id,payment_confirmation_enzona_event_id,central_one_status");
  lookup.searchParams.set("status", "eq.processing");
  lookup.searchParams.set("payment_source", "eq.direct");
  lookup.searchParams.set("payment_method", "eq.Transferencia CUP");
  lookup.searchParams.set("payment_submethod", "eq.enzona");
  lookup.searchParams.set("payment_confirmation_source", "eq.enzona");
  lookup.searchParams.set("payment_confirmation_enzona_event_id", "not.is.null");
  lookup.searchParams.set("payment_confirmed_at", "not.is.null");
  lookup.searchParams.set("payment_confirmed_by", "is.null");
  lookup.searchParams.set("paid_at", "not.is.null");
  lookup.searchParams.set("proof_path", "not.is.null");
  lookup.searchParams.set("player_id_validated", "eq.true");
  lookup.searchParams.set("player_id_validated_at", "not.is.null");
  lookup.searchParams.set("provider_product_id", "not.is.null");
  lookup.searchParams.set("provider_region", "not.is.null");
  lookup.searchParams.set("central_one_order_id", "is.null");
  lookup.searchParams.set("central_one_reference_code", "is.null");
  lookup.searchParams.set("central_one_status", "eq." + expectedStatus);

  if (expectedStatus === "not_submitted") {
    lookup.searchParams.set("central_one_idempotency_key", "is.null");
    lookup.searchParams.set("central_one_submitted_at", "is.null");
  } else {
    lookup.searchParams.set("central_one_idempotency_key", "not.is.null");
    lookup.searchParams.set("central_one_submitted_at", "not.is.null");
    lookup.searchParams.set("central_one_checked_at", "lt." + retryCutoff);
    if (expectedStatus === "submitting") {
      lookup.searchParams.set("central_one_submitted_at", "lt." + staleSubmissionCutoff);
    }
  }

  lookup.searchParams.set("order", "created_at.asc");
  lookup.searchParams.set("limit", String(limit));

  const response = await fetch(lookup, {
    headers: {
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
    },
    signal: AbortSignal.timeout(10000),
  });
  if (!response.ok) {
    const detail = await response.text().catch(() => "");
    console.error("EnZona dispatch candidate lookup failed:", response.status, detail.slice(0, 300));
    throw new Error("No se pudieron consultar los pagos EnZona pendientes de recarga.");
  }
  const rows = await response.json().catch(() => []);
  return Array.isArray(rows) ? rows : [];
}

async function dispatchPendingEnzonaOrders(requestedLimit: number) {
  const limit = Math.max(1, Math.min(3, Math.floor(Number(requestedLimit) || 3)));
  const now = Date.now();
  const staleSubmissionCutoff = new Date(now - 90000).toISOString();
  const retryCutoff = new Date(now - 120000).toISOString();
  const candidates: any[] = [];

  for (const expectedStatus of dispatchStatusOrder()) {
    const remaining = limit - candidates.length;
    if (remaining <= 0) break;
    const rows = await fetchEnzonaDispatchCandidates(
      expectedStatus, remaining, staleSubmissionCutoff, retryCutoff,
    );
    candidates.push(...rows);
  }

  const stats = {
    checked: candidates.length,
    attempted: 0,
    submitted: 0,
    in_progress: 0,
    retryable: 0,
    skipped: 0,
    errors: 0,
  };
  let cursor = 0;

  const worker = async () => {
    while (cursor < candidates.length) {
      const row = candidates[cursor++];
      const orderId = String(row?.id || "");
      const eventId = String(row?.payment_confirmation_enzona_event_id || "");
      if (!/^[0-9a-f-]{36}$/i.test(orderId) || !/^[0-9a-f-]{36}$/i.test(eventId)) {
        stats.errors++;
        continue;
      }

      try {
        stats.attempted++;
        // The signed EnZona event has already confirmed the direct CUP payment.
        // Never use wallet refunds for a direct transfer.
        const result = await submitOrder(orderId, "", null, false, null, null, eventId);
        const payload = await result.json().catch(() => ({}));

        if (payload?.error === "submission_in_progress") {
          stats.in_progress++;
        } else if (result.ok && (payload?.ok === true || payload?.already_submitted === true)) {
          stats.submitted++;
        } else if (
          payload?.retryable === true ||
          ["provider_result_unknown", "provider_response_incomplete"].includes(String(payload?.error || ""))
        ) {
          stats.retryable++;
        } else {
          stats.errors++;
        }
      } catch (error) {
        stats.errors++;
        console.error("EnZona auto-dispatch attempt failed:",
          error instanceof Error ? error.message : "unknown error");
      }
    }
  };

  await Promise.all(Array.from({ length: Math.min(2, candidates.length) }, () => worker()));
  return stats;
}

async function syncOpenOrders(req: Request, body: any) {
  if (!CENTRAL_ONE_API_KEY || !CENTRAL_ONE_BASE) return reply(503,{
    error:!CENTRAL_ONE_API_KEY ? "central_one_not_configured" : "central_one_endpoint_not_configured",
    message:!CENTRAL_ONE_API_KEY
      ? "Falta la clave de Central One."
      : "Este entorno no tiene un endpoint aislado de Central One configurado. No se consultó al proveedor.",
  });
  if (!(await authorizeScheduledOrderSync(req))) {
    return reply(401,{error:"sync_auth_required",message:"La autorización de sincronización no es válida."});
  }

  let dispatchControl: { paused: boolean; reason?: string | null; updated_by?: string | null; updated_at?: string | null } | null = null;
  let dispatchControlReadFailed = false;
  try {
    dispatchControl = await readCentralOneDispatchControl();
  } catch (error) {
    dispatchControlReadFailed = true;
    console.error("Central One dispatch-control read failed; outbound queues will remain stopped:", error);
  }
  const dispatchPaused = dispatchControl?.paused === true || dispatchControlReadFailed;

  const requestedLimit = Math.floor(Number(body?.limit) || 6);
  const limit = Math.max(1,Math.min(6,requestedLimit));

  // Wallet purchases normally dispatch immediately from checkout. This server-side
  // fallback handles pristine not_submitted orders and stale/ambiguous attempts by
  // reusing the same idempotency key. Automatic refunds are disabled for ambiguous attempts.
  let walletAutoDispatch = {
    checked:0, attempted:0, submitted:0, in_progress:0, refunded:0,
    retryable:0, skipped:0, errors:0,
  };
  let eteCubacelAutoDispatch = {
    checked:0, attempted:0, submitted:0, in_progress:0,
    retryable:0, skipped:0, errors:0,
  };
  let transferCupAutoDispatch = {
    checked:0, attempted:0, submitted:0, in_progress:0,
    retryable:0, skipped:0, errors:0,
  };
  if (dispatchPaused) {
    walletAutoDispatch.skipped = 1;
    eteCubacelAutoDispatch.skipped = 1;
    transferCupAutoDispatch.skipped = 1;
  } else {
    try {
      walletAutoDispatch = await dispatchPendingWalletOrders(Math.min(3, limit));
    } catch (walletQueueError) {
      walletAutoDispatch.errors++;
      console.error("Wallet auto-dispatch queue lookup failed:",
        walletQueueError instanceof Error ? walletQueueError.message : "unknown error");
    }

    try {
      eteCubacelAutoDispatch = await dispatchPendingEtecsaOrders(Math.min(3, limit));
    } catch (eteQueueError) {
      eteCubacelAutoDispatch.errors++;
      console.error("Cubacel auto-dispatch queue lookup failed:",
        eteQueueError instanceof Error ? eteQueueError.message : "unknown error");
    }

    try {
      transferCupAutoDispatch = await dispatchPendingTransferCupOrders(Math.min(3, limit));
    } catch (transferQueueError) {
      transferCupAutoDispatch.errors++;
      console.error("BANDEC transfer auto-dispatch queue lookup failed:",
        transferQueueError instanceof Error ? transferQueueError.message : "unknown error");
    }
  }

  // EnZona is intentionally held: its notice does not identify the beneficiary
  // account. Do not query or dispatch EnZona orders until a bank-ledger signal is
  // implemented and validated independently of the payer's notification.
  const enzonaAutoDispatch = {
    checked:0, attempted:0, submitted:0, in_progress:0,
    retryable:0, skipped:0, errors:0,
    paused:true,
    reason:"enzona_bank_credit_not_verified",
  };

  // The deployed pg_cron job runs every minute; the 12-second cutoff prevents repeated checks within a tick.
  const cutoff = new Date(Date.now() - 12000).toISOString();
  const lookup = new URL(SUPABASE_URL + "/rest/v1/orders");
  lookup.searchParams.set("select","id");
  lookup.searchParams.set("central_one_order_id","not.is.null");
  lookup.searchParams.set("status","eq.processing");
  lookup.searchParams.set("central_one_status","in.(created,confirmed,processing,partially_completed,unknown,retryable,rejected)");
  lookup.searchParams.set("or","(central_one_checked_at.is.null,central_one_checked_at.lt." + cutoff + ")");
  lookup.searchParams.set("order","central_one_checked_at.asc.nullsfirst,created_at.asc");
  lookup.searchParams.set("limit",String(limit));

  const localResponse = await fetch(lookup, {
    headers: {
      apikey: SUPABASE_SERVICE_ROLE_KEY,
      Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
    },
    signal: AbortSignal.timeout(10000),
  });
  if (!localResponse.ok) {
    return reply(503,{error:"open_orders_lookup_failed",message:"No se pudieron consultar los pedidos pendientes de entrega."});
  }
  const rows = await localResponse.json().catch(() => []);
  const orderIds = Array.isArray(rows)
    ? rows.map((row: any) => String(row?.id || "")).filter((id: string) => /^[0-9a-f-]{36}$/i.test(id))
    : [];

  let cursor = 0;
  let completed = 0;
  let rejected = 0;
  let stillOpen = 0;
  let errors = 0;
  const worker = async () => {
    while (cursor < orderIds.length) {
      const index = cursor++;
      const orderId = orderIds[index];
      try {
        const result = await refreshOrder(orderId);
        const data = await result.json().catch(() => ({}));
        if (!result.ok || data?.ok !== true) {
          errors++;
          continue;
        }
        if (data.provider_status === "completed") completed++;
        else if (data.provider_status === "rejected") rejected++;
        else if (["created","confirmed","processing","partially_completed","unknown","retryable"].includes(String(data.provider_status))) stillOpen++;
        else errors++;
      } catch (_) {
        errors++;
      }
    }
  };

  await Promise.all(Array.from({length:Math.min(3,orderIds.length)},()=>worker()));
  return reply(dispatchControlReadFailed ? 503 : 200,{
    ok:!dispatchControlReadFailed,
    dispatch_paused: dispatchPaused,
    dispatch_pause_reason: dispatchControl?.reason ?? null,
    dispatch_control_unavailable: dispatchControlReadFailed,
    message: dispatchControlReadFailed
      ? "Se actualizaron los pedidos ya enviados, pero no se iniciaron nuevas recargas porque no se pudo comprobar la pausa de seguridad."
      : dispatchPaused
        ? "El despacho de nuevas recargas está pausado. Los pedidos ya enviados siguen consultándose."
        : undefined,
    checked:orderIds.length,
    delivered:completed,
    rejected,
    still_open:stillOpen,
    errors,
    wallet_auto_dispatch:walletAutoDispatch,
    ete_cubacel_auto_dispatch:eteCubacelAutoDispatch,
    transfer_cup_auto_dispatch:transferCupAutoDispatch,
    enzona_auto_dispatch:enzonaAutoDispatch,
    checked_at:new Date().toISOString(),
  });
}

Deno.serve(async (req: Request) => {
  if(req.method==="OPTIONS") return new Response("ok",{headers:corsHeaders});
  if(req.method!=="POST") return reply(405,{error:"method_not_allowed"});
  if(!SUPABASE_URL||!SUPABASE_ANON_KEY||!SUPABASE_SERVICE_ROLE_KEY) return reply(503,{error:"backend_not_configured"});
  try{
    const body=await req.json().catch(() => ({}));
    const action=body?.action;
    if(action==="sync_open_orders") return await syncOpenOrders(req,body);
    if(action==="dispatch_control_get"){
      const admin=await adminContext(req);
      const control=await serviceRpc("central_one_dispatch_control_get",{p_admin_id:admin.userId});
      if(!control||typeof control.paused!=="boolean") return reply(503,{error:"dispatch_control_unavailable"});
      return reply(200,{ok:true,...control});
    }
    if(action==="dispatch_control_set"){
      const admin=await adminContext(req);
      if(typeof body?.paused!=="boolean") return reply(400,{error:"invalid_pause_state",message:"Selecciona si deseas pausar o reanudar el despacho."});
      const reason=typeof body?.reason==="string"?body.reason.trim():"";
      if(body.paused && (reason.length<5 || reason.length>300)){
        return reply(400,{error:"invalid_pause_reason",message:"Explica el motivo de la pausa (entre 5 y 300 caracteres)."});
      }
      const control=await serviceRpc("central_one_dispatch_control_set",{
        p_admin_id:admin.userId,
        p_paused:body.paused,
        p_reason:body.paused?reason:null,
      });
      if(!control||typeof control.paused!=="boolean") return reply(503,{error:"dispatch_control_update_unconfirmed",message:"No se pudo confirmar el cambio del control de despacho."});
      return reply(200,{ok:true,...control});
    }
    const orderId=typeof body?.order_id==="string"?body.order_id:"";
    if(!/^[0-9a-f-]{36}$/i.test(orderId)) return reply(400,{error:"invalid_order_id",message:"El identificador del pedido no es válido."});
    if(action==="submit_wallet"){
      const customer=await customerContext(req);
      return await submitOrder(orderId,customer.userId,customer.userId);
    }
    const admin=await adminContext(req);
    if(action==="submit") return await submitOrder(orderId,admin.userId);
    if(action==="refresh") return await refreshOrder(orderId);
    return reply(400,{error:"unsupported_action",allowed_actions:["submit","submit_wallet","refresh","sync_open_orders","dispatch_control_get","dispatch_control_set"]});
  }catch(error){
    const status=Number((error as any)?.status)||400;
    return reply(status,{error:"central_one_order_failed",message:error instanceof Error?error.message:"No se pudo procesar la solicitud."});
  }
});
