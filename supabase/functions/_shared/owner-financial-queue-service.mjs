import { buildOwnerFinanceDirectPaymentQueue } from "./owner-financial-source-eligibility.mjs";

const MAX_LIMIT = 200;
const MAX_OFFSET = 10000;

/** @param {unknown} value @returns {value is Record<string, unknown>} */
function isRecord(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

/**
 * @typedef {{ ok: true, limit: number, offset: number } | { ok: false, error: string }} QueueRequestResult
 *
 * Validate a small, read-only pagination request. Unknown parameters are rejected
 * so a browser cannot influence SQL filters or pass source identifiers.
 * @param {unknown} [input]
 * @returns {QueueRequestResult}
 */
export function parseOwnerFinancialQueueRequest(input = {}) {
  if (!isRecord(input)) {
    return { ok: false, error: "invalid_request" };
  }

  const unknown = Object.keys(input).some((key) => key !== "limit" && key !== "offset");
  if (unknown) return { ok: false, error: "unsupported_request_field" };

  const limit = input.limit === undefined ? 100 : input.limit;
  const offset = input.offset === undefined ? 0 : input.offset;

  if (typeof limit !== "number" || !Number.isSafeInteger(limit) || limit < 1 || limit > MAX_LIMIT) {
    return { ok: false, error: "invalid_limit" };
  }
  if (typeof offset !== "number" || !Number.isSafeInteger(offset) || offset < 0 || offset > MAX_OFFSET) {
    return { ok: false, error: "invalid_offset" };
  }

  return { ok: true, limit, offset };
}

/**
 * Convert the server-only RPC result into the minimal administrative DTO.
 * The RPC intentionally returns sensitive source fields only to this server
 * function so eligibility can be re-evaluated; they are never copied to items.
 */
export function buildOwnerFinancialQueuePage(sourcePayload, request) {
  if (!isRecord(sourcePayload) ||
      !Array.isArray(sourcePayload.orders) ||
      !Array.isArray(sourcePayload.ete_events) ||
      !Array.isArray(sourcePayload.transfer_events) ||
      typeof sourcePayload.has_more !== "boolean") {
    throw new TypeError("invalid_queue_source_payload");
  }

  const { limit, offset } = request || {};
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > MAX_LIMIT ||
      !Number.isSafeInteger(offset) || offset < 0 || offset > MAX_OFFSET) {
    throw new TypeError("invalid_queue_page_request");
  }

  // Prevent an unexpectedly broad RPC response from amplifying memory use.
  if (sourcePayload.orders.length > limit ||
      sourcePayload.ete_events.length > limit ||
      sourcePayload.transfer_events.length > limit) {
    throw new TypeError("queue_source_payload_exceeds_page_limit");
  }
  if ([...sourcePayload.orders, ...sourcePayload.ete_events, ...sourcePayload.transfer_events]
      .some((row) => !isRecord(row))) {
    throw new TypeError("invalid_queue_source_row");
  }

  const queue = buildOwnerFinanceDirectPaymentQueue({
    orders: sourcePayload.orders,
    eteEvents: sourcePayload.ete_events,
    transferEvents: sourcePayload.transfer_events,
    limit,
  });

  return {
    items: queue.items,
    counts: queue.counts,
    returned: queue.items.length,
    total_in_page: queue.total,
    limit,
    offset,
    has_more: sourcePayload.has_more,
    next_offset: sourcePayload.has_more ? offset + queue.items.length : null,
  };
}

export const OWNER_FINANCIAL_QUEUE_LIMITS = Object.freeze({
  maxLimit: MAX_LIMIT,
  maxOffset: MAX_OFFSET,
});
