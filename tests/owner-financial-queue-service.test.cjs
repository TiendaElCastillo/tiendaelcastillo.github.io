const test = require("node:test");
const assert = require("node:assert/strict");
const {
  buildOwnerFinancialQueuePage,
  parseOwnerFinancialQueueRequest,
  OWNER_FINANCIAL_QUEUE_LIMITS,
} = require("../supabase/functions/_shared/owner-financial-queue-service.mjs");

const orderId = "11111111-1111-4111-8111-111111111111";
const eventId = "22222222-2222-4222-8222-222222222222";
const postedAt = "2027-01-02T10:15:00.000Z";

function sourceOrder(overrides = {}) {
  return {
    id: orderId,
    order_code: "TC-QUEUE-01",
    status: "processing",
    central_one_status: "not_submitted",
    payment_confirmed_at: postedAt,
    payment_confirmed_by: null,
    payment_source: "direct",
    payment_method: "Saldo móvil",
    payment_sender_phone: "55555555",
    payment_reported_amount: null,
    proof_path: "private/proofs/customer-upload.jpg",
    player_id_validated: true,
    player_id_validated_at: postedAt,
    price: "1200.00",
    payment_confirmation_source: "ete_cubacel",
    payment_confirmation_event_id: eventId,
    payment_confirmation_transfer_event_id: null,
    payment_submethod: null,
    ...overrides,
  };
}

function sourceEvent(overrides = {}) {
  return {
    id: eventId,
    status: "matched",
    matched_order_id: orderId,
    sender: "ETECSA",
    amount: "1200.00",
    currency: "CUP",
    posted_at: postedAt,
    received_at: "2027-01-02T10:17:00.000Z",
    sender_phone: "55555555",
    ...overrides,
  };
}

test("request defaults and valid page bounds are deterministic", () => {
  assert.deepEqual(parseOwnerFinancialQueueRequest(), {
    ok: true,
    limit: 100,
    offset: 0,
  });
  assert.deepEqual(parseOwnerFinancialQueueRequest({ limit: 200, offset: 10000 }), {
    ok: true,
    limit: 200,
    offset: 10000,
  });
  assert.equal(OWNER_FINANCIAL_QUEUE_LIMITS.maxLimit, 200);
  assert.equal(OWNER_FINANCIAL_QUEUE_LIMITS.maxOffset, 10000);
});

test("request rejects client filters, non-integers, oversized limits and offsets", () => {
  for (const value of [
    null,
    [],
    { limit: "100" },
    { limit: 0 },
    { limit: 201 },
    { limit: 1.5 },
    { offset: -1 },
    { offset: 10001 },
    { after: "2027-01-02" },
    { order_id: orderId },
  ]) {
    assert.equal(parseOwnerFinancialQueueRequest(value).ok, false);
  }
});

test("server source rows are required, typed as arrays and bounded to requested page size", () => {
  const bad = [
    null,
    {},
    { orders: [], ete_events: [], transfer_events: [] },
    { orders: [], ete_events: [], transfer_events: [], has_more: "false" },
    { orders: [null], ete_events: [], transfer_events: [], has_more: false },
  ];
  for (const source of bad) {
    assert.throws(
      () => buildOwnerFinancialQueuePage(source, { limit: 1, offset: 0 }),
      TypeError,
    );
  }
  assert.throws(
    () => buildOwnerFinancialQueuePage({
      orders: [sourceOrder(), sourceOrder({ id: "33333333-3333-4333-8333-333333333333" })],
      ete_events: [],
      transfer_events: [],
      has_more: false,
    }, { limit: 1, offset: 0 }),
    /exceeds_page_limit/,
  );
});

test("queue service returns only the sanitized DTO and a continuation offset", () => {
  const page = buildOwnerFinancialQueuePage({
    orders: [sourceOrder()],
    ete_events: [sourceEvent()],
    transfer_events: [],
    has_more: true,
  }, { limit: 1, offset: 20 });

  assert.equal(page.returned, 1);
  assert.equal(page.total_in_page, 1);
  assert.equal(page.has_more, true);
  assert.equal(page.next_offset, 21);
  assert.equal(page.items[0].payment_status, "ready_for_accounting_review");
  assert.equal(page.items[0].asset_code, "MOBILE");
  assert.equal(page.items[0].proof_present, true);

  const forbidden = [
    "user_id",
    "sender_phone",
    "payment_sender_phone",
    "payment_reference",
    "recipient_account_hash",
    "recipient_account_last4",
    "proof_path",
    "raw_message",
    "payment_reported_amount",
  ];
  for (const key of forbidden) {
    assert.equal(key in page.items[0], false, "DTO must not expose " + key);
  }
  assert.equal(JSON.stringify(page).includes("private/proofs"), false);
  assert.equal(JSON.stringify(page).includes("55555555"), false);
});
