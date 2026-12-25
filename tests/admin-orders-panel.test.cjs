const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const html = fs.readFileSync(path.join(root, "index.html"), "utf8");
const css = fs.readFileSync(path.join(root, "assets/admin-panel.css"), "utf8");
const sw = fs.readFileSync(path.join(root, "sw.js"), "utf8");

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
  assert.match(html, /admin-panel\.css\?v=35/);
  assert.match(sw, /shell-v232/);
  assert.match(sw, /admin-panel\.css\?v=35/);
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
    ["hipone", "hipone-placeholder.svg"]
  ]) {
    assert.match(choices, new RegExp('id:"' + id + '"[^\\n]*iconFile:"' + file + '"'));
    const svgPath = path.join(root, "assets", "payment-logos", file);
    assert.ok(fs.existsSync(svgPath), "Falta el icono local " + file);
    assert.match(fs.readFileSync(svgPath, "utf8"), /<svg[\\s>]/);
    assert.ok(html.includes('data-transfer-cup-submethod="\'+item.id+\'"'));
  }
  assert.match(choices, /id:"hipone"[^\\n]*brandVerified:false/);
  assert.match(choices, /id:"transfermovil"[^\\n]*brandVerified:true/);
  assert.match(choices, /id:"enzona"[^\\n]*brandVerified:true/);
  assert.match(choices, /id:"mitransfer"[^\\n]*brandVerified:true/);
  assert.match(html, /aria-pressed="\'+\(active\?"true":"false"\)\+'/);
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
