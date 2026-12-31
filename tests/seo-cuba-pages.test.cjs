const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const read = file => fs.existsSync(path.join(root, file))
  ? fs.readFileSync(path.join(root, file), "utf8")
  : "";
const homepage = read("index.html");
const hub = read("recargas-juegos-cuba.html");
const freeFire = read("recargar-free-fire-cuba.html");
const bloodStrike = read("recargar-blood-strike-cuba.html");
const mobileLegends = read("recargar-mobile-legends-cuba.html");
const pubgMobile = read("recargar-pubg-mobile-cuba.html");
const arenaBreakout = read("recargar-arena-breakout-cuba.html");
const paymentGuide = read("como-pagar-recargas-juegos-cuba.html");
const sitemap = read("sitemap.xml");
const llms = read("llms.txt");
const serviceWorker = read("sw.js");

const pages = [
  { file: "pase-booyah-free-fire-cuba.html", title: "Pase Booyah Free Fire en Cuba | Tienda El Castillo", required: ["LATAM", "UID", "Android", "Pase Booyah"] },
  { file: "pases-mobile-legends-cuba.html", title: "Pases Mobile Legends en Cuba | Tienda El Castillo", required: ["GLOBAL", "User ID", "Zone ID", "membresías"] }
].map(page => ({ ...page, html: read(page.file) }));

const publicPages = [
  "index.html",
  "recargas-juegos-cuba.html",
  "pase-booyah-free-fire-cuba.html",
  "pases-mobile-legends-cuba.html",
  "recargar-free-fire-cuba.html",
  "recargar-mobile-legends-cuba.html",
  "recargar-blood-strike-cuba.html",
  "recargar-pubg-mobile-cuba.html",
  "recargar-arena-breakout-cuba.html",
  "como-pagar-recargas-juegos-cuba.html",
  "consultar-estado-recarga-cuba.html",
  "sobre-tienda-el-castillo.html",
  "canal-whatsapp-tienda-el-castillo.html"
];

function jsonLd(source) {
  return [...source.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/gi)]
    .map(match => JSON.parse(match[1]));
}

function plainText(value) {
  return value.replace(/<[^>]+>/g, "").replace(/&amp;/g, "&").trim();
}

test("la portada anuncia recargas por ID en Cuba y enlaza las guías de servicio", () => {
  assert.match(homepage, /<h1>Recargas de videojuegos desde Cuba por ID<\/h1>/i);
  for (const file of [
    "recargas-juegos-cuba.html",
    "recargar-free-fire-cuba.html",
    "recargar-mobile-legends-cuba.html",
    "pase-booyah-free-fire-cuba.html",
    "pases-mobile-legends-cuba.html"
  ]) assert.ok(homepage.includes(file), "La portada debe enlazar a " + file);
});

test("el hub central distribuye enlaces descriptivos y estructura los productos por juego", () => {
  assert.ok(hub.includes("pase-booyah-free-fire-cuba.html"));
  assert.ok(hub.includes("pases-mobile-legends-cuba.html"));
  for (const anchor of [
    '<a href="./recargar-blood-strike-cuba.html">Oro de Blood Strike Global por ID:</a>',
    '<a href="./recargar-mobile-legends-cuba.html">Diamantes Mobile Legends Global — User ID y Zone ID:</a>',
    '<a href="./recargar-pubg-mobile-cuba.html">UC de PUBG Mobile Global por Character ID:</a>',
    '<a href="./recargar-arena-breakout-cuba.html">Arena Breakout Mobile Global por Player ID:</a>'
  ]) assert.ok(hub.includes(anchor), "El hub necesita un enlace descriptivo: " + anchor);
  const description = hub.match(/<meta name="description" content="([^"]+)"/i)?.[1] || "";
  assert.match(description, /diamantes Free Fire.*Oro de Blood Strike.*diamantes Mobile Legends.*UC de PUBG/i);
  const graph = jsonLd(hub).flatMap(node => node["@graph"] || [node]);
  const webPage = graph.find(node => node["@type"] === "WebPage");
  const itemList = graph.find(node => node["@type"] === "ItemList");
  const faq = graph.find(node => node["@type"] === "FAQPage");
  assert.equal(webPage?.description, description);
  assert.ok(itemList?.itemListElement.some(item => /Oro de Blood Strike Global por ID/i.test(item.name)));
  assert.ok(itemList?.itemListElement.some(item => /Diamantes Mobile Legends.*User ID y Zone ID/i.test(item.name)));
  assert.ok(itemList?.itemListElement.some(item => /UC PUBG Mobile.*Character ID/i.test(item.name)));
  const dataQuestion = faq?.mainEntity.find(item => item.name === "¿Qué datos necesito para cada juego?");
  assert.ok(dataQuestion);
  assert.ok(hub.includes("<h3>" + dataQuestion.name + "</h3><p>" + dataQuestion.acceptedAnswer.text + "</p>"), "La FAQ visible debe coincidir exactamente con FAQPage");
});

test("la guía de Free Fire responde a la búsqueda desde Android y enlaza el Pase Booyah", () => {
  assert.match(freeFire, /Cómo recargar diamantes de Free Fire desde Android/i);
  assert.ok(freeFire.includes("pase-booyah-free-fire-cuba.html"));
});


test("la página Free Fire responde a la búsqueda comercial y a las dudas de pago de Cuba", () => {
  const title = freeFire.match(/<title>([^<]+)<\/title>/i)?.[1] || "";
  const description = freeFire.match(/<meta name="description" content="([^"]+)"/i)?.[1] || "";
  assert.equal(title, "Diamantes Free Fire por ID en Cuba | Tienda El Castillo");
  assert.ok(title.length <= 60);
  assert.ok(description.length <= 160);
  assert.match(freeFire, /Recargar diamantes Free Fire en Cuba por UID \(LATAM\)/i);
  assert.match(freeFire, /Cómo pagar diamantes Free Fire desde Cuba/i);
  assert.match(freeFire, /saldo móvil Cubacel \(ETECSA\)/i);
  assert.match(freeFire, /Transfermóvil/i);
  assert.match(freeFire, /el importe final se muestra/i);
  const graph = jsonLd(freeFire).flatMap(node => node["@graph"] || [node]);
  const faq = graph.find(node => node["@type"] === "FAQPage");
  const howTo = faq?.mainEntity.find(item => item.name === "¿Cómo recargar diamantes de Free Fire desde Cuba por UID?");
  assert.ok(howTo, "La FAQ debe responder directamente cómo completar la recarga");
  assert.match(howTo.acceptedAnswer.text, /Inicia sesión.*UID o Player ID/i);
  assert.match(howTo.acceptedAnswer.text, /LATAM/i);
  assert.match(howTo.acceptedAnswer.text, /No compartas (?:tu|la) contraseña/i);
  assert.ok(faq.mainEntity.some(item => item.name === "¿Puedo pagar diamantes Free Fire con Transfermóvil o saldo móvil Cubacel?"));
});


test("Blood Strike responde a las preguntas de recarga por ID y pago desde Cuba", () => {
  assert.match(bloodStrike, /<title>Recargar Blood Strike por ID en Cuba \| Tienda El Castillo<\/title>/i);
  assert.match(bloodStrike, /<h1>Recargar Oro de Blood Strike desde Cuba por ID<\/h1>/i);
  assert.match(bloodStrike, /Recarga Oro \(Gold\) de Blood Strike Global desde Cuba por ID de jugador/i);
  assert.match(bloodStrike, /Cómo recargar Blood Strike desde Cuba por ID/i);
  assert.match(bloodStrike, /Cómo pagar una recarga de Blood Strike desde Cuba/i);
  assert.match(bloodStrike, /Oro \(Gold\) de Blood Strike Global/i);
  assert.match(bloodStrike, /no MENA/i);
  const graph = jsonLd(bloodStrike).flatMap(node => node["@graph"] || [node]);
  const faq = graph.find(node => node["@type"] === "FAQPage");
  for (const question of [
    "¿Cómo recargar en Blood Strike por ID?",
    "¿Dónde puedo recargar Blood Strike desde Cuba?",
    "¿Puedo pagar Blood Strike desde Cuba con Transfermóvil o saldo móvil?"
  ]) {
    assert.ok(faq?.mainEntity.some(item => item.name === question), "Falta la FAQ: " + question);
    assert.ok(bloodStrike.includes(`<h3>${question}</h3>`), "FAQ no visible: " + question);
  }
  const howTo = faq.mainEntity.find(item => item.name === "¿Cómo recargar en Blood Strike por ID?");
  assert.match(howTo.acceptedAnswer.text, /ID de jugador/i);
  assert.match(howTo.acceptedAnswer.text, /Global/i);
  assert.match(howTo.acceptedAnswer.text, /No compartas tu contraseña/i);
});

test("la guía principal de Mobile Legends enlaza su guía de pases y membresías", () => {
  assert.ok(mobileLegends.includes("pases-mobile-legends-cuba.html"));
  assert.match(mobileLegends, /<title>Diamantes Mobile Legends por ID en Cuba \| Tienda El Castillo<\/title>/i);
  assert.match(mobileLegends, /<h1>Recargar diamantes de Mobile Legends desde Cuba por User ID y Zone ID<\/h1>/i);
  assert.match(mobileLegends, /Recarga diamantes de Mobile Legends Global desde Cuba con User ID \+ Zone ID/i);
  assert.match(pubgMobile, /<title>UC PUBG Mobile en Cuba por ID \| Tienda El Castillo<\/title>/i);
  assert.match(pubgMobile, /<h1>Recargar UC de PUBG Mobile desde Cuba por Character ID<\/h1>/i);
  assert.match(pubgMobile, /Recarga UC de PUBG Mobile Global desde Cuba por Character ID/i);
  assert.match(arenaBreakout, /<title>Arena Breakout Mobile por ID en Cuba \| Tienda El Castillo<\/title>/i);
  assert.match(arenaBreakout, /Arena Breakout: Infinite para PC/i);
  assert.match(paymentGuide, /<h1>Cómo pagar recargas de juegos en Cuba<\/h1>/i);
});

test("la guía de pagos distingue Cubacel, Transfermóvil y revisión manual sin repetir instrucciones", () => {
  const html = paymentGuide;
  const title = html.match(/<title>([^<]+)<\/title>/i)?.[1] || "";
  const description = html.match(/<meta name="description" content="([^"]+)"/i)?.[1] || "";
  assert.equal(title, "Cómo pagar recargas de juegos en Cuba | Tienda El Castillo");
  assert.ok(description.length <= 160);
  assert.match(description, /saldo móvil Cubacel.*transferencia CUP por Transfermóvil/i);
  assert.match(html, /<h1>Cómo pagar recargas de juegos en Cuba<\/h1>/i);
  assert.match(html, /<h3>Transferencia en CUP mediante Transfermóvil<\/h3>/i);
  assert.match(html, /<h3>Saldo móvil Cubacel \(ETECSA\)<\/h3>/i);
  assert.match(html, /Las transferencias realizadas por EnZona, MiTransfer o Banca Remota\/iPhone requieren revisión manual/i);
  assert.match(html, /Las operaciones con USDT requieren revisión manual/i);

  const afterStart = html.indexOf("<h2>Después de pagar: conserva el comprobante y revisa el pedido</h2>");
  const afterEnd = html.indexOf("</section>", afterStart);
  const afterSection = afterStart >= 0 && afterEnd >= 0 ? html.slice(afterStart, afterEnd) : "";
  assert.ok(afterSection);
  assert.equal(afterSection.split("El saldo móvil Cubacel (ETECSA) y las transferencias CUP mediante Transfermóvil pueden confirmarse automáticamente").length - 1, 1);
  assert.equal(afterSection.split("Consulta el estado actualizado desde tu cuenta").length - 1, 1);
  assert.match(afterSection, /no realices un segundo pago ni crees otro pedido/i);

  const graph = jsonLd(html).flatMap(node => node["@graph"] || [node]);
  const webPage = graph.find(node => node["@type"] === "WebPage");
  const faq = graph.find(node => node["@type"] === "FAQPage");
  assert.equal(webPage?.description, description);
  for (const question of faq?.mainEntity || []) {
    assert.ok(html.includes("<h3>" + question.name + "</h3><p>" + question.acceptedAnswer.text + "</p>"), "FAQ visible no coincide con Schema.org: " + question.name);
  }
  const methods = faq?.mainEntity.find(item => item.name === "¿Qué métodos de pago puedo utilizar?");
  assert.ok(methods?.acceptedAnswer.text.includes("Cubacel (ETECSA)"));
  assert.ok(methods?.acceptedAnswer.text.includes("Transfermóvil"));
  assert.ok(methods?.acceptedAnswer.text.includes("EnZona, MiTransfer, Banca Remota/iPhone y USDT requieren revisión manual"));
});

test("cada nueva guía es indexable, canónica y mantiene metadatos concisos", () => {
  for (const page of pages) {
    assert.ok(page.html.length > 0, "Falta crear " + page.file);
    assert.match(page.html, /<html lang="es-CU">/i);
    assert.match(page.html, /<meta name="robots" content="index,follow/i);
    assert.ok(page.html.includes('href="https://tiendaelcastillo.github.io/' + page.file + '"'));
    assert.ok(page.html.includes('hreflang="es-CU"'));
    const title = page.html.match(/<title>([^<]+)<\/title>/i)?.[1] || "";
    const description = page.html.match(/<meta name="description" content="([^"]+)"/i)?.[1] || "";
    assert.equal(title, page.title);
    assert.ok(title.length > 0 && title.length <= 60, page.file + " necesita un título de hasta 60 caracteres");
    assert.ok(description.length > 0 && description.length <= 160, page.file + " necesita una descripción de hasta 160 caracteres");
    assert.equal([...page.html.matchAll(/<h1\b/gi)].length, 1);
    assert.match(page.html, /"dateModified":"2026-12-31"/);
  }
});

test("los datos estructurados de cada guía describen el contenido visible", () => {
  for (const page of pages) {
    const graph = jsonLd(page.html).flatMap(node => node["@graph"] || [node]);
    const title = page.html.match(/<title>([^<]+)<\/title>/i)?.[1];
    const description = page.html.match(/<meta name="description" content="([^"]+)"/i)?.[1];
    const webPage = graph.find(node => node["@type"] === "WebPage");
    const faq = graph.find(node => node["@type"] === "FAQPage");
    const breadcrumb = graph.find(node => node["@type"] === "BreadcrumbList");
    assert.equal(webPage?.name, title);
    assert.equal(webPage?.description, description);
    assert.equal(webPage?.dateModified, "2026-12-31");
    assert.ok(faq && faq.mainEntity.length >= 4, page.file + " necesita preguntas frecuentes útiles");
    assert.ok(breadcrumb && breadcrumb.itemListElement.length === 3, page.file + " necesita migas de navegación");
    const headings = [...page.html.matchAll(/<h3[^>]*>([\s\S]*?)<\/h3>/gi)].map(match => plainText(match[1]));
    for (const question of faq.mainEntity.map(item => item.name)) {
      assert.ok(headings.includes(question), "FAQ no visible en " + page.file + ": " + question);
    }
  }
});

test("las guías nuevas explican sus identificadores y no inventan precios ni stock permanente", () => {
  for (const page of pages) {
    for (const item of page.required) {
      assert.ok(page.html.toLowerCase().includes(item.toLowerCase()), page.file + " debe explicar " + item);
    }
    assert.match(page.html, /No necesitas compartir la contraseña/i);
    assert.match(page.html, /después de iniciar sesión/i);
    assert.doesNotMatch(page.html, /\b\d+(?:[.,]\d{1,2})?\s*(?:CUP|USDT)\b/i);
    assert.doesNotMatch(page.html, /Central One|entrega instantánea|garantizada 24\/7/i);
  }
});

test("las dos guías nuevas figuran en el sitemap y en llms.txt", () => {
  for (const page of pages) {
    const url = "https://tiendaelcastillo.github.io/" + page.file;
    assert.ok(sitemap.includes("<loc>" + url + "</loc><lastmod>2026-12-31</lastmod>"));
    assert.ok(llms.includes(url));
  }
});

test("el service worker precarga las guías públicas y renueva la caché del sitio", () => {
  assert.match(serviceWorker, /shell-v260/);
  for (const page of pages) assert.ok(serviceWorker.includes("./" + page.file));
  assert.ok(serviceWorker.includes("./sobre-tienda-el-castillo.html"));
  assert.ok(serviceWorker.includes("./consultar-estado-recarga-cuba.html"));
});

test("las páginas públicas principales permiten ampliar la pantalla con el zoom del navegador", () => {
  for (const file of publicPages) {
    const html = read(file);
    assert.ok(html.length > 0, "No se encontró " + file);
    const viewport = html.match(/<meta name="viewport" content="([^"]+)"/i)?.[1] || "";
    assert.ok(viewport, file + " necesita meta viewport");
    assert.doesNotMatch(viewport, /maximum-scale\s*=\s*1|user-scalable\s*=\s*no/i, file + " no debe bloquear el zoom");
  }
});

const deliveryPages = [
  "index.html", "recargas-juegos-cuba.html", "recargar-free-fire-cuba.html",
  "recargar-mobile-legends-cuba.html", "pase-booyah-free-fire-cuba.html",
  "pases-mobile-legends-cuba.html", "como-pagar-recargas-juegos-cuba.html",
  "consultar-estado-recarga-cuba.html", "sobre-tienda-el-castillo.html"
];

test("las páginas públicas explican el plazo real de entrega y cuándo empieza a contar", () => {
  for (const file of deliveryPages) {
    const html = read(file);
    assert.match(html, /(?:menos de 10 minutos|inferior a 10 minutos)/i, file + " debe mostrar el plazo habitual");
    assert.match(html, /hasta 30 minutos/i, file + " debe informar el plazo de mayor demanda");
    assert.match(html, /pago está confirmado/i, file + " debe explicar cuándo comienza el plazo");
    assert.match(html, /ID y la región/i, file + " debe explicar la validación de datos");
  }
  assert.doesNotMatch(homepage, /No prometemos entrega instantánea/i);
  assert.match(llms, /inferior a 10 minutos.*hasta 30 minutos/i);
});

test("Inicio conserva el contador real de todas las recargas entregadas y deja las pruebas detalladas en Sobre", () => {
  assert.match(homepage, /<section class="store-delivery-card" aria-label="Total de recargas entregadas">/);
  assert.match(homepage, /id="storeDeliveredCount"/);
  assert.match(homepage, /id="storeDeliveryLabel"/);
  assert.match(homepage, /db\.rpc\("get_total_delivered_recargas"\)/);
  assert.doesNotMatch(homepage, /store-proof-panel|ID y región revisados|Pago comprobado/i);
  const about = read("sobre-tienda-el-castillo.html");
  assert.match(about, /Pruebas del proceso que puedes comprobar/i);
});

test("la página pública Sobre explica cómo verificar identidad del pedido, pago y soporte", () => {
  const about = read("sobre-tienda-el-castillo.html");
  assert.match(about, /Pruebas del proceso que puedes comprobar/i);
  assert.match(about, /nombre mostrado/i);
  assert.match(about, /Comprobante recibido/i);
  assert.match(about, /Mis solicitudes/i);
  assert.match(about, /no se acredita una devolución anticipada/i);
  assert.match(about, /consultar-estado-recarga-cuba\.html/);
  assert.match(about, /como-pagar-recargas-juegos-cuba\.html/);
  assert.match(about, /castle-trust-blue-theme/);
  assert.doesNotMatch(about, /aggregateRating|ratingValue|5 estrellas/i);
});



test("la guía Free Fire responde a la búsqueda de recarga desde Cuba y explica comprobaciones reales", () => {
  assert.ok(freeFire.includes('<title>Diamantes Free Fire por ID en Cuba | Tienda El Castillo</title>'));
  assert.ok(freeFire.includes('<h1>Recargar diamantes Free Fire en Cuba por UID (LATAM)</h1>'));
  assert.match(freeFire, /Qué se comprueba antes de autorizar la recarga/i);
  assert.match(freeFire, /Una captura por sí sola no confirma que el dinero haya llegado/i);
  assert.match(freeFire, /nombre mostrado/i);
  assert.match(freeFire, /no compartas la contraseña de tu cuenta/i);
  assert.match(freeFire, /no realices otro pago ni crees otro pedido/i);
  assert.ok(freeFire.includes("consultar-estado-recarga-cuba.html"));
  assert.ok(freeFire.includes("como-pagar-recargas-juegos-cuba.html"));
  assert.doesNotMatch(freeFire, /[0-9]+(?:[.,][0-9]{1,2})?\s*(?:CUP|USDT)\b/i);
});

test("las guías relacionadas enlazan a Free Fire con texto descriptivo", () => {
  assert.ok(hub.includes('<a href="./recargar-free-fire-cuba.html">Recargar diamantes Free Fire en Cuba por UID (LATAM)</a>'));
  assert.ok(read("como-pagar-recargas-juegos-cuba.html").includes('<a href="./recargar-free-fire-cuba.html">Guía para pagar y recargar Free Fire desde Cuba</a>'));
  assert.ok(read("consultar-estado-recarga-cuba.html").includes('<a href="./recargar-free-fire-cuba.html">Guía de recarga Free Fire LATAM por UID</a>'));
  assert.ok(read("sobre-tienda-el-castillo.html").includes('<a href="./recargar-free-fire-cuba.html">Cómo funciona la recarga de Free Fire LATAM</a>'));
});


const paymentTruthPages = [
  "index.html",
  "recargas-juegos-cuba.html",
  "recargar-free-fire-cuba.html",
  "recargar-blood-strike-cuba.html",
  "recargar-mobile-legends-cuba.html",
  "recargar-pubg-mobile-cuba.html",
  "recargar-arena-breakout-cuba.html",
  "como-pagar-recargas-juegos-cuba.html",
  "consultar-estado-recarga-cuba.html",
  "sobre-tienda-el-castillo.html",
  "pase-booyah-free-fire-cuba.html",
  "pases-mobile-legends-cuba.html"
];

const exactAutomaticPaymentDisclosure = "El saldo móvil Cubacel (ETECSA) y las transferencias CUP mediante Transfermóvil pueden confirmarse automáticamente cuando llega una notificación válida y coincide exactamente con un único pedido o depósito.";

test("las páginas públicas explican con precisión la confirmación automática de Cubacel y Transfermóvil", () => {
  for (const file of paymentTruthPages) {
    const html = read(file);
    assert.ok(html.includes(exactAutomaticPaymentDisclosure), file + " debe mostrar la condición exacta de confirmación automática");
    assert.doesNotMatch(html, /(?:las transferencias CUP|los pagos por transferencia CUP),?\s+(?:el\s+)?saldo móvil(?:\s+y USDT)?\s+(?:se revisan|requieren revisión)/i, file + " no debe afirmar que todos los pagos CUP y saldo móvil son manuales");
    assert.doesNotMatch(html, /precios más bajos de Cuba|somos los más baratos|garantizamos el precio más bajo|nadie tiene mejores precios/i, file + " no debe publicar comparaciones de precio sin evidencia");
  }
});

test("la portada ofrece enlaces descriptivos y rastreables a las cinco páginas de juego", () => {
  const links = [
    ['recargar-free-fire-cuba.html', "Recargar diamantes Free Fire LATAM desde Cuba por UID"],
    ['recargar-blood-strike-cuba.html', "Recargar Oro de Blood Strike Global desde Cuba por ID"],
    ['recargar-mobile-legends-cuba.html', "Recargar diamantes Mobile Legends Global desde Cuba con User ID y Zone ID"],
    ['recargar-pubg-mobile-cuba.html', "Recargar UC de PUBG Mobile Global desde Cuba por Character ID"],
    ['recargar-arena-breakout-cuba.html', "Recargar Arena Breakout Mobile Global desde Cuba por Player ID"]
  ];
  for (const [file, anchor] of links) {
    assert.ok(homepage.includes('href="./' + file + '">' + anchor + '</a>'), "Falta el enlace descriptivo a " + file);
  }
});

test("las páginas de juego mantienen la información comercial honesta y conducen al catálogo", () => {
  const gamePages = paymentTruthPages.slice(2, 7);
  for (const file of gamePages) {
    const html = read(file);
    assert.match(html, /No necesitas compartir la contraseña/i, file);
    assert.match(html, /después de iniciar sesión/i, file);
    assert.match(html, /consultar-estado-recarga-cuba\.html/, file + " debe enlazar al seguimiento del pedido");
    assert.doesNotMatch(html, /\b\d+(?:[.,]\d{1,2})?\s*(?:CUP|USDT)\b/i, file + " no debe exponer tarifas públicas");
  }
});


test("las páginas públicas no duplican el bloque de pagos y mantienen la información dentro del contenido principal", () => {
  for (const file of paymentTruthPages.filter(file => file !== "index.html")) {
    const html = read(file);
    assert.doesNotMatch(html, /<section class="section payment-automation-section"/, file + " no debe añadir un segundo bloque después del contenido principal");
    assert.ok(html.includes(exactAutomaticPaymentDisclosure), file + " debe explicar Cubacel y Transfermóvil con la condición de coincidencia única");
    assert.doesNotMatch(html, /La recarga de Coronas a la Cartera es diferente: el saldo queda pendiente hasta que la tienda revise y apruebe el pago/i, file + " no debe presentar todos los depósitos como manuales");
    assert.doesNotMatch(html, /añadir Coronas a la Cartera (?:también )?requiere que la tienda revise y apruebe el depósito/i, file + " debe reconocer la conciliación automática compatible");
  }
});

test("las respuestas FAQ visibles y FAQPage describen la misma confirmación automática", () => {
  const paymentQuestion = /¿(?:Cuándo se autoriza la recarga\?|Las recargas pagadas con Coronas son automáticas\?|Cómo sé si mi recarga fue autorizada\?|Qué sucede después de pagar\?|Cómo se confirma una recarga\?|Las compras con Coronas se procesan automáticamente\?|Puedo pagar diamantes Free Fire con Transfermóvil o saldo móvil Cubacel\?)/i;
  for (const file of paymentTruthPages.filter(file => file !== "index.html")) {
    const html = read(file);
    const graph = jsonLd(html).flatMap(node => node["@graph"] || [node]);
    const faq = graph.find(node => node["@type"] === "FAQPage");
    assert.ok(faq, file + " debe conservar FAQPage");
    const body = html.slice(html.indexOf("<body>"));
    const visible = new Map([...body.matchAll(/<article[^>]*>\s*<h3[^>]*>([\s\S]*?)<\/h3>\s*<p[^>]*>([\s\S]*?)<\/p>\s*<\/article>/gi)]
      .map(match => [match[1].replace(/<[^>]+>/g, "").trim(), match[2].replace(/<[^>]+>/g, "").replace(/&amp;/g, "&").trim()]));
    const relevant = faq.mainEntity.filter(item => paymentQuestion.test(item.name));
    assert.ok(relevant.length > 0, file + " debe explicar la confirmación en una pregunta frecuente");
    for (const item of relevant) {
      const answer = item.acceptedAnswer?.text || "";
      assert.ok(visible.has(item.name), file + " debe mostrar la pregunta FAQ: " + item.name);
      assert.equal(visible.get(item.name), answer, file + " debe alinear la respuesta visible y JSON-LD: " + item.name);
      assert.match(answer, /Cubacel \(ETECSA\)/i, file + " debe identificar ETECSA");
      assert.match(answer, /Transfermóvil/i, file + " debe identificar Transfermóvil");
      assert.match(answer, /notificación válida/i, file + " debe exigir una notificación válida");
      assert.match(answer, /único (?:pedido|depósito)/i, file + " debe exigir una coincidencia única");
      assert.match(answer, /EnZona, MiTransfer, Banca Remota\/iPhone y USDT requieren revisión manual/i, file + " debe aclarar los métodos manuales");
    }
  }
});


test("la tienda comunica su objetivo de precios competitivos sin convertirlo en una garantía no demostrada", () => {
  const pricingPositioningPages = [
    "index.html",
    "recargas-juegos-cuba.html",
    "recargar-free-fire-cuba.html",
    "recargar-blood-strike-cuba.html",
    "recargar-mobile-legends-cuba.html",
    "recargar-pubg-mobile-cuba.html",
    "recargar-arena-breakout-cuba.html",
    "sobre-tienda-el-castillo.html"
  ];
  for (const file of pricingPositioningPages) {
    const html = read(file);
    assert.match(html, /Trabajamos cada día para ofrecerte los mejores precios del mercado cubano/i, file + " debe comunicar el objetivo de precios competitivos");
    assert.match(html, /el importe final se muestra dentro de tu cuenta antes de confirmar/i, file + " debe mantener la transparencia de precios antes del pago");
    assert.doesNotMatch(html, /somos los más baratos|garantizamos el precio más bajo|nadie tiene mejores precios/i, file + " no debe convertir el objetivo en una garantía universal");
  }
});

test("las fichas de juego alinean título, descripción, H1 y datos estructurados con la búsqueda cubana", () => {
  const topicalPages = [
    {
      html: freeFire,
      title: "Diamantes Free Fire por ID en Cuba | Tienda El Castillo",
      h1: "Recargar diamantes Free Fire en Cuba por UID (LATAM)",
      terms: ["diamantes Free Fire", "UID", "LATAM"]
    },
    {
      html: bloodStrike,
      title: "Recargar Blood Strike por ID en Cuba | Tienda El Castillo",
      h1: "Recargar Oro de Blood Strike desde Cuba por ID",
      terms: ["Oro (Gold)", "Blood Strike Global", "ID de jugador"]
    },
    {
      html: mobileLegends,
      title: "Diamantes Mobile Legends por ID en Cuba | Tienda El Castillo",
      h1: "Recargar diamantes de Mobile Legends desde Cuba por User ID y Zone ID",
      terms: ["diamantes", "User ID + Zone ID", "Global"]
    },
    {
      html: pubgMobile,
      title: "UC PUBG Mobile en Cuba por ID | Tienda El Castillo",
      h1: "Recargar UC de PUBG Mobile desde Cuba por Character ID",
      terms: ["UC de PUBG Mobile", "Global", "Character ID"]
    },
    {
      html: arenaBreakout,
      title: "Arena Breakout Mobile por ID en Cuba | Tienda El Castillo",
      h1: "Recargar Arena Breakout Mobile desde Cuba por ID",
      terms: ["Arena Breakout Mobile Global", "Player ID", "Arena Breakout: Infinite para PC"]
    }
  ];

  for (const page of topicalPages) {
    const title = page.html.match(/<title>([^<]+)<\/title>/i)?.[1] || "";
    const description = page.html.match(/<meta name="description" content="([^"]+)"/i)?.[1] || "";
    assert.equal(title, page.title);
    assert.ok(title.length <= 60, title + " debe ser conciso");
    assert.ok(description.length > 0 && description.length <= 160);
    assert.ok(page.html.includes("<h1>" + page.h1 + "</h1>"));
    assert.ok(page.html.includes('<meta property="og:title" content="' + title + '">'));
    assert.ok(page.html.includes('<meta name="twitter:title" content="' + title + '">'));
    assert.ok(page.html.includes('<meta property="og:description" content="' + description + '">'));
    assert.ok(page.html.includes('<meta name="twitter:description" content="' + description + '">'));
    for (const term of page.terms) assert.ok(page.html.toLowerCase().includes(term.toLowerCase()), title + " debe explicar " + term);
    const graph = jsonLd(page.html).flatMap(node => node["@graph"] || [node]);
    const webPage = graph.find(node => node["@type"] === "WebPage");
    assert.equal(webPage?.name, title);
    assert.equal(webPage?.description, description);
    assert.match(page.html, /<meta name="robots" content="index,follow/i);
    assert.equal([...page.html.matchAll(/<h1\b/gi)].length, 1);
  }
});


test("las 13 páginas públicas mantienen coherencia entre title, description, Open Graph, Twitter y WebPage", () => {
  const files = [
    "index.html",
    "recargas-juegos-cuba.html",
    "recargar-free-fire-cuba.html",
    "pase-booyah-free-fire-cuba.html",
    "recargar-mobile-legends-cuba.html",
    "pases-mobile-legends-cuba.html",
    "recargar-blood-strike-cuba.html",
    "recargar-pubg-mobile-cuba.html",
    "recargar-arena-breakout-cuba.html",
    "como-pagar-recargas-juegos-cuba.html",
    "consultar-estado-recarga-cuba.html",
    "sobre-tienda-el-castillo.html",
    "canal-whatsapp-tienda-el-castillo.html"
  ];

  for (const file of files) {
    const html = read(file);
    const title = html.match(/<title>([^<]+)<\/title>/i)?.[1] || "";
    const description = html.match(/<meta name="description" content="([^"]+)"/i)?.[1] || "";
    const ogTitle = html.match(/<meta property="og:title" content="([^"]+)"/i)?.[1] || "";
    const ogDescription = html.match(/<meta property="og:description" content="([^"]+)"/i)?.[1] || "";
    const twitterTitle = html.match(/<meta name="twitter:title" content="([^"]+)"/i)?.[1] || "";
    const twitterDescription = html.match(/<meta name="twitter:description" content="([^"]+)"/i)?.[1] || "";
    const canonical = html.match(/<link rel="canonical" href="([^"]+)"/i)?.[1] || "";
    const graph = jsonLd(html).flatMap(node => node["@graph"] || [node]);
    const webPage = graph.find(node => node["@type"] === "WebPage");
    const expectedCanonical = file === "index.html"
      ? "https://tiendaelcastillo.github.io/"
      : "https://tiendaelcastillo.github.io/" + file;

    assert.ok(title, file + " necesita title");
    assert.ok(description, file + " necesita meta description");
    assert.ok(title.length <= 60, file + " necesita un title conciso");
    assert.ok(description.length <= 160, file + " necesita una meta description concisa");
    assert.equal(ogTitle, title, file + " debe alinear Open Graph title");
    assert.equal(twitterTitle, title, file + " debe alinear Twitter title");
    assert.equal(ogDescription, description, file + " debe alinear Open Graph description");
    assert.equal(twitterDescription, description, file + " debe alinear Twitter description");
    assert.equal(canonical, expectedCanonical, file + " debe tener canonical autorreferente");
    assert.match(html, /<meta name="robots" content="index,follow/i);
    assert.equal([...html.matchAll(/<h1\b/gi)].length, 1, file + " debe tener un H1");
    assert.equal(webPage?.name, title, file + " debe alinear WebPage.name");
    assert.equal(webPage?.description, description, file + " debe alinear WebPage.description");
    assert.equal(webPage?.url, expectedCanonical, file + " debe alinear WebPage.url");
    if (file === "canal-whatsapp-tienda-el-castillo.html") {
      assert.equal(webPage?.dateModified, "2026-12-31");
      assert.ok(sitemap.includes("<loc>https://tiendaelcastillo.github.io/" + file + "</loc><lastmod>2026-12-31</lastmod>"));
    }
  }
});


test("las guías de pases explican pagos sin duplicaciones y conservan las condiciones reales", () => {
  const booyah = read("pase-booyah-free-fire-cuba.html");
  const mobilePasses = read("pases-mobile-legends-cuba.html");
  assert.ok(booyah.includes("<h1>Cómo solicitar el Pase Booyah de Free Fire en Cuba por UID</h1>"));

  for (const [file, html, heading] of [
    ["pase-booyah-free-fire-cuba.html", booyah, "Pago y seguimiento del pedido"],
    ["pases-mobile-legends-cuba.html", mobilePasses, "Pagos y seguimiento"]
  ]) {
    const start = html.indexOf("<h2>" + heading + "</h2>");
    const end = html.indexOf("</section>", start);
    const paymentSection = start >= 0 && end >= 0 ? html.slice(start, end) : "";
    assert.ok(paymentSection, file + " debe tener una sección de pagos");
    assert.equal(paymentSection.includes("<p>Sí."), false, file + " no debe conservar un Sí sin pregunta anterior");
    assert.equal(paymentSection.split("Cubacel (ETECSA)").length - 1, 1, file + " no debe duplicar Cubacel");
    assert.equal(paymentSection.split("Transfermóvil").length - 1, 1, file + " no debe duplicar Transfermóvil");
    assert.ok(paymentSection.includes("notificación válida"));
    assert.ok(paymentSection.includes("coincide exactamente con un único pedido o depósito"));
    assert.ok(paymentSection.includes("EnZona, MiTransfer, Banca Remota/iPhone y USDT requieren revisión manual"));
    assert.ok(paymentSection.includes("El comprobante recibido no confirma por sí solo"));
    assert.ok(paymentSection.includes("guía de pagos de Tienda El Castillo"));
  }
});

test("Google recibe el nombre de marca preferido y un favicon PNG coherente", () => {
  const graph = jsonLd(homepage).flatMap(node => node["@graph"] || [node]);
  const website = graph.find(node => node["@type"] === "WebSite");
  assert.equal(website?.name, "Tienda El Castillo");
  assert.deepEqual(website?.alternateName, ["El Castillo"]);
  assert.equal(website?.url, "https://tiendaelcastillo.github.io/");
  for (const file of publicPages) {
    const html = read(file);
    assert.match(
      html,
      /<link rel="icon" type="image\\/png" sizes="64x64" href="\\/favicon\\.png">/i,
      "El favicon debe ser único y compatible en " + file
    );
  }
  assert.ok(fs.existsSync(path.join(root, "favicon.png")), "Falta el favicon PNG de 64×64");
  assert.match(serviceWorker, /shell-v260/);
});
