-- Cubacel ETECSA payment automation: staging-safe, private and additive.
-- Does not alter checkout, manual payment review, CUP transfers, USDT or Coronas.

CREATE TABLE IF NOT EXISTS private.ete_cubacel_devices (
  id uuid PRIMARY KEY,
  public_key_b64 text NOT NULL CHECK (length(public_key_b64) BETWEEN 100 AND 4096),
  fingerprint text NOT NULL UNIQUE CHECK (fingerprint ~ '^[a-f0-9]{64}$'),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','revoked')),
  created_by_admin uuid NOT NULL REFERENCES auth.users(id),
  paired_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  revoked_by uuid REFERENCES auth.users(id),
  last_seen_at timestamptz
);

CREATE TABLE IF NOT EXISTS private.ete_cubacel_pairing_codes (
  code_hash text PRIMARY KEY CHECK (code_hash ~ '^[a-f0-9]{64}$'),
  created_by_admin uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL,
  used_at timestamptz,
  used_by_device uuid REFERENCES private.ete_cubacel_devices(id)
);

CREATE TABLE IF NOT EXISTS private.ete_cubacel_nonces (
  device_id uuid NOT NULL REFERENCES private.ete_cubacel_devices(id) ON DELETE RESTRICT,
  nonce uuid NOT NULL,
  fingerprint text NOT NULL CHECK (fingerprint ~ '^[a-f0-9]{64}$'),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (device_id, nonce)
);

CREATE TABLE IF NOT EXISTS private.ete_cubacel_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  device_id uuid NOT NULL REFERENCES private.ete_cubacel_devices(id) ON DELETE RESTRICT,
  fingerprint text NOT NULL UNIQUE CHECK (fingerprint ~ '^[a-f0-9]{64}$'),
  sender text NOT NULL CHECK (sender = 'ETECSA'),
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  currency text NOT NULL CHECK (currency = 'CUP'),
  sender_phone text NOT NULL CHECK (sender_phone ~ '^[56][0-9]{7}$'),
  package_name text NOT NULL CHECK (package_name ~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'),
  message_time_ms bigint NOT NULL CHECK (message_time_ms > 0),
  posted_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN ('pending','matched','ambiguous','conflict','rejected')),
  match_reason text,
  matched_order_id uuid UNIQUE REFERENCES public.orders(id) ON DELETE RESTRICT,
  matched_at timestamptz,
  last_attempt_at timestamptz
);

CREATE TABLE IF NOT EXISTS private.ete_cubacel_audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_id uuid REFERENCES private.ete_cubacel_events(id) ON DELETE RESTRICT,
  order_id uuid REFERENCES public.orders(id) ON DELETE RESTRICT,
  device_id uuid REFERENCES private.ete_cubacel_devices(id) ON DELETE RESTRICT,
  action text NOT NULL,
  reason text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS ete_cubacel_events_pending_idx
  ON private.ete_cubacel_events(posted_at, received_at)
  WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS ete_cubacel_events_order_idx
  ON private.ete_cubacel_events(matched_order_id)
  WHERE matched_order_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS ete_cubacel_audit_event_idx
  ON private.ete_cubacel_audit(event_id, created_at DESC);
CREATE INDEX IF NOT EXISTS ete_cubacel_pairing_codes_expiry_idx
  ON private.ete_cubacel_pairing_codes(expires_at)
  WHERE used_at IS NULL;

ALTER TABLE private.ete_cubacel_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.ete_cubacel_pairing_codes ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.ete_cubacel_nonces ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.ete_cubacel_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.ete_cubacel_audit ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  private.ete_cubacel_devices,
  private.ete_cubacel_pairing_codes,
  private.ete_cubacel_nonces,
  private.ete_cubacel_events,
  private.ete_cubacel_audit
FROM PUBLIC, anon, authenticated;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_confirmation_source text,
  ADD COLUMN IF NOT EXISTS payment_confirmation_event_id uuid;

DO $migration$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'orders_payment_confirmation_source_check'
      AND conrelid = 'public.orders'::regclass
  ) THEN
    ALTER TABLE public.orders
      ADD CONSTRAINT orders_payment_confirmation_source_check
      CHECK (
        payment_confirmation_source IS NULL
        OR payment_confirmation_source = 'ete_cubacel'
      );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'orders_payment_confirmation_event_id_fkey'
      AND conrelid = 'public.orders'::regclass
  ) THEN
    ALTER TABLE public.orders
      ADD CONSTRAINT orders_payment_confirmation_event_id_fkey
      FOREIGN KEY (payment_confirmation_event_id)
      REFERENCES private.ete_cubacel_events(id)
      ON DELETE RESTRICT;
  END IF;
END
$migration$;

CREATE UNIQUE INDEX IF NOT EXISTS orders_payment_confirmation_event_unique
  ON public.orders(payment_confirmation_event_id)
  WHERE payment_confirmation_event_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS orders_ete_cubacel_dispatch_idx
  ON public.orders(created_at)
  WHERE payment_confirmation_source = 'ete_cubacel'
    AND status = 'processing'
    AND central_one_order_id IS NULL;

CREATE OR REPLACE FUNCTION public.ete_cubacel_issue_pairing_code(
  p_code_hash text,
  p_admin_id uuid
)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_expiry timestamptz := now() + interval '5 minutes';
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;
  IF p_code_hash IS NULL OR p_code_hash !~ '^[a-f0-9]{64}$'
     OR p_admin_id IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles
       WHERE id = p_admin_id AND role = 'admin'
     ) THEN
    RAISE EXCEPTION 'No se pudo autorizar el emparejamiento.';
  END IF;

  DELETE FROM private.ete_cubacel_pairing_codes
  WHERE created_by_admin = p_admin_id
    AND used_at IS NULL;

  INSERT INTO private.ete_cubacel_pairing_codes(code_hash, created_by_admin, expires_at)
  VALUES (p_code_hash, p_admin_id, v_expiry);

  INSERT INTO private.ete_cubacel_audit(action, reason, details)
  VALUES ('pairing_code_issued', 'admin_authorized', jsonb_build_object('expires_at', v_expiry));

  RETURN v_expiry;
END;
$function$;

CREATE OR REPLACE FUNCTION public.ete_cubacel_pair_device(
  p_code_hash text,
  p_device_id uuid,
  p_public_key_b64 text,
  p_fingerprint text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_code private.ete_cubacel_pairing_codes%rowtype;
  v_admin_id uuid;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;
  IF p_code_hash IS NULL OR p_code_hash !~ '^[a-f0-9]{64}$'
     OR p_device_id IS NULL
     OR p_public_key_b64 IS NULL OR length(p_public_key_b64) NOT BETWEEN 100 AND 4096
     OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Los datos de emparejamiento no son válidos.';
  END IF;

  SELECT * INTO v_code
  FROM private.ete_cubacel_pairing_codes
  WHERE code_hash = p_code_hash
    AND used_at IS NULL
    AND expires_at > now()
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El código ha caducado o ya fue utilizado. Genera uno nuevo desde el panel administrador.';
  END IF;

  IF EXISTS (SELECT 1 FROM private.ete_cubacel_devices WHERE id = p_device_id) THEN
    RAISE EXCEPTION 'Este dispositivo ya está registrado. Revócalo antes de volver a emparejarlo.';
  END IF;

  v_admin_id := v_code.created_by_admin;

  INSERT INTO private.ete_cubacel_devices(
    id, public_key_b64, fingerprint, status, created_by_admin
  )
  VALUES (p_device_id, p_public_key_b64, p_fingerprint, 'active', v_admin_id);

  UPDATE private.ete_cubacel_pairing_codes
  SET used_at = now(), used_by_device = p_device_id
  WHERE code_hash = p_code_hash;

  INSERT INTO private.ete_cubacel_audit(device_id, action, reason, details)
  VALUES (p_device_id, 'device_paired', 'single_use_code', jsonb_build_object('fingerprint', p_fingerprint));

  RETURN jsonb_build_object(
    'paired', true,
    'device_id', p_device_id,
    'fingerprint', p_fingerprint,
    'status', 'active'
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.ete_cubacel_get_device_key(p_device_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('found', false);
  END IF;

  RETURN jsonb_build_object(
    'found', true,
    'status', v_device.status,
    'public_key_b64', v_device.public_key_b64,
    'fingerprint', v_device.fingerprint
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.ete_cubacel_revoke_device(
  p_device_id uuid,
  p_admin_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = p_admin_id AND role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Solo un administrador puede revocar el lector.';
  END IF;

  UPDATE private.ete_cubacel_devices
  SET status = 'revoked', revoked_at = now(), revoked_by = p_admin_id
  WHERE id = p_device_id AND status = 'active';

  IF NOT FOUND THEN
    RETURN false;
  END IF;

  INSERT INTO private.ete_cubacel_audit(device_id, action, reason)
  VALUES (p_device_id, 'device_revoked', 'admin_action');

  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_event(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event private.ete_cubacel_events%rowtype;
  v_order public.orders%rowtype;
  v_candidate_id uuid;
  v_count integer := 0;
  v_phone_digits text;
BEGIN
  SELECT * INTO v_event
  FROM private.ete_cubacel_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Evento ETECSA no encontrado.';
  END IF;

  IF v_event.status <> 'pending' THEN
    RETURN jsonb_build_object('status', v_event.status, 'order_id', v_event.matched_order_id);
  END IF;

  -- Revocation also invalidates events that were received but not yet matched.
  IF NOT EXISTS (
    SELECT 1 FROM private.ete_cubacel_devices
    WHERE id = v_event.device_id AND status = 'active'
  ) THEN
    UPDATE private.ete_cubacel_events
    SET status = 'rejected', match_reason = 'device_revoked_before_match'
    WHERE id = p_event_id AND status = 'pending';
    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason)
    VALUES (p_event_id, v_event.device_id, 'event_rejected', 'device_revoked_before_match');
    RETURN jsonb_build_object('status', 'rejected', 'reason', 'device_revoked_before_match');
  END IF;

  SELECT count(*), min(o.id::text)::uuid
  INTO v_count, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Saldo móvil'
    AND o.payment_source = 'direct'
    AND round(o.price, 2) = v_event.amount
    AND o.payment_reported_amount IS NULL
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
      END
    ) = v_event.sender_phone
    AND o.created_at BETWEEN v_event.posted_at - interval '6 minutes'
                         AND v_event.posted_at + interval '6 minutes';

  v_phone_digits := v_event.sender_phone;

  UPDATE private.ete_cubacel_events
  SET last_attempt_at = now(), match_reason = NULL
  WHERE id = p_event_id;

  IF v_count = 0 THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'no_exact_order_yet'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'no_exact_order_yet');
  END IF;

  IF v_count > 1 THEN
    UPDATE private.ete_cubacel_events
    SET status = 'ambiguous', match_reason = 'multiple_exact_orders'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (p_event_id, v_event.device_id, 'event_ambiguous', 'multiple_exact_orders',
            jsonb_build_object('candidate_count', v_count));
    RETURN jsonb_build_object('status', 'ambiguous', 'candidate_count', v_count);
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_candidate_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE private.ete_cubacel_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'candidate_disappeared');
  END IF;

  IF v_order.payment_confirmed_at IS NOT NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.paid_at IS NOT NULL
     OR v_order.central_one_order_id IS NOT NULL
     OR v_order.central_one_submitted_at IS NOT NULL
     OR v_order.central_one_idempotency_key IS NOT NULL
     OR v_order.central_one_status IS DISTINCT FROM 'not_submitted' THEN
    UPDATE private.ete_cubacel_events
    SET status = 'conflict', match_reason = 'order_not_eligible_or_already_consumed'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_or_already_consumed');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_not_eligible_or_already_consumed');
  END IF;

  -- The customer may have created the order before uploading the proof.
  -- Keep the signed ETECSA event pending; the order trigger retries when it enters payment_review.
  IF v_order.status = 'pending' THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'order_not_yet_submitted'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'order_not_yet_submitted');
  END IF;

  IF v_order.status IS DISTINCT FROM 'payment_review' THEN
    UPDATE private.ete_cubacel_events
    SET status = 'conflict', match_reason = 'order_not_eligible_status'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_status');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_not_eligible_status');
  END IF;

  IF v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs'
         AND name = v_order.proof_path
     )
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'order_waiting_for_proof_or_player_validation'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'order_waiting_for_proof_or_player_validation');
  END IF;

  UPDATE public.orders
  SET status = 'processing',
      payment_confirmed_at = now(),
      payment_confirmed_by = NULL,
      paid_at = coalesce(paid_at, now()),
      payment_confirmation_source = 'ete_cubacel',
      payment_confirmation_event_id = p_event_id
  WHERE id = v_order.id
    AND status = 'payment_review'
    AND payment_confirmed_at IS NULL
    AND payment_confirmation_event_id IS NULL;

  IF NOT FOUND THEN
    UPDATE private.ete_cubacel_events
    SET status = 'conflict', match_reason = 'order_changed_during_reconciliation'
    WHERE id = p_event_id;
    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_changed_during_reconciliation');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_changed_during_reconciliation');
  END IF;

  UPDATE private.ete_cubacel_events
  SET status = 'matched',
      matched_order_id = v_order.id,
      matched_at = now(),
      match_reason = 'unique_exact_match'
  WHERE id = p_event_id AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pudo reservar el evento ETECSA de forma única.';
  END IF;

  INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, v_order.id, v_event.device_id,
    'payment_auto_confirmed', 'unique_exact_match',
    jsonb_build_object(
      'amount_cup', v_event.amount,
      'sender_phone', v_event.sender_phone,
      'posted_at', v_event.posted_at,
      'window_minutes', 6
    )
  );

  RETURN jsonb_build_object('status', 'matched', 'order_id', v_order.id);
END;
$function$;

CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_order_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event_id uuid;
BEGIN
  IF NEW.status <> 'payment_review'
     OR NEW.payment_source <> 'direct'
     OR NEW.payment_method <> 'Saldo móvil'
     OR NEW.payment_sender_phone IS NULL
     OR NEW.payment_reported_amount IS NULL
     OR NEW.proof_path IS NULL
     OR NEW.player_id_validated IS DISTINCT FROM true THEN
    RETURN NEW;
  END IF;

  FOR v_event_id IN
    SELECT e.id
    FROM private.ete_cubacel_events e
    WHERE e.status = 'pending'
      AND e.posted_at BETWEEN NEW.created_at - interval '6 minutes'
                          AND NEW.created_at + interval '6 minutes'
      AND e.amount = round(NEW.price, 2)
      AND NEW.payment_reported_amount IS NULL
      AND e.sender_phone = (
        CASE
          WHEN length(regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(NEW.payment_sender_phone,''), '[^0-9]', '', 'g')
        END
      )
    ORDER BY e.posted_at, e.received_at
    LIMIT 10
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.ete_cubacel_reconcile_event(v_event_id);
  END LOOP;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS orders_ete_cubacel_reconcile ON public.orders;
CREATE TRIGGER orders_ete_cubacel_reconcile
AFTER INSERT OR UPDATE ON public.orders
FOR EACH ROW
WHEN (
  NEW.status = 'payment_review'
  AND NEW.payment_source = 'direct'
  AND NEW.payment_method = 'Saldo móvil'
)
EXECUTE FUNCTION private.ete_cubacel_reconcile_order_trigger();

CREATE OR REPLACE FUNCTION public.ete_cubacel_ingest_event(
  p_device_id uuid,
  p_nonce uuid,
  p_fingerprint text,
  p_sender text,
  p_amount numeric,
  p_currency text,
  p_sender_phone text,
  p_package_name text,
  p_message_time_ms bigint,
  p_posted_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_event private.ete_cubacel_events%rowtype;
  v_rows integer;
  v_reconcile jsonb;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  IF p_device_id IS NULL OR p_nonce IS NULL
     OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_sender IS DISTINCT FROM 'ETECSA'
     OR p_amount IS NULL OR p_amount <= 0 OR round(p_amount, 2) <> p_amount
     OR p_currency IS DISTINCT FROM 'CUP'
     OR p_sender_phone IS NULL OR p_sender_phone !~ '^[56][0-9]{7}$'
     OR p_package_name IS NULL
     OR p_package_name !~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'
     OR p_message_time_ms IS NULL OR p_message_time_ms <= 0
     OR p_posted_at IS NULL THEN
    RAISE EXCEPTION 'El evento ETECSA contiene campos no válidos.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id AND status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Este lector no está emparejado o fue revocado.';
  END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id, nonce, fingerprint)
  VALUES (p_device_id, p_nonce, p_fingerprint)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'La petición ya fue utilizada. Se rechazó el reenvío.';
  END IF;

  INSERT INTO private.ete_cubacel_events(
    device_id, fingerprint, sender, amount, currency, sender_phone,
    package_name, message_time_ms, posted_at
  )
  VALUES (
    p_device_id, p_fingerprint, p_sender, round(p_amount, 2), p_currency,
    p_sender_phone, p_package_name, p_message_time_ms, p_posted_at
  )
  ON CONFLICT (fingerprint) DO NOTHING
  RETURNING * INTO v_event;

  IF NOT FOUND THEN
    SELECT * INTO v_event
    FROM private.ete_cubacel_events
    WHERE fingerprint = p_fingerprint;
    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella ya pertenece a otro lector. Se rechazó el evento duplicado.';
    END IF;
    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;
    RETURN jsonb_build_object(
      'accepted', true,
      'duplicate', true,
      'event_id', v_event.id,
      'status', v_event.status
    );
  END IF;

  UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

  v_reconcile := private.ete_cubacel_reconcile_event(v_event.id);

  INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason)
  VALUES (v_event.id, p_device_id, 'event_received', 'signed_device');

  RETURN jsonb_build_object(
    'accepted', true,
    'duplicate', false,
    'event_id', v_event.id,
    'status', v_reconcile->>'status',
    'reason', v_reconcile->>'reason'
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.claim_central_one_ete_cubacel_order(
  p_order_id uuid,
  p_event_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_order public.orders%rowtype;
  v_product public.products%rowtype;
  v_event private.ete_cubacel_events%rowtype;
  v_key text;
  v_target_schema_supported boolean := false;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No encontramos ese pedido.'; END IF;

  IF v_order.central_one_order_id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'claim_status','already_submitted',
      'provider_order_id',v_order.central_one_order_id,
      'reference_code',v_order.central_one_reference_code,
      'provider_status',v_order.central_one_status
    );
  END IF;

  SELECT * INTO v_event
  FROM private.ete_cubacel_events
  WHERE id = p_event_id
    AND status = 'matched'
    AND matched_order_id = p_order_id
  FOR UPDATE;

  IF NOT FOUND
     OR v_order.payment_confirmation_source IS DISTINCT FROM 'ete_cubacel'
     OR v_order.payment_confirmation_event_id IS DISTINCT FROM p_event_id
     OR v_order.payment_source IS DISTINCT FROM 'direct'
     OR v_order.payment_method IS DISTINCT FROM 'Saldo móvil'
     OR v_order.status <> 'processing'
     OR v_order.payment_confirmed_at IS NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.paid_at IS NULL
     OR v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs'
         AND name = v_order.proof_path
     )
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR v_order.provider_product_id IS NULL
     OR v_order.provider_region IS NULL THEN
    RAISE EXCEPTION 'El pago Cubacel no tiene una confirmación automática válida. No se enviará la recarga.';
  END IF;

  IF round(v_order.price, 2) IS DISTINCT FROM v_event.amount
     OR v_order.payment_reported_amount IS NOT NULL
     OR v_order.payment_sender_phone IS NULL
     OR (
       CASE
         WHEN length(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
           AND left(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
         THEN substring(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
         ELSE regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')
       END
     ) <> v_event.sender_phone
     OR abs(extract(epoch FROM (v_order.created_at - v_event.posted_at))) > 360
     OR v_order.central_one_status NOT IN ('not_submitted','submitting','retryable','unknown') THEN
    RAISE EXCEPTION 'Los datos del pago o del pedido cambiaron. Se bloqueó el envío.';
  END IF;

  SELECT * INTO v_product FROM public.products WHERE id = v_order.product_id;
  IF NOT FOUND OR v_product.active IS DISTINCT FROM true
     OR v_product.provider_product_id IS DISTINCT FROM v_order.provider_product_id
     OR upper(coalesce(v_product.provider_region,'')) <> upper(coalesce(v_order.provider_region,''))
     OR coalesce(v_product.provider_validation_supported,false) IS DISTINCT FROM true
     OR lower(coalesce(v_product.provider_status,'')) <> 'active'
     OR v_product.provider_in_stock IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'El paquete ya no está habilitado o disponible en Central One.';
  END IF;

  IF lower(coalesce(v_product.game,'')) = 'mobile legends: bang bang'
     AND upper(coalesce(v_product.provider_region,'')) <> 'GLOBAL' THEN
    RAISE EXCEPTION 'Mobile Legends solo se vende en la región GLOBAL. Este pedido no se enviará.';
  END IF;

  IF lower(coalesce(v_product.game,'')) = 'mobile legends: bang bang' THEN
    v_target_schema_supported := private.mobile_legends_target_schema_supported(
      v_product.provider_target_fields, v_product.provider_target_schema
    );
  ELSE
    v_target_schema_supported := coalesce(
      private.additional_game_target_schema_supported(
        v_product.provider_target_fields, v_product.provider_target_schema
      ),
      false
    );
  END IF;

  IF coalesce(v_product.provider_requires_target,false) IS DISTINCT FROM true
     OR NOT v_target_schema_supported THEN
    RAISE EXCEPTION 'El formato de datos del jugador cambió. La recarga quedó bloqueada.';
  END IF;

  IF v_order.central_one_status = 'submitting'
     AND v_order.central_one_submitted_at > now() - interval '90 seconds' THEN
    RETURN jsonb_build_object('claim_status','in_progress');
  END IF;

  v_key := coalesce(
    v_order.central_one_idempotency_key,
    'EC_ORDER_' || replace(v_order.id::text, '-', '')
  );

  UPDATE public.orders
  SET central_one_idempotency_key = v_key,
      central_one_status = 'submitting',
      central_one_submitted_at = now(),
      central_one_checked_at = now(),
      central_one_error_code = NULL,
      central_one_error_message = NULL
  WHERE id = p_order_id;

  INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, p_order_id, v_event.device_id,
    'central_one_claimed', 'scheduled_server_dispatch',
    jsonb_build_object('idempotency_key', v_key)
  );

  RETURN jsonb_build_object(
    'claim_status','claimed',
    'order_id',v_order.id,
    'order_code',v_order.order_code,
    'provider_product_id',v_product.provider_product_id,
    'provider_region',v_product.provider_region,
    'provider_target_fields',v_product.provider_target_fields,
    'provider_target_schema',v_product.provider_target_schema,
    'player_id',v_order.player_id,
    'order_price',v_order.price,
    'payment_method',v_order.payment_method,
    'idempotency_key',v_key
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.ete_cubacel_issue_pairing_code(text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.ete_cubacel_pair_device(text, uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.ete_cubacel_get_device_key(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.ete_cubacel_revoke_device(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.ete_cubacel_ingest_event(uuid, uuid, text, text, numeric, text, text, text, bigint, timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.claim_central_one_ete_cubacel_order(uuid, uuid) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.ete_cubacel_issue_pairing_code(text, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_pair_device(text, uuid, text, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_get_device_key(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_revoke_device(uuid, uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_ingest_event(uuid, uuid, text, text, numeric, text, text, text, bigint, timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.claim_central_one_ete_cubacel_order(uuid, uuid) TO service_role;

-- Triggers call this internal function as their table owner. It is never exposed through PostgREST.
REVOKE ALL ON FUNCTION private.ete_cubacel_reconcile_event(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.ete_cubacel_reconcile_order_trigger() FROM PUBLIC, anon, authenticated;
