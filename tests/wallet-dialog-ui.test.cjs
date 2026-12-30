const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const storefront = fs.readFileSync(path.join(root, "index.html"), "utf8");
const styles = fs.readFileSync(path.join(root, "assets", "storefront-polish.css"), "utf8");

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
