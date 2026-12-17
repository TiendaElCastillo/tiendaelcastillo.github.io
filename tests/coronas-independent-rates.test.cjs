const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const root = path.join(__dirname, "..");
const indexHtml = fs.readFileSync(path.join(root, "index.html"), "utf8");
const migration = fs.readFileSync(
  path.join(root, "supabase/migrations/20261205224500_coronas_independent_deposit_rates.sql"),
  "utf8"
);
const approvedRatesMigration = fs.readFileSync(
  path.join(root, "supabase/migrations/20261205221800_restore_approved_coronas_rates.sql"),
  "utf8"
);
const welcomeBonusMigration = fs.readFileSync(
  path.join(root, "supabase/migrations/20261124222142_coronas_production_wallet_and_first_purchase_rewards.sql"),
  "utf8"
);
const currentRatesMigration = fs.readFileSync(
  path.join(root, "supabase/migrations/20261217210613_align_payment_pricing_defaults_1200_255.sql"),
  "utf8"
);

test("Coronas usa tasas propias y no altera las tasas mayoristas de los juegos", () => {
  assert.match(migration, /ADD COLUMN IF NOT EXISTS cup_per_corona[\s\S]*DEFAULT 1170/);
  assert.match(migration, /ADD COLUMN IF NOT EXISTS mobile_units_per_corona[\s\S]*DEFAULT 310/);
  assert.match(migration, /SET cup_per_corona = 1170,[\s\S]*mobile_units_per_corona = 310/);
  assert.match(approvedRatesMigration, /cup_per_corona SET DEFAULT 1200,[\s\S]*mobile_units_per_corona SET DEFAULT 320/);
  assert.match(approvedRatesMigration, /SET cup_per_corona = 1200,[\s\S]*mobile_units_per_corona = 320/);
  assert.match(migration, /'cup_per_corona', v_settings\.cup_per_corona/);
  assert.match(migration, /'mobile_units_per_corona', v_settings\.mobile_units_per_corona/);
  assert.match(currentRatesMigration, /cup_per_usd SET DEFAULT 1200[\s\S]*cup_per_corona SET DEFAULT 1200[\s\S]*mobile_units_per_corona SET DEFAULT 255/);\n  assert.match(currentRatesMigration, /mobile_credit_units SET DEFAULT 255[\s\S]*mobile_cost_cup SET DEFAULT 1200[\s\S]*mobile_units_per_usdt SET DEFAULT 255/);\n  assert.match(currentRatesMigration, /SET cup_per_usd = 1200,[\s\S]*cup_per_corona = 1200,[\s\S]*mobile_units_per_corona = 255/);\n  assert.match(currentRatesMigration, /SET usdt_cup_rate = 1200,[\s\S]*markup_percent = 13,[\s\S]*mobile_units_per_usdt = 255/);\n  assert.match(indexHtml, /walletSettings=\{cup_per_corona:1200,mobile_units_per_corona:255,/);
  assert.match(indexHtml, /walletSettings\.cup_per_corona/);
  assert.match(indexHtml, /walletSettings\.mobile_units_per_corona/);
  assert.match(indexHtml, /1 Corona = 1 USDT\./);
  assert.doesNotMatch(indexHtml.slice(
    indexHtml.indexOf("async function saveWalletSettings(){"),
    indexHtml.indexOf("async function loadWalletData(){")
  ), /from\("pricing_settings"\)/);
});

test("la base de datos mantiene el mínimo de 1 Corona en los tres métodos", () => {
  assert.match(migration, /NEW\.amount < v_rate[\s\S]*recarga mínima es 1 Corona/);
  assert.match(migration, /NEW\.amount < 1[\s\S]*recarga mínima es 1 USDT/);
  assert.match(migration, /NEW\.amount < ceil\(v_units_per_corona\)[\s\S]*recarga mínima es % unidades de saldo móvil/);
  assert.match(migration, /IF coalesce\(NEW\.credited_amount, 0\) < 1 THEN/);
});

test("el formulario calcula 1.200 CUP, 255 unidades y 1 USDT por Corona", () => {
  const start = indexHtml.indexOf("function walletMobileUnitsPerCorona(){");
  const end = indexHtml.indexOf("function goWalletDepositStep(step){", start);
  assert.notEqual(start, -1);
  assert.notEqual(end, -1);
  const helpers = indexHtml.slice(start, end);
  const context = { walletSettings: { cup_per_corona: 1200, mobile_units_per_corona: 255 } };
  const result = vm.runInNewContext(
    helpers + `
      ({
        mobileUnits: walletMobileUnitsPerCorona(),
        cupMinimum: walletDepositMinimum("Transferencia CUP"),
        usdtMinimum: walletDepositMinimum("USDT"),
        mobileMinimum: walletDepositMinimum("Saldo móvil"),
        cupCredit: walletDepositCreditedAmount("Transferencia CUP", 1200),
        usdtCredit: walletDepositCreditedAmount("USDT", 1),
        mobileCredit: walletDepositCreditedAmount("Saldo móvil", 255)
      })
    `,
    context
  );
  assert.equal(result.mobileUnits, 255);
  assert.equal(result.cupMinimum, 1200);
  assert.equal(result.usdtMinimum, 1);
  assert.equal(result.mobileMinimum, 255);
  assert.equal(result.cupCredit, 1);
  assert.equal(result.usdtCredit, 1);
  assert.equal(result.mobileCredit, 1);
});

test("se conserva el bono del 3 % en la primera recarga aprobada y solo una vez", () => {
  assert.match(welcomeBonusMigration, /v_welcome_bonus := round\(v_deposit\.credited_amount \* 0\.03,4\)/);
  assert.match(welcomeBonusMigration, /if not v_has_previous_deposit then/);
  assert.match(welcomeBonusMigration, /v_deposit\.credited_amount \+ v_welcome_bonus/);
  assert.match(welcomeBonusMigration, /castle-wallet-first-deposit:/);
});
