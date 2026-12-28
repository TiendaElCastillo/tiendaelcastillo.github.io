const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const indexHtml = fs.readFileSync(path.join(root, "index.html"), "utf8");
const adminPanel = fs.readFileSync(path.join(root, "assets/admin-panel.js"), "utf8");
const checkoutReliability = fs.readFileSync(path.join(root, "assets/checkout-reliability.js"), "utf8");
const manualMethodsMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261228120000_activate_manual_cup_methods_owner_requirements.sql"), "utf8");
const senderPhoneMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261228170000_require_transfermovil_sender_phone.sql"), "utf8");
const proofUploadTest = fs.readFileSync(path.join(root, "tests/direct-proof-staging.test.cjs"), "utf8");
const manualReviewMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261226150000_secure_manual_payment_review_and_block_auto_override.sql"), "utf8");

function sourceBetween(source, start, end) {
  const a = source.indexOf(start);
  assert.ok(a >= 0, "No se encontró " + start);
  const b = source.indexOf(end, a + start.length);
  assert.ok(b > a, "No se encontró el cierre de " + start);
  return source.slice(a, b);
}

test("EnZona muestra tarjeta, móvil de confirmación y exige referencia y captura sin recortar", () => {
  const instructions = sourceBetween(indexHtml, "function updatePaymentInstructions(){", "function previewPaymentProof(){");
  const fields = sourceBetween(indexHtml, "function updatePaymentFields(){", "function renderPaymentMethodAdmin(){");
  const ready = sourceBetween(indexHtml, "function isTransferCupSubmethodReady(value){", "\nfunction renderTransferCupSubmethods()");
  assert.match(instructions, /Cuenta o tarjeta receptora EnZona/);
  assert.match(instructions, /Móvil a confirmar en EnZona/);
  assert.match(instructions, /Móvil a confirmar/);
  assert.match(instructions, /número de transferencia/i);
  assert.match(instructions, /captura completa y sin recortar/i);
  assert.match(fields, /N\.º de operación EnZona \(obligatorio\)/);
  assert.match(fields, /Captura completa del mensaje de confirmación EnZona \(obligatoria\)/);
  assert.match(ready, /n[uú]mero de transferencia/i);
  assert.match(ready, /captura/i);
  assert.match(ready, /sin recortar/i);
  assert.match(manualMethodsMigration, /Móvil a confirmar: 51884050/);
  assert.match(manualMethodsMigration, /Tarjeta receptora: 9234-0699-9730-2710/);
});

test("iPhone solo muestra tarjeta e importe y exige únicamente la captura", () => {
  const instructions = sourceBetween(indexHtml, "function updatePaymentInstructions(){", "function previewPaymentProof(){");
  const start = instructions.indexOf('}else if(isCup&&submethod==="banca_remota"){');
  const end = instructions.indexOf('}else if(name==="Saldo móvil"){', start);
  assert.ok(start >= 0 && end > start, "No se encontró el bloque de iPhone");
  const iphone = instructions.slice(start, end);
  assert.match(iphone, /Tarjeta receptora/);
  assert.match(iphone, /Importe exacto a pagar/);
  assert.match(iphone, /captura que demuestre que realizaste la transferencia/i);
  assert.doesNotMatch(iphone, /n[uú]mero de transferencia|móvil remitente|aplicación para pagar|pantalla final/i);

  const fields = sourceBetween(indexHtml, "function updatePaymentFields(){", "function renderPaymentMethodAdmin(){");
  assert.match(fields, /submethod==="banca_remota"\?"Captura que demuestre que realizaste el pago \(obligatoria\)"/);
  assert.match(fields, /iPhone no pide número de transferencia ni referencia/);
  assert.match(manualMethodsMigration, /No se solicita número de operación ni móvil remitente/);
});

test("MiTransfer muestra su móvil receptor y exige número de transferencia y captura", () => {
  const instructions = sourceBetween(indexHtml, "function updatePaymentInstructions(){", "function previewPaymentProof(){");
  const fields = sourceBetween(indexHtml, "function updatePaymentFields(){", "function renderPaymentMethodAdmin(){");
  const ready = sourceBetween(indexHtml, "function isTransferCupSubmethodReady(value){", "\nfunction renderTransferCupSubmethods()");
  assert.match(instructions, /Número de teléfono de la Bolsa MiTransfer/);
  assert.match(instructions, /56923122/);
  assert.match(instructions, /número de transferencia/i);
  assert.match(fields, /N\.º de transferencia MiTransfer \(obligatorio\)/);
  assert.match(ready, /n[uú]mero de transferencia/i);
  assert.match(manualMethodsMigration, /Número de teléfono de destino: 56923122/);
});

test("Transfermóvil exige el móvil remitente en la interfaz, el checkout y Supabase", () => {
  const fields = sourceBetween(indexHtml, "function updatePaymentFields(){", "function renderPaymentMethodAdmin(){");
  const uploadFlow = sourceBetween(indexHtml, "async function uploadAndCreateDirectOrderWithProof(args){", "\nfunction getWalletRequestIdentity");
  assert.match(fields, /\$\("senderPhone"\)\.required=!isWallet&&\(isMobile\|\|\(isTransfer&&submethod==="transfermovil"\)\)/);
  assert.match(fields, /móvil desde el que realizaste la transferencia \(obligatorio\)/);
  assert.match(uploadFlow, /paymentSubmethod==="transfermovil"&&!nationalPhone/);
  assert.match(adminPanel, /const needsSender=method==="Saldo móvil"\|\|\(hasCupSubmethod&&cupSubmethod==="transfermovil"\)/);
  assert.match(checkoutReliability, /cupSubmethod==="transfermovil"&&!national/);
  assert.match(senderPhoneMigration, /v_phone_digits !~ '\^53\[56\]\[0-9\]\{7\}\$'/);
  assert.match(senderPhoneMigration, /AND v_sender_digits !~ '\^53\[56\]\[0-9\]\{7\}\$'/);
});

test("los tres métodos nuevos son manuales y no se confunden con Transfermóvil automático", () => {
  assert.match(manualMethodsMigration, /Revisión manual en menos de 10 minutos/);
  assert.match(manualMethodsMigration, /payment_submethod NOT IN/);
  assert.match(manualReviewMigration, /CREATE OR REPLACE FUNCTION public.admin_update_order_status/);
  assert.match(manualReviewMigration, /Este método requiere confirmación manual de un administrador autenticado/);
  assert.match(manualMethodsMigration, /create_direct_order_with_payment_proof/);
  assert.match(indexHtml, /Automático: el sistema comprobará el aviso PAGOxMOVIL/);
  assert.match(indexHtml, /Revisión en menos de 10 minutos/);
});

test("la captura debe llegar y verificarse antes de crear el pedido", () => {
  assert.match(proofUploadTest, /sube y verifica la captura antes de crear el pedido/i);
  assert.match(proofUploadTest, /castleUploadProofBinary/);
  assert.match(proofUploadTest, /create_direct_order_with_payment_proof/);
});
