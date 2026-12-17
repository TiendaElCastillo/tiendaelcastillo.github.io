const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const root = path.join(__dirname, "..");
const indexHtml = fs.readFileSync(path.join(root, "index.html"), "utf8");
const migration = fs.readFileSync(
  path.join(root, "supabase/migrations/20261217230000_unify_catalog_prices_by_usdt.sql"),
  "utf8"
);

function unifiedPrices(providerCost, markup = 13, cupPerUsdt = 1200, mobilePerUsdt = 255) {
  const priceUsdtCents = Math.ceil(providerCost * (1 + markup / 100) * 100 - 1e-9);
  return {
    usdt: Number((priceUsdtCents / 100).toFixed(2)),
    cup: Math.ceil(priceUsdtCents * cupPerUsdt / 100 - 1e-9),
    mobile: Math.ceil(priceUsdtCents * mobilePerUsdt / 100 - 1e-9)
  };
}

test("todos los métodos parten del precio final en USDT y usan un solo margen", () => {
  assert.match(migration, /NEW\.price_usdt := ceil\(NEW\.provider_cost \* \(1 \+ v_markup \/ 100\) \* 100\) \/ 100/);
  assert.match(migration, /NEW\.price_transfer := ceil\(NEW\.price_usdt \* v_rate\)/);
  assert.match(migration, /NEW\.price_mobile := ceil\(NEW\.price_usdt \* v_mobile_units\)/);
  assert.match(migration, /ALTER COLUMN rounding_cup SET DEFAULT 1/);
  assert.match(migration, /mobile_markup_percent SET DEFAULT 13/);
  assert.match(migration, /booyah_markup_percent SET DEFAULT 13/);
  assert.match(migration, /UPDATE public\.products p\s+SET provider_cost = p\.provider_cost/);
  assert.match(indexHtml, /Margen general sobre el coste/);
  assert.match(indexHtml, /Los dos importes se derivan del precio USDT/);
  assert.doesNotMatch(indexHtml, /id="pricingMobileMarkup"|id="pricingBooyahMarkup"|id="pricingRounding"/);
});

test("los 110 diamantes conservan 0,81 USDT y sus conversiones coinciden", () => {
  assert.deepEqual(unifiedPrices(0.71), { usdt: 0.81, cup: 972, mobile: 207 });
});

test("el Pase Booyah LATAM usa el mismo 13 % que cualquier otro producto", () => {
  assert.deepEqual(unifiedPrices(0.7996), { usdt: 0.91, cup: 1092, mobile: 233 });
  assert.deepEqual(unifiedPrices(2.2119), { usdt: 2.5, cup: 3000, mobile: 638 });
});

test("la calculadora administrativa no admite un margen especial para Booyah ni para saldo móvil", () => {
  assert.match(indexHtml, /function previewRetailPrice\(\)/);
  assert.match(indexHtml, /const retailUsdtCents=Math\.ceil\(cost\*\(1\+markup\/100\)\*100-1e-9\)/);
  assert.match(indexHtml, /const saleCup=Math\.ceil\(retailUsdtCents\*rate\/100-1e-9\)/);
  assert.match(indexHtml, /const mobileAmount=Math\.ceil\(retailUsdtCents\*mobileUnitsPerUsdt\/100-1e-9\)/);
});
