-- Tienda El Castillo: safe automatic wallet deposit reconciliation.
-- Additive only: historical deposits, transactions, rate snapshots and proofs are preserved.
-- Only signed ETECSA and PAGOxMOVIL/Transfermovil events can auto-credit Coronas.
-- EnZona, MiTransfer, iPhone/Banca Remota and USDT remain manual.


-- ---------------------------------------------------------------------------
-- 1. Additive schema: old rows keep payment_submethod NULL and their snapshots.
-- ---------------------------------------------------------------------------

ALTER TABLE public.wallet_deposits
  ADD COLUMN IF NOT EXISTS payment_submethod text,
  ADD COLUMN IF NOT EXISTS payment_confirmation_source text,
  ADD COLUMN IF NOT EXISTS payment_confirmation_ete_event_id uuid,
  ADD COLUMN IF NOT EXISTS payment_confirmation_transfer_event_id uuid;

ALTER TABLE private.ete_cubacel_events
  ADD COLUMN IF NOT EXISTS matched_deposit_id uuid;

ALTER TABLE private.transfer_cup_events
  ADD COLUMN IF NOT EXISTS candidate_deposit_id uuid;

ALTER TABLE private.ete_cubacel_audit
  ADD COLUMN IF NOT EXISTS deposit_id uuid;

ALTER TABLE private.transfer_cup_audit
  ADD COLUMN IF NOT EXISTS deposit_id uuid;

DO $constraints$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.wallet_deposits'::regclass
      AND conname='wallet_deposits_payment_submethod_check'
  ) THEN
    ALTER TABLE public.wallet_deposits
      ADD CONSTRAINT wallet_deposits_payment_submethod_check
      CHECK (
        (payment_method='Transferencia CUP'
          AND (payment_submethod IS NULL OR payment_submethod IN ('transfermovil','enzona','mitransfer','banca_remota')))
        OR
        (payment_method<>'Transferencia CUP' AND payment_submethod IS NULL)
      );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.wallet_deposits'::regclass
      AND conname='wallet_deposits_payment_confirmation_source_check'
  ) THEN
    ALTER TABLE public.wallet_deposits
      ADD CONSTRAINT wallet_deposits_payment_confirmation_source_check
      CHECK (
        (payment_confirmation_source IS NULL
          AND payment_confirmation_ete_event_id IS NULL
          AND payment_confirmation_transfer_event_id IS NULL)
        OR
        (payment_confirmation_source='admin_manual'
          AND payment_confirmation_ete_event_id IS NULL
          AND payment_confirmation_transfer_event_id IS NULL)
        OR
        (payment_confirmation_source='ete_cubacel'
          AND payment_confirmation_ete_event_id IS NOT NULL
          AND payment_confirmation_transfer_event_id IS NULL)
        OR
        (payment_confirmation_source='transfermovil'
          AND payment_confirmation_ete_event_id IS NULL
          AND payment_confirmation_transfer_event_id IS NOT NULL)
      );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='private.ete_cubacel_events'::regclass
      AND conname='ete_cubacel_events_single_payment_target_check'
  ) THEN
    ALTER TABLE private.ete_cubacel_events
      ADD CONSTRAINT ete_cubacel_events_single_payment_target_check
      CHECK (num_nonnulls(matched_order_id,matched_deposit_id)<=1);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='private.transfer_cup_events'::regclass
      AND conname='transfer_cup_events_single_payment_target_check'
  ) THEN
    ALTER TABLE private.transfer_cup_events
      ADD CONSTRAINT transfer_cup_events_single_payment_target_check
      CHECK (num_nonnulls(candidate_order_id,candidate_deposit_id)<=1);
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='private.ete_cubacel_events'::regclass
      AND conname='ete_cubacel_events_matched_deposit_id_fkey'
  ) THEN
    ALTER TABLE private.ete_cubacel_events
      ADD CONSTRAINT ete_cubacel_events_matched_deposit_id_fkey
      FOREIGN KEY (matched_deposit_id) REFERENCES public.wallet_deposits(id) ON DELETE RESTRICT;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='private.transfer_cup_events'::regclass
      AND conname='transfer_cup_events_candidate_deposit_id_fkey'
  ) THEN
    ALTER TABLE private.transfer_cup_events
      ADD CONSTRAINT transfer_cup_events_candidate_deposit_id_fkey
      FOREIGN KEY (candidate_deposit_id) REFERENCES public.wallet_deposits(id) ON DELETE RESTRICT;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.wallet_deposits'::regclass
      AND conname='wallet_deposits_payment_confirmation_ete_event_fkey'
  ) THEN
    ALTER TABLE public.wallet_deposits
      ADD CONSTRAINT wallet_deposits_payment_confirmation_ete_event_fkey
      FOREIGN KEY (payment_confirmation_ete_event_id) REFERENCES private.ete_cubacel_events(id) ON DELETE RESTRICT;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='public.wallet_deposits'::regclass
      AND conname='wallet_deposits_payment_confirmation_transfer_event_fkey'
  ) THEN
    ALTER TABLE public.wallet_deposits
      ADD CONSTRAINT wallet_deposits_payment_confirmation_transfer_event_fkey
      FOREIGN KEY (payment_confirmation_transfer_event_id) REFERENCES private.transfer_cup_events(id) ON DELETE RESTRICT;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='private.ete_cubacel_audit'::regclass
      AND conname='ete_cubacel_audit_deposit_id_fkey'
  ) THEN
    ALTER TABLE private.ete_cubacel_audit
      ADD CONSTRAINT ete_cubacel_audit_deposit_id_fkey
      FOREIGN KEY (deposit_id) REFERENCES public.wallet_deposits(id) ON DELETE RESTRICT;
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conrelid='private.transfer_cup_audit'::regclass
      AND conname='transfer_cup_audit_deposit_id_fkey'
  ) THEN
    ALTER TABLE private.transfer_cup_audit
      ADD CONSTRAINT transfer_cup_audit_deposit_id_fkey
      FOREIGN KEY (deposit_id) REFERENCES public.wallet_deposits(id) ON DELETE RESTRICT;
  END IF;
END
$constraints$;

CREATE UNIQUE INDEX IF NOT EXISTS ete_cubacel_events_matched_deposit_id_key
  ON private.ete_cubacel_events(matched_deposit_id)
  WHERE matched_deposit_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS transfer_cup_events_candidate_deposit_id_key
  ON private.transfer_cup_events(candidate_deposit_id)
  WHERE candidate_deposit_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS wallet_deposits_payment_confirmation_ete_event_unique
  ON public.wallet_deposits(payment_confirmation_ete_event_id)
  WHERE payment_confirmation_ete_event_id IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS wallet_deposits_payment_confirmation_transfer_event_unique
  ON public.wallet_deposits(payment_confirmation_transfer_event_id)
  WHERE payment_confirmation_transfer_event_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS wallet_deposits_mobile_auto_candidate_idx
  ON public.wallet_deposits(sender_phone,amount,created_at)
  WHERE payment_method='Saldo móvil'
    AND currency='MOBILE'
    AND status IN ('pending','payment_review')
    AND payment_confirmation_source IS NULL;

CREATE INDEX IF NOT EXISTS wallet_deposits_transfer_auto_candidate_idx
  ON public.wallet_deposits(payment_submethod,payment_reference,amount,created_at)
  WHERE payment_method='Transferencia CUP'
    AND currency='CUP'
    AND payment_submethod='transfermovil'
    AND status IN ('pending','payment_review')
    AND payment_confirmation_source IS NULL;

-- The former unique index treated every CUP payment as the same method.
-- Isolate the operation reference by real submethod; NULL remains a legacy lane.
DROP INDEX IF EXISTS public.wallet_deposits_transfer_reference_unique;

CREATE UNIQUE INDEX wallet_deposits_transfer_reference_by_submethod_unique
  ON public.wallet_deposits(
    coalesce(payment_submethod,'legacy'),
    upper(regexp_replace(trim(payment_reference),'[[:space:]]+','','g'))
  )
  WHERE payment_method='Transferencia CUP'
    AND payment_reference IS NOT NULL
    AND trim(payment_reference)<>'';

CREATE INDEX IF NOT EXISTS ete_cubacel_audit_deposit_idx
  ON private.ete_cubacel_audit(deposit_id,created_at DESC)
  WHERE deposit_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS transfer_cup_audit_deposit_idx
  ON private.transfer_cup_audit(deposit_id,created_at DESC)
  WHERE deposit_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 2. Keep the old deposit insert contract, while validating new CUP submethods.
-- ---------------------------------------------------------------------------

DROP POLICY IF EXISTS "wallet deposits insert own pending" ON public.wallet_deposits;

CREATE POLICY "wallet deposits insert own pending"
  ON public.wallet_deposits
  FOR INSERT
  TO authenticated
  WITH CHECK (
    (SELECT auth.uid())=user_id
    AND status='pending'
    AND proof_path IS NULL
    AND (
      (currency='CUP' AND payment_method='Transferencia CUP'
        AND (payment_submethod IS NULL OR payment_submethod IN ('transfermovil','enzona','mitransfer','banca_remota')))
      OR
      (currency='USDT' AND payment_method='USDT' AND payment_submethod IS NULL)
      OR
      (currency='MOBILE' AND payment_method='Saldo móvil' AND payment_submethod IS NULL)
    )
  );

-- ---------------------------------------------------------------------------
-- 3. Patch the existing validation trigger without replacing its rate logic.
-- ---------------------------------------------------------------------------

DO $patch_validator$
DECLARE
  v_def text;
  v_old text;
  v_new text;
  v_anchor text;
BEGIN
  SELECT pg_get_functiondef('public.validate_wallet_deposit_request()'::regprocedure)
  INTO v_def;

  v_anchor := E'  IF auth.uid() IS NULL OR NEW.user_id IS DISTINCT FROM auth.uid() THEN';
  IF position(v_anchor IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró el guard de identidad de validate_wallet_deposit_request().';
  END IF;

  v_new :=
    E'  IF NEW.payment_method=''Transferencia CUP'' THEN\n' ||
    E'    IF NEW.currency IS DISTINCT FROM ''CUP'' OR\n' ||
    E'       (NEW.payment_submethod IS NOT NULL AND NEW.payment_submethod NOT IN (''transfermovil'',''enzona'',''mitransfer'',''banca_remota'')) THEN\n' ||
    E'      RAISE EXCEPTION ''El submétodo de recarga CUP no es válido.'';\n' ||
    E'    END IF;\n' ||
    E'  ELSIF NEW.payment_submethod IS NOT NULL THEN\n' ||
    E'    RAISE EXCEPTION ''Este método no admite un submétodo CUP.'';\n' ||
    E'  END IF;\n' ||
    v_anchor;

  v_def := replace(v_def,v_anchor,v_new);

  v_old := 'WHERE pm.name = NEW.payment_method';
  v_new := $replacement$where pm.name = CASE
      WHEN new.payment_method='Transferencia CUP' AND new.payment_submethod='enzona' THEN 'EnZona'
      WHEN new.payment_method='Transferencia CUP' AND new.payment_submethod='mitransfer' THEN 'Bolsa MiTransfer'
      WHEN new.payment_method='Transferencia CUP' AND new.payment_submethod='banca_remota' THEN 'iPhone'
      ELSE new.payment_method
    END$replacement$;

  IF position(v_old IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró la validación activa del método de pago en validate_wallet_deposit_request().';
  END IF;

  v_def := replace(v_def,v_old,v_new);

  v_old := '  NEW.reviewed_by := NULL;';
  v_new := '  NEW.reviewed_by := NULL;'||E'\n  NEW.payment_confirmation_source := NULL;\n  NEW.payment_confirmation_ete_event_id := NULL;\n  NEW.payment_confirmation_transfer_event_id := NULL;';
  IF position(v_old IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró el reinicio de metadatos de pago en validate_wallet_deposit_request().';
  END IF;
  v_def := replace(v_def,v_old,v_new);

  EXECUTE v_def;
END
$patch_validator$;

-- ---------------------------------------------------------------------------
-- 4. Patch proof intake for each real method; preserve USDT and Storage checks.
-- ---------------------------------------------------------------------------

DO $patch_proof_intake$
DECLARE
  v_def text;
  v_start text;
  v_end text;
  v_pos_start integer;
  v_pos_end integer;
  v_replacement text;
BEGIN
  SELECT pg_get_functiondef(
    'private.submit_wallet_deposit_proofs(uuid,text[],text,text,text,text)'::regprocedure
  ) INTO v_def;

  v_start := '  if v_deposit.payment_method in (''Transferencia CUP'',''Saldo móvil'') then';
  v_end := '  elsif v_deposit.payment_method = ''USDT'' then';
  v_pos_start := position(v_start IN v_def);
  v_pos_end := position(v_end IN v_def);

  IF v_pos_start=0 OR v_pos_end=0 OR v_pos_end<=v_pos_start THEN
    RAISE EXCEPTION 'No se encontró el bloque de validación CUP/móvil de submit_wallet_deposit_proofs().';
  END IF;

  v_replacement := $sql$
  if v_deposit.payment_method in ('Transferencia CUP','Saldo móvil') then
    if v_deposit.payment_method='Transferencia CUP' then
      if coalesce(v_deposit.payment_submethod,'legacy') in ('transfermovil','legacy') then
        if v_reference is null or length(v_reference)<3 or length(v_reference)>100 then
          raise exception 'Escribe el número de transferencia del banco.';
        end if;
        if v_phone is null then
          raise exception 'Escribe el teléfono desde el que hiciste la transferencia.';
        end if;
      elsif v_deposit.payment_submethod in ('enzona','mitransfer') then
        if v_reference is null or length(v_reference)<3 or length(v_reference)>100 then
          raise exception 'Escribe el código o referencia de la operación.';
        end if;
      elsif v_deposit.payment_submethod='banca_remota' then
        if v_reference is not null or v_phone is not null then
          raise exception 'Banca Remota solo requiere la captura de confirmación; no introduzcas una referencia o un teléfono no solicitado.';
        end if;
      else
        raise exception 'El submétodo de transferencia CUP no está habilitado.';
      end if;
    else
      if v_phone is null then
        raise exception 'Escribe el teléfono desde el que enviaste el saldo móvil.';
      end if;
    end if;

    if v_reference is not null and (length(v_reference)<3 or length(v_reference)>100) then
      raise exception 'La referencia debe tener entre 3 y 100 caracteres.';
    end if;

    if v_phone is not null and (
      v_phone !~ '^[+]?[0-9 ().-]{8,20}$'
      or length(regexp_replace(v_phone,'[^0-9]','','g')) not between 8 and 15
    ) then
      raise exception 'El teléfono remitente no tiene un formato válido.';
    end if;

    if v_reference is not null then
      v_reference_scope := case
        when v_deposit.payment_method='Transferencia CUP'
          then 'CUP:' || coalesce(v_deposit.payment_submethod,'legacy')
        else 'MOBILE'
      end;

      perform pg_advisory_xact_lock(
        hashtextextended('castle-payment-reference:' || v_reference_scope || ':' || v_reference,0)
      );

      if v_deposit.payment_reference is not null
         and upper(regexp_replace(v_deposit.payment_reference,'[[:space:]]+','','g'))<>v_reference then
        raise exception 'La referencia ya quedó registrada en esta solicitud.';
      end if;

      if exists (
        select 1
        from public.wallet_deposits d
        where d.id<>p_deposit_id
          and d.payment_method=v_deposit.payment_method
          and d.payment_submethod IS NOT DISTINCT FROM v_deposit.payment_submethod
          and upper(regexp_replace(coalesce(d.payment_reference,''),'[[:space:]]+','','g'))=v_reference
      ) then
        raise exception 'Esa referencia ya fue utilizada en otra solicitud de recarga del mismo método.';
      end if;

      if exists (
        select 1
        from public.orders o
        where o.payment_method=v_deposit.payment_method
          and CASE
            WHEN coalesce(v_deposit.payment_submethod,'legacy') IN ('transfermovil','legacy')
              THEN coalesce(o.payment_submethod,'transfermovil')='transfermovil'
            ELSE o.payment_submethod IS NOT DISTINCT FROM v_deposit.payment_submethod
          END
          and upper(regexp_replace(coalesce(o.payment_reference,''),'[[:space:]]+','','g'))=v_reference
          and o.status in ('payment_review','processing','completed','rejected')
      ) then
        raise exception 'Esa referencia ya fue utilizada en un pedido directo del mismo método.';
      end if;
    end if;

  $sql$ || E'\n  ' || v_end;

  v_def := substring(v_def from 1 for v_pos_start-1)
    || v_replacement
    || substring(v_def from v_pos_end+length(v_end));

  -- A wallet's mobile receiver phone is mandatory; for CUP only
  -- Transfermóvil and the legacy NULL lane retain a payer phone.
  v_def := replace(
    v_def,
    'sender_phone = case when v_deposit.payment_method in (''Transferencia CUP'',''Saldo móvil'') then v_phone else null end',
    'sender_phone = case when v_deposit.payment_method=''Saldo móvil'' or (v_deposit.payment_method=''Transferencia CUP'' and coalesce(v_deposit.payment_submethod,''legacy'') in (''transfermovil'',''legacy'')) then v_phone else null end'
  );

  IF position('coalesce(v_deposit.payment_submethod,''legacy'')' IN v_def)=0 THEN
    RAISE EXCEPTION 'No se pudo instalar la validación de submétodos en submit_wallet_deposit_proofs().';
  END IF;

  EXECUTE v_def;
END
$patch_proof_intake$;

-- ---------------------------------------------------------------------------
-- 5. Keep failed-upload locking safe for submethods that do not request phone.
-- ---------------------------------------------------------------------------

DO $patch_failed_upload$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.lock_wallet_deposit_after_failed_submission(uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;

  v_old := 'WHEN v_deposit.payment_method IN (''Transferencia CUP'',''Saldo móvil'') THEN v_phone';
  v_new := 'WHEN v_deposit.payment_method=''Saldo móvil'' OR (v_deposit.payment_method=''Transferencia CUP'' AND coalesce(v_deposit.payment_submethod,''legacy'') IN (''transfermovil'',''legacy'')) THEN v_phone';

  IF position(v_old IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró el almacenamiento del teléfono en lock_wallet_deposit_after_failed_submission().';
  END IF;

  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;
END
$patch_failed_upload$;

-- ---------------------------------------------------------------------------
-- 6. Preserve manual review, welcome bonus and referral behavior.
-- ---------------------------------------------------------------------------

DO $patch_manual_review$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'public.admin_review_wallet_deposit(uuid,boolean,text)'::regprocedure
  ) INTO v_def;

  v_old := $old$      IF v_deposit.payment_method = 'Transferencia CUP'
         AND (v_deposit.payment_reference IS NULL OR v_deposit.sender_phone IS NULL) THEN
        RAISE EXCEPTION 'Faltan los datos de verificación de la transferencia CUP.';
      END IF;

      IF v_deposit.payment_method = 'Saldo móvil'
         AND v_deposit.sender_phone IS NULL THEN
        RAISE EXCEPTION 'Falta el teléfono de origen del saldo móvil.';
      END IF;$old$;

  v_new := $new$      IF v_deposit.payment_method='Transferencia CUP' THEN
        IF coalesce(v_deposit.payment_submethod,'legacy') IN ('transfermovil','legacy')
           AND (v_deposit.payment_reference IS NULL OR v_deposit.sender_phone IS NULL) THEN
          RAISE EXCEPTION 'Faltan la referencia y el teléfono de Transfermóvil.';
        ELSIF v_deposit.payment_submethod IN ('enzona','mitransfer')
           AND v_deposit.payment_reference IS NULL THEN
          RAISE EXCEPTION 'Falta la referencia de la operación CUP.';
        ELSIF v_deposit.payment_submethod='banca_remota'
           AND (v_deposit.payment_reference IS NOT NULL OR v_deposit.sender_phone IS NOT NULL) THEN
          RAISE EXCEPTION 'Banca Remota no debe contener referencia ni teléfono remitente.';
        END IF;
      END IF;

      IF v_deposit.payment_method='Saldo móvil' AND v_deposit.sender_phone IS NULL THEN
        RAISE EXCEPTION 'Falta el teléfono de origen del saldo móvil.';
      END IF;$new$;

  IF position(v_old IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró el bloque de validación manual de admin_review_wallet_deposit().';
  END IF;

  v_def := replace(v_def,v_old,v_new);

  v_old := $old$    UPDATE public.wallet_deposits
    SET status = 'approved',
        welcome_bonus_amount = v_welcome_bonus,$old$;

  v_new := $new$    UPDATE public.wallet_deposits
    SET status = 'approved',
        payment_confirmation_source='admin_manual',
        payment_confirmation_ete_event_id=NULL,
        payment_confirmation_transfer_event_id=NULL,
        welcome_bonus_amount = v_welcome_bonus,$new$;

  IF position(v_old IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró la actualización de aprobación en admin_review_wallet_deposit().';
  END IF;

  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;
END
$patch_manual_review$;

-- ---------------------------------------------------------------------------
-- 6b. Preserve the customer lock while allowing the trusted deposit RPC/trigger
--     chain to complete a server-confirmed automatic credit in the same request.
-- ---------------------------------------------------------------------------

DO $patch_customer_lock$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  SELECT pg_get_functiondef(
    'private.guard_customer_wallet_deposit_after_review()'::regprocedure
  ) INTO v_def;

  v_old := E'OLD.status = ''payment_review''\n     AND (SELECT auth.uid()) = OLD.user_id';
  v_new := E'OLD.status = ''payment_review''\n     AND (SELECT auth.uid()) = OLD.user_id\n     AND current_user IN (''anon'',''authenticated'')';

  IF position(v_old IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró la protección de edición del cliente en guard_customer_wallet_deposit_after_review().';
  END IF;

  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;
END
$patch_customer_lock$;

-- ---------------------------------------------------------------------------
-- 7. Single privileged, transactional wallet-credit function.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.credit_wallet_deposit_from_signed_event(
  p_deposit_id uuid,
  p_source text,
  p_event_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_deposit public.wallet_deposits%rowtype;
  v_ete private.ete_cubacel_events%rowtype;
  v_transfer private.transfer_cup_events%rowtype;
  v_payment_at timestamptz;
  v_receiver jsonb;
  v_bonus numeric(14,4):=0;
  v_has_previous boolean:=false;
  v_now timestamptz:=now();
BEGIN
  IF p_source NOT IN ('ete_cubacel','transfermovil') OR p_deposit_id IS NULL OR p_event_id IS NULL THEN
    RAISE EXCEPTION 'La confirmación automática de la recarga no es válida.';
  END IF;

  SELECT * INTO v_deposit
  FROM public.wallet_deposits
  WHERE id=p_deposit_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se encontró la recarga de Coronas.';
  END IF;

  IF v_deposit.status<>'payment_review'
     OR coalesce(v_deposit.credited_amount,0)<1
     OR v_deposit.payment_confirmation_source IS NOT NULL
     OR v_deposit.payment_confirmation_ete_event_id IS NOT NULL
     OR v_deposit.payment_confirmation_transfer_event_id IS NOT NULL
     OR EXISTS (SELECT 1 FROM public.wallet_transactions wt WHERE wt.deposit_id=p_deposit_id) THEN
    RETURN jsonb_build_object('status','pending','reason','wallet_deposit_not_eligible');
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.wallet_deposit_proofs p
    JOIN storage.objects so
      ON so.bucket_id='payment-proofs'
     AND so.name=p.proof_path
    WHERE p.deposit_id=p_deposit_id
      AND p.user_id=v_deposit.user_id
  ) THEN
    RETURN jsonb_build_object('status','pending','reason','wallet_deposit_proof_not_stored');
  END IF;

  IF p_source='ete_cubacel' THEN
    SELECT * INTO v_ete
    FROM private.ete_cubacel_events
    WHERE id=p_event_id
    FOR UPDATE;

    IF NOT FOUND OR v_ete.status<>'pending'
       OR v_ete.matched_order_id IS NOT NULL
       OR v_ete.matched_deposit_id IS NOT NULL
       OR NOT EXISTS (
         SELECT 1 FROM private.ete_cubacel_devices d
         WHERE d.id=v_ete.device_id AND d.status='active'
       ) THEN
      RAISE EXCEPTION 'El evento ETECSA ya fue consumido o el lector no está autorizado.';
    END IF;

    v_payment_at:=private.ete_cubacel_arrival_match_at(
      v_ete.message_time_ms,v_ete.message_time_source,v_ete.posted_at
    );

    IF v_deposit.payment_method IS DISTINCT FROM 'Saldo móvil'
       OR v_deposit.currency IS DISTINCT FROM 'MOBILE'
       OR v_deposit.payment_submethod IS NOT NULL
       OR round(v_deposit.amount,2) IS DISTINCT FROM v_ete.amount
       OR (
         CASE
           WHEN length(regexp_replace(coalesce(v_deposit.sender_phone,''),'[^0-9]','','g'))=10
             AND left(regexp_replace(coalesce(v_deposit.sender_phone,''),'[^0-9]','','g'),2)='53'
           THEN substring(regexp_replace(coalesce(v_deposit.sender_phone,''),'[^0-9]','','g') FROM 3)
           ELSE regexp_replace(coalesce(v_deposit.sender_phone,''),'[^0-9]','','g')
         END
       ) IS DISTINCT FROM v_ete.sender_phone
       OR v_payment_at IS NULL
       OR v_deposit.created_at NOT BETWEEN v_payment_at-interval '60 minutes'
                                         AND v_payment_at+interval '60 minutes' THEN
      RAISE EXCEPTION 'El SMS ETECSA no coincide con la recarga de Coronas.';
    END IF;

  ELSE
    SELECT * INTO v_transfer
    FROM private.transfer_cup_events
    WHERE id=p_event_id
    FOR UPDATE;

    IF NOT FOUND OR v_transfer.status<>'pending'
       OR v_transfer.candidate_order_id IS NOT NULL
       OR v_transfer.candidate_deposit_id IS NOT NULL
       OR NOT EXISTS (
         SELECT 1 FROM private.ete_cubacel_devices d
         WHERE d.id=v_transfer.device_id AND d.status='active'
       ) THEN
      RAISE EXCEPTION 'El evento Transfermóvil ya fue consumido o el lector no está autorizado.';
    END IF;

    v_receiver:=private.transfer_cup_current_receiver_account();

    IF v_receiver IS NULL
       OR v_transfer.recipient_account_hash IS DISTINCT FROM v_receiver->>'account_hash'
       OR v_transfer.recipient_account_last4 IS DISTINCT FROM v_receiver->>'last_four'
       OR v_receiver->>'bank_code' IS DISTINCT FROM 'BANDEC'
       OR NOT EXISTS (
         SELECT 1 FROM private.transfer_cup_recipient_accounts a
         WHERE a.account_hash=v_transfer.recipient_account_hash
           AND a.bank_code='BANDEC'
           AND a.status='active'
       ) THEN
      RAISE EXCEPTION 'La cuenta BANDEC del aviso no está autorizada actualmente.';
    END IF;

    IF v_deposit.payment_method IS DISTINCT FROM 'Transferencia CUP'
       OR v_deposit.currency IS DISTINCT FROM 'CUP'
       OR v_deposit.payment_submethod IS DISTINCT FROM 'transfermovil'
       OR round(v_deposit.amount,2) IS DISTINCT FROM v_transfer.amount
       OR upper(regexp_replace(btrim(coalesce(v_deposit.payment_reference,'')),'[[:space:]]+','','g'))
          IS DISTINCT FROM v_transfer.transaction_reference
       OR v_transfer.sender_phone IS NULL
       OR (
         CASE
           WHEN length(regexp_replace(coalesce(v_deposit.sender_phone,''),'[^0-9]','','g'))=10
             AND left(regexp_replace(coalesce(v_deposit.sender_phone,''),'[^0-9]','','g'),2)='53'
           THEN substring(regexp_replace(coalesce(v_deposit.sender_phone,''),'[^0-9]','','g') FROM 3)
           ELSE regexp_replace(coalesce(v_deposit.sender_phone,''),'[^0-9]','','g')
         END
       ) IS DISTINCT FROM v_transfer.sender_phone
       OR NOT private.transfer_cup_order_date_matches(v_deposit.created_at,v_transfer.operation_date) THEN
      RAISE EXCEPTION 'El aviso PAGOxMOVIL no coincide con la recarga de Coronas.';
    END IF;
  END IF;

  -- Same per-user lock as the existing manual approval RPC: the 3% welcome
  -- bonus can be consumed once across automatic and manual deposits.
  PERFORM pg_advisory_xact_lock(
    hashtextextended('castle-wallet-first-deposit:'||v_deposit.user_id::text,0)
  );

  SELECT EXISTS (
    SELECT 1
    FROM public.wallet_transactions wt
    WHERE wt.user_id=v_deposit.user_id
      AND wt.currency='USD'
      AND (
        wt.kind='deposit'
        OR (
          wt.kind='adjustment'
          AND wt.description LIKE 'Bono de bienvenida del 3 % por primera recarga:%'
        )
      )
  ) INTO v_has_previous;

  IF NOT v_has_previous THEN
    v_bonus:=round(v_deposit.credited_amount*0.03,4);
  END IF;

  INSERT INTO public.wallet_transactions(
    user_id,deposit_id,kind,amount,currency,description
  )
  VALUES (
    v_deposit.user_id,
    p_deposit_id,
    'deposit',
    v_deposit.credited_amount+v_bonus,
    'USD',
    CASE
      WHEN p_source='ete_cubacel' AND v_bonus>0
        THEN 'Primera recarga de saldo móvil aprobada automáticamente + bono del 3 %'
      WHEN p_source='ete_cubacel'
        THEN 'Recarga de saldo móvil aprobada automáticamente'
      WHEN v_bonus>0
        THEN 'Primera recarga Transfermóvil aprobada automáticamente + bono del 3 %'
      ELSE 'Recarga Transfermóvil aprobada automáticamente'
    END
  );

  UPDATE public.wallet_deposits
  SET status='approved',
      payment_confirmation_source=p_source,
      payment_confirmation_ete_event_id=CASE WHEN p_source='ete_cubacel' THEN p_event_id ELSE NULL END,
      payment_confirmation_transfer_event_id=CASE WHEN p_source='transfermovil' THEN p_event_id ELSE NULL END,
      welcome_bonus_amount=v_bonus,
      reviewed_at=v_now,
      reviewed_by=NULL,
      admin_notes=CASE
        WHEN coalesce(btrim(admin_notes),'')=''
          THEN 'Acreditación automática tras coincidencia única de evento firmado y comprobante almacenado.'
        ELSE admin_notes
      END
  WHERE id=p_deposit_id
    AND status='payment_review'
    AND payment_confirmation_source IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'La recarga cambió durante la acreditación automática; se revirtió toda la transacción.';
  END IF;

  IF p_source='ete_cubacel' THEN
    UPDATE private.ete_cubacel_events
    SET status='matched',
        matched_deposit_id=p_deposit_id,
        matched_at=v_now,
        match_reason='unique_exact_wallet_deposit_match'
    WHERE id=p_event_id AND status='pending'
      AND matched_order_id IS NULL AND matched_deposit_id IS NULL;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'El evento ETECSA ya fue reservado por otra operación.';
    END IF;

    INSERT INTO private.ete_cubacel_audit(
      event_id,deposit_id,device_id,action,reason,details
    )
    VALUES (
      p_event_id,p_deposit_id,v_ete.device_id,'wallet_deposit_auto_credited',
      'unique_exact_wallet_deposit_match',
      jsonb_build_object('amount',v_ete.amount,'source','ete_cubacel','welcome_bonus',v_bonus)
    );
  ELSE
    UPDATE private.transfer_cup_events
    SET status='matched',
        candidate_deposit_id=p_deposit_id,
        matched_at=v_now,
        credit_verified_at=coalesce(credit_verified_at,v_now),
        bank_credit_event_ref=v_transfer.transaction_reference,
        match_reason='bandec_exact_wallet_deposit_match'
    WHERE id=p_event_id AND status='pending'
      AND candidate_order_id IS NULL AND candidate_deposit_id IS NULL;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'El evento PAGOxMOVIL ya fue reservado por otra operación.';
    END IF;

    INSERT INTO private.transfer_cup_audit(
      event_id,deposit_id,device_id,action,reason,details
    )
    VALUES (
      p_event_id,p_deposit_id,v_transfer.device_id,'wallet_deposit_auto_credited',
      'bandec_exact_wallet_deposit_match',
      jsonb_build_object(
        'amount',v_transfer.amount,
        'reference_suffix',right(v_transfer.transaction_reference,4),
        'recipient_last4',v_transfer.recipient_account_last4,
        'welcome_bonus',v_bonus
      )
    );
  END IF;

  RETURN jsonb_build_object(
    'status','matched',
    'deposit_id',p_deposit_id,
    'credit_verified',true,
    'credited_amount',v_deposit.credited_amount,
    'welcome_bonus_amount',v_bonus
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.credit_wallet_deposit_from_signed_event(uuid,text,uuid)
  FROM PUBLIC,anon,authenticated,service_role;

-- ---------------------------------------------------------------------------
-- 8. Global candidate selection: orders + wallet deposits share one event.
--    Any cross-destination ambiguity is fail-closed.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_wallet_deposit(
  p_event_id uuid,
  p_order_candidate_count integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event private.ete_cubacel_events%rowtype;
  v_payment_at timestamptz;
  v_deposit_id uuid;
  v_deposit_count integer:=0;
  v_deposit public.wallet_deposits%rowtype;
  v_result jsonb;
BEGIN
  SELECT * INTO v_event
  FROM private.ete_cubacel_events
  WHERE id=p_event_id;

  IF NOT FOUND OR v_event.status<>'pending' OR p_order_candidate_count<0 THEN
    RETURN NULL;
  END IF;

  v_payment_at:=private.ete_cubacel_arrival_match_at(
    v_event.message_time_ms,v_event.message_time_source,v_event.posted_at
  );
  IF v_payment_at IS NULL THEN
    RETURN NULL;
  END IF;

  -- An older unresolved wallet deposit with the same sender/amount can be a
  -- delayed SMS. Keep this event pending for manual resolution instead of
  -- assigning it to a newer deposit inside the ordinary matching window.
  IF EXISTS (
    SELECT 1
    FROM public.wallet_deposits older
    WHERE older.payment_method='Saldo móvil'
      AND older.currency='MOBILE'
      AND older.status IN ('pending','payment_review')
      AND older.payment_confirmation_source IS NULL
      AND older.payment_confirmation_ete_event_id IS NULL
      AND older.payment_confirmation_transfer_event_id IS NULL
      AND round(older.amount,2)=v_event.amount
      AND (
        CASE
          WHEN length(regexp_replace(coalesce(older.sender_phone,''),'[^0-9]','','g'))=10
            AND left(regexp_replace(coalesce(older.sender_phone,''),'[^0-9]','','g'),2)='53'
          THEN substring(regexp_replace(coalesce(older.sender_phone,''),'[^0-9]','','g') FROM 3)
          ELSE regexp_replace(coalesce(older.sender_phone,''),'[^0-9]','','g')
        END
      )=v_event.sender_phone
      AND older.created_at>=v_payment_at-interval '48 hours'
      AND older.created_at<v_payment_at-interval '60 minutes'
      AND NOT EXISTS (
        SELECT 1 FROM public.wallet_transactions wt WHERE wt.deposit_id=older.id
      )
  ) THEN
    UPDATE private.ete_cubacel_events
    SET last_attempt_at=now(),
        match_reason='older_unresolved_wallet_deposit_same_sender_and_amount'
    WHERE id=p_event_id AND status='pending';

    INSERT INTO private.ete_cubacel_audit(
      event_id,device_id,action,reason,details
    )
    VALUES (
      p_event_id,v_event.device_id,'event_manual_review',
      'older_unresolved_wallet_deposit_same_sender_and_amount',
      jsonb_build_object('message_arrival_at',v_payment_at,'lookback_hours',48)
    );

    RETURN jsonb_build_object(
      'status','pending',
      'reason','manual_review_possible_delayed_wallet_deposit',
      'credit_verified',false
    );
  END IF;

  SELECT count(*)::integer,
         (array_agg(d.id ORDER BY d.created_at,d.id))[1]
  INTO v_deposit_count,v_deposit_id
  FROM public.wallet_deposits d
  WHERE d.payment_method='Saldo móvil'
    AND d.currency='MOBILE'
    AND d.payment_submethod IS NULL
    AND d.status IN ('pending','payment_review')
    AND d.payment_confirmation_source IS NULL
    AND d.payment_confirmation_ete_event_id IS NULL
    AND d.payment_confirmation_transfer_event_id IS NULL
    AND round(d.amount,2)=v_event.amount
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(d.sender_phone,''),'[^0-9]','','g'))=10
          AND left(regexp_replace(coalesce(d.sender_phone,''),'[^0-9]','','g'),2)='53'
        THEN substring(regexp_replace(coalesce(d.sender_phone,''),'[^0-9]','','g') FROM 3)
        ELSE regexp_replace(coalesce(d.sender_phone,''),'[^0-9]','','g')
      END
    )=v_event.sender_phone
    AND d.created_at BETWEEN v_payment_at-interval '60 minutes'
                         AND v_payment_at+interval '60 minutes'
    AND NOT EXISTS (
      SELECT 1 FROM public.wallet_transactions wt WHERE wt.deposit_id=d.id
    );

  IF v_deposit_count=0 THEN
    RETURN NULL;
  END IF;

  UPDATE private.ete_cubacel_events
  SET last_attempt_at=now()
  WHERE id=p_event_id AND status='pending';

  IF p_order_candidate_count+v_deposit_count>1 THEN
    UPDATE private.ete_cubacel_events
    SET status='ambiguous',
        match_reason='global_order_and_wallet_deposit_candidates_ambiguous'
    WHERE id=p_event_id AND status='pending';

    INSERT INTO private.ete_cubacel_audit(
      event_id,device_id,action,reason,details
    )
    VALUES (
      p_event_id,v_event.device_id,'event_manual_review',
      'global_order_and_wallet_deposit_candidates_ambiguous',
      jsonb_build_object(
        'order_candidate_count',p_order_candidate_count,
        'wallet_deposit_candidate_count',v_deposit_count,
        'amount',v_event.amount,
        'sender_last4',right(v_event.sender_phone,4)
      )
    );

    RETURN jsonb_build_object(
      'status','ambiguous',
      'reason','global_order_and_wallet_deposit_candidates_ambiguous',
      'credit_verified',false
    );
  END IF;

  IF p_order_candidate_count<>0 OR v_deposit_count<>1 THEN
    RETURN NULL;
  END IF;

  SELECT * INTO v_deposit
  FROM public.wallet_deposits
  WHERE id=v_deposit_id
  FOR UPDATE;

  IF NOT FOUND OR v_deposit.status<>'payment_review'
     OR NOT EXISTS (
       SELECT 1 FROM public.wallet_deposit_proofs p
       JOIN storage.objects so ON so.bucket_id='payment-proofs' AND so.name=p.proof_path
       WHERE p.deposit_id=v_deposit_id AND p.user_id=v_deposit.user_id
     ) THEN
    UPDATE private.ete_cubacel_events
    SET match_reason='wallet_deposit_waiting_for_stored_proof'
    WHERE id=p_event_id AND status='pending';

    RETURN jsonb_build_object(
      'status','pending',
      'reason','wallet_deposit_waiting_for_stored_proof',
      'credit_verified',false
    );
  END IF;

  v_result:=private.credit_wallet_deposit_from_signed_event(v_deposit_id,'ete_cubacel',p_event_id);
  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION private.ete_cubacel_reconcile_wallet_deposit(uuid,integer)
  FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_wallet_deposit(
  p_event_id uuid,
  p_order_candidate_count integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event private.transfer_cup_events%rowtype;
  v_deposit_id uuid;
  v_deposit_count integer:=0;
  v_deposit public.wallet_deposits%rowtype;
  v_result jsonb;
BEGIN
  SELECT * INTO v_event
  FROM private.transfer_cup_events
  WHERE id=p_event_id;

  IF NOT FOUND OR v_event.status<>'pending' OR p_order_candidate_count<0 THEN
    RETURN NULL;
  END IF;

  -- This helper is reached only after the existing Transfermóvil reconciler
  -- verified the active BANDEC receiver and the payer phone.
  IF v_event.sender_phone IS NULL THEN
    RETURN NULL;
  END IF;

  SELECT count(*)::integer,
         (array_agg(d.id ORDER BY d.created_at,d.id))[1]
  INTO v_deposit_count,v_deposit_id
  FROM public.wallet_deposits d
  WHERE d.payment_method='Transferencia CUP'
    AND d.currency='CUP'
    AND d.payment_submethod='transfermovil'
    AND d.status IN ('pending','payment_review')
    AND d.payment_confirmation_source IS NULL
    AND d.payment_confirmation_ete_event_id IS NULL
    AND d.payment_confirmation_transfer_event_id IS NULL
    AND round(d.amount,2)=v_event.amount
    AND upper(regexp_replace(btrim(coalesce(d.payment_reference,'')),'[[:space:]]+','','g'))
        =v_event.transaction_reference
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(d.sender_phone,''),'[^0-9]','','g'))=10
          AND left(regexp_replace(coalesce(d.sender_phone,''),'[^0-9]','','g'),2)='53'
        THEN substring(regexp_replace(coalesce(d.sender_phone,''),'[^0-9]','','g') FROM 3)
        ELSE regexp_replace(coalesce(d.sender_phone,''),'[^0-9]','','g')
      END
    )=v_event.sender_phone
    AND private.transfer_cup_order_date_matches(d.created_at,v_event.operation_date)
    AND NOT EXISTS (
      SELECT 1 FROM public.wallet_transactions wt WHERE wt.deposit_id=d.id
    );

  IF v_deposit_count=0 THEN
    RETURN NULL;
  END IF;

  UPDATE private.transfer_cup_events
  SET last_attempt_at=now()
  WHERE id=p_event_id AND status='pending';

  IF p_order_candidate_count+v_deposit_count>1 THEN
    UPDATE private.transfer_cup_events
    SET status='ambiguous',
        match_reason='global_order_and_wallet_deposit_candidates_ambiguous'
    WHERE id=p_event_id AND status='pending';

    INSERT INTO private.transfer_cup_audit(
      event_id,device_id,action,reason,details
    )
    VALUES (
      p_event_id,v_event.device_id,'event_manual_review',
      'global_order_and_wallet_deposit_candidates_ambiguous',
      jsonb_build_object(
        'order_candidate_count',p_order_candidate_count,
        'wallet_deposit_candidate_count',v_deposit_count,
        'amount',v_event.amount,
        'reference_suffix',right(v_event.transaction_reference,4),
        'sender_last4',right(v_event.sender_phone,4),
        'recipient_last4',v_event.recipient_account_last4
      )
    );

    RETURN jsonb_build_object(
      'status','ambiguous',
      'reason','global_order_and_wallet_deposit_candidates_ambiguous',
      'credit_verified',false
    );
  END IF;

  IF p_order_candidate_count<>0 OR v_deposit_count<>1 THEN
    RETURN NULL;
  END IF;

  SELECT * INTO v_deposit
  FROM public.wallet_deposits
  WHERE id=v_deposit_id
  FOR UPDATE;

  IF NOT FOUND OR v_deposit.status<>'payment_review'
     OR NOT EXISTS (
       SELECT 1 FROM public.wallet_deposit_proofs p
       JOIN storage.objects so ON so.bucket_id='payment-proofs' AND so.name=p.proof_path
       WHERE p.deposit_id=v_deposit_id AND p.user_id=v_deposit.user_id
     ) THEN
    UPDATE private.transfer_cup_events
    SET match_reason='wallet_deposit_waiting_for_stored_proof'
    WHERE id=p_event_id AND status='pending';

    RETURN jsonb_build_object(
      'status','pending',
      'reason','wallet_deposit_waiting_for_stored_proof',
      'credit_verified',false
    );
  END IF;

  v_result:=private.credit_wallet_deposit_from_signed_event(v_deposit_id,'transfermovil',p_event_id);
  RETURN v_result;
END;
$function$;

REVOKE ALL ON FUNCTION private.transfer_cup_reconcile_wallet_deposit(uuid,integer)
  FROM PUBLIC,anon,authenticated,service_role;

-- ---------------------------------------------------------------------------
-- 9. Insert the global wallet candidate check into the current event routines.
--    If there is no wallet candidate, the existing order-only behavior is kept.
-- ---------------------------------------------------------------------------

DO $patch_ete_reconcile$
DECLARE
  v_def text;
  v_anchor text;
  v_insert text;
BEGIN
  SELECT pg_get_functiondef('private.ete_cubacel_reconcile_event(uuid)'::regprocedure)
  INTO v_def;

  v_anchor := E'  UPDATE private.ete_cubacel_events\n  SET last_attempt_at = now(), match_reason = NULL\n  WHERE id = p_event_id;';
  IF position(v_anchor IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró el punto de conciliación de pedidos en ete_cubacel_reconcile_event().';
  END IF;

  IF position('v_wallet_result jsonb' IN v_def)=0 THEN
    v_def:=replace(
      v_def,
      '  v_duplicate record;',
      '  v_duplicate record;'||E'\n  v_wallet_result jsonb;'
    );
  END IF;

  v_insert :=
    E'  v_wallet_result := private.ete_cubacel_reconcile_wallet_deposit(p_event_id,v_count);\n' ||
    E'  IF v_wallet_result IS NOT NULL THEN\n' ||
    E'    RETURN v_wallet_result;\n' ||
    E'  END IF;\n\n' ||
    v_anchor;

  v_def:=replace(v_def,v_anchor,v_insert);

  v_def:=replace(
    v_def,
    'RETURN jsonb_build_object(''status'', v_event.status, ''order_id'', v_event.matched_order_id);',
    'RETURN jsonb_build_object(''status'',v_event.status,''order_id'',v_event.matched_order_id,''deposit_id'',v_event.matched_deposit_id);'
  );

  IF position('private.ete_cubacel_reconcile_wallet_deposit(p_event_id,v_count)' IN v_def)=0
     OR position('deposit_id'',v_event.matched_deposit_id' IN v_def)=0 THEN
    RAISE EXCEPTION 'No se pudo integrar la conciliación ETECSA de Coronas de forma segura.';
  END IF;

  EXECUTE v_def;
END
$patch_ete_reconcile$;

DO $patch_transfer_reconcile$
DECLARE
  v_def text;
  v_anchor text;
  v_insert text;
BEGIN
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_event(uuid)'::regprocedure)
  INTO v_def;

  -- If no exact order exists, first preserve the deployed payer-phone mismatch
  -- detector. A same-reference/amount order with a different payer blocks wallet auto-credit.
  v_anchor := E'    UPDATE private.transfer_cup_events\n    SET match_reason = ''no_exact_order_yet''\n    WHERE id = p_event_id AND status = ''pending'';';

  IF position(v_anchor IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró el punto posterior a la detección de remitente distinto en transfer_cup_reconcile_event().';
  END IF;

  IF position('v_wallet_result jsonb' IN v_def)=0 THEN
    v_def:=replace(
      v_def,
      '  v_duplicate record;',
      '  v_duplicate record;'||E'\n  v_wallet_result jsonb;'
    );
  END IF;

  v_insert :=
    E'    v_wallet_result := private.transfer_cup_reconcile_wallet_deposit(p_event_id,0);\n' ||
    E'    IF v_wallet_result IS NOT NULL THEN\n' ||
    E'      RETURN v_wallet_result;\n' ||
    E'    END IF;\n\n' ||
    v_anchor;
  v_def:=replace(v_def,v_anchor,v_insert);

  v_anchor := E'  IF v_count > 1 THEN';
  IF position(v_anchor IN v_def)=0 THEN
    RAISE EXCEPTION 'No se encontró la selección de pedidos múltiples en transfer_cup_reconcile_event().';
  END IF;
  v_insert :=
    E'  IF v_count > 0 THEN\n' ||
    E'    v_wallet_result := private.transfer_cup_reconcile_wallet_deposit(p_event_id,v_count);\n' ||
    E'    IF v_wallet_result IS NOT NULL THEN\n' ||
    E'      RETURN v_wallet_result;\n' ||
    E'    END IF;\n' ||
    E'  END IF;\n\n' ||
    v_anchor;
  v_def:=replace(v_def,v_anchor,v_insert);
  v_def:=replace(
    v_def,
    '''order_id'', v_event.candidate_order_id,',
    '''order_id'', v_event.candidate_order_id,' || E'\n      ''deposit_id'',v_event.candidate_deposit_id,'
  );

  IF position('private.transfer_cup_reconcile_wallet_deposit(p_event_id,v_count)' IN v_def)=0
     OR position('deposit_id'',v_event.candidate_deposit_id' IN v_def)=0 THEN
    RAISE EXCEPTION 'No se pudo integrar la conciliación Transfermóvil de Coronas.';
  END IF;

  EXECUTE v_def;
END
$patch_transfer_reconcile$;

-- ---------------------------------------------------------------------------
-- 10. Reconcile an event that arrives before the customer submits the proof.
--     The trigger runs only after the deposit enters payment_review.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION private.wallet_deposit_reconcile_signed_events_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event_id uuid;
BEGIN
  IF NEW.status IS DISTINCT FROM 'payment_review' THEN
    RETURN NEW;
  END IF;

  IF NEW.payment_method='Saldo móvil' AND NEW.currency='MOBILE' THEN
    FOR v_event_id IN
      SELECT e.id
      FROM private.ete_cubacel_events e
      WHERE e.status='pending'
        AND round(e.amount,2)=round(NEW.amount,2)
        AND e.sender_phone=(
          CASE
            WHEN length(regexp_replace(coalesce(NEW.sender_phone,''),'[^0-9]','','g'))=10
              AND left(regexp_replace(coalesce(NEW.sender_phone,''),'[^0-9]','','g'),2)='53'
            THEN substring(regexp_replace(coalesce(NEW.sender_phone,''),'[^0-9]','','g') FROM 3)
            ELSE regexp_replace(coalesce(NEW.sender_phone,''),'[^0-9]','','g')
          END
        )
        AND private.ete_cubacel_arrival_match_at(
          e.message_time_ms,e.message_time_source,e.posted_at
        ) BETWEEN NEW.created_at-interval '60 minutes'
              AND NEW.created_at+interval '60 minutes'
      ORDER BY e.posted_at,e.received_at
      LIMIT 10
      FOR UPDATE SKIP LOCKED
    LOOP
      PERFORM private.ete_cubacel_reconcile_event(v_event_id);
    END LOOP;

  ELSIF NEW.payment_method='Transferencia CUP'
    AND NEW.currency='CUP'
    AND NEW.payment_submethod='transfermovil'
    AND NEW.payment_reference IS NOT NULL
    AND NEW.sender_phone IS NOT NULL THEN

    FOR v_event_id IN
      SELECT e.id
      FROM private.transfer_cup_events e
      WHERE e.status='pending'
        AND e.transaction_reference=upper(regexp_replace(btrim(NEW.payment_reference),'[[:space:]]+','','g'))
        AND e.amount=round(NEW.amount,2)
        AND e.sender_phone=(
          CASE
            WHEN length(regexp_replace(coalesce(NEW.sender_phone,''),'[^0-9]','','g'))=10
              AND left(regexp_replace(coalesce(NEW.sender_phone,''),'[^0-9]','','g'),2)='53'
            THEN substring(regexp_replace(coalesce(NEW.sender_phone,''),'[^0-9]','','g') FROM 3)
            ELSE regexp_replace(coalesce(NEW.sender_phone,''),'[^0-9]','','g')
          END
        )
        AND private.transfer_cup_order_date_matches(NEW.created_at,e.operation_date)
      ORDER BY e.posted_at,e.received_at
      LIMIT 10
      FOR UPDATE SKIP LOCKED
    LOOP
      PERFORM private.transfer_cup_reconcile_event(v_event_id);
    END LOOP;
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.wallet_deposit_reconcile_signed_events_trigger()
  FROM PUBLIC,anon,authenticated,service_role;

DROP TRIGGER IF EXISTS wallet_deposits_reconcile_signed_events ON public.wallet_deposits;

CREATE TRIGGER wallet_deposits_reconcile_signed_events
AFTER UPDATE OF status,proof_path,payment_reference,sender_phone
ON public.wallet_deposits
FOR EACH ROW
WHEN (NEW.status='payment_review')
EXECUTE FUNCTION private.wallet_deposit_reconcile_signed_events_trigger();

-- ---------------------------------------------------------------------------
-- 11. Reader summary keeps payment events distinct from web orders.
--     It exposes the linked wallet deposit ID but never marks it as a game order.
-- ---------------------------------------------------------------------------

DO $patch_reader_summary$
DECLARE
  v_def text;
  v_pairs text[] := ARRAY[
    'e.match_reason AS reason,e.matched_order_id AS linked_order_id',
    'e.match_reason,e.candidate_order_id',
    'e.match_reason,NULL::uuid',
    'SELECT e.*,o.order_code,o.status AS order_status,o.central_one_status,',
    'FROM event_rows e LEFT JOIN public.orders o ON o.id=e.linked_order_id',
    '''order_code'',e.order_code,''order_status'',e.order_status,''central_one_status'',e.central_one_status,'
  ];
  v_replacements text[] := ARRAY[
    'e.match_reason AS reason,e.matched_order_id AS linked_order_id,e.matched_deposit_id AS linked_deposit_id',
    'e.match_reason,e.candidate_order_id,e.candidate_deposit_id',
    'e.match_reason,NULL::uuid,NULL::uuid',
    'SELECT e.*,o.order_code,o.status AS order_status,o.central_one_status,d.id AS wallet_deposit_id,d.status AS wallet_deposit_status,',
    'FROM event_rows e LEFT JOIN public.orders o ON o.id=e.linked_order_id LEFT JOIN public.wallet_deposits d ON d.id=e.linked_deposit_id',
    '''order_code'',e.order_code,''order_status'',e.order_status,''central_one_status'',e.central_one_status,''wallet_deposit_id'',e.wallet_deposit_id,''wallet_deposit_status'',e.wallet_deposit_status,'
  ];
  i integer;
  v_before integer;
  v_after integer;
BEGIN
  SELECT pg_get_functiondef(
    'public.ete_cubacel_device_financial_summary(uuid,bigint,bigint,integer)'::regprocedure
  ) INTO v_def;

  FOR i IN 1..array_length(v_pairs,1) LOOP
    v_before:=length(v_def)-length(replace(v_def,v_pairs[i],''));
    IF v_before=0 OR v_before % length(v_pairs[i])<>0 THEN
      RAISE EXCEPTION 'No se encontró el contrato esperado del resumen financiero del lector: %',v_pairs[i];
    END IF;
    v_def:=replace(v_def,v_pairs[i],v_replacements[i]);
  END LOOP;

  EXECUTE v_def;
END
$patch_reader_summary$;

COMMENT ON COLUMN public.wallet_deposits.payment_submethod IS
  'CUP recharge submethod. NULL preserves historical/legacy requests and never enables automatic Transfermóvil reconciliation.';
COMMENT ON COLUMN private.ete_cubacel_events.matched_deposit_id IS
  'Wallet deposit consumed by this ETECSA notice. Mutually exclusive with matched_order_id.';
COMMENT ON COLUMN private.transfer_cup_events.candidate_deposit_id IS
  'Wallet deposit consumed by this PAGOxMOVIL notice. Mutually exclusive with candidate_order_id.';

-- Serialize match-key contenders across the game-order and wallet-deposit
-- routes. Event and order/deposit triggers acquire the same transaction lock.
DO $patch_payment_match_locks$
DECLARE
  v_def text;
  v_pos integer;
BEGIN
  -- ETECSA event reconciliation: lock by exact amount + normalized payer phone.
  SELECT pg_get_functiondef('private.ete_cubacel_reconcile_event(uuid)'::regprocedure)
  INTO v_def;
  IF position('castle-ete-match:' IN v_def)=0 THEN
    v_pos:=position('  v_payment_at := private.ete_cubacel_arrival_match_at(' IN v_def);
    IF v_pos=0 THEN
      RAISE EXCEPTION 'No se encontró el punto de bloqueo ETECSA.';
    END IF;
    v_def:=substring(v_def from 1 for v_pos-1)
      || E'  PERFORM pg_advisory_xact_lock(hashtextextended(''castle-ete-match:''||round(v_event.amount,2)::text||'':''||v_event.sender_phone,0));\n\n'
      || substring(v_def from v_pos);
    EXECUTE v_def;
  END IF;

  -- PAGOxMOVIL event reconciliation: lock by reference + amount + payer phone.
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_event(uuid)'::regprocedure)
  INTO v_def;
  IF position('castle-transfer-cup-match:' IN v_def)=0 THEN
    v_pos:=position('  v_current := private.transfer_cup_current_receiver_account();' IN v_def);
    IF v_pos=0 THEN
      RAISE EXCEPTION 'No se encontró el punto de bloqueo Transfermóvil.';
    END IF;
    v_def:=substring(v_def from 1 for v_pos-1)
      || E'  PERFORM pg_advisory_xact_lock(hashtextextended(''castle-transfer-cup-match:''||v_event.transaction_reference||'':''||round(v_event.amount,2)::text||'':''||coalesce(v_event.sender_phone,''''),0));\n\n'
      || substring(v_def from v_pos);
    EXECUTE v_def;
  END IF;

  -- Order-first ETECSA path: obtain the same key before scanning event rows.
  SELECT pg_get_functiondef('private.ete_cubacel_reconcile_order_trigger()'::regprocedure)
  INTO v_def;
  IF position('castle-ete-match:' IN v_def)=0 THEN
    v_pos:=position('  FOR v_event_id IN' IN v_def);
    IF v_pos=0 THEN
      RAISE EXCEPTION 'No se encontró el bucle del trigger de pedidos ETECSA.';
    END IF;
    v_def:=substring(v_def from 1 for v_pos-1)
      || E'  PERFORM pg_advisory_xact_lock(hashtextextended(''castle-ete-match:''||round(NEW.price,2)::text||'':''||CASE WHEN length(regexp_replace(coalesce(NEW.payment_sender_phone,''''),''[^0-9]'','''',''g''))=10 AND left(regexp_replace(coalesce(NEW.payment_sender_phone,''''),''[^0-9]'','''',''g''),2)=''53'' THEN substring(regexp_replace(coalesce(NEW.payment_sender_phone,''''),''[^0-9]'','''',''g'') FROM 3) ELSE regexp_replace(coalesce(NEW.payment_sender_phone,''''),''[^0-9]'','''',''g'') END,0));\n\n'
      || substring(v_def from v_pos);
    EXECUTE v_def;
  END IF;

  -- Order-first Transfermóvil path: use the exact transaction reference.
  SELECT pg_get_functiondef('private.transfer_cup_reconcile_order_trigger()'::regprocedure)
  INTO v_def;
  IF position('castle-transfer-cup-match:' IN v_def)=0 THEN
    v_pos:=position('  FOR v_event_id IN' IN v_def);
    IF v_pos=0 THEN
      RAISE EXCEPTION 'No se encontró el bucle del trigger de pedidos Transfermóvil.';
    END IF;
    v_def:=substring(v_def from 1 for v_pos-1)
      || E'  PERFORM pg_advisory_xact_lock(hashtextextended(''castle-transfer-cup-match:''||upper(regexp_replace(btrim(coalesce(NEW.payment_reference,'''')),''[[:space:]]+'','''',''g''))||'':''||round(NEW.price,2)::text||'':''||CASE WHEN length(regexp_replace(coalesce(NEW.payment_sender_phone,''''),''[^0-9]'','''',''g''))=10 AND left(regexp_replace(coalesce(NEW.payment_sender_phone,''''),''[^0-9]'','''',''g''),2)=''53'' THEN substring(regexp_replace(coalesce(NEW.payment_sender_phone,''''),''[^0-9]'','''',''g'') FROM 3) ELSE regexp_replace(coalesce(NEW.payment_sender_phone,''''),''[^0-9]'','''',''g'') END,0));\n\n'
      || substring(v_def from v_pos);
    EXECUTE v_def;
  END IF;
END
$patch_payment_match_locks$;

