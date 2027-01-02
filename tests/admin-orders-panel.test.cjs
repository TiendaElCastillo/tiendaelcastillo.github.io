const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.join(__dirname, "..");
const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
const css = fs.readFileSync(path.join(root, "assets/admin-panel.css"), "utf8");
const storefrontCss = fs.readFileSync(path.join(root, "assets/storefront-polish.css"), "utf8");
const sw = fs.readFileSync(path.join(root, "sw.js"), "utf8");
const adminJs = fs.readFileSync(path.join(root, "assets/admin-panel.js"), "utf8");
const brandCss = fs.readFileSync(path.join(root, "assets/brand-identity.css"), "utf8");
const readerManifest = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/AndroidManifest.xml"), "utf8");
const readerMain = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/MainActivity.kt"), "utf8");
const readerListener = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/EtecsaNotificationListener.kt"), "utf8");
const readerResolver = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/SmsNotificationSourceResolver.kt"), "utf8");
const readerGradle = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/build.gradle.kts"), "utf8");
const readerStore = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelLocalStore.kt"), "utf8");
const readerWorker = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelSyncWorker.kt"), "utf8");
const readerSearch = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/PaymentEventSearch.kt"), "utf8");
const readerFinancialSummary = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/PaymentFinancialSummary.kt"), "utf8");
const readerFinancialSummaryTest = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/test/java/cu/tiendaelcastillo/etecsa/PaymentFinancialSummaryTest.kt"), "utf8");
const readerAlertManager = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/ReaderAlertManager.kt"), "utf8");
const readerIdentity = fs.readFileSync(path.join(root, "android/ete-cubacel-reader/app/src/main/java/cu/tiendaelcastillo/etecsa/CubacelDeviceIdentity.kt"), "utf8");
const readerFinancialMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261229202022_reader_financial_summary_and_heartbeat.sql"), "utf8");
const readerProductionSigningWorkflow = fs.readFileSync(path.join(root, ".github/workflows/ete-cubacel-production-debug.yml"), "utf8");
const readerFinancialCountsMigration = fs.readFileSync(path.join(root, "supabase/migrations/20261229205044_fix_reader_financial_summary_counts.sql"), "utf8");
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
  assert.match(html, /admin-panel\.css\?v=39/);
  assert.match(sw, /shell-v267/);
  assert.match(sw, /admin-panel\.css\?v=39/);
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


test("solo habilita submétodos CUP con los datos mínimos del propietario", () => {
  const start = html.indexOf("function isTransferCupSubmethodReady(value){");
  const end = html.indexOf("\nfunction renderTransferCupSubmethods(){", start);
  assert.ok(start >= 0 && end > start, "Debe existir la validación de preparación del submétodo");
  const readySource = html.slice(start, end);
  const configs = {
    transfermovil: { active: true, instructions: "Tarjeta receptora: 1234567890123456. Móvil a confirmar: +53 51234567" },
    enzona: { active: true, instructions: "EnZona. Tarjeta receptora: 9234-0699-9730-2710. Móvil a confirmar: 51884050. Número de transferencia obligatorio. Captura completa sin recortar." },
    mitransfer: { active: true, instructions: "Número de teléfono de destino: +53 56923122. Número de transferencia obligatorio. Captura completa del pago." },
    banca_remota: { active: true, instructions: "Tarjeta receptora: 9234-0699-9730-2710. Captura que demuestra que realizó el pago." }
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
  for (const method of ["transfermovil","enzona","mitransfer","banca_remota"]) {
    assert.equal(sandbox.ready(method), true, method + " debe habilitarse con sus instrucciones válidas");
  }

  configs.enzona.instructions = "EnZona. Tarjeta receptora: 9234-0699-9730-2710. Número de transferencia. Captura completa sin recortar.";
  assert.equal(sandbox.ready("enzona"), false, "EnZona necesita móvil a confirmar");
  configs.enzona.instructions = "EnZona. Móvil a confirmar: 51884050. Número de transferencia. Captura completa sin recortar.";
  assert.equal(sandbox.ready("enzona"), false, "EnZona necesita tarjeta receptora");
  configs.enzona.instructions = "EnZona. Tarjeta receptora: 9234-0699-9730-2710. Móvil a confirmar: 51884050. Captura completa.";
  assert.equal(sandbox.ready("enzona"), false, "EnZona necesita instrucción de número de transferencia");
  configs.enzona.instructions += " Número de transferencia obligatorio.";
  assert.equal(sandbox.ready("enzona"), false, "EnZona exige captura completa sin recortar");
  configs.enzona.instructions += " Sin recortar.";
  assert.equal(sandbox.ready("enzona"), true, "EnZona queda habilitado con captura completa sin recortar");

  configs.iphone = configs.banca_remota;
  configs.banca_remota.instructions = "Tarjeta receptora: 9234-0699-9730-2710";
  assert.equal(sandbox.ready("banca_remota"), false, "iPhone necesita indicar que se adjunte captura");
  configs.banca_remota.instructions = "Tarjeta receptora: 9234-0699-9730-2710. Captura que demuestra que realizó el pago.";
  assert.equal(sandbox.ready("banca_remota"), true, "iPhone no requiere app ni pantalla bancaria concreta");

  configs.mitransfer.instructions = "Número de teléfono de destino: 12345678. Número de transferencia. Captura completa.";
  assert.equal(sandbox.ready("mitransfer"), false, "MiTransfer necesita un móvil cubano válido");
  configs.mitransfer.instructions = "Número de teléfono de destino: +53 56923122. Captura completa.";
  assert.equal(sandbox.ready("mitransfer"), false, "MiTransfer necesita número de transferencia");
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
  assert.match(html, /brand-identity\.css\?v=6/);
  assert.match(sw, /brand-identity\.css\?v=6/);
  assert.match(sw, /shell-v267/);
  assert.match(brandCss, /\.checkout-method-icon\{[\s\S]*?width:42px;[\s\S]*?height:42px/);
  assert.match(brandCss, /\.checkout-method-icon \.payment-brand-logo/);
  assert.match(brandCss, /\.customer-order-payment-brand\{[\s\S]*?display:inline-flex/);
  assert.match(brandCss, /\.customer-order-payment-brand \.payment-brand-logo/);
});


test("solo Transfermóvil muestra las capturas originales y los pagos externos exigen comprobante", () => {
  for (const asset of [
    "assets/payment-guides/transfermovil-before-payment.jpg",
    "assets/payment-guides/transfermovil-transaction-number.jpg"
  ]) {
    assert.ok(fs.existsSync(path.join(root, asset)), "Falta la captura original " + asset);
  }
  assert.match(html, /function transfermovilCheckoutPhotosHtml\(submethod\)/);
  assert.match(html, /transfermovilCheckoutPhotosHtml\(submethod\)/);
  assert.match(html, /if\(submethod!==\"transfermovil\"\)return \"\"/);
  assert.doesNotMatch(html, /paymentGuideHtml|(?:transfermovil|enzona|mitransfer|iphone)-guide\.svg/i);
  assert.match(html, /\$\("paymentProof"\)\.required=!isWallet/);
  assert.match(html, /Captura completa de Transfermóvil \(obligatoria\)/);
  assert.match(html, /Captura completa del mensaje de confirmación EnZona \(obligatoria\)/);
  assert.match(html, /Captura que demuestre que realizaste el pago \(obligatoria\)/);
  assert.match(html, /Captura de confirmación de MiTransfer \(obligatoria\)/);
  assert.match(html, /Aprobación manual en menos de 10 minutos/);
});

test("el panel de administración mantiene seis bandejas de pago separadas, con contadores y filtros de estado coordinados", () => {
  assert.match(html, /data-admin-payment-filter="transfermovil"/);
  assert.match(html, /data-admin-payment-filter="saldo_movil">Saldo móvil/);
  assert.match(html, /data-admin-payment-filter="enzona"/);
  assert.match(html, /data-admin-payment-filter="banca_remota">iPhone/);
  assert.match(html, /data-admin-payment-filter="mitransfer">MiTransfer/);
  assert.match(html, /data-admin-payment-filter="legacy">CUP antiguos/);
  assert.equal((html.match(/admin-payment-filter-count/g) || []).length >= 7, true);
  assert.match(html, /data-payment-method=/);
  assert.match(adminJs, /activeOrderPaymentFilter=\["all","transfermovil","saldo_movil","enzona","banca_remota","mitransfer","legacy"\]/);
  assert.match(adminJs, /paymentMethod==="Saldo móvil"/);
  assert.match(adminJs, /paymentCounts\.saldo_movil/);
  assert.match(adminJs, /rawSubmethod==="hipone"\?"banca_remota":rawSubmethod/);
  assert.match(adminJs, /paymentCounts/);
  assert.match(adminJs, /filteredCounts/);
  assert.match(adminJs, /data-admin-payment-filter/);
  assert.match(adminJs, /window\.castleApplyOrderPaymentFilter=applyOrderPaymentFilter/);
});


test("la tienda muestra ofertas por defecto y mantiene selector legible en móviles", () => {
  assert.match(html, /gamePaymentMethod=methodNames\.includes\("Transferencia CUP"\)\?"Transferencia CUP":\(methodNames\[0\]\|\|""\);/);
  assert.match(storefrontCss, /game-payment-choices\{grid-template-columns:repeat\(2,minmax\(0,1fr\)\)/);
  assert.match(storefrontCss, /game-method\.active \.game-method-title\{color:#20365a\}/);
  assert.match(storefrontCss, /homeGames \.tile-title\{font-size:15px/);
  assert.match(storefrontCss, /bs-category-tab,[\s\S]*?font-size:12px/);
});

test("el panel muestra la validación real de cada método y refresca al cargar las tasas", () => {
  assert.match(html, /function paymentMethodAdminReadiness\(method\)/);
  assert.match(html, /Configuración válida · revisión manual/);
  assert.match(html, /Configuración válida · Transfermóvil automático/);
  const start = html.indexOf("async function loadWalletSettings(){");
  const end = html.indexOf("\nasync function saveWalletSettings(){", start);
  const source = html.slice(start, end);
  assert.match(source, /updateCheckoutSummary\(\);\s*if\(currentProfile\?\.role==="admin"\)renderPaymentMethodAdmin\(\);/);
});
test("EnZona solo se habilita con tarjeta, móvil a confirmar, transferencia y captura completa", () => {
  const start = html.indexOf("function isTransferCupSubmethodReady(value){");
  const end = html.indexOf("\nfunction renderTransferCupSubmethods(){", start);
  const readySource = html.slice(start, end);
  const configs = {
    enzona: { active: true, instructions: "EnZona. Tarjeta receptora: 9234-0699-9730-2710. Móvil a confirmar: 51884050. Número de transferencia obligatorio. Captura completa sin recortar." }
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
  configs.enzona.instructions = "EnZona. Tarjeta receptora: 9234-0699-9730-2710. Número de transferencia obligatorio. Captura completa sin recortar.";
  assert.equal(sandbox.ready("enzona"), false);
  configs.enzona.instructions = "EnZona. Móvil a confirmar: 51884050. Número de transferencia obligatorio. Captura completa sin recortar.";
  assert.equal(sandbox.ready("enzona"), false);
  configs.enzona.instructions = "EnZona. Tarjeta receptora: 9234-0699-9730-2710. Móvil a confirmar: 51884050. Captura completa sin recortar.";
  assert.equal(sandbox.ready("enzona"), false);
  assert.match(html, /N\.º de operación EnZona \(obligatorio\)/);
  assert.match(html, /Captura completa del mensaje de confirmación EnZona \(obligatoria\)/);
  assert.match(html, /captura completa y sin recortar del mensaje de confirmación/i);
});

test("iPhone solo requiere tarjeta receptora y una captura que pruebe el pago", () => {
  const start = html.indexOf("function isTransferCupSubmethodReady(value){");
  const end = html.indexOf("\nfunction renderTransferCupSubmethods(){", start);
  const readySource = html.slice(start, end);
  const configs = {
    banca_remota: { active: true, instructions: "Tarjeta receptora: 9234-0699-9730-2710. Captura que demuestra que realizó el pago." }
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
  configs.banca_remota.instructions = "Tarjeta receptora: 9234-0699-9730-2710";
  assert.equal(sandbox.ready("banca_remota"), false, "iPhone requiere instrucción para adjuntar captura");
  configs.banca_remota.instructions = "Tarjeta receptora: 9234-0699-9730-2710. Captura que demuestra que realizó el pago.";
  assert.equal(sandbox.ready("banca_remota"), true, "No se requiere identificar aplicación ni pantalla");

  assert.match(html, /Tarjeta receptora/);
  assert.match(html, /Importe exacto a pagar/);
  assert.match(html, /Captura que demuestre que realizaste el pago \(obligatoria\)/);
  assert.doesNotMatch(html, /Aplicación para pagar desde iPhone|Pantalla que debes capturar/);
  assert.match(html, /No se solicita número de operación ni móvil remitente/);
});

test("MiTransfer se habilita con móvil receptor, número de transferencia y captura", () => {
  const start = html.indexOf("function isTransferCupSubmethodReady(value){");
  const end = html.indexOf("\nfunction renderTransferCupSubmethods(){", start);
  const readySource = html.slice(start, end);
  const configs = {
    mitransfer: { active: true, instructions: "Número de teléfono de destino: +53 56923122. Número de transferencia obligatorio. Captura completa del pago." }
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
  assert.equal(sandbox.ready("mitransfer"), true);
  configs.mitransfer.instructions = "Número de teléfono de destino: 12345678. Número de transferencia. Captura.";
  assert.equal(sandbox.ready("mitransfer"), false, "MiTransfer exige móvil cubano válido");
  configs.mitransfer.instructions = "Número de teléfono de destino: +53 56923122. Captura.";
  assert.equal(sandbox.ready("mitransfer"), false, "MiTransfer exige número de transferencia");
  assert.match(html, /Número de teléfono de la Bolsa MiTransfer/);
  assert.match(html, /N\.º de transferencia MiTransfer \(obligatorio\)/);
  assert.match(html, /captura completa y sin recortar/i);
});

test("el cliente distingue confirmación automática de métodos manuales y muestra el plazo de revisión", () => {
  assert.match(html, /Verificación automática · Saldo móvil/);
  assert.match(html, /status:"Automático en pocos segundos"/);
  assert.match(html, /description:"Recomendado\. PAGOxMOVIL debe coincidir/);
  assert.match(html, /Aprobación manual · menos de 10 minutos/);
  assert.match(html, /Aprobación manual en menos de 10 minutos/);
  assert.match(html, /Móvil a confirmar/);
  assert.match(html, /No se solicita número de operación ni móvil remitente/);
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
  assert.match(html, /Revisión en menos de 10 min/);
  assert.match(html, /Más de "\+targetMinutes\+" min/);
});


test("el selector inicial informa automatización y plazo manual antes de que el cliente elija", () => {
  assert.match(html, /function paymentMethodGuidance\(name\)/);
  assert.match(html, /Automático en pocos segundos · SMS ETECSA/);
  assert.match(html, /Transfermóvil automático en pocos segundos · otros submétodos manuales/);
  assert.match(html, /EnZona, MiTransfer e iPhone: aprobación manual en menos de 10 minutos/);
  assert.match(html, /gamePaymentButton\(method,rows\)[\s\S]*?paymentMethodGuidance\(method\.name\)/);
  assert.match(html, /productCard\(p\)[\s\S]*?class="payment-method-guidance"/);
  assert.match(html, /checkout-method-locked[\s\S]*?paymentMethodGuidance\(method\)/);
  assert.match(brandCss, /\.game-method-copy[\s\S]*?text-align:left/);
  assert.match(brandCss, /\.payment-method-guidance[\s\S]*?overflow-wrap:anywhere/);
  assert.match(sw, /shell-v267/);
  assert.match(sw, /brand-identity\.css\?v=6/);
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
  assert.ok(html.includes("./assets/admin-panel.js?v=35"));
  assert.ok(sw.includes("shell-v267"));
  assert.ok(sw.includes("./assets/admin-panel.js?v=35"));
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
  assert.match(readerMain, /Reintentar conexión del lector/);
  assert.match(readerMain, /NotificationListenerService\.requestRebind/);
  assert.match(readerListener, /requestRebind\(ComponentName\(this, EtecsaNotificationListener::class\.java\)\)/);
  assert.match(readerMain, /Avisos pendientes de envío:/);
  assert.match(readerMain, /Reintentar avisos rechazados/);
  assert.match(readerMain, /retryRejectedEvents\(\)/);
  assert.match(readerMain, /serverRejectionLabel\(event\)/);
  assert.match(readerStore, /fun countRejectedEvents\(\): Int/);
  assert.match(readerStore, /fun retryRejectedEvents\(\): Int/);
  assert.match(readerStore, /fun markRejected\(eventId: String, httpStatus: Int\? = null, serverMessage: String\? = null\)/);
  assert.match(readerWorker, /markRejected\(eventId, response\.statusCode, serverMessage\)/);
  assert.match(readerMain, /Buscar en el historial de ingresos/);
  assert.match(readerMain, /Buscar en todos los avisos/);
  assert.match(readerMain, /eventSearchInput/);
  assert.match(readerMain, /searchEvents\(query, SEARCH_RESULT_LIMIT\)/);
  assert.match(readerMain, /Transferencia CUP · EnZona/);
  assert.match(readerMain, /Saldo móvil · /);
  assert.match(readerStore, /fun searchEvents\(query: String, limit: Int = SEARCH_RESULTS_LIMIT\): JSONArray/);
  assert.match(readerStore, /"senderPhone"/);
  assert.match(readerStore, /"transactionReference"/);
  assert.match(readerSearch, /fun matches\(query: String, searchableValues: List<String>\)/);
  assert.match(readerSearch, /dateVariants/);
  assert.match(readerMain, /Resumen financiero/);
  assert.match(readerMain, /device_financial_summary/);
  assert.match(readerMain, /signFinancialSummary/);
  assert.match(readerMain, /Activar avisos del lector/);
  assert.match(readerIdentity, /ETE_CUBACEL_FINANCIAL_SUMMARY_V1/);
  assert.match(readerListener, /override fun onLost\(network: Network\)/);
  assert.match(readerListener, /NETWORK_LOSS_ALERT_DELAY_MS/);
  assert.match(readerListener, /ACTION_FINANCIAL_REFRESH/);
  assert.match(readerMain, /intent\?\.action == EtecsaNotificationListener\.ACTION_FINANCIAL_REFRESH/);
  assert.match(readerWorker, /ReaderAlertManager\.serverUnavailable/);
  assert.match(readerWorker, /runCatching \{ store\.countRejectedEvents\(\) \}\.getOrDefault\(0\)/);
  assert.match(readerWorker, /ReaderAlertManager\.rejectedPayments\(applicationContext, rejectedLocalCount\)/);
  assert.match(readerWorker, /val creditVerified = eventType != "enzona_cup"/);
  assert.match(readerFinancialSummary, /source != "enzona_cup"/);
  assert.match(readerFinancialSummaryTest, /enzonaIsNeverCountedAsAutomaticallyConfirmedWebPayment/);
  assert.match(readerAlertManager, /Se perdió Internet/);
  assert.match(cubacelApi, /case "device_financial_summary"/);
  assert.match(cubacelApi, /!\/\^\\d\{13\}\$\/\.test\(createdAt\)/);
  assert.match(cubacelApi, /!\/\^\\d\{1,13\}\$\/\.test\(fromMs\)/);
  assert.match(cubacelApi, /!\/\^\\d\{13\}\$\/\.test\(toMs\)/);
  assert.match(cubacelApi, /ete_cubacel_device_financial_summary/);
  assert.match(readerFinancialMigration, /SECURITY DEFINER/);
  assert.match(readerFinancialMigration, /REVOKE ALL ON FUNCTION public\.ete_cubacel_device_financial_summary/);
  assert.match(readerFinancialCountsMigration, /count\(\*\) FILTER\(WHERE e\.status='pending'\)::integer AS pending_count/);
  assert.doesNotMatch(readerFinancialCountsMigration, /status IN \('pending','awaiting_credit_verification'\)/);
  assert.doesNotMatch(readerManifest, /android\.permission\.(READ_SMS|RECEIVE_SMS)/);
  assert.match(readerManifest, /android\.provider\.Telephony\.SMS_DELIVER/);
  assert.match(readerManifest, /android\.intent\.action\.SENDTO[\s\S]*android:scheme="smsto"/);
  assert.match(readerManifest, /android\.permission\.POST_NOTIFICATIONS/);
  assert.match(readerGradle, /versionCode = 12/);
  assert.match(readerGradle, /versionName = "0\.7\.0"/);
});

test("el workflow enmascara las contraseñas derivadas antes de exportarlas", () => {
  assert.match(readerProductionSigningWorkflow, /::add-mask::/);
  const maskPosition = readerProductionSigningWorkflow.indexOf("::add-mask::");
  const environmentPosition = readerProductionSigningWorkflow.indexOf('with open(os.environ["GITHUB_ENV"]');
  assert.ok(maskPosition >= 0 && environmentPosition > maskPosition);
  assert.match(readerProductionSigningWorkflow, /ANDROID_KEYSTORE_PASSWORD/);
  assert.match(readerProductionSigningWorkflow, /ANDROID_KEY_PASSWORD/);
});

test("el resumen financiero solo clasifica como web un evento conciliado con confirmación exacta", () => {
  assert.match(readerFinancialSummary, /status == "matched"/);
  assert.match(readerFinancialSummary, /webOrder && creditVerified/);
  assert.match(readerFinancialSummary, /sin pedido web vinculado/i);
  assert.match(readerFinancialSummary, /saldo móvil se mantiene separado/);
  assert.match(readerFinancialSummary, /EnZona no se presenta como pago confirmado/);
  assert.match(readerFinancialSummary, /no es la contabilidad completa de la tienda/);
  assert.match(readerFinancialSummary, /Avisos pendientes solo en este teléfono/);
});

test("la bandeja administrativa explica los avisos Transfermóvil que no pueden autoacreditarse", () => {
  assert.match(adminJs, /manual_review_missing_sender_phone/);
  assert.match(adminJs, /el aviso no contiene el móvil remitente obligatorio/);
  assert.match(adminJs, /el móvil remitente del aviso no coincide con el pedido/);
});

test("Transfermóvil exige que el aviso entrante coincida también con el móvil remitente del checkout", () => {
  assert.match(html, /Automático en pocos segundos cuando llega PAGOxMOVIL y coinciden exactamente/);
  assert.match(html, /móvil remitente obligatorio que el cliente escribió en el pedido/);
  assert.match(html, /Si el aviso no muestra el móvil o no coincide con el que escribiste/);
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

test("FAQ y checkout explican que Transfermóvil exige el móvil remitente exacto del aviso", () => {
  assert.match(html, /El aviso PAGOxMOVIL debe mostrar ese mismo número/);
  assert.match(html, /Si el aviso no muestra el móvil o no coincide, el pedido queda en revisión manual/);
  assert.match(html, /Para Transfermóvil también es obligatorio/);
  assert.doesNotMatch(html, /Para Transferencia CUP es opcional/);
  assert.doesNotMatch(html, /no tenemos conexión automática con los SMS de tu banco/);
});

