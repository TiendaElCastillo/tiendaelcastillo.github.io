CREATE INDEX IF NOT EXISTS payment_duplicate_alerts_primary_order_idx
  ON private.payment_duplicate_alerts(primary_order_id)
  WHERE primary_order_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS payment_duplicate_alerts_duplicate_order_idx
  ON private.payment_duplicate_alerts(duplicate_order_id)
  WHERE duplicate_order_id IS NOT NULL;
