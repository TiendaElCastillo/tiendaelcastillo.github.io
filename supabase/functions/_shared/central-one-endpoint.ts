const PRODUCTION_SUPABASE_HOST = "kfllglkfncebpknnugnx.supabase.co";
const CENTRAL_ONE_PRODUCTION_BASE = "https://portal.centraloneglobal.com/api/v1";
const CENTRAL_ONE_DOMAIN = "centraloneglobal.com";

/**
 * Resolve the provider endpoint without allowing a staging Supabase project
 * to call Central One's live domain.
 *
 * Production keeps its existing official endpoint by default. Every other
 * environment must explicitly configure a separate HTTPS sandbox/mock URL.
 * An empty string means provider calls must stay disabled.
 */
export function resolveCentralOneBase(
  supabaseUrl: string,
  configuredBase: string | null | undefined,
): string {
  let projectHost = "";
  try {
    projectHost = new URL(supabaseUrl).hostname.toLowerCase().replace(/\.$/, "");
  } catch {
    return "";
  }

  const isProductionProject = projectHost === PRODUCTION_SUPABASE_HOST;
  const configured = String(configuredBase ?? "").trim();
  if (!configured) {
    return isProductionProject ? CENTRAL_ONE_PRODUCTION_BASE : "";
  }

  let target: URL;
  try {
    target = new URL(configured);
  } catch {
    return "";
  }

  if (target.protocol !== "https:" || target.username || target.password || target.search || target.hash) {
    return "";
  }

  const targetHost = target.hostname.toLowerCase().replace(/\.$/, "");
  const isLiveCentralOneDomain =
    targetHost === CENTRAL_ONE_DOMAIN || targetHost.endsWith("." + CENTRAL_ONE_DOMAIN);

  // Staging must never be able to target the real supplier, even if a secret
  // is accidentally copied from production.
  if (!isProductionProject && isLiveCentralOneDomain) {
    return "";
  }

  const path = target.pathname.replace(/\/+$/, "");
  return target.origin + (path || "");
}
