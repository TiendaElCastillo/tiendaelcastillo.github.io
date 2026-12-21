const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
const serviceWorker = fs.readFileSync(path.join(root, "sw.js"), "utf8");
const migrationPath = path.join(root, "supabase/migrations/20261221190000_silent_signup_bot_protection.sql");
const migration = fs.readFileSync(migrationPath, "utf8");
const legacyConfirmationPath = path.join(root, "supabase/migrations/20261221191000_autoconfirm_legacy_email_accounts.sql");
const legacyConfirmationMigration = fs.readFileSync(legacyConfirmationPath, "utf8");

function section(start, end) {
  const startAt = html.indexOf(start);
  assert.notEqual(startAt, -1, "No se encontró el bloque: " + start);
  const endAt = html.indexOf(end, startAt + start.length);
  assert.notEqual(endAt, -1, "No se encontró el final del bloque: " + end);
  return html.slice(startAt, endAt);
}

test("el formulario de acceso no carga Cloudflare ni muestra un CAPTCHA", () => {
  assert.doesNotMatch(html, /turnstile|captchaToken|castleCaptcha|castleTurnstile|challenges\.cloudflare\.com/i);
  assert.doesNotMatch(html, /id="castleTurnstile"|class="field auth-captcha-field"/);
  assert.match(html, /id="authSubmit"/);
});

test("el inicio de sesión de clientes existentes no espera validaciones visuales", () => {
  const login = section("async function login(){", "async function openStore(user){");
  assert.match(login, /db\.auth\.signInWithPassword\(\{email,password\}\)/);
  assert.doesNotMatch(login, /captcha|turnstile|cloudflare/i);
  assert.match(login, /await openStore\(data\.user\)/);
});

test("el registro conserva nombre, correo y contraseña y agrega señales silenciosas anti-bots", () => {
  const register = section("async function register(){", "function showEmailConfirmationHelp(message){");
  assert.match(register, /full_name:name/);
  assert.match(register, /castle_signup_device_id:castleSignupDeviceId\(\)/);
  assert.match(register, /castle_signup_elapsed_ms:/);
  assert.match(register, /castle_signup_website:/);
  assert.match(register, /options:\{data:signupMetadata/);
  assert.match(html, /id="castleSignupWebsite"/);
  assert.match(html, /localStorage\.getItem\(key\)/);
  assert.match(html, /crypto\.getRandomValues\(bytes\)/);
  assert.match(html, /if\(registering\)castleSignupFormStartedAt=Date\.now\(\)/);
  assert.doesNotMatch(register, /captcha|turnstile|cloudflare/i);
});

test("recuperación y reenvío no dependen de un CAPTCHA", () => {
  const recovery = section("async function sendPasswordRecovery(){", "async function saveRecoveredPassword(){");
  const resend = section("async function resendSignupConfirmation(){", "function showPasswordRecovery(){");
  assert.match(recovery, /resetPasswordForEmail\(email,\{redirectTo:/);
  assert.match(resend, /db\.auth\.resend\(\{type:"signup",email/);
  assert.doesNotMatch(recovery + resend, /captcha|turnstile|cloudflare/i);
});

test("la defensa del servidor detecta honeypots y limita una cuenta distinta por dispositivo en 10 minutos", () => {
  assert.match(migration, /private\.guard_customer_signup\(event jsonb\)/);
  assert.match(migration, /castle_signup_website/);
  assert.match(migration, /castle_signup_device_id/);
  assert.match(migration, /interval '10 minutes'/);
  assert.match(migration, /device_signup_cooldown/);
  assert.match(migration, /signup_honeypot/);
  assert.match(migration, /supabase_auth_admin/);
});

test("la IP compartida no se bloquea por sí sola y se guarda como huella HMAC", () => {
  assert.match(migration, /extensions\.hmac/);
  assert.match(migration, /create extension if not exists pgcrypto with schema extensions/i);
  assert.match(migration, /create schema if not exists private/i);
  assert.match(migration, /ip_fingerprint/);
  assert.match(migration, /allowed_high_shared_ip_activity/);
  assert.doesNotMatch(migration, /if\s+v_ip_attempts\s*>?=\s*25\s+then\s+v_block_reason/i);
});

test("el hook falla de forma abierta ante un error interno para no dejar a clientes sin acceso", () => {
  assert.match(migration, /Fail open on an internal guard failure/);
  assert.match(migration, /return '\{\}'::jsonb/);
});

test("las cuentas antiguas pendientes de confirmar quedan habilitadas sin visitar Gmail", () => {
  assert.match(legacyConfirmationMigration, /auth_email_confirmation_backfill_audit/);
  assert.match(legacyConfirmationMigration, /coalesce\(u\.raw_app_meta_data->>'provider',''\)\s*=\s*'email'/);
  assert.match(legacyConfirmationMigration, /email_confirmed_at\s*=\s*coalesce/i);
  assert.match(legacyConfirmationMigration, /update auth\.users/i);
  assert.match(legacyConfirmationMigration, /email_confirmed_at is null/i);
});

test("el service worker renueva la caché para móviles que ya visitaron la tienda", () => {
  assert.match(serviceWorker, /shell-v226/);
  assert.doesNotMatch(serviceWorker, /shell-v225/);
});
