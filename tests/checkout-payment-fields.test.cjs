"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.join(__dirname, "..");
const indexHtml = fs.readFileSync(path.join(root, "index.html"), "utf8");
const migration = fs.readFileSync(
  path.join(root, "supabase/migrations/20270101190000_capture_manual_payment_operation_context.sql"),
  "utf8"
);

function sourceBetween(source, start, end) {
  const from = source.indexOf(start);
  assert.ok(from >= 0, "No se encontró " + start);
  const to = source.indexOf(end, from + start.length);
  assert.ok(to > from, "No se encontró el cierre de " + start);
  return source.slice(from, to);
}

const paymentDetails = sourceBetween(
  indexHtml,
  '<div id="checkoutPaymentDetails"',
  '<div id="checkoutStageDone"'
);

test("el formulario de pago conserva IDs únicos y no añade campos operativos no solicitados", () => {
  const ids = [...paymentDetails.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
  const duplicates = [...new Set(ids.filter((id, index) => ids.indexOf(id) !== index))];
  assert.deepEqual(duplicates, [], "No puede haber IDs duplicados dentro del formulario de pago");
  for (const id of ["senderPhoneWrap", "senderPhoneLabel", "senderPhone", "senderPhoneHelp"]) {
    assert.equal(ids.filter(value => value === id).length, 1, id + " debe existir una sola vez");
  }
  assert.doesNotMatch(paymentDetails, /operationAt|operationSourceHint|operationReference|datetime-local|hora aproximada/i);
  assert.doesNotMatch(paymentDetails, /<\/div(?!>)/, "Todas las etiquetas div deben cerrarse correctamente");
  const orderedIds = ['id="paymentInstructions"', 'id="senderPhoneWrap"', 'id="referenceWrap"', 'id="proofWrap"']
    .map(marker => paymentDetails.indexOf(marker));
  assert.ok(orderedIds.every(index => index >= 0), "Instrucciones, campos necesarios y captura deben existir");
  assert.deepEqual(orderedIds, [...orderedIds].sort((a, b) => a - b),
    "Las instrucciones y los campos necesarios deben aparecer antes de la captura");
});

function makeField(id) {
  const classes = new Set();
  return {
    id,
    value: "",
    required: false,
    minLength: 0,
    maxLength: 0,
    placeholder: "",
    inputMode: "",
    textContent: "",
    dataset: {},
    previousElementSibling: { textContent: "" },
    addEventListener() {},
    classList: {
      toggle(name, force) {
        if (force) classes.add(name);
        else classes.delete(name);
      },
      add(name) { classes.add(name); },
      remove(name) { classes.delete(name); },
      contains(name) { return classes.has(name); }
    }
  };
}

function getPaymentFieldState(method, submethod = "") {
  const ids = [
    "paymentInstructions", "senderPhone", "senderPhoneWrap", "referenceWrap",
    "reference", "reportedAmountWrap", "reportedAmount", "proofWrap",
    "paymentProof", "referenceLabel", "referenceHelp", "senderPhoneLabel",
    "senderPhoneHelp", "proofLabel", "proofHelp", "payment"
  ];
  const fields = Object.fromEntries(ids.map(id => [id, makeField(id)]));
  fields.payment.value = method;
  const sandbox = {
    $: id => fields[id] || null,
    window: { updateCheckoutSubmitState() {} },
    checkoutLockedPaymentMethod: "",
    checkoutPaymentSubmethod: submethod,
    cubaMobileInputValue: value => value
  };
  const updateFields = sourceBetween(indexHtml, "function updatePaymentFields(){", "function paymentMethodAdminReadiness(");
  vm.runInNewContext(updateFields + "\nupdatePaymentFields();", sandbox);
  return {
    referenceVisible: !fields.referenceWrap.classList.contains("hidden"),
    referenceRequired: fields.reference.required,
    referenceMinLength: fields.reference.minLength,
    senderVisible: !fields.senderPhoneWrap.classList.contains("hidden"),
    senderRequired: fields.senderPhone.required,
    proofVisible: !fields.proofWrap.classList.contains("hidden"),
    proofRequired: fields.paymentProof.required
  };
}

test("cada método solicita únicamente los datos necesarios y su comprobante", () => {
  const cases = [
    { method: "Transferencia CUP", submethod: "transfermovil", expected: {
      referenceVisible: true, referenceRequired: true, referenceMinLength: 8,
      senderVisible: true, senderRequired: true, proofVisible: true, proofRequired: true
    }},
    { method: "Transferencia CUP", submethod: "enzona", expected: {
      referenceVisible: true, referenceRequired: true, referenceMinLength: 8,
      senderVisible: false, senderRequired: false, proofVisible: true, proofRequired: true
    }},
    { method: "Transferencia CUP", submethod: "mitransfer", expected: {
      referenceVisible: true, referenceRequired: true, referenceMinLength: 3,
      senderVisible: false, senderRequired: false, proofVisible: true, proofRequired: true
    }},
    { method: "Transferencia CUP", submethod: "banca_remota", expected: {
      referenceVisible: false, referenceRequired: false, referenceMinLength: 0,
      senderVisible: false, senderRequired: false, proofVisible: true, proofRequired: true
    }},
    { method: "Saldo móvil", expected: {
      referenceVisible: false, referenceRequired: false,
      senderVisible: true, senderRequired: true, proofVisible: true, proofRequired: true
    }},
    { method: "USDT", expected: {
      referenceVisible: true, referenceRequired: true, referenceMinLength: 64,
      senderVisible: false, senderRequired: false, proofVisible: true, proofRequired: true
    }},
    { method: "Saldo de Tienda El Castillo", expected: {
      referenceVisible: false, referenceRequired: false,
      senderVisible: false, senderRequired: false, proofVisible: false, proofRequired: false
    }}
  ];
  for (const item of cases) {
    const actual = getPaymentFieldState(item.method, item.submethod);
    for (const [key, value] of Object.entries(item.expected)) {
      assert.equal(actual[key], value, item.method + (item.submethod ? "/" + item.submethod : "") + " · " + key);
    }
  }
});

test("el checkout no solicita fecha/hora ni datos opcionales de origen o referencia", () => {
  assert.doesNotMatch(paymentDetails, /operationAt|operationSourceHint|operationReference|datetime-local|hora aproximada/i);
  assert.doesNotMatch(indexHtml, /Fecha y hora aproximada/);
});

test("la administración oculta campos adicionales nuevos y mantiene compatibilidad con datos históricos", () => {
  const helper = sourceBetween(indexHtml, "function adminOrderPaymentOperationDetailsHtml(order){", "function adminOrderPaymentVerificationGuideHtml(order){");
  assert.doesNotMatch(helper, /operation_at|Fecha y hora aproximada/);
  assert.match(helper, /details\.source_hint/);
  assert.match(helper, /details\.operation_reference/);
  assert.doesNotMatch(helper, /No indicado|No indicada/);
});


test("los detalles manuales se guardan separados de la referencia usada por la conciliación", () => {
  assert.match(migration, /ADD COLUMN IF NOT EXISTS payment_operation_details jsonb/);
  assert.match(migration, /private\.create_direct_order_with_payment_context/);
  assert.match(migration, /private\.create_direct_order_with_payment_proof\s*\(/);
  assert.match(migration, /SECURITY DEFINER\s+SET search_path = ''/);
  assert.match(migration, /SECURITY INVOKER\s+SET search_path = ''/);
  assert.match(migration, /GRANT EXECUTE[\s\S]+TO authenticated/);
  assert.match(migration, /FROM PUBLIC, anon/);
  assert.match(migration, /operation_at/);
  assert.match(migration, /source_hint/);
  assert.match(migration, /operation_reference/);
  assert.doesNotMatch(migration, /UPDATE public\.orders\s+SET\s+payment_reference/i,
    "La fecha, el origen y la referencia opcional de iPhone no deben mezclarse con payment_reference");
});
