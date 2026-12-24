-- Transfermóvil CUP notification inbox.
-- PAGOxMOVIL notices identify a sender's initiated operation but do NOT by themselves
-- prove that the beneficiary account has been credited. Never confirm or dispatch from this event alone.

CREATE TABLE IF NOT EXISTS private.transfer_cup_recipient_accounts (
  account_hash text PRIMARY KEY CHECK (account_hash ~ '^[a-f0-9]{64}$'),
  last_four text NOT NULL CHECK (last_four ~ '^[0-9]{4}$'),
  label text NOT NULL CHECK (length(btrim(label)) BETWEEN 1 AND 80),
  status text NOT NULL DEFAULT 'active' CHECK (status IN ('active','revoked')),
  created_by_admin uuid NOT NULL REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  revoked_by uuid REFERENCES auth.users(id)
);

CREATE TABLE IF NOT EXISTS private.transfer_cup_events (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  device_id uuid NOT NULL REFERENCES private.ete_cubacel_devices(id) ON DELETE RESTRICT,
  fingerprint text NOT NULL UNIQUE CHECK (fingerprint ~ '^[a-f0-9]{64}$'),
  source_sender text NOT NULL CHECK (source_sender = 'PAGOxMOVIL'),
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  currency text NOT NULL CHECK (currency = 'CUP'),
  sender_phone text CHECK (sender_phone IS NULL OR sender_phone ~ '^[56][0-9]{7}$'),
  recipient_account_hash text NOT NULL REFERENCES private.transfer_cup_recipient_accounts(account_hash) ON DELETE RESTRICT,
  recipient_account_last4 text NOT NULL CHECK (recipient_account_last4 ~ '^[0-9]{4}$'),
  transaction_reference text NOT NULL CHECK (transaction_reference ~ '^[A-Z0-9]{8,32}$'),
  operation_date date NOT NULL,
  package_name text NOT NULL CHECK (package_name ~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'),
  message_time_ms bigint NOT NULL CHECK (message_time_ms > 0),
  posted_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending'
    CHECK (status IN (
      'pending',
      'awaiting_credit_verification',
      'manual_review_missing_sender_phone',
      'manual_review_unknown_recipient',
      'ambiguous',
      'conflict',
      'rejected'
    )),
  candidate_order_id uuid UNIQUE REFERENCES public.orders(id) ON DELETE RESTRICT,
  match_reason text,
  credit_verified_at timestamptz,
  credit_verified_by uuid REFERENCES auth.users(id),
  bank_credit_event_ref text,
  matched_at timestamptz,
  last_attempt_at timestamptz,
  UNIQUE (recipient_account_hash, transaction_reference)
);

CREATE TABLE IF NOT EXISTS private.transfer_cup_audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_id uuid REFERENCES private.transfer_cup_events(id) ON DELETE RESTRICT,
  order_id uuid REFERENCES public.orders(id) ON DELETE RESTRICT,
  device_id uuid REFERENCES private.ete_cubacel_devices(id) ON DELETE RESTRICT,
  action text NOT NULL,
  reason text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS transfer_cup_events_pending_idx
  ON private.transfer_cup_events(posted_at, received_at)
  WHERE status = 'pending';
CREATE INDEX IF NOT EXISTS transfer_cup_events_review_idx
  ON private.transfer_cup_events(status, posted_at DESC);
CREATE INDEX IF NOT EXISTS transfer_cup_events_candidate_idx
  ON private.transfer_cup_events(candidate_order_id)
  WHERE candidate_order_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS transfer_cup_audit_event_idx
  ON private.transfer_cup_audit(event_id, created_at DESC);

ALTER TABLE private.transfer_cup_recipient_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.transfer_cup_events ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.transfer_cup_audit ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE
  private.transfer_cup_recipient_accounts,
  private.transfer_cup_events,
  private.transfer_cup_audit
FROM PUBLIC, anon, authenticated;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_confirmation_transfer_event_id uuid;

ALTER TABLE public.orders
  DROP CONSTRAINT IF EXISTS orders_payment_confirmation_source_check;

ALTER TABLE public.orders
  ADD CONSTRAINT orders_payment_confirmation_source_check
  CHECK (
    payment_confirmation_source IS NULL
    OR payment_confirmation_source IN ('ete_cubacel','transfermovil')
  );

DO $migration$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'orders_payment_confirmation_transfer_event_id_fkey'
      AND conrelid = 'public.orders'::regclass
  ) THEN
    ALTER TABLE public.orders
      ADD CONSTRAINT orders_payment_confirmation_transfer_event_id_fkey
      FOREIGN KEY (payment_confirmation_transfer_event_id)
      REFERENCES private.transfer_cup_events(id)
      ON DELETE RESTRICT;
  END IF;
END
$migration$;

CREATE UNIQUE INDEX IF NOT EXISTS orders_payment_confirmation_transfer_event_unique
  ON public.orders(payment_confirmation_transfer_event_id)
  WHERE payment_confirmation_transfer_event_id IS NOT NULL;

CREATE OR REPLACE FUNCTION public.transfer_cup_add_recipient_account(
  p_account_hash text,
  p_last_four text,
  p_label text,
  p_admin_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_account private.transfer_cup_recipient_accounts%rowtype;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles WHERE id = p_admin_id AND role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Solo un administrador puede registrar cuentas receptoras.';
  END IF;
  IF p_account_hash IS NULL OR p_account_hash !~ '^[a-f0-9]{64}$'
     OR p_last_four IS NULL OR p_last_four !~ '^[0-9]{4}$'
     OR p_label IS NULL OR length(btrim(p_label)) NOT BETWEEN 1 AND 80 THEN
    RAISE EXCEPTION 'Los datos de la cuenta receptora no son válidos.';
  END IF;

  INSERT INTO private.transfer_cup_recipient_accounts(
    account_hash, last_four, label, status, created_by_admin
  )
  VALUES (p_account_hash, p_last_four, btrim(p_label), 'active', p_admin_id)
  ON CONFLICT (account_hash) DO UPDATE
    SET last_four = EXCLUDED.last_four,
        label = EXCLUDED.label,
        status = 'active',
        revoked_at = NULL,
        revoked_by = NULL
  RETURNING * INTO v_account;

  INSERT INTO private.transfer_cup_audit(action, reason, details)
  VALUES (
    'recipient_account_registered',
    'admin_action',
    jsonb_build_object('last_four', v_account.last_four, 'label', v_account.label)
  );

  RETURN jsonb_build_object(
    'account_hash', v_account.account_hash,
    'last_four', v_account.last_four,
    'label', v_account.label,
    'status', v_account.status
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.transfer_cup_list_recipient_accounts(p_admin_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role'
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles WHERE id = p_admin_id AND role = 'admin'
     ) THEN
    RAISE EXCEPTION 'Operación administrativa no autorizada.';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'account_hash', account_hash,
      'last_four', last_four,
      'label', label,
      'status', status,
      'created_at', created_at,
      'revoked_at', revoked_at
    ) ORDER BY created_at DESC)
    FROM private.transfer_cup_recipient_accounts
  ), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION public.transfer_cup_revoke_recipient_account(
  p_account_hash text,
  p_admin_id uuid
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role'
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles WHERE id = p_admin_id AND role = 'admin'
     ) THEN
    RAISE EXCEPTION 'Operación administrativa no autorizada.';
  END IF;
  IF p_account_hash IS NULL OR p_account_hash !~ '^[a-f0-9]{64}$' THEN
    RAISE EXCEPTION 'Identificador de cuenta no válido.';
  END IF;

  UPDATE private.transfer_cup_recipient_accounts
  SET status = 'revoked', revoked_at = now(), revoked_by = p_admin_id
  WHERE account_hash = p_account_hash AND status = 'active';

  IF NOT FOUND THEN RETURN false; END IF;

  INSERT INTO private.transfer_cup_audit(action, reason, details)
  VALUES ('recipient_account_revoked', 'admin_action',
          jsonb_build_object('account_hash_suffix', right(p_account_hash, 8)));
  RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_event(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event private.transfer_cup_events%rowtype;
  v_order public.orders%rowtype;
  v_candidate_id uuid;
  v_count integer := 0;
BEGIN
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'Evento de transferencia no encontrado.'; END IF;
  IF v_event.status <> 'pending' THEN
    RETURN jsonb_build_object(
      'status', v_event.status,
      'order_id', v_event.candidate_order_id,
      'credit_verified', v_event.credit_verified_at IS NOT NULL
    );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.ete_cubacel_devices
    WHERE id = v_event.device_id AND status = 'active'
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'rejected', match_reason = 'device_revoked_before_match'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
    VALUES (p_event_id, v_event.device_id, 'event_rejected', 'device_revoked_before_match');
    RETURN jsonb_build_object('status', 'rejected', 'reason', 'device_revoked_before_match');
  END IF;

  IF v_event.sender_phone IS NULL THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_missing_sender_phone',
        match_reason = 'PAGOxMOVIL_notice_did_not_include_sender_phone'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
    VALUES (p_event_id, v_event.device_id, 'event_manual_review', 'sender_phone_missing');
    RETURN jsonb_build_object('status', 'manual_review_missing_sender_phone');
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.transfer_cup_recipient_accounts
    WHERE account_hash = v_event.recipient_account_hash AND status = 'active'
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_unknown_recipient',
        match_reason = 'recipient_account_not_allowlisted'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (p_event_id, v_event.device_id, 'event_manual_review', 'unknown_recipient_account',
            jsonb_build_object('account_last4', v_event.recipient_account_last4));
    RETURN jsonb_build_object('status', 'manual_review_unknown_recipient');
  END IF;

  -- The reference, sender phone, amount and destination account must all identify
  -- exactly one candidate. Keep pending orders in the collision count.
  SELECT count(*), min(o.id::text)::uuid
  INTO v_count, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Transferencia CUP'
    AND o.payment_source = 'direct'
    AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '\s+', '', 'g')) = v_event.transaction_reference
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
      END
    ) = v_event.sender_phone
    AND round(coalesce(o.price,0), 2) = v_event.amount
    AND o.payment_reported_amount IS NULL
    AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                         AND v_event.posted_at + interval '60 minutes'
    AND o.status IN ('pending','payment_review');

  UPDATE private.transfer_cup_events
  SET last_attempt_at = now(), match_reason = NULL
  WHERE id = p_event_id;

  IF v_count = 0 THEN
    UPDATE private.transfer_cup_events
    SET match_reason = 'no_exact_order_yet'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'no_exact_order_yet');
  END IF;

  IF v_count > 1 THEN
    UPDATE private.transfer_cup_events
    SET status = 'ambiguous', match_reason = 'multiple_exact_orders'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (p_event_id, v_event.device_id, 'event_ambiguous', 'multiple_exact_orders',
            jsonb_build_object('candidate_count', v_count));
    RETURN jsonb_build_object('status', 'ambiguous', 'candidate_count', v_count);
  END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = v_candidate_id FOR UPDATE;
  IF NOT FOUND THEN
    UPDATE private.transfer_cup_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'candidate_disappeared');
  END IF;

  IF v_order.status = 'pending' OR v_order.proof_path IS NULL THEN
    UPDATE private.transfer_cup_events
    SET match_reason = 'order_waiting_for_proof_submission'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status', 'pending', 'reason', 'order_waiting_for_proof_submission');
  END IF;

  IF v_order.status <> 'payment_review'
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs' AND name = v_order.proof_path
     ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'conflict', match_reason = 'order_not_eligible_for_credit_match'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_for_credit_match');
    RETURN jsonb_build_object('status', 'conflict', 'reason', 'order_not_eligible_for_credit_match');
  END IF;

  UPDATE private.transfer_cup_events
  SET status = 'awaiting_credit_verification',
      candidate_order_id = v_order.id,
      matched_at = now(),
      match_reason = 'unique_exact_candidate_but_bank_credit_unverified'
  WHERE id = p_event_id AND status = 'pending';

  IF NOT FOUND THEN RAISE EXCEPTION 'No se pudo reservar el candidato de transferencia de forma única.'; END IF;

  INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, v_order.id, v_event.device_id,
    'transfer_candidate_linked', 'awaiting_bank_credit_verification',
    jsonb_build_object(
      'amount_cup', v_event.amount,
      'sender_phone', v_event.sender_phone,
      'transaction_reference', v_event.transaction_reference,
      'recipient_account_last4', v_event.recipient_account_last4,
      'operation_date', v_event.operation_date,
      'posted_at', v_event.posted_at
    )
  );

  RETURN jsonb_build_object(
    'status', 'awaiting_credit_verification',
    'order_id', v_order.id,
    'credit_verified', false
  );
END;
$function$;

CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_order_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event_id uuid;
BEGIN
  IF NEW.payment_method <> 'Transferencia CUP'
     OR NEW.payment_source <> 'direct'
     OR NEW.payment_reference IS NULL
     OR NEW.payment_sender_phone IS NULL THEN
    RETURN NEW;
  END IF;

  FOR v_event_id IN
    SELECT e.id
    FROM private.transfer_cup_events e
    WHERE e.status = 'pending'
      AND e.transaction_reference = upper(regexp_replace(btrim(NEW.payment_reference), '\s+', '', 'g'))
      AND e.amount = round(coalesce(NEW.price,0),2)
      AND e.posted_at BETWEEN NEW.created_at - interval '60 minutes'
                          AND NEW.created_at + interval '60 minutes'
    ORDER BY e.posted_at, e.received_at
    LIMIT 10
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.transfer_cup_reconcile_event(v_event_id);
  END LOOP;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS orders_transfer_cup_reconcile ON public.orders;
CREATE TRIGGER orders_transfer_cup_reconcile
AFTER INSERT OR UPDATE ON public.orders
FOR EACH ROW
WHEN (
  NEW.payment_method = 'Transferencia CUP'
  AND NEW.payment_source = 'direct'
)
EXECUTE FUNCTION private.transfer_cup_reconcile_order_trigger();

CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event(
  p_device_id uuid,
  p_nonce uuid,
  p_fingerprint text,
  p_amount numeric,
  p_currency text,
  p_sender_phone text,
  p_recipient_account_hash text,
  p_recipient_account_last4 text,
  p_transaction_reference text,
  p_operation_date date,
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
  v_event private.transfer_cup_events%rowtype;
  v_rows integer;
  v_reconcile jsonb;
  v_reference text;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  v_reference := upper(coalesce(p_transaction_reference,''));
  IF p_device_id IS NULL OR p_nonce IS NULL
     OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_amount IS NULL OR p_amount <= 0 OR round(p_amount,2) <> p_amount
     OR p_currency IS DISTINCT FROM 'CUP'
     OR (p_sender_phone IS NOT NULL AND p_sender_phone !~ '^[56][0-9]{7}$')
     OR p_recipient_account_hash IS NULL OR p_recipient_account_hash !~ '^[a-f0-9]{64}$'
     OR p_recipient_account_last4 IS NULL OR p_recipient_account_last4 !~ '^[0-9]{4}$'
     OR v_reference !~ '^[A-Z0-9]{8,32}$'
     OR p_operation_date IS NULL
     OR p_package_name IS NULL
     OR p_package_name !~ '^[A-Za-z0-9_]+(\.[A-Za-z0-9_]+)+$'
     OR p_message_time_ms IS NULL OR p_message_time_ms <= 0
     OR p_posted_at IS NULL THEN
    RAISE EXCEPTION 'El evento PAGOxMOVIL contiene campos no válidos.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id AND status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN RAISE EXCEPTION 'El lector no está emparejado o fue revocado.'; END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id, nonce, fingerprint)
  VALUES (p_device_id, p_nonce, p_fingerprint)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'La petición ya fue utilizada. Se rechazó el reenvío.';
  END IF;

  INSERT INTO private.transfer_cup_events(
    device_id, fingerprint, source_sender, amount, currency, sender_phone,
    recipient_account_hash, recipient_account_last4, transaction_reference,
    operation_date, package_name, message_time_ms, posted_at
  )
  VALUES (
    p_device_id, p_fingerprint, 'PAGOxMOVIL', round(p_amount,2), 'CUP',
    p_sender_phone, p_recipient_account_hash, p_recipient_account_last4,
    v_reference, p_operation_date, p_package_name, p_message_time_ms, p_posted_at
  )
  ON CONFLICT (fingerprint) DO NOTHING
  RETURNING * INTO v_event;

  IF NOT FOUND THEN
    SELECT * INTO v_event
    FROM private.transfer_cup_events
    WHERE fingerprint = p_fingerprint;
    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella de transacción ya pertenece a otro lector.';
    END IF;
    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;
    RETURN jsonb_build_object(
      'accepted', true,
      'duplicate', true,
      'event_id', v_event.id,
      'status', v_event.status,
      'credit_verified', false
    );
  END IF;

  UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

  IF NOT EXISTS (
    SELECT 1 FROM private.transfer_cup_recipient_accounts
    WHERE account_hash = p_recipient_account_hash AND status = 'active'
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_unknown_recipient',
        match_reason = 'recipient_account_not_allowlisted'
    WHERE id = v_event.id;
    v_reconcile := jsonb_build_object('status','manual_review_unknown_recipient');
  ELSIF p_sender_phone IS NULL THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_missing_sender_phone',
        match_reason = 'PAGOxMOVIL_notice_did_not_include_sender_phone'
    WHERE id = v_event.id;
    v_reconcile := jsonb_build_object('status','manual_review_missing_sender_phone');
  ELSE
    v_reconcile := private.transfer_cup_reconcile_event(v_event.id);
  END IF;

  INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
  VALUES (
    v_event.id, p_device_id, 'transfer_notification_received',
    coalesce(v_reconcile->>'status','pending')
  );

  RETURN jsonb_build_object(
    'accepted', true,
    'duplicate', false,
    'event_id', v_event.id,
    'status', v_reconcile->>'status',
    'reason', v_reconcile->>'reason',
    'credit_verified', false
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.transfer_cup_list_events(p_admin_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role'
     OR NOT EXISTS (
       SELECT 1 FROM public.profiles WHERE id = p_admin_id AND role = 'admin'
     ) THEN
    RAISE EXCEPTION 'Operación administrativa no autorizada.';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(jsonb_build_object(
      'event_id', e.id,
      'amount', e.amount,
      'currency', e.currency,
      'sender_phone', e.sender_phone,
      'recipient_last_four', e.recipient_account_last4,
      'transaction_reference', e.transaction_reference,
      'operation_date', e.operation_date,
      'posted_at', e.posted_at,
      'status', e.status,
      'match_reason', e.match_reason,
      'candidate_order_id', e.candidate_order_id,
      'credit_verified', e.credit_verified_at IS NOT NULL
    ) ORDER BY e.posted_at DESC)
    FROM private.transfer_cup_events e
  ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.transfer_cup_add_recipient_account(text,text,text,uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.transfer_cup_list_recipient_accounts(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.transfer_cup_revoke_recipient_account(text,uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.transfer_cup_ingest_event(uuid,uuid,text,numeric,text,text,text,text,text,date,text,bigint,timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.transfer_cup_list_events(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.transfer_cup_reconcile_event(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.transfer_cup_reconcile_order_trigger() FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.transfer_cup_add_recipient_account(text,text,text,uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.transfer_cup_list_recipient_accounts(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.transfer_cup_revoke_recipient_account(text,uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.transfer_cup_ingest_event(uuid,uuid,text,numeric,text,text,text,text,text,date,text,bigint,timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.transfer_cup_list_events(uuid) TO service_role;
