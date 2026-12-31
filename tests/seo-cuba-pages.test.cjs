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
const mobileLegends = read("recargar-mobile-legends-cuba.html");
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

test("el hub central distribuye enlaces a las dos guías nuevas", () => {
  assert.ok(hub.includes("pase-booyah-free-fire-cuba.html"));
  assert.ok(hub.includes("pases-mobile-legends-cuba.html"));
});

test("la guía de Free Fire responde a la búsqueda desde Android y enlaza el Pase Booyah", () => {
  assert.match(freeFire, /Cómo recargar diamantes de Free Fire desde Android/i);
  assert.ok(freeFire.includes("pase-booyah-free-fire-cuba.html"));
});

test("la guía principal de Mobile Legends enlaza su guía de pases y membresías", () => {
  assert.ok(mobileLegends.includes("pases-mobile-legends-cuba.html"));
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
  assert.match(serviceWorker, /shell-v257/);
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
  assert.ok(freeFire.includes('<title>Recargar diamantes Free Fire Cuba por ID | El Castillo</title>'));
  assert.ok(freeFire.includes('<h1>Cómo recargar diamantes de Free Fire desde Cuba por ID</h1>'));
  assert.match(freeFire, /Qué se comprueba antes de autorizar la recarga/i);
  assert.match(freeFire, /el comprobante se asocia al pedido/i);
  assert.match(freeFire, /nombre mostrado/i);
  assert.match(freeFire, /no compartas la contraseña/i);
  assert.match(freeFire, /no realices otro pago ni crees otro pedido/i);
  assert.ok(freeFire.includes("consultar-estado-recarga-cuba.html"));
  assert.ok(freeFire.includes("como-pagar-recargas-juegos-cuba.html"));
  assert.doesNotMatch(freeFire, /[0-9]+(?:[.,][0-9]{1,2})?\s*(?:CUP|USDT)\b/i);
});

test("las guías relacionadas enlazan a Free Fire con texto descriptivo", () => {
  assert.ok(hub.includes('<a href="./recargar-free-fire-cuba.html">Cómo recargar diamantes de Free Fire desde Cuba por ID</a>'));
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

const exactAutomaticPaymentDisclosure = "Saldo móvil Cubacel (ETECSA) y Transfermóvil se confirman automáticamente cuando el sistema recibe una notificación válida y la relaciona con un único pedido o depósito mediante coincidencia exacta. Si la notificación no llega, no coincide o es ambigua, el pago pasa a revisión manual. EnZona, MiTransfer, Banca Remota/iPhone y USDT requieren revisión manual.";

test("las páginas públicas explican con precisión la confirmación automática de Cubacel y Transfermóvil", () => {
  for (const file of paymentTruthPages) {
    const html = read(file);
    assert.ok(html.includes(exactAutomaticPaymentDisclosure), file + " debe mostrar la condición exacta de confirmación automática");
    assert.doesNotMatch(html, /(?:las transferencias CUP|los pagos por transferencia CUP),?\s+(?:el\s+)?saldo móvil(?:\s+y USDT)?\s+(?:se revisan|requieren revisión)/i, file + " no debe afirmar que todos los pagos CUP y saldo móvil son manuales");
    assert.doesNotMatch(html, /mejores precios del mercado|precios más bajos de Cuba|somos los más baratos/i, file + " no debe publicar comparaciones de precio sin evidencia");
  }
});

test("la portada ofrece enlaces descriptivos y rastreables a las cinco páginas de juego", () => {
  const links = [
    ['recargar-free-fire-cuba.html', "Recargar diamantes Free Fire LATAM desde Cuba por UID"],
    ['recargar-blood-strike-cuba.html', "Recargar Blood Strike Global desde Cuba por ID"],
    ['recargar-mobile-legends-cuba.html', "Recargar Mobile Legends Global desde Cuba con User ID y Zone ID"],
    ['recargar-pubg-mobile-cuba.html', "Recargar PUBG Mobile Global desde Cuba por Character ID"],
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


test("el hub y sus datos estructurados no contradicen la confirmación automática de Cubacel y Transfermóvil", () => {
  const faq = jsonLd(hub).flatMap(node => node["@graph"] || [node]).find(node => node["@type"] === "FAQPage");
  const paymentAnswer = faq?.mainEntity?.find(item => item.name === "¿Cuándo se autoriza la recarga?")?.acceptedAnswer?.text || "";
  assert.match(paymentAnswer, /Cubacel \(ETECSA\) y Transfermóvil pueden confirmarse automáticamente/i);
  assert.match(paymentAnswer, /notificación válida/i);
  assert.match(paymentAnswer, /único pedido o depósito/i);
  assert.match(paymentAnswer, /EnZona, MiTransfer, Banca Remota\/iPhone y USDT requieren revisión manual/i);
  assert.doesNotMatch(paymentAnswer, /transferencia CUP, saldo móvil o USDT, el pago se revisa/i);
});

test("la guía de pagos, la página institucional y llms.txt no dicen que todos los pagos externos son manuales", () => {
  for (const file of ["como-pagar-recargas-juegos-cuba.html", "sobre-tienda-el-castillo.html", "llms.txt"]) {
    const html = read(file);
    assert.doesNotMatch(html, /pagos externos se revisan antes de autorizar|pagos externos se revisan antes de iniciar ese plazo/i, file);
    assert.doesNotMatch(html, /los otros métodos pasan por la revisión del pago/i, file);
  }
});
