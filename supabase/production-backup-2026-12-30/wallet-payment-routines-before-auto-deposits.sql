-- Targeted rollback snapshot before Coronas automatic deposit reconciliation.
-- Production project: kfllglkfncebpknnugnx (PostgreSQL 17.11).
-- Captured 2026-12-30 via read-only pg_catalog/information_schema inspection.
-- Contains live wallet/payment function definitions, wallet_deposits policies and triggers.
-- No customer rows, balances, proof files, Auth users, Storage bytes or Vault secrets.
-- This is a targeted routine/access backup, NOT a complete pg_dump.
-- Restore only after reviewing grants, ownership, migration state and the rollback procedure.

-- ---------------------------------------------------------------------------
-- private.ete_cubacel_reconcile_event(p_event_id uuid)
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
  v_distinct_users integer := 0;
  v_payment_at timestamptz;
  v_duplicate record;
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

  v_payment_at := private.ete_cubacel_arrival_match_at(
    v_event.message_time_ms,
    v_event.message_time_source,
    v_event.posted_at
  );

  IF v_payment_at IS NULL THEN
    UPDATE private.ete_cubacel_events
    SET status = 'manual_review_untrusted_message_timestamp',
        match_reason = 'messaging_app_arrival_time_not_smsc_sent_time'
    WHERE id = p_event_id AND status = 'pending';
    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review',
      'messaging_app_arrival_time_not_smsc_sent_time',
      jsonb_build_object(
        'message_time_source',v_event.message_time_source,
        'notification_posted_at',v_event.posted_at
      )
    );
    RETURN jsonb_build_object(
      'status','manual_review_untrusted_message_timestamp',
      'reason','messaging_app_arrival_time_not_smsc_sent_time',
      'credit_verified',false
    );
  END IF;

  -- If an older unresolved order with the same sender and amount exists, a
  -- late-delivered SMS may belong to that order. Do not guess which purchase paid.
  IF EXISTS (
    SELECT 1
    FROM public.orders older
    WHERE older.payment_method = 'Saldo móvil'
      AND older.payment_source = 'direct'
      AND older.status IN ('pending','payment_review')
      AND older.payment_confirmation_source IS NULL
      AND older.payment_confirmation_event_id IS NULL
      AND older.payment_confirmation_transfer_event_id IS NULL
      AND older.payment_confirmed_at IS NULL
      AND older.payment_confirmed_by IS NULL
      AND older.paid_at IS NULL
      AND older.central_one_order_id IS NULL
      AND older.central_one_submitted_at IS NULL
      AND older.central_one_idempotency_key IS NULL
      AND older.central_one_status = 'not_submitted'
      AND round(older.price,2) = v_event.amount
      AND (
        CASE
          WHEN length(regexp_replace(coalesce(older.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(older.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(older.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(older.payment_sender_phone,''), '[^0-9]', '', 'g')
        END
      ) = v_event.sender_phone
      AND older.payment_duplicate_of_order_id IS NULL
      AND older.payment_duplicate_reason IS NULL
      AND older.created_at >= v_payment_at - interval '48 hours'
      AND older.created_at < v_payment_at - interval '60 minutes'
  ) THEN
    UPDATE private.ete_cubacel_events
    SET status = 'manual_review_possible_delayed_delivery',
        match_reason = 'older_unresolved_order_same_sender_and_amount'
    WHERE id = p_event_id AND status = 'pending';
    INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review',
      'older_unresolved_order_same_sender_and_amount',
      jsonb_build_object(
        'message_arrival_at',v_payment_at,
        'notification_posted_at',v_event.posted_at,
        'lookback_hours',48
      )
    );
    RETURN jsonb_build_object(
      'status','manual_review_possible_delayed_delivery',
      'reason','older_unresolved_order_same_sender_and_amount',
      'credit_verified',false
    );
  END IF;

  -- Replays of the same SMS are handled by the event fingerprint and nonce.
  -- A distinct signed SMS is a separate payment even when amount and sender match.

  SELECT
    count(*)::integer,
    count(DISTINCT o.user_id)::integer,
    (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
  INTO v_count, v_distinct_users, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Saldo móvil'
    AND o.payment_source = 'direct'
    AND o.status IN ('pending','payment_review')
    AND o.payment_duplicate_of_order_id IS NULL
    AND o.payment_duplicate_reason IS NULL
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
    AND o.created_at BETWEEN v_payment_at - interval '60 minutes'
                         AND v_payment_at + interval '60 minutes';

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
    FOR v_duplicate IN
      SELECT o.id, o.order_code
      FROM public.orders o
      WHERE o.payment_method = 'Saldo móvil'
        AND o.payment_source = 'direct'
        AND o.status IN ('pending','payment_review')
        AND o.payment_duplicate_of_order_id IS NULL
        AND o.payment_duplicate_reason IS NULL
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
        AND o.created_at BETWEEN v_payment_at - interval '60 minutes'
                             AND v_payment_at + interval '60 minutes'
        AND o.id <> v_candidate_id
      ORDER BY o.created_at ASC, o.id ASC
    LOOP
      IF v_distinct_users > 1 THEN
        PERFORM private.record_payment_duplicate_alert(
          'ete-cross-account:' || p_event_id::text || ':' || v_duplicate.id::text,
          'ete_cubacel_cross_account_ambiguous',
          p_event_id,
          v_candidate_id,
          v_duplicate.id,
          'Pago móvil coincidente entre cuentas distintas',
          'Un único SMS de ETECSA coincide con varios pedidos de cuentas web diferentes. No se acreditó ninguno automáticamente. Pedidos implicados: ' ||
            coalesce((SELECT order_code FROM public.orders WHERE id = v_candidate_id),'?') ||
            ' y ' || coalesce(v_duplicate.order_code,'?') ||
            '. Revisa las cuentas y comprobantes antes de confirmar.',
          jsonb_build_object('candidate_count',v_count,'distinct_accounts',v_distinct_users,'sender_phone',v_event.sender_phone,'amount',v_event.amount)
        );
      ELSE
        PERFORM private.record_payment_duplicate_alert(
          'ete-same-account:' || p_event_id::text || ':' || v_duplicate.id::text,
          'ete_cubacel_same_account_duplicate_orders',
          p_event_id,
          v_candidate_id,
          v_duplicate.id,
          'Varios pedidos con los mismos datos de saldo móvil',
          'Un SMS de ETECSA coincide con varios pedidos de la misma cuenta web. Solo el pedido más antiguo podrá recibir este pago automáticamente. El pedido ' ||
            coalesce(v_duplicate.order_code,'?') ||
            ' queda pendiente de revisión administrativa y no recibirá este mismo pago.',
          jsonb_build_object('candidate_count',v_count,'sender_phone',v_event.sender_phone,'amount',v_event.amount)
        );
      END IF;
    END LOOP;

    IF v_distinct_users > 1 THEN
      UPDATE private.ete_cubacel_events
      SET status = 'ambiguous',
          match_reason = 'same_payment_data_across_different_web_accounts'
      WHERE id = p_event_id AND status = 'pending';

      INSERT INTO private.ete_cubacel_audit(event_id, device_id, action, reason, details)
      VALUES (
        p_event_id, v_event.device_id, 'event_ambiguous',
        'same_payment_data_across_different_web_accounts',
        jsonb_build_object('candidate_count',v_count,'distinct_accounts',v_distinct_users)
      );

      RETURN jsonb_build_object(
        'status','ambiguous',
        'reason','same_payment_data_across_different_web_accounts',
        'candidate_count',v_count,
        'credit_verified',false
      );
    END IF;
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_candidate_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE private.ete_cubacel_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','candidate_disappeared');
  END IF;

  IF v_order.status = 'pending' THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'earliest_same_account_order_waiting_for_proof_submission'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','earliest_same_account_order_waiting_for_proof_submission');
  END IF;

  IF v_order.status IS DISTINCT FROM 'payment_review'
     OR v_order.proof_path IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs' AND name = v_order.proof_path
     )
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR v_order.payment_duplicate_of_order_id IS NOT NULL
     OR v_order.payment_duplicate_reason IS NOT NULL THEN
    UPDATE private.ete_cubacel_events
    SET match_reason = 'earliest_order_waiting_for_valid_proof_or_player_check'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','earliest_order_waiting_for_valid_proof_or_player_check');
  END IF;

  -- Reserve the signed SMS before the order update. The order trigger then sees
  -- a non-pending event and cannot re-enter the same payment.
  UPDATE private.ete_cubacel_events
  SET status = 'matched',
      matched_order_id = v_order.id,
      matched_at = now(),
      match_reason = CASE WHEN v_count > 1
        THEN 'oldest_order_same_web_account_first_wins'
        ELSE 'unique_exact_match'
      END
  WHERE id = p_event_id AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pudo reservar el evento ETECSA de forma única.';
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
    AND payment_confirmation_event_id IS NULL
    AND payment_duplicate_of_order_id IS NULL
    AND payment_duplicate_reason IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió durante la conciliación ETECSA. Se revirtió toda la confirmación.';
  END IF;

  -- Other open orders remain eligible for a later, distinct ETECSA SMS.
  -- This matched event cannot be used twice because its status is no longer pending.

  INSERT INTO private.ete_cubacel_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, v_order.id, v_event.device_id,
    'payment_auto_confirmed',
    CASE WHEN v_count > 1 THEN 'oldest_order_same_web_account_first_wins' ELSE 'unique_exact_match' END,
    jsonb_build_object(
      'amount_cup', v_event.amount,
      'sender_phone', v_event.sender_phone,
      'posted_at', v_event.posted_at,
      'message_arrival_at', v_payment_at,
      'message_time_source', v_event.message_time_source,
      'window_minutes', 60,
      'same_account_candidates', v_count
    )
  );

  RETURN jsonb_build_object('status','matched','order_id',v_order.id);
END;
$function$

-- ---------------------------------------------------------------------------
-- private.ete_cubacel_reconcile_order_trigger()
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
          OR NEW.proof_path IS NULL
     OR NEW.player_id_validated IS DISTINCT FROM true THEN
    RETURN NEW;
  END IF;

  FOR v_event_id IN
    SELECT e.id
    FROM private.ete_cubacel_events e
    WHERE e.status = 'pending'
      AND private.ete_cubacel_arrival_match_at(e.message_time_ms, e.message_time_source, e.posted_at)
        BETWEEN NEW.created_at - interval '60 minutes'
            AND NEW.created_at + interval '60 minutes'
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
$function$

-- ---------------------------------------------------------------------------
-- private.guard_customer_wallet_deposit_after_review()
CREATE OR REPLACE FUNCTION private.guard_customer_wallet_deposit_after_review()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
BEGIN
  IF OLD.status = 'payment_review'
     AND (SELECT auth.uid()) = OLD.user_id THEN
    RAISE EXCEPTION 'Esta recarga ya fue enviada a revisión y no admite cambios ni comprobantes adicionales.';
  END IF;
  RETURN NEW;
END;
$function$

-- ---------------------------------------------------------------------------
-- private.lock_wallet_deposit_after_failed_submission(p_deposit_id uuid, p_reference text, p_sender_phone text, p_txid text, p_network text)
CREATE OR REPLACE FUNCTION private.lock_wallet_deposit_after_failed_submission(p_deposit_id uuid, p_reference text DEFAULT NULL::text, p_sender_phone text DEFAULT NULL::text, p_txid text DEFAULT NULL::text, p_network text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_deposit public.wallet_deposits%rowtype;
  v_reference text := nullif(upper(regexp_replace(left(btrim(coalesce(p_reference,'')),100),'[[:space:]]+','','g')),'');
  v_txid text := nullif(lower(left(btrim(coalesce(p_txid,'')),128)),'');
  v_phone text := nullif(left(btrim(coalesce(p_sender_phone,'')),20),'');
  v_network text := nullif(left(btrim(coalesce(p_network,'')),64),'');
  v_uploaded_path text;
  v_inserted integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Debes iniciar sesión.';
  END IF;

  SELECT * INTO v_deposit
  FROM public.wallet_deposits
  WHERE id = p_deposit_id AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No encontramos la recarga en tu cuenta.';
  END IF;

  IF v_deposit.status <> 'pending' THEN
    RAISE EXCEPTION 'Esta recarga ya fue enviada a revisión y no admite cambios.';
  END IF;

  -- Do not reject the fallback for missing, malformed or duplicated details.
  -- The customer already submitted the payment: preserve bounded values for
  -- the admin to inspect and keep the request locked for manual verification.
  SELECT so.name INTO v_uploaded_path
  FROM storage.objects so
  WHERE so.bucket_id = 'payment-proofs'
    AND (storage.foldername(so.name))[1] = v_uid::text
    AND (storage.foldername(so.name))[2] = p_deposit_id::text
    AND so.name ~ ('^' || v_uid::text || '/' || p_deposit_id::text || '/[a-f0-9-]{36}[.](jpg|jpeg|png|webp)$')
  ORDER BY so.created_at ASC
  LIMIT 1;

  IF v_uploaded_path IS NOT NULL THEN
    INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
    VALUES (p_deposit_id,v_uid,v_uploaded_path)
    ON CONFLICT (deposit_id,proof_path) DO NOTHING;
    GET DIAGNOSTICS v_inserted = ROW_COUNT;
  END IF;

  UPDATE public.wallet_deposits
  SET proof_path = coalesce(proof_path,v_uploaded_path),
      payment_reference = CASE
        WHEN v_deposit.payment_method IN ('Transferencia CUP','Saldo móvil') THEN v_reference
        WHEN v_deposit.payment_method = 'USDT' THEN v_txid
        ELSE payment_reference
      END,
      sender_phone = CASE
        WHEN v_deposit.payment_method IN ('Transferencia CUP','Saldo móvil') THEN v_phone
        ELSE NULL
      END,
      txid = CASE WHEN v_deposit.payment_method = 'USDT' THEN v_txid ELSE NULL END,
      network = CASE
        WHEN v_deposit.payment_method = 'USDT'
         AND upper(coalesce(v_network,'')) IN ('BNB SMART CHAIN (BEP20)','BEP20')
          THEN 'BNB Smart Chain (BEP20)'
        WHEN v_deposit.payment_method = 'USDT' THEN v_network
        ELSE NULL
      END,
      status = 'payment_review',
      admin_notes = COALESCE(
        NULLIF(btrim(admin_notes),''),
        'Envío incompleto: verificar manualmente el ingreso y revisar posibles referencias o TxID repetidos antes de aprobar.'
      )
  WHERE id = p_deposit_id AND user_id = v_uid;

  RETURN jsonb_build_object(
    'deposit_id',p_deposit_id,
    'status','payment_review',
    'proofs_received',v_inserted,
    'manual_review_required',true
  );
END;
$function$

-- ---------------------------------------------------------------------------
-- private.submit_wallet_deposit_proofs(p_deposit_id uuid, p_proof_paths text[], p_reference text, p_sender_phone text, p_txid text, p_network text)
CREATE OR REPLACE FUNCTION private.submit_wallet_deposit_proofs(p_deposit_id uuid, p_proof_paths text[], p_reference text DEFAULT NULL::text, p_sender_phone text DEFAULT NULL::text, p_txid text DEFAULT NULL::text, p_network text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid uuid := auth.uid();
  v_deposit public.wallet_deposits%rowtype;
  v_path text;
  v_reference text := nullif(upper(regexp_replace(btrim(coalesce(p_reference,'')),'[[:space:]]+','','g')),'');
  v_txid text := nullif(lower(btrim(coalesce(p_txid,''))),'');
  v_phone text := nullif(btrim(coalesce(p_sender_phone,'')),'');
  v_count integer := 0;
  v_inserted integer := 0;
  v_existing_proofs integer := 0;
  v_requested_proofs integer := 0;
  v_new_proofs integer := 0;
  v_reference_scope text;
begin
  if v_uid is null then
    raise exception 'Debes iniciar sesión.';
  end if;

  if p_proof_paths is null or cardinality(p_proof_paths) < 1 or cardinality(p_proof_paths) > 2 then
    raise exception 'Adjunta entre 1 y 2 comprobantes.';
  end if;

  select count(distinct requested_path)
  into v_requested_proofs
  from unnest(p_proof_paths) as paths(requested_path);

  if v_requested_proofs <> cardinality(p_proof_paths) then
    raise exception 'No adjuntes la misma imagen más de una vez.';
  end if;

  select * into v_deposit
  from public.wallet_deposits
  where id = p_deposit_id
    and user_id = v_uid
  for update;

  if not found then
    raise exception 'No encontramos la recarga en tu cuenta.';
  end if;

  if v_deposit.status not in ('pending','payment_review') then
    raise exception 'Esta recarga ya no admite comprobantes.';
  end if;

  select count(distinct existing_path)
  into v_existing_proofs
  from (
    select wdp.proof_path as existing_path
    from public.wallet_deposit_proofs wdp
    where wdp.deposit_id = p_deposit_id
      and wdp.user_id = v_uid
    union all
    select wd.proof_path
    from public.wallet_deposits wd
    where wd.id = p_deposit_id
      and wd.user_id = v_uid
      and wd.proof_path is not null
  ) existing
  where existing_path is not null;

  select count(*)
  into v_new_proofs
  from (
    select requested_path
    from unnest(p_proof_paths) as paths(requested_path)
    except
    select existing_path
    from (
      select wdp.proof_path as existing_path
      from public.wallet_deposit_proofs wdp
      where wdp.deposit_id = p_deposit_id
        and wdp.user_id = v_uid
      union
      select wd.proof_path
      from public.wallet_deposits wd
      where wd.id = p_deposit_id
        and wd.user_id = v_uid
        and wd.proof_path is not null
    ) existing
    where existing_path is not null
  ) new_paths;

  if v_existing_proofs + v_new_proofs > 2 then
    raise exception 'Cada recarga admite un máximo de dos comprobantes en total.';
  end if;

  if v_deposit.payment_method in ('Transferencia CUP','Saldo móvil') then
    if v_deposit.payment_method = 'Transferencia CUP'
       and (v_reference is null or length(v_reference) < 3 or length(v_reference) > 100) then
      raise exception 'Escribe el número de transferencia del banco.';
    end if;

    if v_reference is not null and (length(v_reference) < 3 or length(v_reference) > 100) then
      raise exception 'La referencia debe tener entre 3 y 100 caracteres.';
    end if;

    if v_phone is null or v_phone !~ '^[+]?[0-9 ().-]{8,20}$'
       or length(regexp_replace(v_phone,'[^0-9]','','g')) not between 8 and 15 then
      raise exception 'Escribe el teléfono desde el que enviaste el pago.';
    end if;

    if v_reference is not null then
      v_reference_scope := case
        when v_deposit.payment_method = 'Transferencia CUP' then 'CUP'
        else 'MOBILE'
      end;

      perform pg_advisory_xact_lock(
        hashtextextended('castle-payment-reference:' || v_reference_scope || ':' || v_reference,0)
      );

      if v_deposit.payment_reference is not null
         and upper(regexp_replace(v_deposit.payment_reference,'[[:space:]]+','','g')) <> v_reference then
        raise exception 'La referencia ya quedó registrada en esta solicitud.';
      end if;

      if exists (
        select 1
        from public.wallet_deposits d
        where d.id <> p_deposit_id
          and d.payment_method = v_deposit.payment_method
          and upper(regexp_replace(coalesce(d.payment_reference,''),'[[:space:]]+','','g')) = v_reference
      ) then
        raise exception 'Esa referencia ya fue utilizada en otra solicitud de recarga.';
      end if;

      if exists (
        select 1
        from public.orders o
        where o.payment_method = v_deposit.payment_method
          and upper(regexp_replace(coalesce(o.payment_reference,''),'[[:space:]]+','','g')) = v_reference
          and o.status in ('payment_review','processing','completed','rejected')
      ) then
        raise exception 'Esa referencia ya fue utilizada en un pedido directo.';
      end if;
    end if;

  elsif v_deposit.payment_method = 'USDT' then
    if v_txid is null or v_txid !~ '^[a-f0-9]{64}$' then
      raise exception 'El TxID debe tener 64 caracteres hexadecimales.';
    end if;

    if upper(coalesce(p_network,'')) not in ('BNB SMART CHAIN (BEP20)','BEP20') then
      raise exception 'La red debe ser BNB Smart Chain (BEP20).';
    end if;

    perform pg_advisory_xact_lock(
      hashtextextended('castle-payment-reference:USDT:' || v_txid,0)
    );

    if v_deposit.txid is not null and lower(v_deposit.txid) <> v_txid then
      raise exception 'El TxID ya quedó registrado en esta solicitud.';
    end if;

    if exists (
      select 1 from public.wallet_deposits d
      where d.id <> p_deposit_id
        and lower(coalesce(d.txid,'')) = v_txid
    ) then
      raise exception 'Ese TxID ya fue utilizado en otra solicitud de recarga.';
    end if;

    if exists (
      select 1 from public.orders o
      where o.payment_method = 'USDT'
        and lower(coalesce(o.payment_reference,'')) = v_txid
        and o.status in ('payment_review','processing','completed','rejected')
    ) then
      raise exception 'Ese TxID ya fue utilizado en un pedido directo.';
    end if;
  else
    raise exception 'Método de recarga no válido.';
  end if;

  foreach v_path in array p_proof_paths loop
    if v_path !~ ('^' || v_uid::text || '/' || p_deposit_id::text || '/[a-f0-9-]{36}[.](jpg|jpeg|png|webp)$') then
      raise exception 'La ruta de uno de los comprobantes no es válida.';
    end if;

    if not exists (
      select 1 from storage.objects so
      where so.bucket_id = 'payment-proofs'
        and so.name = v_path
    ) then
      raise exception 'No encontramos uno de los archivos subidos.';
    end if;

    insert into public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
    values(p_deposit_id,v_uid,v_path)
    on conflict(deposit_id,proof_path) do nothing;

    get diagnostics v_inserted = row_count;
    v_count := v_count + v_inserted;
  end loop;

  update public.wallet_deposits
  set proof_path = coalesce(proof_path,p_proof_paths[1]),
      payment_reference = case when v_deposit.payment_method = 'USDT' then v_txid else v_reference end,
      sender_phone = case when v_deposit.payment_method in ('Transferencia CUP','Saldo móvil') then v_phone else null end,
      txid = case when v_deposit.payment_method = 'USDT' then v_txid else null end,
      network = case when v_deposit.payment_method = 'USDT' then 'BNB Smart Chain (BEP20)' else null end,
      status = 'payment_review'
  where id = p_deposit_id
    and user_id = v_uid;

  return jsonb_build_object(
    'deposit_id',p_deposit_id,
    'status','payment_review',
    'proofs_received',v_count
  );
end;
$function$

-- ---------------------------------------------------------------------------
-- private.transfer_cup_reconcile_event(p_event_id uuid)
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
  v_distinct_users integer := 0;
  v_current jsonb;
  v_order_phone text;
  v_order_reference text;
  v_duplicate record;
BEGIN
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Evento de transferencia no encontrado.';
  END IF;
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
    RETURN jsonb_build_object('status','rejected','reason','device_revoked_before_match');
  END IF;

  v_current := private.transfer_cup_current_receiver_account();
  IF v_current IS NULL
     OR v_event.recipient_account_hash IS DISTINCT FROM v_current->>'account_hash'
     OR v_event.recipient_account_last4 IS DISTINCT FROM v_current->>'last_four'
     OR v_current->>'bank_code' IS DISTINCT FROM 'BANDEC' THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_recipient_mismatch',
        match_reason = 'notification_recipient_does_not_match_current_checkout_bandec_account'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review',
      'recipient_does_not_match_checkout',
      jsonb_build_object('account_last4',v_event.recipient_account_last4)
    );
    RETURN jsonb_build_object('status','manual_review_recipient_mismatch');
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM private.transfer_cup_recipient_accounts
    WHERE account_hash = v_event.recipient_account_hash
      AND bank_code = 'BANDEC'
      AND status = 'active'
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_unknown_recipient',
        match_reason = 'recipient_account_not_registered_as_bandec'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review',
      'unknown_bandec_recipient',
      jsonb_build_object('account_last4',v_event.recipient_account_last4)
    );
    RETURN jsonb_build_object('status','manual_review_unknown_recipient');
  END IF;

  IF v_event.sender_phone IS NULL THEN
    UPDATE private.transfer_cup_events
    SET status = 'manual_review_missing_sender_phone',
        match_reason = 'checkout_requires_payer_phone_but_notice_does_not_include_it'
    WHERE id = p_event_id AND status = 'pending';

    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
    VALUES (
      p_event_id, v_event.device_id, 'event_manual_review', 'payer_phone_missing_from_notice',
      jsonb_build_object(
        'amount_cup',v_event.amount,
        'reference_suffix',right(v_event.transaction_reference,4),
        'operation_date',v_event.operation_date
      )
    );

    PERFORM private.record_payment_duplicate_alert(
      'transfer-missing-payer-phone:' || p_event_id::text,
      'transfer_cup_missing_payer_phone',
      p_event_id, NULL, NULL,
      'PAGOxMOVIL sin móvil remitente: revisión manual',
      'El checkout exige el móvil remitente, pero el aviso PAGOxMOVIL no contiene ese dato. El evento se conservó; no se acreditó ningún pedido ni se enviará una recarga automática. Revisa la notificación bancaria y el comprobante.',
      jsonb_build_object(
        'amount_cup',v_event.amount,
        'reference_suffix',right(v_event.transaction_reference,4),
        'operation_date',v_event.operation_date,
        'recipient_account_last4',v_event.recipient_account_last4
      )
    );

    RETURN jsonb_build_object(
      'status','manual_review_missing_sender_phone',
      'reason','payer_phone_missing_from_notice',
      'credit_verified',false
    );
  END IF;

  SELECT
    count(*)::integer,
    count(DISTINCT o.user_id)::integer,
    (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
  INTO v_count, v_distinct_users, v_candidate_id
  FROM public.orders o
  WHERE o.payment_method = 'Transferencia CUP'
    AND o.payment_submethod = 'transfermovil'
    AND o.payment_source = 'direct'
    AND o.status IN ('pending','payment_review')
    AND o.payment_duplicate_of_order_id IS NULL
    AND o.payment_duplicate_reason IS NULL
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
    AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
    AND round(coalesce(o.price,0),2) = v_event.amount
    AND o.payment_reported_amount IS NULL
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
      END
    ) = v_event.sender_phone
    AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date);

  UPDATE private.transfer_cup_events
  SET last_attempt_at = now(), match_reason = NULL
  WHERE id = p_event_id;

  IF v_count = 0 THEN
    SELECT count(*)::integer,
           (array_agg(o.id ORDER BY o.created_at ASC, o.id ASC))[1]
    INTO v_count, v_candidate_id
    FROM public.orders o
    WHERE o.payment_method = 'Transferencia CUP'
      AND o.payment_submethod = 'transfermovil'
      AND o.payment_source = 'direct'
      AND o.status IN ('pending','payment_review')
      AND o.payment_duplicate_of_order_id IS NULL
      AND o.payment_duplicate_reason IS NULL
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
      AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
      AND round(coalesce(o.price,0),2) = v_event.amount
      AND o.payment_reported_amount IS NULL
      AND (
        CASE
          WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
            AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
          THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
          ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
        END
      ) IS DISTINCT FROM v_event.sender_phone
      AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date);

    IF v_count > 0 THEN
      UPDATE private.transfer_cup_events
      SET status = 'conflict', match_reason = 'payer_sender_phone_mismatch'
      WHERE id = p_event_id AND status = 'pending';

      INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
      VALUES (
        p_event_id, v_candidate_id, v_event.device_id, 'event_manual_review',
        'payer_sender_phone_mismatch',
        jsonb_build_object(
          'amount_cup',v_event.amount,
          'reference_suffix',right(v_event.transaction_reference,4),
          'notice_sender_phone_last4',right(v_event.sender_phone,4),
          'order_code',(SELECT order_code FROM public.orders WHERE id=v_candidate_id)
        )
      );

      PERFORM private.record_payment_duplicate_alert(
        'transfer-payer-phone-mismatch:' || p_event_id::text,
        'transfer_cup_payer_phone_mismatch',
        p_event_id, v_candidate_id, NULL,
        'PAGOxMOVIL: el móvil remitente no coincide',
        'El aviso PAGOxMOVIL coincide en tarjeta receptora, importe y número de operación, pero el móvil remitente no coincide con el que el cliente escribió en el pedido ' ||
          coalesce((SELECT order_code FROM public.orders WHERE id=v_candidate_id),'?') ||
          '. No se acreditó el pedido ni se enviará una recarga. Revisa el comprobante y los datos manualmente.',
        jsonb_build_object(
          'order_id',v_candidate_id,
          'amount_cup',v_event.amount,
          'reference_suffix',right(v_event.transaction_reference,4),
          'notice_sender_phone_last4',right(v_event.sender_phone,4)
        )
      );

      RETURN jsonb_build_object('status','conflict','reason','payer_sender_phone_mismatch','credit_verified',false);
    END IF;

    UPDATE private.transfer_cup_events
    SET match_reason = 'no_exact_order_yet'
    WHERE id = p_event_id AND status = 'pending';
    RETURN jsonb_build_object('status','pending','reason','no_exact_order_yet');
  END IF;

  IF v_count > 1 THEN
    FOR v_duplicate IN
      SELECT o.id, o.order_code
      FROM public.orders o
      WHERE o.payment_method = 'Transferencia CUP'
        AND o.payment_submethod = 'transfermovil'
        AND o.payment_source = 'direct'
        AND o.status IN ('pending','payment_review')
        AND o.payment_duplicate_of_order_id IS NULL
        AND o.payment_duplicate_reason IS NULL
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
        AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
        AND round(coalesce(o.price,0),2) = v_event.amount
        AND o.payment_reported_amount IS NULL
        AND (
          CASE
            WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
              AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
            THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
            ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
          END
        ) = v_event.sender_phone
        AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date)
        AND o.id <> v_candidate_id
      ORDER BY o.created_at ASC, o.id ASC
    LOOP
      IF v_distinct_users > 1 THEN
        PERFORM private.record_payment_duplicate_alert(
          'transfer-cross-account:' || p_event_id::text || ':' || v_duplicate.id::text,
          'transfer_cup_cross_account_ambiguous',
          p_event_id,
          v_candidate_id,
          v_duplicate.id,
          'Transferencia coincidente entre cuentas distintas',
          'Un único aviso PAGOxMOVIL coincide con varios pedidos de cuentas web diferentes. No se acreditó ninguno automáticamente. Pedidos implicados: ' ||
            coalesce((SELECT order_code FROM public.orders WHERE id = v_candidate_id),'?') ||
            ' y ' || coalesce(v_duplicate.order_code,'?') ||
            '. Revisa los datos antes de confirmar.',
          jsonb_build_object('candidate_count',v_count,'distinct_accounts',v_distinct_users,'amount',v_event.amount,'reference_suffix',right(v_event.transaction_reference,4))
        );
      ELSE
        PERFORM private.record_payment_duplicate_alert(
          'transfer-same-account:' || p_event_id::text || ':' || v_duplicate.id::text,
          'transfer_cup_same_account_duplicate_orders',
          p_event_id,
          v_candidate_id,
          v_duplicate.id,
          'Varios pedidos usan los mismos datos de transferencia',
          'Un único aviso PAGOxMOVIL coincide con varios pedidos de la misma cuenta web. Solo el pedido más antiguo podrá recibir este pago automáticamente. El pedido ' ||
            coalesce(v_duplicate.order_code,'?') ||
            ' queda pendiente de revisión administrativa y no recibirá esta misma transferencia.',
          jsonb_build_object('candidate_count',v_count,'amount',v_event.amount,'reference_suffix',right(v_event.transaction_reference,4))
        );
      END IF;
    END LOOP;

    IF v_distinct_users > 1 THEN
      UPDATE private.transfer_cup_events
      SET status = 'ambiguous',
          match_reason = 'same_payment_data_across_different_web_accounts'
      WHERE id = p_event_id AND status = 'pending';

      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
      VALUES (
        p_event_id, v_event.device_id, 'event_ambiguous',
        'same_payment_data_across_different_web_accounts',
        jsonb_build_object('candidate_count',v_count,'distinct_accounts',v_distinct_users)
      );

      RETURN jsonb_build_object(
        'status','ambiguous',
        'reason','same_payment_data_across_different_web_accounts',
        'candidate_count',v_count,
        'credit_verified',false
      );
    END IF;
  END IF;

  SELECT * INTO v_order
  FROM public.orders
  WHERE id = v_candidate_id
  FOR UPDATE;

  IF NOT FOUND THEN
    UPDATE private.transfer_cup_events SET match_reason = 'candidate_disappeared' WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','candidate_disappeared');
  END IF;

  v_order_reference := upper(regexp_replace(btrim(coalesce(v_order.payment_reference,'')), '[[:space:]]+', '', 'g'));
  v_order_phone := CASE
    WHEN length(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
      AND left(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
    THEN substring(regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
    ELSE regexp_replace(coalesce(v_order.payment_sender_phone,''), '[^0-9]', '', 'g')
  END;

  IF v_order.status = 'pending' OR v_order.proof_path IS NULL
     OR v_order.player_id_validated IS DISTINCT FROM true
     OR v_order.player_id_validated_at IS NULL
     OR NOT EXISTS (
       SELECT 1 FROM storage.objects
       WHERE bucket_id = 'payment-proofs' AND name = v_order.proof_path
     ) THEN
    UPDATE private.transfer_cup_events
    SET match_reason = 'earliest_order_waiting_for_proof_or_player_validation'
    WHERE id = p_event_id;
    RETURN jsonb_build_object('status','pending','reason','earliest_order_waiting_for_proof_or_player_validation');
  END IF;

  IF v_order.status <> 'payment_review'
     OR v_order.payment_confirmation_source IS NOT NULL
     OR v_order.payment_confirmation_transfer_event_id IS NOT NULL
     OR v_order.payment_confirmation_event_id IS NOT NULL
     OR v_order.payment_confirmed_at IS NOT NULL
     OR v_order.payment_confirmed_by IS NOT NULL
     OR v_order.paid_at IS NOT NULL
     OR v_order.central_one_order_id IS NOT NULL
     OR v_order.central_one_submitted_at IS NOT NULL
     OR v_order.central_one_idempotency_key IS NOT NULL
     OR v_order.central_one_status IS DISTINCT FROM 'not_submitted'
     OR v_order.payment_reported_amount IS NOT NULL
     OR v_order.payment_duplicate_of_order_id IS NOT NULL
     OR v_order.payment_duplicate_reason IS NOT NULL
     OR round(coalesce(v_order.price,0),2) IS DISTINCT FROM v_event.amount
     OR v_order_reference IS DISTINCT FROM v_event.transaction_reference
     OR v_event.sender_phone IS NULL
     OR v_order_phone IS DISTINCT FROM v_event.sender_phone
     OR NOT private.transfer_cup_order_date_matches(v_order.created_at,v_event.operation_date) THEN
    UPDATE private.transfer_cup_events
    SET status = 'conflict', match_reason = 'order_not_eligible_or_payment_data_changed'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_not_eligible_or_payment_data_changed');
    RETURN jsonb_build_object('status','conflict','reason','order_not_eligible_or_payment_data_changed');
  END IF;

  IF EXISTS (
    SELECT 1 FROM private.transfer_cup_events other_event
    WHERE other_event.candidate_order_id = v_order.id
      AND other_event.id <> p_event_id
  ) THEN
    UPDATE private.transfer_cup_events
    SET status = 'conflict', match_reason = 'order_already_linked_to_other_transfer_event'
    WHERE id = p_event_id;
    INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason)
    VALUES (p_event_id, v_order.id, v_event.device_id, 'event_conflict', 'order_already_linked_to_other_transfer_event');
    RETURN jsonb_build_object('status','conflict','reason','order_already_linked_to_other_transfer_event');
  END IF;

  -- Reserve event first; all updates commit or roll back together.
  UPDATE private.transfer_cup_events
  SET status = 'matched',
      candidate_order_id = v_order.id,
      matched_at = now(),
      credit_verified_at = coalesce(credit_verified_at, now()),
      bank_credit_event_ref = v_event.transaction_reference,
      match_reason = 'bandec_exact_recipient_amount_reference_and_sender_phone_match'
  WHERE id = p_event_id AND status = 'pending';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pudo reservar el evento BANDEC de forma única.';
  END IF;

  UPDATE public.orders
  SET status = 'processing',
      payment_confirmed_at = now(),
      payment_confirmed_by = NULL,
      paid_at = coalesce(paid_at, now()),
      payment_confirmation_source = 'transfermovil',
      payment_confirmation_transfer_event_id = p_event_id
  WHERE id = v_order.id
    AND status = 'payment_review'
    AND payment_confirmation_source IS NULL
    AND payment_confirmation_transfer_event_id IS NULL
    AND payment_confirmed_at IS NULL
    AND payment_confirmed_by IS NULL
    AND paid_at IS NULL
    AND payment_duplicate_of_order_id IS NULL
    AND payment_duplicate_reason IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El pedido cambió durante la conciliación BANDEC. Se revirtió toda la confirmación.';
  END IF;

  IF v_count > 1 THEN
    FOR v_duplicate IN
      SELECT o.id
      FROM public.orders o
      WHERE o.payment_method = 'Transferencia CUP'
        AND o.payment_submethod = 'transfermovil'
        AND o.payment_source = 'direct'
        AND o.status IN ('pending','payment_review')
        AND o.payment_duplicate_of_order_id IS NULL
        AND o.payment_duplicate_reason IS NULL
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
        AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')), '[[:space:]]+', '', 'g')) = v_event.transaction_reference
        AND round(coalesce(o.price,0),2) = v_event.amount
        AND o.payment_reported_amount IS NULL
        AND (
          CASE
            WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')) = 10
              AND left(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g'), 2) = '53'
            THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g') FROM 3)
            ELSE regexp_replace(coalesce(o.payment_sender_phone,''), '[^0-9]', '', 'g')
          END
        ) = v_event.sender_phone
        AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date)
        AND o.id <> v_candidate_id
    LOOP
      UPDATE public.orders
      SET payment_duplicate_of_order_id = v_candidate_id,
          payment_duplicate_reason = 'same_transfer_event_assigned_to_earliest_order'
      WHERE id = v_duplicate.id
        AND payment_duplicate_of_order_id IS NULL
        AND payment_duplicate_reason IS NULL
        AND status IN ('pending','payment_review');

      PERFORM private.record_payment_duplicate_alert(
        'transfer-same-account:' || p_event_id::text || ':' || v_duplicate.id::text,
        'transfer_cup_same_account_duplicate_orders',
        p_event_id,
        v_candidate_id,
        v_duplicate.id,
        'Varios pedidos usan los mismos datos de transferencia',
        'Un único aviso PAGOxMOVIL se asignó al pedido más antiguo de la cuenta. El pedido duplicado quedó apartado para revisión administrativa y no recibirá esta misma transferencia.',
        jsonb_build_object('candidate_count',v_count,'amount',v_event.amount,'reference_suffix',right(v_event.transaction_reference,4))
      );
    END LOOP;
  END IF;

  INSERT INTO private.transfer_cup_audit(event_id, order_id, device_id, action, reason, details)
  VALUES (
    p_event_id, v_order.id, v_event.device_id,
    'payment_auto_confirmed',
    'bandec_exact_recipient_amount_reference_and_sender_phone_match',
    jsonb_build_object(
      'bank_code','BANDEC',
      'amount_cup',v_event.amount,
      'sender_phone',v_event.sender_phone,
      'sender_phone_checked',true,
      'transaction_reference',v_event.transaction_reference,
      'recipient_account_last4',v_event.recipient_account_last4,
      'operation_date',v_event.operation_date,
      'posted_at',v_event.posted_at,
      'same_account_candidates',v_count
    )
  );

  RETURN jsonb_build_object(
    'status','matched',
    'order_id',v_order.id,
    'credit_verified',true
  );
END;
$function$

-- ---------------------------------------------------------------------------
-- private.transfer_cup_reconcile_order_trigger()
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
     OR NEW.payment_submethod IS DISTINCT FROM 'transfermovil'
     OR NEW.payment_reference IS NULL
     THEN
    RETURN NEW;
  END IF;

  FOR v_event_id IN
    SELECT e.id
    FROM private.transfer_cup_events e
    WHERE e.status = 'pending'
      AND e.transaction_reference = upper(regexp_replace(btrim(NEW.payment_reference), '\s+', '', 'g'))
      AND e.amount = round(coalesce(NEW.price,0),2)
      AND private.transfer_cup_order_date_matches(NEW.created_at,e.operation_date)
    ORDER BY e.posted_at, e.received_at
    LIMIT 10
    FOR UPDATE SKIP LOCKED
  LOOP
    PERFORM private.transfer_cup_reconcile_event(v_event_id);
  END LOOP;
  RETURN NEW;
END;
$function$

-- ---------------------------------------------------------------------------
-- public.admin_review_wallet_deposit(p_deposit_id uuid, p_approve boolean, p_note text)
CREATE OR REPLACE FUNCTION public.admin_review_wallet_deposit(p_deposit_id uuid, p_approve boolean, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  v_deposit public.wallet_deposits%rowtype;
  v_note text := nullif(trim(coalesce(p_note,'')),'');
  v_manual_verified boolean := coalesce(p_approve,false)
    AND coalesce(p_note,'') LIKE 'VERIFICADO_MANUALMENTE:%';
  v_has_proof boolean := false;
  v_has_previous_deposit boolean := false;
  v_welcome_bonus numeric(14,4) := 0;
BEGIN
  IF NOT private.is_admin() THEN
    RAISE EXCEPTION 'No autorizado.';
  END IF;

  IF p_approve IS NULL THEN
    RAISE EXCEPTION 'Selecciona aprobar o rechazar.';
  END IF;

  SELECT * INTO v_deposit
  FROM public.wallet_deposits
  WHERE id = p_deposit_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Recarga no encontrada.';
  END IF;

  IF v_deposit.status <> 'payment_review' THEN
    RAISE EXCEPTION 'La recarga debe estar en revisión y no puede acreditarse dos veces.';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.wallet_deposit_proofs p
    WHERE p.deposit_id = p_deposit_id
  ) INTO v_has_proof;

  IF p_approve AND NOT v_has_proof AND NOT v_manual_verified THEN
    RAISE EXCEPTION 'No hay comprobantes asociados. Para aprobar sin captura debes confirmar la verificación manual.';
  END IF;

  IF p_approve AND v_manual_verified AND v_has_proof THEN
    RAISE EXCEPTION 'Esta recarga ya tiene comprobantes. Usa la aprobación normal después de revisarlos.';
  END IF;

  IF p_approve THEN
    IF coalesce(v_deposit.credited_amount,0) < 1 THEN
      RAISE EXCEPTION 'El importe a acreditar no cumple el mínimo de 1 Corona.';
    END IF;

    IF NOT v_manual_verified THEN
      IF v_deposit.payment_method = 'Transferencia CUP'
         AND (v_deposit.payment_reference IS NULL OR v_deposit.sender_phone IS NULL) THEN
        RAISE EXCEPTION 'Faltan los datos de verificación de la transferencia CUP.';
      END IF;

      IF v_deposit.payment_method = 'Saldo móvil'
         AND v_deposit.sender_phone IS NULL THEN
        RAISE EXCEPTION 'Falta el teléfono de origen del saldo móvil.';
      END IF;
    ELSIF v_deposit.payment_method = 'USDT'
       AND (
         v_deposit.txid IS NULL
         OR v_deposit.txid !~ '^[a-f0-9]{64}$'
         OR v_deposit.network <> 'BNB Smart Chain (BEP20)'
         OR coalesce(v_deposit.recipient_address,'') !~* '^0x[a-f0-9]{40}$'
       ) THEN
      RAISE EXCEPTION 'Para aprobar manualmente USDT se necesita un TxID válido y una dirección BEP20 verificable.';
    END IF;

    PERFORM pg_advisory_xact_lock(
      hashtextextended('castle-wallet-first-deposit:' || v_deposit.user_id::text,0)
    );

    -- The one-time 3% promotion is consumed either by an approved deposit
    -- or by the explicit compensation adjustment used for a failed request.
    SELECT EXISTS (
      SELECT 1
      FROM public.wallet_transactions
      WHERE user_id = v_deposit.user_id
        AND currency = 'USD'
        AND (
          kind = 'deposit'
          OR (
            kind = 'adjustment'
            AND description LIKE 'Bono de bienvenida del 3 % por primera recarga:%'
          )
        )
    ) INTO v_has_previous_deposit;

    IF NOT v_has_previous_deposit THEN
      v_welcome_bonus := round(v_deposit.credited_amount * 0.03,4);
    END IF;

    INSERT INTO public.wallet_transactions(
      user_id,deposit_id,kind,amount,currency,description
    )
    VALUES (
      v_deposit.user_id,
      p_deposit_id,
      'deposit',
      v_deposit.credited_amount + v_welcome_bonus,
      'USD',
      CASE
        WHEN v_welcome_bonus > 0 THEN
          CASE
            WHEN v_deposit.payment_method = 'Transferencia CUP' THEN 'Primera recarga CUP aprobada + bono del 3 % sin límite'
            WHEN v_deposit.payment_method = 'Saldo móvil' THEN 'Primera recarga de saldo móvil aprobada + bono del 3 % sin límite'
            ELSE 'Primera recarga USDT BEP20 aprobada + bono del 3 % sin límite'
          END
        ELSE
          CASE
            WHEN v_deposit.payment_method = 'Transferencia CUP' THEN 'Recarga por transferencia CUP aprobada'
            WHEN v_deposit.payment_method = 'Saldo móvil' THEN 'Recarga de saldo móvil aprobada'
            ELSE 'Recarga USDT BEP20 aprobada'
          END
      END
    );

    UPDATE public.wallet_deposits
    SET status = 'approved',
        welcome_bonus_amount = v_welcome_bonus,
        admin_notes = nullif(v_note,''),
        reviewed_at = now(),
        reviewed_by = auth.uid()
    WHERE id = p_deposit_id;
  ELSE
    IF v_note IS NULL OR length(v_note) < 5 THEN
      RAISE EXCEPTION 'Es obligatorio explicar el motivo del rechazo (mínimo 5 caracteres).';
    END IF;

    UPDATE public.wallet_deposits
    SET status = 'rejected',
        admin_notes = v_note,
        reviewed_at = now(),
        reviewed_by = auth.uid()
    WHERE id = p_deposit_id;
  END IF;

  RETURN jsonb_build_object(
    'deposit_id',p_deposit_id,
    'status',CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    'credited_amount',CASE WHEN p_approve THEN v_deposit.credited_amount ELSE 0 END,
    'welcome_bonus_amount',CASE WHEN p_approve THEN v_welcome_bonus ELSE 0 END,
    'referral_bonus_amount',0
  );
END;
$function$

-- ---------------------------------------------------------------------------
-- public.ete_cubacel_device_financial_summary(p_device_id uuid, p_from_ms bigint, p_to_ms bigint, p_limit integer)
CREATE OR REPLACE FUNCTION public.ete_cubacel_device_financial_summary(p_device_id uuid, p_from_ms bigint, p_to_ms bigint, p_limit integer DEFAULT 100)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE v_last_seen timestamptz; v_totals jsonb; v_events jsonb;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN RAISE EXCEPTION 'Operación interna no autorizada.'; END IF;
  IF p_device_id IS NULL OR p_from_ms IS NULL OR p_from_ms<0 OR p_to_ms IS NULL OR p_to_ms<=p_from_ms
     OR p_to_ms>(extract(epoch FROM (now()+interval '5 minutes'))*1000)::bigint
     OR p_limit IS NULL OR p_limit<1 OR p_limit>200 THEN
    RAISE EXCEPTION 'El período o el límite del resumen financiero no son válidos.';
  END IF;
  SELECT d.last_seen_at INTO v_last_seen FROM private.ete_cubacel_devices d
  WHERE d.id=p_device_id AND d.status='active';
  IF NOT FOUND THEN RAISE EXCEPTION 'El lector no está emparejado o fue revocado.'; END IF;

  WITH event_rows AS MATERIALIZED (
    SELECT e.id AS event_id,e.fingerprint,'ete_cubacel'::text AS source,e.amount,e.currency,
      right(e.sender_phone,4) AS sender_last4,NULL::text AS recipient_last4,NULL::text AS transaction_reference,
      e.posted_at,e.received_at,e.status,e.match_reason AS reason,e.matched_order_id AS linked_order_id
    FROM private.ete_cubacel_events e
    WHERE e.device_id=p_device_id AND e.posted_at>=to_timestamp(p_from_ms::double precision/1000.0)
      AND e.posted_at<to_timestamp(p_to_ms::double precision/1000.0)
    UNION ALL
    SELECT e.id,e.fingerprint,'transfer_cup'::text,e.amount,e.currency,right(coalesce(e.sender_phone,''),4),
      e.recipient_account_last4,e.transaction_reference,e.posted_at,e.received_at,e.status,e.match_reason,e.candidate_order_id
    FROM private.transfer_cup_events e
    WHERE e.device_id=p_device_id AND e.posted_at>=to_timestamp(p_from_ms::double precision/1000.0)
      AND e.posted_at<to_timestamp(p_to_ms::double precision/1000.0)
    UNION ALL
    SELECT e.id,e.fingerprint,'enzona_cup'::text,e.amount,e.currency,NULL::text,NULL::text,
      e.transaction_reference,e.posted_at,e.received_at,e.status,e.match_reason,NULL::uuid
    FROM private.enzona_cup_events e
    WHERE e.device_id=p_device_id AND e.posted_at>=to_timestamp(p_from_ms::double precision/1000.0)
      AND e.posted_at<to_timestamp(p_to_ms::double precision/1000.0)
  ),
  enriched AS MATERIALIZED (
    SELECT e.*,o.order_code,o.status AS order_status,o.central_one_status,
      CASE
        WHEN e.source='ete_cubacel' THEN o.payment_confirmation_source='ete_cubacel'
          AND o.payment_confirmation_event_id=e.event_id AND o.payment_confirmed_at IS NOT NULL
        WHEN e.source='transfer_cup' THEN o.payment_confirmation_source='transfermovil'
          AND o.payment_confirmation_transfer_event_id=e.event_id AND o.payment_confirmed_at IS NOT NULL
        ELSE false
      END AS web_order_confirmed
    FROM event_rows e LEFT JOIN public.orders o ON o.id=e.linked_order_id
  )
  SELECT coalesce(jsonb_object_agg(s.source,jsonb_build_object(
    'event_count',s.event_count,'detected_amount',s.detected_amount,
    'web_confirmed_count',s.web_confirmed_count,'web_confirmed_amount',s.web_confirmed_amount,
    'unlinked_count',s.unlinked_count,'unlinked_amount',s.unlinked_amount,
    'pending_count',s.pending_count,'review_count',s.review_count
  )),'{}'::jsonb)
  INTO v_totals
  FROM (
    SELECT e.source,count(*)::integer AS event_count,coalesce(sum(e.amount),0)::numeric(14,2) AS detected_amount,
      count(*) FILTER(WHERE e.web_order_confirmed)::integer AS web_confirmed_count,
      coalesce(sum(e.amount) FILTER(WHERE e.web_order_confirmed),0)::numeric(14,2) AS web_confirmed_amount,
      count(*) FILTER(WHERE e.source<>'enzona_cup' AND e.linked_order_id IS NULL AND e.status='pending')::integer AS unlinked_count,
      coalesce(sum(e.amount) FILTER(WHERE e.source<>'enzona_cup' AND e.linked_order_id IS NULL AND e.status='pending'),0)::numeric(14,2) AS unlinked_amount,
      count(*) FILTER(WHERE e.status='pending')::integer AS pending_count,
      count(*) FILTER(WHERE e.status NOT IN ('pending','matched') OR e.status='awaiting_credit_verification')::integer AS review_count
    FROM enriched e GROUP BY e.source
  ) s;

  WITH event_rows AS MATERIALIZED (
    SELECT e.id AS event_id,e.fingerprint,'ete_cubacel'::text AS source,e.amount,e.currency,
      right(e.sender_phone,4) AS sender_last4,NULL::text AS recipient_last4,NULL::text AS transaction_reference,
      e.posted_at,e.received_at,e.status,e.match_reason AS reason,e.matched_order_id AS linked_order_id
    FROM private.ete_cubacel_events e
    WHERE e.device_id=p_device_id AND e.posted_at>=to_timestamp(p_from_ms::double precision/1000.0)
      AND e.posted_at<to_timestamp(p_to_ms::double precision/1000.0)
    UNION ALL
    SELECT e.id,e.fingerprint,'transfer_cup'::text,e.amount,e.currency,right(coalesce(e.sender_phone,''),4),
      e.recipient_account_last4,e.transaction_reference,e.posted_at,e.received_at,e.status,e.match_reason,e.candidate_order_id
    FROM private.transfer_cup_events e
    WHERE e.device_id=p_device_id AND e.posted_at>=to_timestamp(p_from_ms::double precision/1000.0)
      AND e.posted_at<to_timestamp(p_to_ms::double precision/1000.0)
    UNION ALL
    SELECT e.id,e.fingerprint,'enzona_cup'::text,e.amount,e.currency,NULL::text,NULL::text,
      e.transaction_reference,e.posted_at,e.received_at,e.status,e.match_reason,NULL::uuid
    FROM private.enzona_cup_events e
    WHERE e.device_id=p_device_id AND e.posted_at>=to_timestamp(p_from_ms::double precision/1000.0)
      AND e.posted_at<to_timestamp(p_to_ms::double precision/1000.0)
  ),
  enriched AS MATERIALIZED (
    SELECT e.*,o.order_code,o.status AS order_status,o.central_one_status,
      CASE
        WHEN e.source='ete_cubacel' THEN o.payment_confirmation_source='ete_cubacel'
          AND o.payment_confirmation_event_id=e.event_id AND o.payment_confirmed_at IS NOT NULL
        WHEN e.source='transfer_cup' THEN o.payment_confirmation_source='transfermovil'
          AND o.payment_confirmation_transfer_event_id=e.event_id AND o.payment_confirmed_at IS NOT NULL
        ELSE false
      END AS web_order_confirmed
    FROM event_rows e LEFT JOIN public.orders o ON o.id=e.linked_order_id
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'event_id',e.event_id,'fingerprint',e.fingerprint,'source',e.source,'amount',e.amount,'currency',e.currency,
    'sender_last4',e.sender_last4,'recipient_last4',e.recipient_last4,'transaction_reference',e.transaction_reference,
    'posted_at',e.posted_at,'received_at',e.received_at,'status',e.status,'reason',e.reason,
    'order_code',e.order_code,'order_status',e.order_status,'central_one_status',e.central_one_status,
    'web_order',coalesce(e.web_order_confirmed,false),'credit_verified',coalesce(e.web_order_confirmed,false)
  ) ORDER BY e.posted_at DESC,e.event_id DESC),'[]'::jsonb)
  INTO v_events
  FROM (SELECT * FROM enriched ORDER BY posted_at DESC,event_id DESC LIMIT p_limit) e;

  RETURN jsonb_build_object('period_from_ms',p_from_ms,'period_to_ms',p_to_ms,
    'generated_at',now(),'last_seen_at',v_last_seen,'totals',coalesce(v_totals,'{}'::jsonb),
    'events',coalesce(v_events,'[]'::jsonb));
END;
$function$

-- ---------------------------------------------------------------------------
-- public.ete_cubacel_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_sender text, p_amount numeric, p_currency text, p_sender_phone text, p_package_name text, p_message_time_ms bigint, p_message_time_source text, p_posted_at timestamp with time zone)
CREATE OR REPLACE FUNCTION public.ete_cubacel_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_sender text, p_amount numeric, p_currency text, p_sender_phone text, p_package_name text, p_message_time_ms bigint, p_message_time_source text, p_posted_at timestamp with time zone)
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
     OR p_message_time_source IS NULL
     OR p_message_time_source NOT IN ('messaging_style_arrival','notification_when','notification_posted')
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
    package_name, message_time_ms, message_time_source, posted_at
  )
  VALUES (
    p_device_id, p_fingerprint, p_sender, round(p_amount, 2), p_currency,
    p_sender_phone, p_package_name, p_message_time_ms, p_message_time_source, p_posted_at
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
$function$

-- ---------------------------------------------------------------------------
-- public.ete_cubacel_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_sender text, p_amount numeric, p_currency text, p_sender_phone text, p_package_name text, p_message_time_ms bigint, p_posted_at timestamp with time zone)
CREATE OR REPLACE FUNCTION public.ete_cubacel_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_sender text, p_amount numeric, p_currency text, p_sender_phone text, p_package_name text, p_message_time_ms bigint, p_posted_at timestamp with time zone)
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
$function$

-- ---------------------------------------------------------------------------
-- public.transfer_cup_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_amount numeric, p_currency text, p_sender_phone text, p_recipient_account_hash text, p_recipient_account_last4 text, p_transaction_reference text, p_operation_date date, p_package_name text, p_message_time_ms bigint, p_message_time_source text, p_posted_at timestamp with time zone)
CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_amount numeric, p_currency text, p_sender_phone text, p_recipient_account_hash text, p_recipient_account_last4 text, p_transaction_reference text, p_operation_date date, p_package_name text, p_message_time_ms bigint, p_message_time_source text, p_posted_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_event private.transfer_cup_events%rowtype;
  v_collision_event private.transfer_cup_events%rowtype;
  v_rows integer;
  v_reconcile jsonb;
  v_reference text;
  v_payload_compatible boolean;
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
     OR p_message_time_source IS NULL
     OR p_message_time_source NOT IN ('messaging_style_arrival','notification_when','notification_posted')
     OR p_posted_at IS NULL THEN
    RAISE EXCEPTION 'El evento PAGOxMOVIL contiene campos no válidos.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id AND status = 'active'
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El lector no está emparejado o fue revocado.';
  END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id, nonce, fingerprint)
  VALUES (p_device_id, p_nonce, p_fingerprint)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'La petición ya fue utilizada. Se rechazó el reenvío.';
  END IF;

  -- First, an exact operation identity: a repost of the same SMS is idempotent.
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE fingerprint = p_fingerprint
  FOR UPDATE;

  IF FOUND THEN
    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella ya pertenece a otro lector. Se rechazó el evento duplicado.';
    END IF;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

    IF v_event.status = 'pending' THEN
      v_reconcile := private.transfer_cup_reconcile_event(v_event.id);
    ELSE
      v_reconcile := jsonb_build_object(
        'status',v_event.status,
        'credit_verified',v_event.credit_verified_at IS NOT NULL
      );
    END IF;

    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
    VALUES (v_event.id, p_device_id, 'duplicate_notification_accepted', 'same_signed_operation_fingerprint');

    RETURN jsonb_build_object(
      'accepted',true,
      'duplicate',true,
      'event_id',v_event.id,
      'status',v_reconcile->>'status',
      'reason',v_reconcile->>'reason',
      'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,v_event.credit_verified_at IS NOT NULL)
    );
  END IF;

  -- Same recipient + operation date + transaction number is a collision domain.
  -- A different message time or payload is preserved as a conflict, never auto-matched.
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE recipient_account_hash = p_recipient_account_hash
    AND operation_date = p_operation_date
    AND transaction_reference = v_reference
    AND status <> 'conflict'
  ORDER BY received_at ASC
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    v_payload_compatible :=
      v_event.source_sender IS NOT DISTINCT FROM 'PAGOxMOVIL'
      AND v_event.amount IS NOT DISTINCT FROM round(p_amount,2)
      AND v_event.currency IS NOT DISTINCT FROM p_currency
      AND v_event.recipient_account_hash IS NOT DISTINCT FROM p_recipient_account_hash
      AND v_event.recipient_account_last4 IS NOT DISTINCT FROM p_recipient_account_last4
      AND v_event.transaction_reference IS NOT DISTINCT FROM v_reference
      AND v_event.operation_date IS NOT DISTINCT FROM p_operation_date
      AND v_event.message_time_source IS NOT DISTINCT FROM p_message_time_source
      AND v_event.sender_phone IS NOT DISTINCT FROM p_sender_phone
      AND v_event.package_name IS NOT DISTINCT FROM p_package_name
      AND v_event.message_time_ms IS NOT DISTINCT FROM p_message_time_ms;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

    IF v_payload_compatible THEN
      IF v_event.status = 'pending' THEN
        v_reconcile := private.transfer_cup_reconcile_event(v_event.id);
      ELSE
        v_reconcile := jsonb_build_object(
          'status',v_event.status,
          'credit_verified',v_event.credit_verified_at IS NOT NULL
        );
      END IF;

      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
      VALUES (v_event.id, p_device_id, 'duplicate_notification_accepted', 'same_reference_date_and_signed_payload');

      RETURN jsonb_build_object(
        'accepted',true,
        'duplicate',true,
        'event_id',v_event.id,
        'status',v_reconcile->>'status',
        'reason',v_reconcile->>'reason',
        'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,v_event.credit_verified_at IS NOT NULL)
      );
    END IF;

    INSERT INTO private.transfer_cup_events(
      device_id, fingerprint, source_sender, amount, currency, sender_phone,
      recipient_account_hash, recipient_account_last4, transaction_reference,
      operation_date, package_name, message_time_ms, message_time_source, posted_at, status, match_reason
    )
    VALUES (
      p_device_id, p_fingerprint, 'PAGOxMOVIL', round(p_amount,2), 'CUP', p_sender_phone,
      p_recipient_account_hash, p_recipient_account_last4, v_reference,
      p_operation_date, p_package_name, p_message_time_ms, p_message_time_source, p_posted_at,
      'conflict', 'same_reference_date_different_signed_notification'
    )
    ON CONFLICT (fingerprint) DO NOTHING
    RETURNING * INTO v_collision_event;

    IF NOT FOUND THEN
      SELECT * INTO v_collision_event
      FROM private.transfer_cup_events
      WHERE fingerprint = p_fingerprint;
    END IF;

    IF v_collision_event.id IS NOT NULL THEN
      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
      VALUES (
        v_collision_event.id,
        p_device_id,
        'duplicate_reference_payload_conflict',
        'same_reference_and_operation_date_with_different_signed_notice',
        jsonb_build_object(
          'original_event_id',v_event.id,
          'amount',round(p_amount,2),
          'currency',p_currency,
          'sender_phone',p_sender_phone,
          'recipient_account_last4',p_recipient_account_last4,
          'transaction_reference_suffix',right(v_reference,4),
          'operation_date',p_operation_date,
          'message_time_ms',p_message_time_ms
        )
      );

      PERFORM private.record_payment_duplicate_alert(
        'pagoxmovil-reference-collision:' || v_collision_event.id::text,
        'pagoxmovil_reference_collision_same_day',
        v_collision_event.id,
        v_event.candidate_order_id,
        NULL,
        'Referencia PAGOxMOVIL repetida en la misma fecha',
        'Llegó otro aviso PAGOxMOVIL con el mismo número de operación y fecha, pero con datos u hora de mensaje diferentes. El nuevo aviso quedó bloqueado y no acreditará otra recarga. Revisa el evento y el pedido asociado.',
        jsonb_build_object(
          'original_event_id',v_event.id,
          'reference_suffix',right(v_reference,4),
          'operation_date',p_operation_date,
          'incoming_amount',round(p_amount,2),
          'incoming_sender_phone',p_sender_phone,
          'incoming_message_time_ms',p_message_time_ms,
          'stored_message_time_ms',v_event.message_time_ms
        )
      );

      RETURN jsonb_build_object(
        'accepted',true,
        'duplicate',true,
        'event_id',v_collision_event.id,
        'status','conflict',
        'reason','same_reference_date_different_signed_notification',
        'credit_verified',false
      );
    END IF;

    RAISE EXCEPTION 'No se pudo guardar el aviso conflictivo PAGOxMOVIL.';
  END IF;

  INSERT INTO private.transfer_cup_events(
    device_id, fingerprint, source_sender, amount, currency, sender_phone,
    recipient_account_hash, recipient_account_last4, transaction_reference,
    operation_date, package_name, message_time_ms, message_time_source, posted_at
  )
  VALUES (
    p_device_id, p_fingerprint, 'PAGOxMOVIL', round(p_amount,2), 'CUP',
    p_sender_phone, p_recipient_account_hash, p_recipient_account_last4,
    v_reference, p_operation_date, p_package_name, p_message_time_ms, p_message_time_source, p_posted_at
  )
  ON CONFLICT (fingerprint) DO NOTHING
  RETURNING * INTO v_event;

  IF NOT FOUND THEN
    SELECT * INTO v_event
    FROM private.transfer_cup_events
    WHERE fingerprint = p_fingerprint
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'No se pudo recuperar el aviso PAGOxMOVIL duplicado.';
    END IF;

    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella ya pertenece a otro lector. Se rechazó el evento duplicado.';
    END IF;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;
    RETURN jsonb_build_object(
      'accepted',true,
      'duplicate',true,
      'event_id',v_event.id,
      'status',v_event.status,
      'credit_verified',v_event.credit_verified_at IS NOT NULL
    );
  END IF;

  UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

  v_reconcile := private.transfer_cup_reconcile_event(v_event.id);

  INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
  VALUES (v_event.id, p_device_id, 'transfer_notification_received', coalesce(v_reconcile->>'status','pending'));

  RETURN jsonb_build_object(
    'accepted',true,
    'duplicate',false,
    'event_id',v_event.id,
    'status',v_reconcile->>'status',
    'reason',v_reconcile->>'reason',
    'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,false)
  );
END;
$function$

-- ---------------------------------------------------------------------------
-- public.transfer_cup_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_amount numeric, p_currency text, p_sender_phone text, p_recipient_account_hash text, p_recipient_account_last4 text, p_transaction_reference text, p_operation_date date, p_package_name text, p_message_time_ms bigint, p_posted_at timestamp with time zone)
CREATE OR REPLACE FUNCTION public.transfer_cup_ingest_event(p_device_id uuid, p_nonce uuid, p_fingerprint text, p_amount numeric, p_currency text, p_sender_phone text, p_recipient_account_hash text, p_recipient_account_last4 text, p_transaction_reference text, p_operation_date date, p_package_name text, p_message_time_ms bigint, p_posted_at timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_event private.transfer_cup_events%rowtype;
  v_collision_event private.transfer_cup_events%rowtype;
  v_rows integer;
  v_reconcile jsonb;
  v_reference text;
  v_payload_compatible boolean;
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

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El lector no está emparejado o fue revocado.';
  END IF;

  INSERT INTO private.ete_cubacel_nonces(device_id, nonce, fingerprint)
  VALUES (p_device_id, p_nonce, p_fingerprint)
  ON CONFLICT DO NOTHING;

  GET DIAGNOSTICS v_rows = ROW_COUNT;
  IF v_rows = 0 THEN
    RAISE EXCEPTION 'La petición ya fue utilizada. Se rechazó el reenvío.';
  END IF;

  -- First, an exact operation identity: a repost of the same SMS is idempotent.
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE fingerprint = p_fingerprint
  FOR UPDATE;

  IF FOUND THEN
    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella ya pertenece a otro lector. Se rechazó el evento duplicado.';
    END IF;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

    IF v_event.status = 'pending' THEN
      v_reconcile := private.transfer_cup_reconcile_event(v_event.id);
    ELSE
      v_reconcile := jsonb_build_object(
        'status',v_event.status,
        'credit_verified',v_event.credit_verified_at IS NOT NULL
      );
    END IF;

    INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
    VALUES (v_event.id, p_device_id, 'duplicate_notification_accepted', 'same_signed_operation_fingerprint');

    RETURN jsonb_build_object(
      'accepted',true,
      'duplicate',true,
      'event_id',v_event.id,
      'status',v_reconcile->>'status',
      'reason',v_reconcile->>'reason',
      'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,v_event.credit_verified_at IS NOT NULL)
    );
  END IF;

  -- Same recipient + operation date + transaction number is a collision domain.
  -- A different message time or payload is preserved as a conflict, never auto-matched.
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE recipient_account_hash = p_recipient_account_hash
    AND operation_date = p_operation_date
    AND transaction_reference = v_reference
    AND status <> 'conflict'
  ORDER BY received_at ASC
  LIMIT 1
  FOR UPDATE;

  IF FOUND THEN
    v_payload_compatible :=
      v_event.source_sender IS NOT DISTINCT FROM 'PAGOxMOVIL'
      AND v_event.amount IS NOT DISTINCT FROM round(p_amount,2)
      AND v_event.currency IS NOT DISTINCT FROM p_currency
      AND v_event.recipient_account_hash IS NOT DISTINCT FROM p_recipient_account_hash
      AND v_event.recipient_account_last4 IS NOT DISTINCT FROM p_recipient_account_last4
      AND v_event.transaction_reference IS NOT DISTINCT FROM v_reference
      AND v_event.operation_date IS NOT DISTINCT FROM p_operation_date
      AND v_event.sender_phone IS NOT DISTINCT FROM p_sender_phone
      AND v_event.package_name IS NOT DISTINCT FROM p_package_name
      AND v_event.message_time_ms IS NOT DISTINCT FROM p_message_time_ms;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

    IF v_payload_compatible THEN
      IF v_event.status = 'pending' THEN
        v_reconcile := private.transfer_cup_reconcile_event(v_event.id);
      ELSE
        v_reconcile := jsonb_build_object(
          'status',v_event.status,
          'credit_verified',v_event.credit_verified_at IS NOT NULL
        );
      END IF;

      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
      VALUES (v_event.id, p_device_id, 'duplicate_notification_accepted', 'same_reference_date_and_signed_payload');

      RETURN jsonb_build_object(
        'accepted',true,
        'duplicate',true,
        'event_id',v_event.id,
        'status',v_reconcile->>'status',
        'reason',v_reconcile->>'reason',
        'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,v_event.credit_verified_at IS NOT NULL)
      );
    END IF;

    INSERT INTO private.transfer_cup_events(
      device_id, fingerprint, source_sender, amount, currency, sender_phone,
      recipient_account_hash, recipient_account_last4, transaction_reference,
      operation_date, package_name, message_time_ms, posted_at, status, match_reason
    )
    VALUES (
      p_device_id, p_fingerprint, 'PAGOxMOVIL', round(p_amount,2), 'CUP', p_sender_phone,
      p_recipient_account_hash, p_recipient_account_last4, v_reference,
      p_operation_date, p_package_name, p_message_time_ms, p_posted_at,
      'conflict', 'same_reference_date_different_signed_notification'
    )
    ON CONFLICT (fingerprint) DO NOTHING
    RETURNING * INTO v_collision_event;

    IF NOT FOUND THEN
      SELECT * INTO v_collision_event
      FROM private.transfer_cup_events
      WHERE fingerprint = p_fingerprint;
    END IF;

    IF v_collision_event.id IS NOT NULL THEN
      INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason, details)
      VALUES (
        v_collision_event.id,
        p_device_id,
        'duplicate_reference_payload_conflict',
        'same_reference_and_operation_date_with_different_signed_notice',
        jsonb_build_object(
          'original_event_id',v_event.id,
          'amount',round(p_amount,2),
          'currency',p_currency,
          'sender_phone',p_sender_phone,
          'recipient_account_last4',p_recipient_account_last4,
          'transaction_reference_suffix',right(v_reference,4),
          'operation_date',p_operation_date,
          'message_time_ms',p_message_time_ms
        )
      );

      PERFORM private.record_payment_duplicate_alert(
        'pagoxmovil-reference-collision:' || v_collision_event.id::text,
        'pagoxmovil_reference_collision_same_day',
        v_collision_event.id,
        v_event.candidate_order_id,
        NULL,
        'Referencia PAGOxMOVIL repetida en la misma fecha',
        'Llegó otro aviso PAGOxMOVIL con el mismo número de operación y fecha, pero con datos u hora de mensaje diferentes. El nuevo aviso quedó bloqueado y no acreditará otra recarga. Revisa el evento y el pedido asociado.',
        jsonb_build_object(
          'original_event_id',v_event.id,
          'reference_suffix',right(v_reference,4),
          'operation_date',p_operation_date,
          'incoming_amount',round(p_amount,2),
          'incoming_sender_phone',p_sender_phone,
          'incoming_message_time_ms',p_message_time_ms,
          'stored_message_time_ms',v_event.message_time_ms
        )
      );

      RETURN jsonb_build_object(
        'accepted',true,
        'duplicate',true,
        'event_id',v_collision_event.id,
        'status','conflict',
        'reason','same_reference_date_different_signed_notification',
        'credit_verified',false
      );
    END IF;

    RAISE EXCEPTION 'No se pudo guardar el aviso conflictivo PAGOxMOVIL.';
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
    WHERE fingerprint = p_fingerprint
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'No se pudo recuperar el aviso PAGOxMOVIL duplicado.';
    END IF;

    IF v_event.device_id IS DISTINCT FROM p_device_id THEN
      RAISE EXCEPTION 'La huella ya pertenece a otro lector. Se rechazó el evento duplicado.';
    END IF;

    UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;
    RETURN jsonb_build_object(
      'accepted',true,
      'duplicate',true,
      'event_id',v_event.id,
      'status',v_event.status,
      'credit_verified',v_event.credit_verified_at IS NOT NULL
    );
  END IF;

  UPDATE private.ete_cubacel_devices SET last_seen_at = now() WHERE id = p_device_id;

  v_reconcile := private.transfer_cup_reconcile_event(v_event.id);

  INSERT INTO private.transfer_cup_audit(event_id, device_id, action, reason)
  VALUES (v_event.id, p_device_id, 'transfer_notification_received', coalesce(v_reconcile->>'status','pending'));

  RETURN jsonb_build_object(
    'accepted',true,
    'duplicate',false,
    'event_id',v_event.id,
    'status',v_reconcile->>'status',
    'reason',v_reconcile->>'reason',
    'credit_verified',coalesce((v_reconcile->>'credit_verified')::boolean,false)
  );
END;
$function$

-- ---------------------------------------------------------------------------
-- public.validate_wallet_deposit_request()
CREATE OR REPLACE FUNCTION public.validate_wallet_deposit_request()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  v_settings public.wallet_settings%rowtype;
  v_rate numeric(18,4);
  v_units_per_corona numeric(18,4);
BEGIN
  IF auth.uid() IS NULL OR NEW.user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'No autorizado para crear esta recarga.';
  END IF;

  SELECT *
  INTO v_settings
  FROM public.wallet_settings
  WHERE id = 1;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'La configuración de Coronas no está disponible.';
  END IF;

  v_rate := v_settings.cup_per_corona;
  v_units_per_corona := v_settings.mobile_units_per_corona;

  IF v_rate IS NULL OR v_rate <= 0 THEN
    RAISE EXCEPTION 'La tasa CUP por Corona no está configurada.';
  END IF;

  IF v_units_per_corona IS NULL OR v_units_per_corona <= 0 THEN
    RAISE EXCEPTION 'La conversión de saldo móvil no está configurada.';
  END IF;

  IF NEW.amount IS NULL OR NEW.amount <= 0 THEN
    RAISE EXCEPTION 'El importe debe ser mayor que cero.';
  END IF;

  IF NEW.payment_method = 'Transferencia CUP' AND NEW.currency = 'CUP' THEN
    IF NEW.amount <> trunc(NEW.amount) THEN
      RAISE EXCEPTION 'La transferencia CUP debe indicarse en pesos enteros.';
    END IF;
    IF NEW.amount < v_rate THEN
      RAISE EXCEPTION 'La recarga mínima es 1 Corona: % CUP al cambio actual.', ceil(v_rate);
    END IF;

    NEW.exchange_rate := v_rate;
    NEW.credited_amount := floor((NEW.amount / v_rate) * 100) / 100;
    NEW.network := NULL;
    NEW.txid := NULL;
    NEW.recipient_address := NULL;

  ELSIF NEW.payment_method = 'USDT' AND NEW.currency = 'USDT' THEN
    IF NEW.amount < 1 THEN
      RAISE EXCEPTION 'La recarga mínima es 1 USDT, equivalente a 1 Corona.';
    END IF;
    IF lower(coalesce(v_settings.usdt_network, '')) NOT IN ('bnb smart chain (bep20)', 'bep20')
       OR coalesce(v_settings.usdt_address, '') !~* '^0x[a-f0-9]{40}$' THEN
      RAISE EXCEPTION 'La recarga USDT no está configurada correctamente. No envíes fondos.';
    END IF;

    NEW.exchange_rate := 1;
    NEW.credited_amount := floor(NEW.amount * 10000) / 10000;
    NEW.network := 'BNB Smart Chain (BEP20)';
    NEW.recipient_address := v_settings.usdt_address;

  ELSIF NEW.payment_method = 'Saldo móvil' AND NEW.currency = 'MOBILE' THEN
    IF NEW.amount <> trunc(NEW.amount) THEN
      RAISE EXCEPTION 'El saldo móvil debe indicarse en unidades enteras.';
    END IF;
    IF NEW.amount < ceil(v_units_per_corona) THEN
      RAISE EXCEPTION 'La recarga mínima es % unidades de saldo móvil, equivalentes a 1 Corona.', ceil(v_units_per_corona);
    END IF;

    NEW.exchange_rate := v_units_per_corona;
    NEW.credited_amount := floor((NEW.amount / v_units_per_corona) * 100) / 100;
    NEW.network := NULL;
    NEW.txid := NULL;
    NEW.recipient_address := NULL;

  ELSE
    RAISE EXCEPTION 'Método o moneda de recarga no válido.';
  END IF;

  IF coalesce(NEW.credited_amount, 0) < 1 THEN
    RAISE EXCEPTION 'La recarga debe acreditar al menos 1 Corona.';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.payment_methods pm
    WHERE pm.name = NEW.payment_method
      AND pm.active IS TRUE
      AND nullif(trim(pm.instructions), '') IS NOT NULL
  ) THEN
    RAISE EXCEPTION 'Este método de recarga no está habilitado o no tiene instrucciones.';
  END IF;

  NEW.status := 'pending';
  NEW.proof_path := NULL;
  NEW.payment_reference := NULL;
  NEW.sender_phone := NULL;
  NEW.admin_notes := NULL;
  NEW.reviewed_at := NULL;
  NEW.reviewed_by := NULL;
  NEW.created_at := now();

  RETURN NEW;
END;
$function$

-- ---------------------------------------------------------------------------
-- Existing RLS policies on public.wallet_deposits
-- Policy: Wallet deposits admin update
DROP POLICY IF EXISTS "Wallet deposits admin update" ON public.wallet_deposits;
CREATE POLICY "Wallet deposits admin update" ON public.wallet_deposits
FOR UPDATE TO "authenticated"
USING (private.is_admin())
WITH CHECK (private.is_admin())
;

-- Policy: wallet deposits insert own pending
DROP POLICY IF EXISTS "wallet deposits insert own pending" ON public.wallet_deposits;
CREATE POLICY "wallet deposits insert own pending" ON public.wallet_deposits
FOR INSERT TO "authenticated"
WITH CHECK (((( SELECT auth.uid() AS uid) = user_id) AND (status = 'pending'::text) AND (proof_path IS NULL) AND (((currency = 'CUP'::text) AND (payment_method = 'Transferencia CUP'::text)) OR ((currency = 'USDT'::text) AND (payment_method = 'USDT'::text)) OR ((currency = 'MOBILE'::text) AND (payment_method = 'Saldo móvil'::text)))))
;

-- Policy: wallet deposits read own or admin
DROP POLICY IF EXISTS "wallet deposits read own or admin" ON public.wallet_deposits;
CREATE POLICY "wallet deposits read own or admin" ON public.wallet_deposits
FOR SELECT TO "authenticated"
USING (((user_id = ( SELECT auth.uid() AS uid)) OR ( SELECT private.is_admin() AS is_admin)))
;

-- ---------------------------------------------------------------------------
-- Triggers on public.wallet_deposits
-- Trigger: validate_wallet_deposit_before_insert
CREATE TRIGGER validate_wallet_deposit_before_insert BEFORE INSERT ON public.wallet_deposits FOR EACH ROW EXECUTE FUNCTION validate_wallet_deposit_request();

-- Trigger: wallet_deposit_customer_review_lock
CREATE TRIGGER wallet_deposit_customer_review_lock BEFORE UPDATE ON public.wallet_deposits FOR EACH ROW EXECUTE FUNCTION private.guard_customer_wallet_deposit_after_review();
