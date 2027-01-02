const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const source = fs.readFileSync(
  path.join(__dirname, "../assets/owner-financial-ledger.js"),
  "utf8",
);

test("admin queue calls only the read-only Edge Function with bounded pagination", () => {
  const start = source.indexOf("async function loadOwnerFinancialQueue(");
  const end = source.indexOf("async function loadOwnerFinancialLedger(", start);
  assert.ok(start >= 0 && end > start, "queue loader must be present");
  const loader = source.slice(start, end);

  assert.match(loader, /db\.functions\.invoke\("owner-finance-queue"/);
  assert.match(loader, /limit:OWNER_FINANCE_QUEUE_PAGE_SIZE/);
  assert.match(loader, /offset:ownerFinanceQueueOffset/);
  assert.doesNotMatch(loader, /db\.rpc\s*\(|db\.from\s*\(|\.insert\s*\(|\.update\s*\(|\.delete\s*\(|\.upsert\s*\(/);
});

test("queue UI renders a privacy-minimal view without raw HTML or source identifiers", () => {
  const start = source.indexOf("function renderOwnerFinancialQueue(");
  const end = source.indexOf("async function loadOwnerFinancialQueue(", start);
  assert.ok(start >= 0 && end > start, "queue renderer must be present");
  const renderer = source.slice(start, end);

  assert.doesNotMatch(renderer, /innerHTML|insertAdjacentHTML/);
  for (const sensitiveField of [
    "user_id",
    "sender_phone",
    "payment_sender_phone",
    "payment_reference",
    "recipient_account_hash",
    "recipient_account_last4",
    "proof_path",
    "raw_message",
  ]) {
    assert.equal(renderer.includes(sensitiveField), false, sensitiveField + " must not be rendered");
  }
  assert.match(renderer, /order_reference/);
  assert.match(renderer, /payment_method/);
  assert.match(renderer, /payment_occurred_at/);
  assert.match(renderer, /payment_status/);
  assert.match(renderer, /delivery_status/);
});
