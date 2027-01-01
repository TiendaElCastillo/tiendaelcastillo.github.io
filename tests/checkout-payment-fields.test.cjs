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

test("el formulario de pago tiene identificadores únicos y un orden DOM coherente", () => {
  const ids = [...paymentDetails.matchAll(/\bid="([^"]+)"/g)].map(match => match[1]);
  const duplicates = [...new Set(ids.filter((id, index) => ids.indexOf(id) !== index))];
  assert.deepEqual(duplicates, [], "No puede haber IDs duplicados dentro del formulario de pago");

  for (const id of [
    "senderPhoneWrap", "senderPhoneLabel", "senderPhone", "senderPhoneHelp",
    "operationAtWrap", "operationAt", "operationSourceHintWrap",
    "operationSourceHint", "operationReferenceWrap", "operationReference"
  ]) {
    assert.equal(ids.filter(value => value === id).length, 1, id + " debe existir una sola vez");
  }

  assert.doesNotMatch(paymentDetails, /<\/div(?!>)/, "Todas las etiquetas div deben cerrarse correctamente");
  const orderedIds = [
    'id="paymentInstructions"',
    'id="senderPhoneWrap"',
    'id="referenceWrap"',
    'id="operationAtWrap"',
    'id="operationSourceHintWrap"',
    'id="operationReferenceWrap"',
    'id="proofWrap"'
  ].map(marker => paymentDetails.indexOf(marker));
  assert.ok(orderedIds.every(index => index >= 0), "Todos los grupos de pago deben existir");
  assert.deepEqual(orderedIds, [...orderedIds].sort((a, b) => a - b),
    "Instrucciones, datos específicos, contexto manual y captura deben aparecer en ese orden");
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
    "senderPhoneHelp", "proofLabel", "proofHelp", "payment",
    "operationAtWrap", "operationAt", "operationAtLabel", "operationAtHelp",
    "operationSourceHintWrap", "operationSourceHint", "operationSourceHintLabel",
    "operationSourceHintHelp", "operationReferenceWrap", "operationReference",
    "operationReferenceLabel", "operationReferenceHelp"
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
  const updateFields = sourceBetween(
    indexHtml,
    "function updatePaymentFields(){",
    "function paymentMethodAdminReadiness("
  );
  vm.runInNewContext(updateFields + "\nupdatePaymentFields();", sandbox);
  return {
    referenceVisible: !fields.referenceWrap.classList.contains("hidden"),
    referenceRequired: fields.reference.required,
    referenceMinLength: fields.reference.minLength,
    senderVisible: !fields.senderPhoneWrap.classList.contains("hidden"),
    senderRequired: fields.senderPhone.required,
    operationTimeVisible: !fields.operationAtWrap.classList.contains("hidden"),
    operationTimeRequired: fields.operationAt.required,
    sourceHintVisible: !fields.operationSourceHintWrap.classList.contains("hidden"),
    operationReferenceVisible: !fields.operationReferenceWrap.classList.contains("hidden"),
    proofVisible: !fields.proofWrap.classList.contains("hidden"),
    proofRequired: fields.paymentProof.required,
    referenceLabel: fields.referenceLabel.textContent,
    proofLabel: fields.proofLabel.textContent
  };
}

test("cada método solicita solo sus campos, y Coronas no pide datos de pago externo", () => {
  const cases = [
    {
      method: "Transferencia CUP", submethod: "transfermovil",
      expected: {
        referenceVisible: true, referenceRequired: true, referenceMinLength: 8,
        senderVisible: true, senderRequired: true,
        operationTimeVisible: false, operationTimeRequired: false,
        sourceHintVisible: false, operationReferenceVisible: false,
        proofVisible: true, proofRequired: true
      }
    },
    {
      method: "Transferencia CUP", submethod: "enzona",
      expected: {
        referenceVisible: true, referenceRequired: true, referenceMinLength: 8,
        senderVisible: false, senderRequired: false,
        operationTimeVisible: true, operationTimeRequired: true,
        sourceHintVisible: false, operationReferenceVisible: false,
        proofVisible: true, proofRequired: true
      }
    },
    {
      method: "Transferencia CUP", submethod: "mitransfer",
      expected: {
        referenceVisible: true, referenceRequired: true, referenceMinLength: 3,
        senderVisible: false, senderRequired: false,
        operationTimeVisible: true, operationTimeRequired: true,
        sourceHintVisible: true, operationReferenceVisible: false,
        proofVisible: true, proofRequired: true
      }
    },
    {
      method: "Transferencia CUP", submethod: "banca_remota",
      expected: {
        referenceVisible: false, referenceRequired: false, referenceMinLength: 0,
        senderVisible: false, senderRequired: false,
        operationTimeVisible: true, operationTimeRequired: true,
        sourceHintVisible: true, operationReferenceVisible: true,
        proofVisible: true, proofRequired: true
      }
    },
    {
      method: "Saldo móvil",
      expected: {
        referenceVisible: false, referenceRequired: false,
        senderVisible: true, senderRequired: true,
        operationTimeVisible: false, operationTimeRequired: false,
        sourceHintVisible: false, operationReferenceVisible: false,
        proofVisible: true, proofRequired: true
      }
    },
    {
      method: "USDT",
      expected: {
        referenceVisible: true, referenceRequired: true, referenceMinLength: 64,
        senderVisible: false, senderRequired: false,
        operationTimeVisible: false, operationTimeRequired: false,
        sourceHintVisible: false, operationReferenceVisible: false,
        proofVisible: true, proofRequired: true
      }
    },
    {
      method: "Saldo de Tienda El Castillo",
      expected: {
        referenceVisible: false, referenceRequired: false,
        senderVisible: false, senderRequired: false,
        operationTimeVisible: false, operationTimeRequired: false,
        sourceHintVisible: false, operationReferenceVisible: false,
        proofVisible: false, proofRequired: false
      }
    }
  ];

  for (const item of cases) {
    const actual = getPaymentFieldState(item.method, item.submethod);
    for (const [key, value] of Object.entries(item.expected)) {
      assert.equal(actual[key], value, item.method + (item.submethod ? "/" + item.submethod : "") + " · " + key);
    }
  }
});

test("la fecha y hora escrita se convierte a hora real de Cuba, no a la zona del teléfono", () => {
  const conversion = sourceBetween(
    indexHtml,
    "function checkoutCubaLocalDateTimeToIso(value){",
    "function getCheckoutPaymentOperationContext("
  );
  const sandbox = { Intl, Date, window: {} };
  const winter = vm.runInNewContext(conversion + "\ncheckoutCubaLocalDateTimeToIso('2027-01-01T12:00');", sandbox);
  const summer = vm.runInNewContext(conversion + "\ncheckoutCubaLocalDateTimeToIso('2027-07-01T12:00');", sandbox);
  assert.equal(winter, "2027-01-01T17:00:00.000Z");
  assert.equal(summer, "2027-07-01T16:00:00.000Z");
  assert.equal(vm.runInNewContext(conversion + "\ncheckoutCubaLocalDateTimeToIso('fecha-inválida');", sandbox), null);
});

test("la ficha administrativa muestra la hora y los datos parciales guardados", () => {
  assert.match(indexHtml, /function adminOrderPaymentOperationDetailsHtml\(order\)/);
  assert.match(indexHtml, /order\.payment_operation_details/);
  assert.match(indexHtml, /timeZone:"America\/Havana"/);
  assert.match(indexHtml, /adminOrderPaymentOperationDetailsHtml\(o\)/);
  assert.match(indexHtml, /Fecha y hora aproximada/);
  assert.match(indexHtml, /Dato parcial del origen/);
  assert.match(indexHtml, /Referencia visible de iPhone/);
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
