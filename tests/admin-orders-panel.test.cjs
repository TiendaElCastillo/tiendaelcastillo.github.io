const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.join(__dirname, "..");
const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
const css = fs.readFileSync(path.join(root, "assets/admin-panel.css"), "utf8");
const sw = fs.readFileSync(path.join(root, "sw.js"), "utf8");
const adminJs = fs.readFileSync(path.join(root, "assets/admin-panel.js"), "utf8");
const brandCss = fs.readFileSync(path.join(root, "assets/brand-identity.css"), "utf8");
const readerManifest = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/AndroidManifest.xml"), "utf8");
const readerMain = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/MainActivity.kt"), "utf8");
const readerListener = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/EtecsaNotificationListener.kt"), "utf8");
const readerResolver = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/SmsNotificationSourceResolver.kt"), "utf8");
const readerGradle = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/build.gradle.kts"), "utf8");
const cubacelApi = fs.readFileSync(path.join(root, "supabase/functions/ete-cubacel-api/index.ts"), "utf8");
const readerPairingMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261224205622_ete_cubacel_secure_automatic_payments.sql"), "utf8");
const enzonaReceiverMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261226140000_require_valid_enzona_receiver_details.sql"), "utf8");
const iphonePaymentMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261226160000_require_valid_iphone_payment_details.sql"), "utf8");
const adminPaymentReviewMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261226150000_secure_manual_payment_review_and_block_auto_override.sql"), "utf8");
const miTransferHoldMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261226170000_hold_mitransfer_until_flow_validated.sql"), "utf8");

const loadStart = html.indexOf("async function loadAllOrders(options={})");
const loadEnd = html.indexOf("async function logout()", loadStart);
assert.notEqual(loadStart, -1, "Debe existir loadAllOrders");
assert.notEqual(loadEnd, -1, "Debe existir el final de loadAllOrders");
const loader = html.slice(loadStart, loadEnd);

test("el panel consulta nombre y correo del cliente desde profiles", () => {
  assert.match(loader, /from\("profiles"\)\.select\("id,role,full_name,email"\)/);
  assert.match(loader, /accountProfileByUser\.set\(String\(profile\.id\),profile\)/);
  assert.match(loader, /customerFullName=String\(customerProfile\?\.full_name/);
});

test("el resumen separa al cliente de la tienda del jugador destino", () => {
  assert.match(loader, /<span>Cliente de la tienda<\/span>/);
  assert.match(loader, /<span>Jugador destino<\/span>/);
  assert.match(loader, /customerNameLabel/);
  assert.match(loader, /customerEmailHtml/);
});

test("las fichas empiezan cerradas y conservan el detalle completo", () => {
  assert.match(loader, /<details class="admin-order-collapsible">/);
  assert.match(loader, /<summary class="admin-order-summary">/);
  const summaryStart = loader.indexOf('<summary class="admin-order-summary">');
  const summaryEnd = loader.indexOf("</summary>", summaryStart);
  assert.notEqual(summaryEnd, -1, "El resumen debe cerrar correctamente");
  assert.doesNotMatch(loader.slice(summaryStart, summaryEnd), /<div\b/i, "El resumen debe usar contenido phrasing");
  assert.match(loader, /admin-order-expanded/);
  assert.match(loader, /Compara con el SMS que recibes/);
  assert.match(loader, /data-proof-preview/);
  assert.match(loader, /data-update-order/);
  assert.match(loader, /data-provider-submit/);
  assert.match(loader, /data-provider-refresh/);
});

test("solo puede permanecer abierta una tarjeta a la vez", () => {
  assert.match(loader, /details\.addEventListener\("toggle"/);
  assert.match(loader, /details\.admin-order-collapsible\[open\]/);
  assert.match(loader, /if\(other!==details\)other\.open=false/);
});

test("las clases visuales del resumen tienen ajustes móviles", () => {
  assert.match(css, /\.admin-order-summary-grid/);
  assert.match(css, /\.admin-order-summary-field\.is-customer/);
  assert.match(css, /@media\(max-width:480px\)[\s\S]*?\.admin-order-summary/);
  assert.match(css, /@media\(max-width:350px\)/);
});

test("la versión de estilos y caché se renueva junto con la página", () => {
  assert.match(html, /admin-panel\.css\?v=37/);
  assert.match(sw, /shell-v243/);
  assert.match(sw, /admin-panel\.css\?v=37/);
});


test("cada submétodo CUP tiene un recurso de marca local y conserva el estado seleccionado", () => {
  const choicesStart = html.indexOf("const transferCupSubmethodChoices=[");
  const choicesEnd = html.indexOf("function transferCupSubmethodLabel", choicesStart);
  assert.ok(choicesStart >= 0 && choicesEnd > choicesStart);
  const choices = html.slice(choicesStart, choicesEnd);
  for (const [id, file] of [
    ["transfermovil", "transfermovil.svg"],
    ["enzona", "enzona.svg"],
    ["mitransfer", "mitransfer.svg"],
    ["banca_remota", "iphone-device.svg"]
  ]) {
    assert.match(choices, new RegExp('id:"' + id + '".*?iconFile:"' + file + '"'));
    const svgPath = path.join(root, "assets", "payment-logos", file);
    assert.ok(fs.existsSync(svgPath), "Falta el icono local " + file);
    assert.match(fs.readFileSync(svgPath, "utf8"), /<svg[\s>]/);
  }
  assert.match(choices, /id:"banca_remota".*?label:"iPhone".*?brandVerified:false/);
  assert.match(html, /<option value="iPhone">iPhone<\/option>/);
  assert.match(html, /clean\(m\.name==="Hipone"\?"iPhone":m\.name\)/);
  assert.match(choices, /id:"transfermovil".*?brandVerified:true/);
  assert.match(choices, /id:"enzona".*?brandVerified:true/);
  assert.match(choices, /id:"mitransfer".*?brandVerified:true/);
  assert.match(html, /data-transfer-cup-submethod=.*item\.id/);
  assert.match(html, /aria-pressed=.*active\?"true":"false"/);
  assert.match(html, /checkout-method-selected/);
});

test("el resumen cerrado del pedido muestra importe, método CUP concreto y su identidad visual", () => {
  assert.match(loader, /adminOrderPaymentBrandHtml\(o,"admin-summary"\)/);
  assert.match(loader, /adminOrderPaymentReviewLabel\(o\)/);
  assert.match(loader, /Método de pago/);
  assert.match(loader, /payment_submethod/);
  assert.match(loader, /data-payment-submethod=/);
  assert.match(loader, /adminOrderPaymentBrandHtml\(o,"admin-detail"\)/);
});


test("los pedidos CUP antiguos no reciben un submétodo inventado", () => {
  assert.doesNotMatch(html, /payment_source==="direct"\?"transfermovil"/);
  assert.match(html, /Pedido anterior · método específico no registrado/);
  assert.match(loader, /data-payment-submethod=.*o\.payment_submethod\|\|""/);
  const submethodMigration = fs.readFileSync(
    path.join(root, "supabase/migrations/20261225123000_create_cup_submethods_and_enzona_event_ledger.sql"),
    "utf8"
  );
  assert.doesNotMatch(submethodMigration, /UPDATE\s+public\.orders\s+SET\s+payment_submethod\s*=\s*'transfermovil'/i);
  assert.match(submethodMigration, /Preserve legacy CUP orders with payment_submethod NULL/);
});


test("solo habilita submétodos CUP con datos receptores válidos", () => {
  const start = html.indexOf("function isTransferCupSubmethodReady(value){");
  const end = html.indexOf("\nfunction renderTransferCupSubmethods(){", start);
  assert.ok(start >= 0 && end > start, "Debe existir la validación de preparación del submétodo");
  const readySource = html.slice(start, end);
  const configs = {
    transfermovil: { active: true, instructions: "Tarjeta de prueba: 1234567890123456 Móvil a confirmar: +53 51234567" },
    enzona: { active: true, instructions: "EnZona · Cuenta o tarjeta receptora: 1234567890123456 · Móvil a confirmar: +53 51234567" },
    mitransfer: { active: true, instructions: "Número de destino: +53 51234567" },
    banca_remota: { active: true, instructions: "Instrucciones de pago iPhone y comprobante" }
  };
  const sandbox = {
    transferCupSubmethodPaymentConfig(value) { return configs[value] || null; },
    cubaMobileNational(value) {
      let digits = String(value || "").replace(/\D/g, "");
      if (digits.length === 10 && digits.startsWith("53")) digits = digits.slice(2);
      return /^[56][0-9]{7}$/.test(digits) ? digits : "";
    }
  };
  vm.runInNewContext(readySource + "\nthis.ready = isTransferCupSubmethodReady;", sandbox);
  for (const method of ["transfermovil", "enzona"]) {
    assert.equal(sandbox.ready(method), true, method + " debe habilitarse con instrucciones válidas");
  }
  assert.equal(sandbox.ready("mitransfer"), false, "MiTransfer permanece bloqueado hasta validar su flujo y pantalla final");
  configs.enzona.instructions = "EnZona · Cuenta o tarjeta receptora: 1234567890123456";
  assert.equal(sandbox.ready("enzona"), false, "EnZona necesita móvil de confirmación");
  configs.enzona.instructions = "EnZona · Móvil a confirmar: +53 51234567";
  assert.equal(sandbox.ready("enzona"), false, "EnZona necesita cuenta o tarjeta receptora");
  configs.enzona.instructions = "EnZona · Cuenta o tarjeta receptora: 1234567890123456 · Móvil a confirmar: +53 51234567";
  assert.equal(sandbox.ready("enzona"), true, "EnZona se habilita solo con destinatario y móvil válidos");
  assert.equal(sandbox.ready("banca_remota"), false, "iPhone debe permanecer bloqueado hasta validar la app y su comprobante");

  configs.transfermovil.instructions = "Tarjeta de prueba: 1234567890123456";
  assert.equal(sandbox.ready("transfermovil"), false, "Transfermóvil necesita móvil de confirmación");
  configs.transfermovil.instructions = "Móvil a confirmar: +53 51234567";
  assert.equal(sandbox.ready("transfermovil"), false, "Transfermóvil necesita tarjeta o cuenta receptora");
  configs.mitransfer.instructions = "Número de destino: 12345678";
  assert.equal(sandbox.ready("mitransfer"), false, "MiTransfer necesita un móvil cubano válido");
  configs.enzona.active = false;
  assert.equal(sandbox.ready("enzona"), false, "Un método desactivado no debe habilitarse");
});

test("el servidor exige los datos receptores mínimos de Transfermóvil y MiTransfer", () => {
  const migration = fs.readFileSync(
    path.join(root, "supabase/migrations/20261225194953_require_valid_cup_receiver_details.sql"),
    "utf8"
  );
  assert.match(migration, /WHEN ''transfermovil'' THEN/);
  assert.match(migration, /WHEN ''mitransfer'' THEN/);
  assert.ok(migration.includes("m[oó]vil a confirmar"));
  assert.ok(migration.includes("n[uú]mero|telefono|teléfono"));
  assert.match(migration, /\^\(53\)\?\[56\]\[0-9\]\{7\}\$/);
  assert.match(migration, /Transfermóvil-only/);
});


test("los iconos del método CUP quedan alineados en checkout e historial y se precargan offline", () => {
  assert.match(html, /brand-identity\.css\?v=5/);
  assert.match(sw, /brand-identity\.css\?v=5/);
  assert.match(sw, /shell-v243/);
  assert.match(brandCss, /\.checkout-method-icon\{[\s\S]*?width:42px;[\s\S]*?height:42px/);
  assert.match(brandCss, /\.checkout-method-icon \.payment-brand-logo/);
  assert.match(brandCss, /\.customer-order-payment-brand\{[\s\S]*?display:inline-flex/);
  assert.match(brandCss, /\.customer-order-payment-brand \.payment-brand-logo/);
});


test("las cuatro vías CUP tienen guías visuales y todos los pagos externos exigen captura", () => {
  for (const asset of [
    "assets/payment-guides/transfermovil-guide.svg",
    "assets/payment-guides/enzona-guide.svg",
    "assets/payment-guides/mitransfer-guide.svg",
    "assets/payment-guides/iphone-guide.svg"
  ]) {
    assert.ok(fs.existsSync(path.join(root, asset)), "Falta la guía visual " + asset);
  }
  assert.match(html, /function paymentGuideHtml\(submethod\)/);
  assert.match(html, /paymentGuideHtml\(submethod\)/);
  assert.match(html, /\$\("paymentProof"\)\.required=!isWallet/);
  assert.match(html, /Captura completa de Transfermóvil \(obligatoria\)/);
  assert.match(html, /Captura de confirmación de EnZona \(obligatoria\)/);
  assert.match(html, /Captura de confirmación desde iPhone \(obligatoria\)/);
  assert.match(html, /Captura de confirmación de MiTransfer \(obligatoria\)/);
  assert.match(html, /El SMS o la captura no prueban por sí solos que el dinero llegó a la cuenta de la tienda/);
});

test("el panel de administración mantiene cuatro bandejas CUP separadas, con contadores y filtros de estado coordinados", () => {
  assert.match(html, /data-admin-payment-filter="transfermovil"/);
  assert.match(html, /data-admin-payment-filter="enzona"/);
  assert.match(html, /data-admin-payment-filter="banca_remota">iPhone/);
  assert.match(html, /data-admin-payment-filter="mitransfer">MiTransfer/);
  assert.match(html, /data-admin-payment-filter="legacy">CUP antiguos/);
  assert.equal((html.match(/admin-payment-filter-count/g) || []).length >= 6, true);
  assert.match(html, /data-payment-method=/);
  assert.match(adminJs, /activeOrderPaymentFilter=\["all","transfermovil","enzona","banca_remota","mitransfer","legacy"\]/);
  assert.match(adminJs, /rawSubmethod==="hipone"\?"banca_remota":rawSubmethod/);
  assert.match(adminJs, /paymentCounts/);
  assert.match(adminJs, /filteredCounts/);
  assert.match(adminJs, /data-admin-payment-filter/);
  assert.match(adminJs, /window\.castleApplyOrderPaymentFilter=applyOrderPaymentFilter/);
});


test("EnZona solo se habilita con cuenta receptora, móvil de confirmación, operación y captura", () => {
  const start = html.indexOf("function isTransferCupSubmethodReady(value){");
  const end = html.indexOf("\nfunction renderTransferCupSubmethods(){", start);
  const readySource = html.slice(start, end);
  const configs = {
    enzona: { active: true, instructions: "EnZona · Cuenta o tarjeta receptora: 1234567890123456 · Móvil a confirmar: +53 51234567" }
  };
  const sandbox = {
    transferCupSubmethodPaymentConfig(value) { return configs[value] || null; },
    cubaMobileNational(value) {
      let digits = String(value || "").replace(/\D/g, "");
      if (digits.length === 10 && digits.startsWith("53")) digits = digits.slice(2);
      return /^[56][0-9]{7}$/.test(digits) ? digits : "";
    }
  };
  vm.runInNewContext(readySource + "\nthis.ready = isTransferCupSubmethodReady;", sandbox);
  assert.equal(sandbox.ready("enzona"), true);
  configs.enzona.instructions = "EnZona · Cuenta o tarjeta receptora: 1234567890123456";
  assert.equal(sandbox.ready("enzona"), false);
  configs.enzona.instructions = "EnZona · Móvil a confirmar: +53 51234567";
  assert.equal(sandbox.ready("enzona"), false);
  assert.match(html, /N.º de operación EnZona \(obligatorio\)/);
  assert.match(html, /Captura de confirmación de EnZona \(obligatoria\)/);
  assert.match(enzonaReceiverMigration, /WHEN ''enzona'' THEN/);
  assert.match(enzonaReceiverMigration, /pm\.instructions ~\* ''enzona''/);
  assert.match(enzonaReceiverMigration, /m\[oó\]vil a confirmar/);
  assert.match(enzonaReceiverMigration, /\^\(53\)\?\[56\]\[0-9\]\{7\}\$/);
});

test("iPhone solo se habilita con aplicación, destino y pantalla final de confirmación", () => {
  const start = html.indexOf("function isTransferCupSubmethodReady(value){");
  const end = html.indexOf("\nfunction renderTransferCupSubmethods(){", start);
  const readySource = html.slice(start, end);
  const configs = {
    banca_remota: {
      active: true,
      instructions: "Aplicación: App bancaria ficticia; Cuenta o tarjeta receptora: 1234567890123456; Pantalla de confirmación: operación exitosa con importe, destino y fecha; adjunta captura."
    }
  };
  const sandbox = {
    transferCupSubmethodPaymentConfig(value) { return configs[value] || null; },
    cubaMobileNational(value) {
      let digits = String(value || "").replace(/\D/g, "");
      if (digits.length === 10 && digits.startsWith("53")) digits = digits.slice(2);
      return /^[56][0-9]{7}$/.test(digits) ? digits : "";
    }
  };
  vm.runInNewContext(readySource + "\nthis.ready = isTransferCupSubmethodReady;", sandbox);
  assert.equal(sandbox.ready("banca_remota"), true);
  configs.banca_remota.instructions = "Cuenta o tarjeta receptora: 1234567890123456; Pantalla de confirmación: operación realizada; captura.";
  assert.equal(sandbox.ready("banca_remota"), false, "iPhone necesita identificar la aplicación");
  configs.banca_remota.instructions = "Aplicación: App bancaria ficticia; Pantalla de confirmación: operación realizada; captura.";
  assert.equal(sandbox.ready("banca_remota"), false, "iPhone necesita el destino receptor");
  configs.banca_remota.instructions = "Aplicación: App bancaria ficticia; Cuenta o tarjeta receptora: 1234567890123456; captura.";
  assert.equal(sandbox.ready("banca_remota"), false, "iPhone necesita definir la pantalla de confirmación");
  assert.match(html, /Aplicación para pagar desde iPhone/);
  assert.match(html, /Pantalla que debes capturar/);
  assert.match(html, /Captura de confirmación desde iPhone \(obligatoria\)/);
  assert.match(iphonePaymentMigration, /WHEN ''hipone'' THEN/);
  assert.match(iphonePaymentMigration, /pantalla de confirmación/);
  assert.match(iphonePaymentMigration, /pm\.instructions ~\* ''captura''/);
});

test("MiTransfer permanece desactivado hasta validar la aplicación y la pantalla final", () => {
  const start = html.indexOf("function isTransferCupSubmethodReady(value){");
  const end = html.indexOf("\nfunction renderTransferCupSubmethods(){", start);
  const readySource = html.slice(start, end);
  const sandbox = {
    transferCupSubmethodPaymentConfig() { return { active: true, instructions: "Número de destino: +53 50000000" }; },
    cubaMobileNational(value) {
      let digits = String(value || "").replace(/\D/g, "");
      if (digits.length === 10 && digits.startsWith("53")) digits = digits.slice(2);
      return /^[56][0-9]{7}$/.test(digits) ? digits : "";
    }
  };
  vm.runInNewContext(readySource + "\nthis.ready = isTransferCupSubmethodReady;", sandbox);
  assert.equal(sandbox.ready("mitransfer"), false);
  assert.match(html, /MiTransfer permanecerá desactivado hasta validar el flujo y el comprobante/);
  assert.match(html, /enableMethod=name!=="Bolsa MiTransfer"/);
  assert.match(html, /MiTransfer continúa desactivado hasta que confirmemos el flujo real/);
  assert.match(miTransferHoldMigration, /private\.prepare_direct_order_proof\(uuid,text,bigint,text\)/);
  assert.match(miTransferHoldMigration, /private\.create_direct_order_with_payment_proof\(uuid,uuid,text,text,text,uuid,text,text,text,text\)/);
  assert.match(miTransferHoldMigration, /p_payment_submethod NOT IN \(''transfermovil'',''enzona'',''hipone''\)/);

});

test("el cliente distingue pago automático, revisión manual y objetivo menor a diez minutos", () => {
  assert.match(html, /Saldo móvil[\s\S]{0,120}automático/);
  assert.match(html, /Automático · confirmación con aviso PAGOxMOVIL/);
  assert.match(html, /Revisión manual · acreditación habitual en menos de 10 min/);
  assert.match(html, /data-review-target-minutes=/);
  assert.match(html, /isManualCupPayment\?10:30/);
  assert.match(html, /paymentMethod==="Saldo móvil"\|\|/);
  assert.match(html, /isAutomaticPayment/);
  assert.match(html, /La tienda comprueba manualmente el abono real/);
});


test("la administración muestra las comprobaciones reales y separa confirmar el pago de autorizar Central One", () => {
  assert.match(html, /function adminOrderPaymentVerificationGuideHtml\(order\)/);
  assert.match(html, /Verificación automática · Saldo móvil/);
  assert.match(html, /Verificación automática · Transfermóvil/);
  assert.match(html, /Revisión manual · EnZona/);
  assert.match(html, /El SMS o la imagen del cliente no bastan/);
  assert.match(html, /async function updateOrderStatus\([\s\S]*?db\.rpc\("admin_update_order_status"/);
  assert.match(html, /async function authorizeCentralOneOrder\([\s\S]*?requestCentralOneOrder\("submit",orderId\)/);
  assert.match(html, /Todavía NO se ha enviado la recarga ni se ha usado saldo de Central One/);
});

test("el contador del método manual empieza al recibir comprobante y su objetivo es menor a diez minutos", () => {
  assert.match(html, /statusEventDate\("payment_review"\)\|\|orderData\.updated_at\|\|orderData\.created_at/);
  assert.match(html, /const reviewTargetMinutes=isManualCupPayment\?10:30/);
  assert.match(html, /Acreditación habitual: menos de 10 min/);
  assert.match(html, /Más de "\+targetMinutes\+" min/);
});


test("el selector inicial informa automatización y plazo manual antes de que el cliente elija", () => {
  assert.match(html, /function paymentMethodGuidance\(name\)/);
  assert.match(html, /Automático · confirmación por SMS de ETECSA/);
  assert.match(html, /Transfermóvil automático · EnZona manual \(<10 min\) · MiTransfer e iPhone en preparación/);
  assert.match(html, /EnZona manual \(<10 min\) · MiTransfer e iPhone en preparación/);
  assert.match(html, /gamePaymentButton\(method,rows\)[\s\S]*?paymentMethodGuidance\(method\.name\)/);
  assert.match(html, /productCard\(p\)[\s\S]*?class="payment-method-guidance"/);
  assert.match(html, /checkout-method-locked[\s\S]*?paymentMethodGuidance\(method\)/);
  assert.match(brandCss, /\.game-method-copy[\s\S]*?text-align:left/);
  assert.match(brandCss, /\.payment-method-guidance[\s\S]*?overflow-wrap:anywhere/);
  assert.match(sw, /shell-v243/);
  assert.match(sw, /brand-identity\.css\?v=5/);
});


test("la confirmación manual tiene un RPC administrativo protegido y no puede acreditar métodos automáticos", () => {
  assert.match(adminPaymentReviewMigration, /CREATE OR REPLACE FUNCTION public\.admin_update_order_status\(/);
  assert.match(adminPaymentReviewMigration, /v_admin_id uuid := auth\.uid\(\)/);
  assert.match(adminPaymentReviewMigration, /public\.profiles p[\s\S]*p\.role = ''admin''/);
  assert.ok(adminPaymentReviewMigration.includes("pg_get_functiondef('public.guard_order_status_update()'::regprocedure)"));
  assert.match(adminPaymentReviewMigration, /Saldo móvil solo se confirma con un evento ETECSA válido y único/);
  assert.match(adminPaymentReviewMigration, /Transfermóvil solo se confirma con un evento PAGOxMOVIL validado para este pedido/);
  assert.ok(adminPaymentReviewMigration.includes("payment_confirmation_source = 'admin_manual'"));
  assert.match(adminPaymentReviewMigration, /payment_confirmed_by = v_admin_id/);
  assert.match(adminPaymentReviewMigration, /REVOKE ALL ON FUNCTION public\.admin_update_order_status/);
  assert.match(adminPaymentReviewMigration, /GRANT EXECUTE ON FUNCTION public\.admin_update_order_status/);
  assert.match(html, /db\.rpc\("admin_update_order_status",\{p_order_id:orderId,p_status:newStatus,p_reason:newStatus==="rejected"\?reason:null\}\)/);
});

test("la migración permite acreditar manualmente EnZona pero bloquea un salto directo a completed", () => {
  assert.ok(adminPaymentReviewMigration.includes("IF v_order.payment_method = 'Saldo móvil' THEN"));
  assert.ok(adminPaymentReviewMigration.includes("AND v_order.payment_submethod = 'transfermovil'"));
  assert.ok(adminPaymentReviewMigration.includes("AND v_order.payment_submethod NOT IN ('enzona', 'mitransfer', 'hipone')"));
  assert.match(adminPaymentReviewMigration, /Una compra directa solo puede completarse después de su autorización y respuesta de Central One/);
  assert.ok(adminPaymentReviewMigration.includes("payment_confirmation_source = 'admin_manual'"));
});


test("el panel admin permite generar el código y revocar el lector ETECSA", () => {
  assert.doesNotThrow(() => new vm.Script(adminJs));
  assert.match(html, /id="eteCubacelAdminPanel"/);
  assert.match(html, /id="eteCubacelCreatePairingCode"/);
  assert.match(html, /id="eteCubacelDevicesList"/);
  assert.match(adminJs, /db\.functions\.invoke\("ete-cubacel-api"/);
  assert.match(adminJs, /create_pairing_code/);
  assert.match(adminJs, /list_devices/);
  assert.match(adminJs, /revoke_device/);
  assert.match(adminJs, /Caduca: /);
  assert.match(adminJs, /pulsa «Actualizar teléfonos» para comprobar que aparece como activo/);
  assert.match(adminJs, /window\.createEteCubacelPairingCode/);
  assert.doesNotMatch(adminJs, /service_role/i);
});

test("la caché PWA entrega el panel de pairing con su versión nueva", () => {
  assert.ok(html.includes("./assets/admin-panel.js?v=30"));
  assert.ok(sw.includes("shell-v243"));
  assert.ok(sw.includes("./assets/admin-panel.js?v=30"));
});


test("el lector resuelve Mensajes con API Telephony y fallback smsto sin leer la bandeja SMS", () => {
  assert.match(readerResolver, /Telephony\.Sms\.getDefaultSmsPackage\(context\)/);
  assert.match(readerResolver, /Intent\.ACTION_SENDTO/);
  assert.match(readerResolver, /Uri\.parse\("smsto:"\)/);
  assert.match(readerResolver, /PackageManager\.MATCH_DEFAULT_ONLY/);
  assert.match(readerResolver, /contains\("resolver"\)/);
  assert.match(readerResolver, /contains\("chooser"\)/);
  assert.match(readerMain, /SmsNotificationSourceResolver\.resolve\(this\)/);
  assert.match(readerListener, /SmsNotificationSourceResolver\.resolve\(this\)/);
  assert.doesNotMatch(readerManifest, /android\.permission\.(READ_SMS|RECEIVE_SMS)/);
  assert.match(readerManifest, /android\.provider\.Telephony\.SMS_DELIVER/);
  assert.match(readerManifest, /android\.intent\.action\.SENDTO[\s\S]*android:scheme="smsto"/);
  assert.match(readerGradle, /versionCode = 7/);
  assert.match(readerGradle, /versionName = "0\.5\.0"/);
});

test("la app no permite pairing antes de permiso, servicio conectado y origen SMS detectado", () => {
  assert.match(readerMain, /pairButton\.isEnabled = !paired && listenerReady && !defaultSmsPackage\.isNullOrBlank\(\)/);
  const start = readerMain.indexOf("detailView.text = when");
  const permission = readerMain.indexOf("!enabled ->", start);
  const service = readerMain.indexOf("!serviceConnected ->", start);
  const sms = readerMain.indexOf("defaultSmsPackage.isNullOrBlank() ->", start);
  assert.ok(start >= 0 && permission > start && service > permission && sms > service);
});

test("el backend protege pairing y gestión de dispositivos con rol administrador", () => {
  assert.match(cubacelApi, /async function adminContext\(req: Request\)/);
  assert.match(cubacelApi, /profiles\?\.\[0\]\?\.role !== "admin"/);
  assert.match(cubacelApi, /case "create_pairing_code"[\s\S]*?adminContext\(req\)/);
  assert.match(cubacelApi, /case "list_devices"[\s\S]*?adminContext\(req\)/);
  assert.match(cubacelApi, /case "revoke_device"[\s\S]*?adminContext\(req\)/);
  assert.match(readerPairingMigration, /interval '5 minutes'/);
});
