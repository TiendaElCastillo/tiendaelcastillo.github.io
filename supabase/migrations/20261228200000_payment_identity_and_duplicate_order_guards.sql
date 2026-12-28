-- Durable payment-reference claims and safe handling of duplicate orders.
-- PAGOxMOVIL / ETECSA remain the accepted payment signals under the owner's policy.
-- This migration does not add a secondary bank-ledger confirmation requirement.
BEGIN;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_reference_reuse_blocked boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS payment_reference_reuse_detected_at timestamptz,
  ADD COLUMN IF NOT EXISTS payment_reference_reuse_claim_id uuid;

CREATE TABLE IF NOT EXISTS private.payment_reference_claims (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  payment_rail text NOT NULL CHECK (payment_rail IN ('cup','usdt')),
  normalized_reference text NOT NULL CHECK (length(normalized_reference) BETWEEN 3 AND 100),
  source_type text NOT NULL CHECK (source_type IN ('order','wallet_deposit')),
  source_id uuid NOT NULL,
  user_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT payment_reference_claims_rail_reference_key
    UNIQUE (payment_rail, normalized_reference),
  CONSTRAINT payment_reference_claims_source_key
    UNIQUE (source_type, source_id)
);

CREATE TABLE IF NOT EXISTS private.payment_duplicate_cases (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  case_key text NOT NULL UNIQUE,
  case_type text NOT NULL CHECK (case_type IN (
    'same_account_duplicate',
    'cross_account_collision',
    'reference_reuse'
  )),
  source text NOT NULL CHECK (source IN (
    'ete_cubacel',
    'transfermovil',
    'payment_reference'
  )),
  event_id uuid,
  reference_hash text,
  primary_order_id uuid,
  candidate_order_ids uuid[] NOT NULL DEFAULT '{}'::uuid[],
  duplicate_order_ids uuid[] NOT NULL DEFAULT '{}'::uuid[],
  web_user_id uuid,
  reason text NOT NULL,
  status text NOT NULL DEFAULT 'open' CHECK (status IN ('open','reviewed','dismissed')),
  created_at timestamptz NOT NULL DEFAULT now(),
  resolved_at timestamptz,
  resolved_by uuid
);

CREATE INDEX IF NOT EXISTS payment_duplicate_cases_open_idx
  ON private.payment_duplicate_cases(created_at DESC)
  WHERE status = 'open';

CREATE INDEX IF NOT EXISTS payment_duplicate_cases_candidates_gin_idx
  ON private.payment_duplicate_cases USING gin(candidate_order_ids);

REVOKE ALL ON private.payment_reference_claims FROM PUBLIC, anon, authenticated;
REVOKE ALL ON private.payment_duplicate_cases FROM PUBLIC, anon, authenticated;

-- Import previously used references. Existing live data was checked before this
-- migration and contains no duplicate CUP/USDT references across orders and wallet deposits.
INSERT INTO private.payment_reference_claims(
  payment_rail, normalized_reference, source_type, source_id, user_id, created_at
)
SELECT
  CASE WHEN o.payment_method = 'USDT' THEN 'usdt' ELSE 'cup' END,
  upper(regexp_replace(btrim(o.payment_reference), '[[:space:]]+', '', 'g')),
  'order',
  o.id,
  o.user_id,
  coalesce(o.created_at, now())
FROM public.orders o
WHERE o.payment_source = 'direct'
  AND o.payment_method IN ('Transferencia CUP','USDT')
  AND nullif(btrim(coalesce(o.payment_reference,'')), '') IS NOT NULL
UNION ALL
SELECT
  CASE WHEN d.payment_method = 'USDT' THEN 'usdt' ELSE 'cup' END,
  upper(regexp_replace(
    btrim(coalesce(d.payment_reference, d.txid)),
    '[[:space:]]+', '', 'g'
  )),
  'wallet_deposit',
  d.id,
  d.user_id,
  d.created_at
FROM public.wallet_deposits d
WHERE d.payment_method IN ('Transferencia CUP','USDT')
  AND nullif(btrim(coalesce(d.payment_reference, d.txid, '')), '') IS NOT NULL
ON CONFLICT (payment_rail, normalized_reference) DO NOTHING;

CREATE OR REPLACE FUNCTION private.claim_payment_reference_for_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_rail text;
  v_reference text;
  v_hash text;
  v_claim private.payment_reference_claims%rowtype;
  v_older_order public.orders%rowtype;
  v_primary_user_id uuid;
  v_case_type text;
  v_case_key text;
  v_candidate_ids uuid[];
BEGIN
  IF NEW.payment_source IS DISTINCT FROM 'direct'
     OR NEW.payment_reference IS NULL
     OR nullif(btrim(NEW.payment_reference),'') IS NULL
     OR NEW.payment_method NOT IN ('Transferencia CUP','USDT') THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE'
     AND OLD.payment_reference IS NOT DISTINCT FROM NEW.payment_reference THEN
    RETURN NEW;
  END IF;

  v_rail := CASE WHEN NEW.payment_method = 'USDT' THEN 'usdt' ELSE 'cup' END;
  v_reference := upper(regexp_replace(btrim(NEW.payment_reference), '[[:space:]]+', '', 'g'));
  IF length(v_reference) NOT BETWEEN 3 AND 100 THEN
    RAISE EXCEPTION 'La referencia del pago no tiene una longitud válida.';
  END IF;

  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('castle-payment-reference:' || v_rail || ':' || v_reference, 0)
  );

  -- When one account has two still-open orders with the same checkout identity,
  -- keep the oldest order eligible. The later order remains in payment review.
  SELECT * INTO v_older_order
  FROM public.orders o
  WHERE o.id <> NEW.id
    AND o.user_id = NEW.user_id
    AND o.payment_source = 'direct'
    AND o.product_id IS NOT DISTINCT FROM NEW.product_id
    AND o.player_id IS NOT DISTINCT FROM NEW.player_id
    AND o.payment_method IS NOT DISTINCT FROM NEW.payment_method
    AND coalesce(o.payment_submethod,'') = coalesce(NEW.payment_submethod,'')
    AND round(o.price,2) = round(NEW.price,2)
    AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_reference
    AND o.status IN ('pending','payment_review')
    AND o.payment_confirmation_source IS NULL
    AND o.payment_confirmation_event_id IS NULL
    AND o.payment_confirmation_transfer_event_id IS NULL
    AND o.payment_confirmed_at IS NULL
    AND o.payment_confirmed_by IS NULL
    AND o.paid_at IS NULL
    AND o.central_one_order_id IS NULL
    AND o.central_one_submitted_at IS NULL
    AND o.central_one_idempotency_key IS NULL
    AND o.central_one_status = 'not_submitted'
    AND o.created_at < NEW.created_at
  ORDER BY o.created_at ASC, o.id ASC
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    NEW.payment_reference_reuse_blocked := true;
    NEW.payment_reference_reuse_detected_at := coalesce(
      NEW.payment_reference_reuse_detected_at, now()
    );
    v_hash := encode(extensions.digest(convert_to(v_reference,'UTF8'),'sha256'),'hex');
    v_case_key := 'reference:' || v_hash || ':' || NEW.id::text;
    INSERT INTO private.payment_duplicate_cases(
      case_key, case_type, source, reference_hash,
      primary_order_id, candidate_order_ids, duplicate_order_ids,
      web_user_id, reason
    )
    VALUES (
      v_case_key, 'same_account_duplicate', 'payment_reference', v_hash,
      v_older_order.id, ARRAY[v_older_order.id,NEW.id], ARRAY[NEW.id],
      NEW.user_id, 'older_open_order_has_same_checkout_identity'
    )
    ON CONFLICT (case_key) DO NOTHING;
    RETURN NEW;
  END IF;

  SELECT * INTO v_claim
  FROM private.payment_reference_claims c
  WHERE c.payment_rail = v_rail
    AND c.normalized_reference = v_reference
  FOR UPDATE;

  IF NOT FOUND THEN
    INSERT INTO private.payment_reference_claims(
      payment_rail, normalized_reference, source_type, source_id, user_id
    )
    VALUES (v_rail, v_reference, 'order', NEW.id, NEW.user_id)
    ON CONFLICT (payment_rail, normalized_reference) DO NOTHING;

    SELECT * INTO v_claim
    FROM private.payment_reference_claims c
    WHERE c.payment_rail = v_rail
      AND c.normalized_reference = v_reference
    FOR UPDATE;
  END IF;

  IF v_claim.source_type = 'order' AND v_claim.source_id = NEW.id THEN
    RETURN NEW;
  END IF;

  NEW.payment_reference_reuse_blocked := true;
  NEW.payment_reference_reuse_detected_at := coalesce(
    NEW.payment_reference_reuse_detected_at, now()
  );
  NEW.payment_reference_reuse_claim_id := v_claim.id;
  v_hash := encode(extensions.digest(convert_to(v_reference,'UTF8'),'sha256'),'hex');
  v_case_type := 'reference_reuse';
  v_candidate_ids := ARRAY[NEW.id];

  IF v_claim.source_type = 'order' THEN
    SELECT o.user_id INTO v_primary_user_id
    FROM public.orders o
    WHERE o.id = v_claim.source_id;

    v_candidate_ids := ARRAY[v_claim.source_id,NEW.id];
    IF v_primary_user_id = NEW.user_id THEN
      v_case_type := 'same_account_duplicate';
    ELSE
      v_case_type := 'cross_account_collision';
    END IF;
  END IF;

  v_case_key := 'reference:' || v_hash || ':' || NEW.id::text;
  INSERT INTO private.payment_duplicate_cases(
    case_key, case_type, source, reference_hash,
    primary_order_id, candidate_order_ids, duplicate_order_ids,
    web_user_id, reason
  )
  VALUES (
    v_case_key,
    v_case_type,
    'payment_reference',
    v_hash,
    CASE WHEN v_claim.source_type = 'order' THEN v_claim.source_id ELSE NULL END,
    v_candidate_ids,
    ARRAY[NEW.id],
    CASE WHEN v_case_type = 'same_account_duplicate' THEN NEW.user_id ELSE NULL END,
    CASE WHEN v_claim.source_type = 'wallet_deposit'
      THEN 'reference_already_claimed_by_wallet_deposit'
      ELSE 'reference_already_claimed_by_another_order'
    END
  )
  ON CONFLICT (case_key) DO NOTHING;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS claim_payment_reference_for_order ON public.orders;
CREATE TRIGGER claim_payment_reference_for_order
BEFORE UPDATE OF payment_reference ON public.orders
FOR EACH ROW EXECUTE FUNCTION private.claim_payment_reference_for_order();

CREATE OR REPLACE FUNCTION private.claim_payment_reference_for_wallet_deposit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_rail text;
  v_reference text;
  v_claim private.payment_reference_claims%rowtype;
BEGIN
  IF NEW.payment_method NOT IN ('Transferencia CUP','USDT') THEN
    RETURN NEW;
  END IF;

  v_reference := upper(regexp_replace(
    btrim(coalesce(NEW.payment_reference, NEW.txid, '')),
    '[[:space:]]+', '', 'g'
  ));
  IF v_reference = '' THEN RETURN NEW; END IF;

  IF TG_OP = 'UPDATE'
     AND coalesce(OLD.payment_reference, OLD.txid, '') IS NOT DISTINCT FROM
         coalesce(NEW.payment_reference, NEW.txid, '') THEN
    RETURN NEW;
  END IF;

  v_rail := CASE WHEN NEW.payment_method = 'USDT' THEN 'usdt' ELSE 'cup' END;
  PERFORM pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('castle-payment-reference:' || v_rail || ':' || v_reference, 0)
  );

  SELECT * INTO v_claim
  FROM private.payment_reference_claims c
  WHERE c.payment_rail = v_rail
    AND c.normalized_reference = v_reference
  FOR UPDATE;

  IF NOT FOUND THEN
    INSERT INTO private.payment_reference_claims(
      payment_rail, normalized_reference, source_type, source_id, user_id
    )
    VALUES (v_rail, v_reference, 'wallet_deposit', NEW.id, NEW.user_id)
    ON CONFLICT (payment_rail, normalized_reference) DO NOTHING;
    SELECT * INTO v_claim
    FROM private.payment_reference_claims c
    WHERE c.payment_rail = v_rail
      AND c.normalized_reference = v_reference
    FOR UPDATE;
  END IF;

  IF v_claim.source_type = 'wallet_deposit' AND v_claim.source_id = NEW.id THEN
    RETURN NEW;
  END IF;

  RAISE EXCEPTION 'Esa referencia ya fue registrada en otra operación de Tienda El Castillo. Contacta con la administración si crees que es un error.';
END;
$function$;

DROP TRIGGER IF EXISTS claim_payment_reference_for_wallet_deposit ON public.wallet_deposits;
CREATE TRIGGER claim_payment_reference_for_wallet_deposit
BEFORE UPDATE OF payment_reference, txid ON public.wallet_deposits
FOR EACH ROW EXECUTE FUNCTION private.claim_payment_reference_for_wallet_deposit();

-- Replace the order-level duplicate checks with the permanent database claim.
-- The trigger records a second order as blocked for automatic matching, but keeps
-- its proof and payment_review state so the administrator can inspect it.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.submit_payment_proof(uuid,text,text,text,numeric)'::regprocedure
  ) INTO v_def;

  v_old := $old$
      IF EXISTS (
        SELECT 1 FROM public.orders o
        WHERE o.id <> p_order_id
          AND o.payment_method = 'Transferencia CUP'
          AND coalesce(o.payment_submethod,'transfermovil') = coalesce(v_order.payment_submethod,'transfermovil')
          AND upper(regexp_replace(coalesce(o.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
          AND o.status IN ('payment_review','processing','completed','rejected')
      ) THEN
        RAISE EXCEPTION 'Ese número de operación ya fue utilizado en otro pedido del mismo método.';
      END IF;
      IF EXISTS (
        SELECT 1 FROM public.wallet_deposits d
        WHERE d.payment_method = 'Transferencia CUP'
          AND upper(regexp_replace(coalesce(d.payment_reference,''), '[[:space:]]+', '', 'g')) = v_reference
      ) THEN
        RAISE EXCEPTION 'Ese número de operación ya fue utilizado en un depósito de wallet.';
      END IF;
$old$;

  v_new := $new$
      -- The BEFORE UPDATE trigger claims this reference permanently and marks
      -- any later reuse as ineligible for automatic payment reconciliation.
$new$;

  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el control CUP duplicado esperado en submit_payment_proof.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
    IF EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id <> p_order_id
        AND o.payment_method = 'USDT'
        AND lower(coalesce(o.payment_reference,'')) = lower(v_reference)
        AND o.status IN ('payment_review','processing','completed','rejected')
    ) THEN
      RAISE EXCEPTION 'Ese hash/TxID USDT ya fue utilizado en otro pedido.';
    END IF;
    IF EXISTS (
      SELECT 1 FROM public.wallet_deposits d
      WHERE d.payment_method = 'USDT'
        AND lower(coalesce(d.txid,'')) = lower(v_reference)
    ) THEN
      RAISE EXCEPTION 'Ese hash/TxID ya fue utilizado en un depósito de wallet.';
    END IF;
$old$;

  v_new := $new$
    -- The permanent payment-reference claim below prevents this TxID from
    -- being reused by another order or wallet deposit.
$new$;

  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el control USDT duplicado esperado en submit_payment_proof.';
  END IF;
  v_def := replace(v_def, v_old, v_new);
  EXECUTE v_def;
END
$migration$;

-- Transfermóvil: count only live, unconsumed orders; if several identical
-- candidates belong to one web account, the oldest order wins. Across accounts,
-- fail closed and leave all candidates for administrator review.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.transfer_cup_reconcile_event(uuid)'::regprocedure
  ) INTO v_def;

  v_old := '  v_order_reference text;' || E'\n';
  v_new := '  v_order_reference text;' || E'\n' ||
           '  v_distinct_users integer := 0;' || E'\n' ||
           '  v_candidate_order_ids uuid[];' || E'\n' ||
           '  v_duplicate_order_ids uuid[];' || E'\n';
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la declaración v_order_reference en transfer_cup_reconcile_event.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
  SELECT count(*), (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
  INTO v_count, v_candidate_id
$old$;
  v_new := $new$
  SELECT count(*),
         (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1],
         count(DISTINCT o.user_id),
         array_agg(o.id ORDER BY o.created_at ASC, o.id ASC)
  INTO v_count, v_candidate_id, v_distinct_users, v_candidate_order_ids
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la selección de candidatos Transfermóvil.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
    AND (
      v_event.sender_phone IS NULL
      OR nullif(btrim(coalesce(o.payment_sender_phone, '')), '') IS NULL
      OR (
        CASE
          WHEN length(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g')
        END
      ) = v_event.sender_phone
    )
$old$;
  v_new := $new$
    AND (
      v_event.sender_phone IS NULL
      OR (
        CASE
          WHEN length(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(o.payment_sender_phone, ''), '[^0-9]', '', 'g')
        END
      ) = v_event.sender_phone
    )
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la comparación opcional del teléfono en Transfermóvil.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
    AND o.payment_reported_amount IS NULL
    AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                         AND v_event.posted_at + interval '60 minutes'
$old$;
  v_new := $new$
    AND o.payment_reported_amount IS NULL
    AND o.status IN ('pending','payment_review')
    AND coalesce(o.payment_reference_reuse_blocked,false) IS FALSE
    AND o.payment_confirmation_source IS NULL
    AND o.payment_confirmation_transfer_event_id IS NULL
    AND o.payment_confirmation_event_id IS NULL
    AND o.payment_confirmed_at IS NULL
    AND o.payment_confirmed_by IS NULL
    AND o.paid_at IS NULL
    AND o.central_one_order_id IS NULL
    AND o.central_one_submitted_at IS NULL
    AND o.central_one_idempotency_key IS NULL
    AND o.central_one_status = 'not_submitted'
    AND o.created_at BETWEEN v_event.posted_at - interval '60 minutes'
                         AND v_event.posted_at + interval '60 minutes'
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontraron los filtros de elegibilidad Transfermóvil.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
  IF v_count > 1 THEN
    UPDATE private.transfer_cup_events
    SET status = 'ambiguous',
        match_reason = 'multiple_exact_orders'
    WHERE id = p_event_id
      AND status = 'pending';

    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id,
      v_event.device_id,
      'event_ambiguous',
      'multiple_exact_orders',
      jsonb_build_object('candidate_count', v_count)
    );

    RETURN jsonb_build_object(
      'status', 'ambiguous',
      'reason', 'multiple_exact_orders',
      'candidate_count', v_count,
      'credit_verified', false
    );
  END IF;
$old$;
  v_new := $new$
  IF v_count > 1 THEN
    IF v_distinct_users > 1 THEN
      UPDATE private.transfer_cup_events
      SET status = 'ambiguous',
          match_reason = 'same_payment_credentials_across_accounts'
      WHERE id = p_event_id AND status = 'pending';

      INSERT INTO private.payment_duplicate_cases(
        case_key, case_type, source, event_id, candidate_order_ids,
        duplicate_order_ids, reason
      )
      VALUES (
        'event:transfermovil:' || p_event_id::text,
        'cross_account_collision',
        'transfermovil',
        p_event_id,
        v_candidate_order_ids,
        ARRAY[]::uuid[],
        'same_payment_credentials_match_orders_from_different_web_accounts'
      )
      ON CONFLICT (case_key) DO NOTHING;

      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
      VALUES (
        p_event_id, v_event.device_id, 'event_ambiguous',
        'same_payment_credentials_across_accounts',
        jsonb_build_object('candidate_count', v_count, 'account_count', v_distinct_users)
      );

      RETURN jsonb_build_object(
        'status', 'ambiguous',
        'reason', 'same_payment_credentials_across_accounts',
        'candidate_count', v_count,
        'credit_verified', false
      );
    END IF;

    v_duplicate_order_ids := array_remove(v_candidate_order_ids, v_candidate_id);
    INSERT INTO private.payment_duplicate_cases(
      case_key, case_type, source, event_id, primary_order_id,
      candidate_order_ids, duplicate_order_ids, web_user_id, reason
    )
    SELECT
      'event:transfermovil:' || p_event_id::text,
      'same_account_duplicate',
      'transfermovil',
      p_event_id,
      v_candidate_id,
      v_candidate_order_ids,
      v_duplicate_order_ids,
      v_order_user.user_id,
      'oldest_same_account_order_selected_other_orders_left_for_admin_review'
    FROM public.orders v_order_user
    WHERE v_order_user.id = v_candidate_id
    ON CONFLICT (case_key) DO NOTHING;

    INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_candidate_id, v_event.device_id,
      'duplicate_orders_detected',
      'oldest_same_account_order_selected',
      jsonb_build_object(
        'candidate_count', v_count,
        'duplicate_order_ids', to_jsonb(v_duplicate_order_ids)
      )
    );
  END IF;
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el control de ambigüedad Transfermóvil.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  EXECUTE v_def;
END
$migration$;

DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'public.claim_central_one_transfer_cup_order(uuid,uuid)'::regprocedure
  ) INTO v_def;

  v_old := $old$
     OR v_order.payment_confirmation_source IS DISTINCT FROM 'transfermovil'
$old$;
  v_new := $new$
     OR v_order.payment_reference_reuse_blocked IS TRUE
     OR v_order.payment_confirmation_source IS DISTINCT FROM 'transfermovil'
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el control de claim Transfermóvil.';
  END IF;
  v_def := replace(v_def, v_old, v_new);
  EXECUTE v_def;
END
$migration$;

-- Cubacel: same-account duplicate matches go to the oldest order only.
-- If candidates belong to different accounts, no order is confirmed automatically.
DO $migration$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.ete_cubacel_reconcile_event(uuid)'::regprocedure
  ) INTO v_def;

  v_old := '  v_phone_digits text;' || E'\n';
  v_new := '  v_phone_digits text;' || E'\n' ||
           '  v_distinct_users integer := 0;' || E'\n' ||
           '  v_candidate_order_ids uuid[];' || E'\n' ||
           '  v_duplicate_order_ids uuid[];' || E'\n';
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la declaración v_phone_digits en ete_cubacel_reconcile_event.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
  SELECT count(*), (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
  INTO v_count, v_candidate_id
$old$;
  v_new := $new$
  SELECT count(*),
         (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1],
         count(DISTINCT o.user_id),
         array_agg(o.id ORDER BY o.created_at ASC, o.id ASC)
  INTO v_count, v_candidate_id, v_distinct_users, v_candidate_order_ids
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró la selección de candidatos Cubacel.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
    AND o.payment_reported_amount IS NULL
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
      END
    ) = v_event.sender_phone
$old$;
  v_new := $new$
    AND o.payment_reported_amount IS NULL
    AND coalesce(o.payment_reference_reuse_blocked,false) IS FALSE
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
      END
    ) = v_event.sender_phone
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el filtro Cubacel de importe/remitente.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  v_old := $old$
  IF v_count > 1 THEN
    UPDATE private.ete_cubacel_events
    SET status = 'ambiguous',
        match_reason = 'multiple_exact_orders'
    WHERE id = p_event_id
      AND status = 'pending';

    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id,
      v_event.device_id,
      'event_ambiguous',
      'multiple_exact_orders',
      jsonb_build_object('candidate_count', v_count)
    );

    RETURN jsonb_build_object(
      'status', 'ambiguous',
      'reason', 'multiple_exact_orders',
      'candidate_count', v_count,
      'credit_verified', false
    );
  END IF;
$old$;
  v_new := $new$
  IF v_count > 1 THEN
    IF v_distinct_users > 1 THEN
      UPDATE private.ete_cubacel_events
      SET status = 'ambiguous',
          match_reason = 'same_payment_credentials_across_accounts'
      WHERE id = p_event_id AND status = 'pending';

      INSERT INTO private.payment_duplicate_cases(
        case_key, case_type, source, event_id, candidate_order_ids,
        duplicate_order_ids, reason
      )
      VALUES (
        'event:ete_cubacel:' || p_event_id::text,
        'cross_account_collision',
        'ete_cubacel',
        p_event_id,
        v_candidate_order_ids,
        ARRAY[]::uuid[],
        'same_sender_and_amount_match_orders_from_different_web_accounts'
      )
      ON CONFLICT (case_key) DO NOTHING;

      INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
      VALUES (
        p_event_id, v_event.device_id, 'event_ambiguous',
        'same_payment_credentials_across_accounts',
        jsonb_build_object('candidate_count', v_count, 'account_count', v_distinct_users)
      );

      RETURN jsonb_build_object(
        'status', 'ambiguous',
        'reason', 'same_payment_credentials_across_accounts',
        'candidate_count', v_count,
        'credit_verified', false
      );
    END IF;

    v_duplicate_order_ids := array_remove(v_candidate_order_ids, v_candidate_id);
    INSERT INTO private.payment_duplicate_cases(
      case_key, case_type, source, event_id, primary_order_id,
      candidate_order_ids, duplicate_order_ids, web_user_id, reason
    )
    SELECT
      'event:ete_cubacel:' || p_event_id::text,
      'same_account_duplicate',
      'ete_cubacel',
      p_event_id,
      v_candidate_id,
      v_candidate_order_ids,
      v_duplicate_order_ids,
      v_order_user.user_id,
      'oldest_same_account_order_selected_other_orders_left_for_admin_review'
    FROM public.orders v_order_user
    WHERE v_order_user.id = v_candidate_id
    ON CONFLICT (case_key) DO NOTHING;

    INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_candidate_id, v_event.device_id,
      'duplicate_orders_detected',
      'oldest_same_account_order_selected',
      jsonb_build_object(
        'candidate_count', v_count,
        'duplicate_order_ids', to_jsonb(v_duplicate_order_ids)
      )
    );
  END IF;
$new$;
  IF position(v_old IN v_def) = 0 THEN
    RAISE EXCEPTION 'No se encontró el control de ambigüedad Cubacel.';
  END IF;
  v_def := replace(v_def, v_old, v_new);

  EXECUTE v_def;
END
$migration$;

CREATE OR REPLACE FUNCTION public.payment_duplicate_cases_list(p_admin_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.' USING ERRCODE = '42501';
  END IF;
  IF p_admin_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.id = p_admin_id AND p.role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Se requiere una cuenta administradora válida.' USING ERRCODE = '42501';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(
      jsonb_build_object(
        'case_id', c.id,
        'case_type', c.case_type,
        'source', c.source,
        'reason', c.reason,
        'status', c.status,
        'created_at', c.created_at,
        'primary_order_id', c.primary_order_id,
        'primary_order_code', (
          SELECT o.order_code FROM public.orders o WHERE o.id = c.primary_order_id
        ),
        'candidate_orders', coalesce((
          SELECT jsonb_agg(
            jsonb_build_object(
              'order_id', o.id,
              'order_code', o.order_code,
              'status', o.status,
              'created_at', o.created_at,
              'customer_name', coalesce(nullif(btrim(p.full_name),''), p.email, 'Cuenta ' || left(o.user_id::text,8)),
              'customer_email', p.email
            )
            ORDER BY ids.ordinality
          )
          FROM unnest(c.candidate_order_ids) WITH ORDINALITY AS ids(order_id, ordinality)
          JOIN public.orders o ON o.id = ids.order_id
          LEFT JOIN public.profiles p ON p.id = o.user_id
        ), '[]'::jsonb),
        'duplicate_order_ids', to_jsonb(c.duplicate_order_ids),
        'customer_name', (
          SELECT coalesce(nullif(btrim(p.full_name),''), p.email, 'Cuenta ' || left(p.id::text,8))
          FROM public.profiles p WHERE p.id = c.web_user_id
        ),
        'customer_email', (
          SELECT p.email FROM public.profiles p WHERE p.id = c.web_user_id
        )
      )
      ORDER BY c.created_at DESC
    )
    FROM (
      SELECT *
      FROM private.payment_duplicate_cases
      WHERE status = 'open'
      ORDER BY created_at DESC
      LIMIT 100
    ) c
  ), '[]'::jsonb);
END;
$function$;

CREATE OR REPLACE FUNCTION public.payment_duplicate_case_resolve(
  p_case_id uuid,
  p_admin_id uuid,
  p_resolution text
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_case private.payment_duplicate_cases%rowtype;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.' USING ERRCODE = '42501';
  END IF;
  IF p_admin_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.profiles p WHERE p.id = p_admin_id AND p.role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Se requiere una cuenta administradora válida.' USING ERRCODE = '42501';
  END IF;
  IF p_resolution NOT IN ('reviewed','dismissed') THEN
    RAISE EXCEPTION 'Resolución de caso no válida.';
  END IF;

  UPDATE private.payment_duplicate_cases
  SET status = p_resolution,
      resolved_at = now(),
      resolved_by = p_admin_id
  WHERE id = p_case_id
    AND status = 'open'
  RETURNING * INTO v_case;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El caso no existe o ya fue revisado.';
  END IF;

  RETURN jsonb_build_object(
    'case_id', v_case.id,
    'status', v_case.status,
    'resolved_at', v_case.resolved_at
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.payment_duplicate_cases_list(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.payment_duplicate_case_resolve(uuid,uuid,text) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.payment_duplicate_cases_list(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.payment_duplicate_case_resolve(uuid,uuid,text) TO service_role;

COMMIT;
