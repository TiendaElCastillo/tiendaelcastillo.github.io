const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const storefront = fs.readFileSync(path.join(root, "index.html"), "utf8");
const styles = fs.readFileSync(path.join(root, "assets", "storefront-polish.css"), "utf8");
const serviceWorker = fs.readFileSync(path.join(root, "sw.js"), "utf8");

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

test("el checkout de Coronas muestra las dos guías originales de Transfermóvil en el orden correcto", () => {
  const guide = storefront.slice(storefront.indexOf("function walletDepositTransfermovilGuideHtml"), storefront.indexOf("function updateWalletDepositInstructions"));
  assert.match(guide, /Antes de enviar/);
  assert.match(guide, /Móvil a confirmar/);
  assert.match(guide, /El destinatario recibe mi número de móvil/);
  assert.match(guide, /transfermovil-before-payment\.jpg/);
  assert.match(guide, /Después de enviar/);
  assert.match(guide, /Nro\. Transaccion/);
  assert.match(guide, /transfermovil-transaction-number\.jpg/);
  assert.match(guide, /no copies el código de la imagen/i);
  assert.match(guide, /1500|ejemplos/i);
  const paymentBlock = storefront.slice(storefront.indexOf("function updateWalletDepositInstructions"), storefront.indexOf("async function uploadWalletDepositProofs"));
  assert.match(paymentBlock, /walletDepositTransfermovilGuideHtml\(\)/);
  assert.match(styles, /\.wallet-transfer-guide-grid/);
  assert.match(styles, /@media\(max-width:680px\)\{[\s\S]*?\.wallet-transfer-guide-grid\{grid-template-columns:minmax\(0,1fr\)/);
});

test("las guías originales se precargan para el checkout sin conexión", () => {
  assert.ok(serviceWorker.includes("./assets/payment-guides/transfermovil-before-payment.jpg"));
  assert.ok(serviceWorker.includes("./assets/payment-guides/transfermovil-transaction-number.jpg"));
  assert.match(serviceWorker, /shell-v266/);
  assert.match(serviceWorker, /storefront-polish\\.css\\?v=39/);
  assert.match(storefront, /storefront-polish\\.css\\?v=39/);
});



test("la recarga de Coronas organiza los métodos en pestañas con iconos como la ficha de juego", () => {
  assert.match(storefront, /id="walletDepositMethodChoices"[^>]*role="tablist"/);
  assert.match(storefront, /id="walletDepositMethodPanel"[^>]*role="tabpanel"/);
  assert.match(storefront, /role="tab"[^>]*data-wallet-method/);
  assert.match(storefront, /function walletDepositMethodTabKeydown\(event\)/);
  assert.match(storefront, /gamePaymentMethodIcon\(name\)/);
  assert.match(storefront, /aria-selected=/);
  assert.match(storefront, /aria-controls="walletDepositMethodPanel"/);
  assert.match(storefront, /walletDepositAvailableMethods\(\)/);
});

test("Transferencia CUP separa sus aplicaciones en una segunda fila de pestañas accesibles", () => {
  assert.match(storefront, /id="walletDepositSubmethodChoices"[^>]*role="tablist"/);
  assert.match(storefront, /id="walletDepositSubmethodPanel"[^>]*role="tabpanel"/);
  assert.match(storefront, /role="tab"[^>]*data-wallet-submethod/);
  assert.match(storefront, /function walletDepositSubmethodTabKeydown\(event\)/);
  assert.match(storefront, /aria-controls="walletDepositSubmethodPanel"/);
  for (const label of ["Transfermóvil", "EnZona", "Bolsa MiTransfer", "iPhone · Banca Remota"]) {
    assert.ok(storefront.includes(label), "Debe conservar la opción " + label);
  }
});

test("la primera pantalla explica la selección y presenta tasa, mínimo y revisión por separado", () => {
  assert.match(storefront, /Elige cómo pagar y cuánto recargar/);
  assert.match(storefront, /Elige tu método de pago/);
  assert.match(storefront, /Aplicación de pago/);
  assert.match(storefront, /¿Cuánto vas a recargar\?/);
  assert.match(storefront, /wallet-deposit-rate-main/);
  assert.match(storefront, /wallet-deposit-rate-minimum/);
  assert.match(storefront, /wallet-deposit-rate-status/);
  assert.match(storefront, /Método e importe/);
  assert.match(storefront, /Pago y comprobante/);
  assert.match(storefront, /Solicitud recibida/);
});

test("las pestañas de métodos se adaptan a móvil sin desplazamiento horizontal y conservan foco visible", () => {
  assert.match(styles, /\.wallet-deposit-method-choices[\s\S]*?grid-template-columns:repeat\(3,minmax\(0,1fr\)\)/);
  assert.match(styles, /\.wallet-deposit-submethod-choices[\s\S]*?grid-template-columns:repeat\(2,minmax\(0,1fr\)\)/);
  assert.match(styles, /\.wallet-deposit-method-choice:focus-visible/);
  assert.match(styles, /\.wallet-deposit-submethod-choice:focus-visible/);
  assert.match(styles, /@media\(prefers-reduced-motion:reduce\)/);
});

test("la recarga conserva la selección dinámica, el cálculo, el bono y los datos de envío existentes", () => {
  assert.match(storefront, /walletSettings\.cup_per_corona/);
  assert.match(storefront, /walletMobileUnitsPerCorona\(\)/);
  assert.match(storefront, /walletDepositCreditedAmount\(method,amount\)/);
  assert.match(storefront, /firstStatus=String\(walletReferralSummary\?\.first_deposit_status\|\|"available"\)/);
  assert.match(storefront, /firstStatus==="pending"/);
  assert.match(storefront, /firstStatus==="obtained"/);
  assert.match(storefront, /requestWalletDeposit\(\)/);
  assert.match(storefront, /submit_wallet_deposit_proofs/);
  assert.match(storefront, /admin_review_wallet_deposit/);
});
