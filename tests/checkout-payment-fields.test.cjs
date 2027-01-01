"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.join(__dirname, "..");
const indexHtml = fs.readFileSync(path.join(root, "index.html"), "utf8");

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

  for (const id of ["senderPhoneWrap", "senderPhoneLabel", "senderPhone", "senderPhoneHelp"]) {
    assert.equal(ids.filter(value => value === id).length, 1, id + " debe existir una sola vez");
  }

  assert.doesNotMatch(paymentDetails, /<\/div(?!>)/, "Todas las etiquetas div deben cerrarse correctamente");
  const instructionsIndex = paymentDetails.indexOf('id="paymentInstructions"');
  const senderIndex = paymentDetails.indexOf('id="senderPhoneWrap"');
  const referenceIndex = paymentDetails.indexOf('id="referenceWrap"');
  const proofIndex = paymentDetails.indexOf('id="proofWrap"');
  assert.ok(instructionsIndex >= 0 && senderIndex > instructionsIndex,
    "Las instrucciones deben aparecer antes del campo de teléfono remitente");
  assert.ok(referenceIndex > senderIndex && proofIndex > referenceIndex,
    "Los datos solicitados y la captura deben quedar agrupados después de las instrucciones");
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
    proofVisible: !fields.proofWrap.classList.contains("hidden"),
    proofRequired: fields.paymentProof.required,
    referenceLabel: fields.referenceLabel.textContent,
    proofLabel: fields.proofLabel.textContent
  };
}

test("cada método externo solicita solo los datos acordados y Coronas no pide comprobante externo", () => {
  const cases = [
    {
      method: "Transferencia CUP", submethod: "transfermovil",
      expected: { referenceVisible: true, referenceRequired: true, referenceMinLength: 8, senderVisible: true, senderRequired: true, proofVisible: true, proofRequired: true }
    },
    {
      method: "Transferencia CUP", submethod: "enzona",
      expected: { referenceVisible: true, referenceRequired: true, referenceMinLength: 8, senderVisible: false, senderRequired: false, proofVisible: true, proofRequired: true }
    },
    {
      method: "Transferencia CUP", submethod: "mitransfer",
      expected: { referenceVisible: true, referenceRequired: true, referenceMinLength: 3, senderVisible: false, senderRequired: false, proofVisible: true, proofRequired: true }
    },
    {
      method: "Transferencia CUP", submethod: "banca_remota",
      expected: { referenceVisible: false, referenceRequired: false, referenceMinLength: 0, senderVisible: false, senderRequired: false, proofVisible: true, proofRequired: true }
    },
    {
      method: "Saldo móvil",
      expected: { referenceVisible: false, referenceRequired: false, senderVisible: true, senderRequired: true, proofVisible: true, proofRequired: true }
    },
    {
      method: "USDT",
      expected: { referenceVisible: true, referenceRequired: true, referenceMinLength: 64, senderVisible: false, senderRequired: false, proofVisible: true, proofRequired: true }
    },
    {
      method: "Saldo de Tienda El Castillo",
      expected: { referenceVisible: false, referenceRequired: false, senderVisible: false, senderRequired: false, proofVisible: false, proofRequired: false }
    }
  ];

  for (const item of cases) {
    const actual = getPaymentFieldState(item.method, item.submethod);
    for (const [key, value] of Object.entries(item.expected)) {
      assert.equal(actual[key], value, item.method + (item.submethod ? "/" + item.submethod : "") + " · " + key);
    }
  }
});
