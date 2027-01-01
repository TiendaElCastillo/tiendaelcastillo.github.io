"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.join(__dirname, "..");
const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
const serviceWorker = fs.readFileSync(path.join(root, "sw.js"), "utf8");
const paymentContextMigration = fs.readFileSync(path.join(root, "supabase/migrations/20270101194705_allow_manual_cup_without_operation_time.sql"), "utf8");

function sourceBetween(source, start, end) {
  const from = source.indexOf(start);
  assert.ok(from >= 0, "No se encontró " + start);
  const to = source.indexOf(end, from + start.length);
  assert.ok(to > from, "No se encontró el final de " + start);
  return source.slice(from, to);
}

test("el checkout ya no solicita ni muestra fecha u hora aproximada en ningún método", () => {
  const form = sourceBetween(html, '<div id="checkoutPaymentDetails"', '<div id="checkoutStageDone"');
  const paymentValidation = sourceBetween(
    fs.readFileSync(path.join(root, "assets/checkout-reliability.js"), "utf8"),
    "function validateCheckout(){",
    "const originalPlaceOrder="
  );
  const adminDetails = sourceBetween(
    html,
    "function adminOrderPaymentOperationDetailsHtml(order){",
    "function adminOrderPaymentVerificationGuideHtml(order){"
  );

  assert.doesNotMatch(form, /operationAt|operation_at|datetime-local|hora aproximada|Fecha y hora/i);
  assert.doesNotMatch(paymentValidation, /operationAt|operation_at|datetime-local|hora aproximada|Fecha y hora/i);
  assert.doesNotMatch(adminDetails, /operation_at|operationAt|hora aproximada|Fecha y hora/i);
  assert.doesNotMatch(html, /Fecha y hora aproximada/);
});

test("el checkout elimina todas las ilustraciones SVG inventadas de los submétodos", () => {
  assert.doesNotMatch(html, /paymentGuideHtml|class="payment-guide"|(?:transfermovil|enzona|mitransfer|iphone)-guide\.svg/i);
  for (const guide of ["transfermovil-guide.svg", "enzona-guide.svg", "mitransfer-guide.svg", "iphone-guide.svg"]) {
    assert.equal(serviceWorker.includes("assets/payment-guides/" + guide), false, guide + " no debe precargarse");
  }
});

test("el asistente de Transfermóvil muestra las dos capturas reales y ningún otro método recibe esas fotos", () => {
  const helper = sourceBetween(
    html,
    "function transfermovilCheckoutPhotosHtml(submethod){",
    "function previewPaymentProof(){"
  );
  const render = vm.runInNewContext(
    helper + "\n({transfer:transfermovilCheckoutPhotosHtml('transfermovil'), enzona:transfermovilCheckoutPhotosHtml('enzona'), mitransfer:transfermovilCheckoutPhotosHtml('mitransfer'), iphone:transfermovilCheckoutPhotosHtml('banca_remota')})",
    { clean: value => String(value) }
  );

  assert.ok(render.transfer.includes("transfermovil-before-payment.jpg"));
  assert.ok(render.transfer.includes("transfermovil-transaction-number.jpg"));
  assert.equal(render.transfer.split("<img").length - 1, 2);
  assert.match(render.transfer, /width="1080"/);
  assert.match(render.transfer, /height="1448"/);
  assert.match(render.transfer, /height="810"/);
  for (const [method, markup] of Object.entries(render)) {
    if (method !== "transfer") {
      assert.equal(markup, "", method + " no debe mostrar fotos de Transfermóvil");
    }
  }
});

test("el RPC mantiene compatibilidad histórica pero el checkout no envía datos auxiliares nuevos", () => {
  const upload = sourceBetween(
    html,
    "async function uploadAndCreateDirectOrderWithProof(args){",
    "function getWalletRequestIdentity("
  );
  const form = sourceBetween(html, '<div id="checkoutPaymentDetails"', '<div id="checkoutStageDone"');
  assert.match(upload, /create_direct_order_with_payment_context/);
  assert.match(upload, /p_operation_at:\s*null/);
  assert.match(upload, /p_source_hint:\s*null/);
  assert.match(upload, /p_operation_reference:\s*null/);
  assert.doesNotMatch(form, /operationSourceHint|operationReference|operationAt/);
  assert.doesNotMatch(upload, /sourceHint|operationReference|operationAt/);
});


test("el RPC permite comprobantes manuales sin hora y conserva seguridad y detalles históricos", () => {
  assert.doesNotMatch(paymentContextMigration, /IF p_operation_at IS NULL/i);
  assert.match(paymentContextMigration, /IF p_operation_at IS NOT NULL\s+AND p_operation_at > now\(\) \+ interval '5 minutes'/i);
  assert.match(paymentContextMigration, /IF v_context = '\{\}'::jsonb THEN/i);
  assert.match(paymentContextMigration, /CREATE OR REPLACE FUNCTION private\.create_direct_order_with_payment_context/i);
  assert.match(paymentContextMigration, /SECURITY DEFINER/i);
  assert.match(paymentContextMigration, /SET search_path = ''/i);
  assert.match(paymentContextMigration, /REVOKE ALL ON FUNCTION private\.create_direct_order_with_payment_context[\s\S]*FROM PUBLIC, anon/i);
  assert.match(paymentContextMigration, /GRANT EXECUTE ON FUNCTION private\.create_direct_order_with_payment_context[\s\S]*TO authenticated/i);
});
