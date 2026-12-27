import { resolveCentralOneBase } from "./central-one-endpoint.ts";

const PRODUCTION_SUPABASE = "https://kfllglkfncebpknnugnx.supabase.co";
const STAGING_SUPABASE = "https://kmotmgpzmeooznyymcxl.supabase.co";
const LIVE_PROVIDER = "https://portal.centraloneglobal.com/api/v1";

Deno.test("production retains the official Central One endpoint by default", () => {
  if (resolveCentralOneBase(PRODUCTION_SUPABASE, "") !== LIVE_PROVIDER) {
    throw new Error("Production should retain the existing official provider endpoint.");
  }
});

Deno.test("staging has no provider endpoint by default", () => {
  if (resolveCentralOneBase(STAGING_SUPABASE, "") !== "") {
    throw new Error("Staging must stay disconnected from the real provider by default.");
  }
});

Deno.test("staging refuses the live Central One domain and its subdomains", () => {
  for (const url of [
    LIVE_PROVIDER,
    "https://api.centraloneglobal.com/api/v1",
    "https://portal.centraloneglobal.com./api/v1",
  ]) {
    if (resolveCentralOneBase(STAGING_SUPABASE, url) !== "") {
      throw new Error("Staging accepted the live provider domain: " + url);
    }
  }
});

Deno.test("staging accepts a dedicated HTTPS mock/sandbox and normalizes its path", () => {
  const result = resolveCentralOneBase(STAGING_SUPABASE, "https://central-one-mock.example.test/api/v1///");
  if (result !== "https://central-one-mock.example.test/api/v1") {
    throw new Error("Unexpected staging sandbox URL: " + result);
  }
});

Deno.test("rejects HTTP, URL credentials, query strings and fragments", () => {
  const unsafe = [
    "http://central-one-mock.example.test/api/v1",
    "https://user:password@central-one-mock.example.test/api/v1",
    "https://central-one-mock.example.test/api/v1?token=x",
    "https://central-one-mock.example.test/api/v1#fragment",
  ];
  for (const url of unsafe) {
    if (resolveCentralOneBase(STAGING_SUPABASE, url) !== "") {
      throw new Error("Accepted an unsafe provider URL: " + url);
    }
  }
});

Deno.test("production may explicitly select an approved alternate HTTPS sandbox", () => {
  const sandbox = "https://central-one-sandbox.example.test/v1";
  if (resolveCentralOneBase(PRODUCTION_SUPABASE, sandbox) !== sandbox) {
    throw new Error("Production override should be respected when explicitly configured.");
  }
});
