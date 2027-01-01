const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const crypto = require("node:crypto");

const root = path.join(__dirname, "..");
const storefront = fs.readFileSync(path.join(root, "index.html"), "utf8");
const styles = fs.readFileSync(path.join(root, "assets", "storefront-polish.css"), "utf8");
const sw = fs.readFileSync(path.join(root, "sw.js"), "utf8");

test("los métodos de pago de la ficha de juego son compactos y dejan las ofertas inmediatamente debajo", () => {
  assert.ok(storefront.includes('id="gamePaymentSummary"'), "Debe existir una única línea de detalle para el método activo");
  assert.ok(storefront.includes("gamePaymentButton(method,rows)"), "La selección sigue usando los métodos reales del catálogo");
  assert.ok(styles.includes("grid-template-columns:repeat(4,minmax(0,1fr))"), "Los cuatro métodos deben alinearse en una fila en pantallas anchas");
  assert.ok(styles.includes("grid-template-columns:repeat(2,minmax(0,1fr))"), "En móvil deben ocupar dos columnas compactas");
  assert.ok(styles.includes("flex-direction:row!important"), "El icono y el nombre deben quedar en una línea");
  assert.ok(styles.includes(".game-payment-summary"), "El detalle largo del método activo va separado de las opciones compactas");
});

test("la tarjeta de Coronas abre el asistente de recarga en un diálogo y no al final de la página", () => {
  assert.ok(storefront.includes('id="walletOpenDepositBtn"'), "La tarjeta azul debe incluir el botón Añadir saldo");
  assert.ok(storefront.includes('id="walletDepositDialog"'), "El formulario de recarga debe estar dentro de un diálogo");
  assert.ok(storefront.includes("function openWalletDepositDialog()"), "El botón debe abrir el diálogo");
  assert.ok(storefront.includes("function closeWalletDepositDialog()"), "El diálogo debe poder cerrarse sin perder datos");
  const walletHeroIndex = storefront.indexOf('<section class="wallet-hero"');
  const walletDialogIndex = storefront.indexOf('<dialog id="walletDepositDialog"');
  assert.ok(walletDialogIndex > walletHeroIndex, "El diálogo debe pertenecer a la vista Cartera y seguir a la tarjeta azul");
  assert.ok(walletDialogIndex < storefront.indexOf('<div class="wallet-content-grid">'), "El asistente debe estar fuera del contenido largo de Cartera");
  assert.equal((storefront.match(/class="wallet-panel wallet-deposit-wizard"/g) || []).length, 1, "Debe existir una única instancia del asistente");
  const wizardIndex = storefront.indexOf('<section class="wallet-panel wallet-deposit-wizard">');
  assert.ok(wizardIndex > walletDialogIndex && wizardIndex < storefront.indexOf('</dialog>'), "El asistente único debe vivir dentro del diálogo");
});

test("el diálogo muestra métodos y submétodos activos y conserva el cálculo dinámico de las tasas", () => {
  assert.ok(storefront.includes('id="walletDepositMethodChoices"'), "Debe mostrar las formas de pago como opciones visibles");
  assert.ok(storefront.includes('id="walletDepositSubmethodChoices"'), "Debe mostrar los cuatro submétodos CUP configurados");
  assert.ok(storefront.includes("function renderWalletDepositMethodChoices()"), "Las opciones se construyen desde los métodos configurados");
  assert.ok(storefront.includes("function renderWalletDepositSubmethodChoices()"), "Los submétodos se construyen desde la configuración vigente");
  assert.ok(storefront.includes("walletSettings.cup_per_corona"), "La tasa CUP sigue viniendo de wallet_settings");
  assert.ok(storefront.includes("walletMobileUnitsPerCorona()"), "La tasa de saldo móvil sigue viniendo de wallet_settings");
  assert.ok(storefront.includes('id="walletDepositRateSummary"'), "El cliente debe ver la tasa vigente del método elegido");
});


test("el método de pago seleccionado muestra una sola marca de confirmación", () => {
  assert.doesNotMatch(storefront, /game-method-selected-mark/, "No debe quedar un segundo check dentro del botón");
  assert.match(styles, /\.game-method\.active::after\s*\{[\s\S]*?content:\s*["']✓["']/, "Se conserva la marca dorada del diseño");
  assert.match(storefront, /aria-pressed="\x27\+\(gamePaymentMethod===method\.name\)\+\x27"/, "El estado seleccionado sigue siendo accesible");
});

test("la recarga de Coronas identifica el número correcto para cada submétodo CUP", () => {
  assert.match(storefront, /function walletDepositReferencePresentation\(code\)/);
  assert.match(storefront, /Número de transferencia de Transfermóvil \(obligatorio\)/);
  assert.match(storefront, /«Nro\. de transferencia»/);
  assert.match(storefront, /N\.º de operación EnZona \(obligatorio\)/);
  assert.match(storefront, /N\.º de transferencia MiTransfer \(obligatorio\)/);
  assert.match(storefront, /field\.minLength=presentation\.minLength/);
  assert.match(storefront, /minimumReferenceLength=\(submethod==="transfermovil"\|\|submethod==="enzona"\)\?8:3/);
  const methodUpdater = storefront.slice(storefront.indexOf("function updateWalletDepositMethod"), storefront.indexOf("function updateWalletDepositInstructions"));
  assert.doesNotMatch(methodUpdater, /Código o referencia de la operación/, "El actualizador no debe sobreescribir el texto específico con una etiqueta ambigua");
  const submethodSelector = storefront.slice(storefront.indexOf("function selectWalletDepositSubmethod"), storefront.indexOf("function renderWalletDepositRateSummary"));
  assert.match(submethodSelector, /updateWalletDepositMethod\(false\)/, "Al cambiar de submétodo se debe refrescar el contenido del checkout");
  assert.match(methodUpdater, /No necesitas número de transferencia ni teléfono remitente/, "iPhone/Banca Remota no debe pedir referencia ni móvil remitente");
  assert.match(methodUpdater, /Nro\. de transferencia/);
  const submethodUpdater = storefront.slice(storefront.indexOf("function updateWalletDepositSubmethod"), storefront.indexOf("function previewWalletDeposit"));
  assert.match(submethodUpdater, /updateWalletDepositReferenceField\(code\)/, "La etiqueta debe actualizarse al cambiar de submétodo CUP");
});

test("la recarga conserva comprobante, validación y respaldo manual existente", () => {
  assert.ok(storefront.includes('id="walletDepositProof"'), "Se conserva la captura obligatoria");
  assert.ok(storefront.includes("requestWalletDeposit()"), "Se conserva el envío de la solicitud");
  assert.ok(storefront.includes("admin_review_wallet_deposit"), "Se conserva el flujo de revisión administrativa");
  assert.ok(storefront.includes("aviso firmado"), "Se conserva la explicación de conciliación exacta");
  assert.ok(storefront.includes("revisión manual"), "Los casos sin coincidencia siguen siendo revisables");
  assert.ok(storefront.includes('id="walletDepositDoneNote"'), "La confirmación debe incluir una nota específica para el método");
  assert.ok(storefront.includes("if(doneNote)doneNote.textContent=automatic"), "La nota final debe distinguir el flujo automático del manual");
  assert.doesNotMatch(storefront, /La solicitud queda en revisión\. Si es tu primera recarga aprobada/, "No debe afirmar que todos los depósitos quedan manualmente pendientes");
});


test("Transfermóvil muestra las dos fotos originales correctas y conserva sus bytes", () => {
  const beforePath = path.join(root, "assets", "payment-guides", "transfermovil-before-payment.jpg");
  const receiptPath = path.join(root, "assets", "payment-guides", "transfermovil-receipt-number.jpg");
  const before = fs.readFileSync(beforePath);
  const receipt = fs.readFileSync(receiptPath);
  assert.equal(before.length, 246471, "La guía previa conserva el tamaño original");
  assert.equal(receipt.length, 98864, "La guía del comprobante conserva el tamaño original");
  assert.equal(crypto.createHash("sha256").update(before).digest("hex"), "4684e09fe4395a99527a5adfcbabb495be5a704ce9636c458dc3ee969265b695");
  assert.equal(crypto.createHash("sha256").update(receipt).digest("hex"), "58406061c5a3f868a0fcd2a0954af051908c8a9c190c33e7463b10156a19a7aa");
  assert.match(storefront, /Antes de pagar en Transfermóvil[\s\S]*?Móvil a confirmar[\s\S]*?El destinatario recibe mi número de móvil/);
  assert.match(storefront, /el móvil, la tarjeta y el importe que aparecen en la foto son solo ejemplos/);
  assert.match(storefront, /código que aparece justo debajo del rótulo amarillo/);
  assert.match(storefront, /width="1080" height="1448" loading="lazy"/);
  assert.match(storefront, /width="1080" height="810" loading="lazy"/);
  assert.match(storefront, /receiptGuide\.classList\.toggle\("hidden",code!=="transfermovil"\)/);
  assert.match(sw, /transfermovil-before-payment\.jpg/);
  assert.match(sw, /transfermovil-receipt-number\.jpg/);
  assert.match(sw, /shell-v261/);
  assert.match(sw, /storefront-polish\.css\?v=38/);
});
