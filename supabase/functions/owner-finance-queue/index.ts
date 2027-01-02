import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import {
  buildOwnerFinancialQueuePage,
  parseOwnerFinancialQueueRequest,
} from "../_shared/owner-financial-queue-service.mjs";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL") || "";
const SUPABASE_ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY") || "";
const SUPABASE_SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Max-Age": "86400",
  "Content-Type": "application/json; charset=utf-8",
};

function reply(status: number, payload: unknown) {
  return new Response(JSON.stringify(payload), { status, headers: corsHeaders });
}

async function readAdminId(req: Request): Promise<string> {
  if (!SUPABASE_URL || !SUPABASE_ANON_KEY) {
    throw Object.assign(new Error("service_unavailable"), { status: 503 });
  }

  const token = (req.headers.get("Authorization") || "").match(/^Bearer\s+(.+)$/i)?.[1];
  if (!token) throw Object.assign(new Error("authentication_required"), { status: 401 });

  const userResponse = await fetch(SUPABASE_URL + "/auth/v1/user", {
    headers: { apikey: SUPABASE_ANON_KEY, Authorization: "Bearer " + token },
    signal: AbortSignal.timeout(10000),
  });
  if (!userResponse.ok) {
    throw Object.assign(new Error("invalid_session"), { status: 401 });
  }

  const user = await userResponse.json();
  if (!user?.id || !UUID.test(String(user.id))) {
    throw Object.assign(new Error("invalid_session"), { status: 401 });
  }

  // Read the current server-controlled profile role; never authorize from
  // user_metadata or a role value supplied by the browser.
  const profileResponse = await fetch(
    SUPABASE_URL + "/rest/v1/profiles?id=eq." + encodeURIComponent(user.id) + "&select=role&limit=1",
    {
      headers: { apikey: SUPABASE_ANON_KEY, Authorization: "Bearer " + token },
      signal: AbortSignal.timeout(10000),
    },
  );
  if (!profileResponse.ok) {
    throw Object.assign(new Error("admin_check_unavailable"), { status: 503 });
  }

  const profiles = await profileResponse.json();
  if (profiles?.[0]?.role !== "admin") {
    throw Object.assign(new Error("admin_only"), { status: 403 });
  }
  return user.id as string;
}

async function readQueueSources(adminId: string, request: { limit: number; offset: number }) {
  if (!SUPABASE_SERVICE_ROLE_KEY) {
    throw Object.assign(new Error("service_unavailable"), { status: 503 });
  }

  // The database RPC is deliberately callable only with service_role. Its SQL
  // contract checks the live admin profile again and reads existing private
  // event inboxes without exposing those tables through PostgREST.
  const response = await fetch(
    SUPABASE_URL + "/rest/v1/rpc/owner_finance_direct_payment_queue_sources_v1",
    {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        apikey: SUPABASE_SERVICE_ROLE_KEY,
        Authorization: "Bearer " + SUPABASE_SERVICE_ROLE_KEY,
      },
      body: JSON.stringify({
        p_admin_id: adminId,
        p_limit: request.limit,
        p_offset: request.offset,
      }),
      signal: AbortSignal.timeout(15000),
    },
  );

  if (!response.ok) {
    // Do not return database errors, function details, source rows or credentials.
    throw Object.assign(new Error("queue_source_unavailable"), { status: 503 });
  }
  return await response.json();
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (req.method !== "POST") return reply(405, { error: "method_not_allowed" });

  try {
    const adminId = await readAdminId(req);
    const declaredLength = Number(req.headers.get("content-length") || 0);
    if (Number.isFinite(declaredLength) && declaredLength > 4096) {
      return reply(413, { error: "request_too_large" });
    }

    const rawBody = await req.text();
    if (new TextEncoder().encode(rawBody).byteLength > 4096) {
      return reply(413, { error: "request_too_large" });
    }

    let body: unknown = {};
    if (rawBody.trim()) {
      try {
        body = JSON.parse(rawBody);
      } catch {
        return reply(400, { error: "invalid_json" });
      }
    }

    const parsed = parseOwnerFinancialQueueRequest(body);
    if (!parsed.ok) return reply(400, { error: parsed.error });

    const sources = await readQueueSources(adminId, {
      limit: parsed.limit,
      offset: parsed.offset,
    });
    const data = buildOwnerFinancialQueuePage(sources, parsed);
    return reply(200, { ok: true, data });
  } catch (error) {
    const status = Number((error as { status?: number })?.status);
    const safeStatus = Number.isInteger(status) && status >= 400 && status <= 599 ? status : 503;
    const safeError = error instanceof Error && [
      "authentication_required",
      "invalid_session",
      "admin_check_unavailable",
      "admin_only",
      "service_unavailable",
      "queue_source_unavailable",
    ].includes(error.message) ? error.message : "queue_unavailable";
    return reply(safeStatus, { error: safeError });
  }
});
