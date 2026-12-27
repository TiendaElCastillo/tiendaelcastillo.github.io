CREATE TABLE IF NOT EXISTS private.enzona_cup_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  device_id uuid NOT NULL REFERENCES private.ete_cubacel_devices(id) ON DELETE RESTRICT,
  fingerprint text NOT NULL UNIQUE CHECK (fingerprint ~ '^[a-f0-9]{64}$'),
  source_sender text NOT NULL CHECK (source_sender = 'EnZona'),
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  currency text NOT NULL CHECK (currency = 'CUP'),
  transaction_reference text NOT NULL CHECK (transaction_reference ~ '^[A-Z0-9]{8,32}$'),
  package_name text NOT NULL CHECK (package_name ~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'),
  message_time_ms bigint NOT NULL CHECK (message_time_ms > 0),
  posted_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending','matched','ambiguous','conflict','rejected')),
  candidate_order_id uuid UNIQUE REFERENCES public.orders(id) ON DELETE RESTRICT,
  match_reason text,
  matched_at timestamptz,
  last_attempt_at timestamptz,
  UNIQUE (source_sender, transaction_reference)
);

CREATE TABLE IF NOT EXISTS private.enzona_cup_audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_id uuid REFERENCES private.enzona_cup_events(id) ON DELETE RESTRICT,
  order_id uuid REFERENCES public.orders(id) ON DELETE RESTRICT,
  device_id uuid REFERENCES private.ete_cubacel_devices(id) ON DELETE RESTRICT,
  action text NOT NULL,
  reason text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE private.enzona_cup_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.enzona_cup_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.enzona_cup_events, private.enzona_cup_audit FROM PUBLIC, anon, authenticated;

CREATE INDEX IF NOT EXISTS enzona_cup_events_pending_idx
  ON private.enzona_cup_events(posted_at, received_at)
  WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS enzona_cup_audit_event_idx
  ON private.enzona_cup_audit(event_id, created_at DESC);

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_submethod text,
  ADD COLUMN IF NOT EXISTS payment_confirmation_enzona_event_id uuid;

-- Preserve legacy CUP orders with payment_submethod NULL. Runtime matching may
-- interpret NULL as the historical Transfermovil flow, but records remain
-- visibly legacy and are not retroactively assigned a new submethod.

ALTER TABLE public.orders
  DROP CONSTRAINT IF EXISTS orders_payment_submethod_check,
  DROP CONSTRAINT IF EXISTS orders_payment_confirmation_source_check,
  ADD CONSTRAINT orders_payment_submethod_check
    CHECK (payment_submethod IS NULL OR payment_submethod IN ('transfermovil','enzona','mitransfer','hipone')),
  ADD CONSTRAINT orders_payment_confirmation_source_check
    CHECK (payment_confirmation_source IS NULL OR payment_confirmation_source IN ('ete_cubacel','transfermovil','enzona')),
  ADD CONSTRAINT orders_payment_confirmation_enzona_event_id_fkey
    FOREIGN KEY (payment_confirmation_enzona_event_id)
    REFERENCES private.enzona_cup_events(id) ON DELETE RESTRICT;

CREATE UNIQUE INDEX IF NOT EXISTS orders_payment_confirmation_enzona_event_unique
  ON public.orders(payment_confirmation_enzona_event_id)
  WHERE payment_confirmation_enzona_event_id IS NOT NULL;

ALTER TABLE private.direct_order_proof_uploads
  ADD COLUMN IF NOT EXISTS payment_submethod text;

ALTER TABLE private.direct_order_proof_uploads
  DROP CONSTRAINT IF EXISTS direct_order_proof_uploads_payment_submethod_check,
  ADD CONSTRAINT direct_order_proof_uploads_payment_submethod_check
    CHECK (payment_submethod IS NULL OR payment_submethod IN ('transfermovil','enzona','mitransfer','hipone'));

COMMENT ON COLUMN public.orders.payment_submethod IS
  'CUP submethod: transfermovil, enzona, mitransfer or hipone. Transfermóvil is the legacy default for NULL.';
COMMENT ON TABLE private.enzona_cup_events IS
  'Signed EnZona inbound notifications. Payment reconciliation uses exact amount, transaction reference and time, never recipient-card data.';
