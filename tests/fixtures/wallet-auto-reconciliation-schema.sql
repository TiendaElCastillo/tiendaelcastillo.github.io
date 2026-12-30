CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- Minimal PostgreSQL 17 schema fixture matching the production contracts
-- required by wallet-auto-reconciliation.sql. This file is for a fresh CI DB only.

CREATE SCHEMA private;
CREATE SCHEMA auth;
CREATE SCHEMA storage;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END
$roles$;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql
STABLE
AS $function$
  SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$function$;

CREATE OR REPLACE FUNCTION auth.jwt()
RETURNS jsonb
LANGUAGE sql
STABLE
AS $function$
  SELECT jsonb_build_object('role',coalesce(current_setting('request.jwt.claim.role',true),'service_role'))
$function$;

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  role text NOT NULL
);

CREATE TABLE public.payment_methods (
  id uuid,
  name text NOT NULL,
  active boolean NOT NULL,
  instructions text NOT NULL
);

CREATE TABLE public.wallet_settings (
  id smallint PRIMARY KEY,
  cup_per_corona numeric NOT NULL,
  mobile_units_per_corona integer NOT NULL,
  usdt_network text NOT NULL,
  usdt_address text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid
);

CREATE TABLE public.wallet_deposits (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL,
  amount numeric NOT NULL,
  currency text NOT NULL,
  payment_method text NOT NULL,
  payment_reference text,
  status text NOT NULL,
  proof_path text,
  admin_notes text,
  created_at timestamptz NOT NULL DEFAULT now(),
  reviewed_at timestamptz,
  credited_amount numeric,
  exchange_rate numeric,
  sender_phone text,
  txid text,
  network text,
  recipient_address text,
  reviewed_by uuid,
  welcome_bonus_amount numeric NOT NULL DEFAULT 0,
  CONSTRAINT wallet_deposits_currency_check CHECK(currency IN ('CUP','USDT','MOBILE')),
  CONSTRAINT wallet_deposits_payment_method_check CHECK(payment_method IN ('Transferencia CUP','USDT','Saldo móvil')),
  CONSTRAINT wallet_deposits_status_check CHECK(status IN ('pending','payment_review','approved','rejected'))
);

CREATE TABLE public.wallet_deposit_proofs (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  deposit_id uuid NOT NULL,
  user_id uuid NOT NULL,
  proof_path text NOT NULL,
  UNIQUE(deposit_id,proof_path)
);

CREATE TABLE public.wallet_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  deposit_id uuid,
  order_id uuid,
  kind text NOT NULL,
  amount numeric NOT NULL,
  currency text NOT NULL,
  description text
);

CREATE UNIQUE INDEX wallet_transactions_deposit_id_unique
  ON public.wallet_transactions(deposit_id) WHERE deposit_id IS NOT NULL;

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  order_code text,
  user_id uuid,
  payment_method text NOT NULL,
  payment_submethod text,
  payment_source text,
  status text NOT NULL,
  price numeric NOT NULL,
  proof_path text,
  payment_reference text,
  payment_sender_phone text,
  payment_reported_amount numeric,
  payment_confirmed_at timestamptz,
  payment_confirmed_by uuid,
  payment_confirmation_source text,
  payment_confirmation_event_id uuid,
  payment_confirmation_transfer_event_id uuid,
  paid_at timestamptz,
  central_one_order_id uuid,
  central_one_submitted_at timestamptz,
  central_one_idempotency_key text,
  central_one_status text NOT NULL DEFAULT 'not_submitted',
  player_id_validated boolean NOT NULL DEFAULT true,
  player_id_validated_at timestamptz DEFAULT now(),
  customer_rejection_reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT orders_payment_submethod_check CHECK(payment_submethod IS NULL OR payment_submethod IN ('transfermovil','enzona','mitransfer','banca_remota'))
);

CREATE TABLE storage.objects (
  bucket_id text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY(bucket_id,name)
);

CREATE TABLE private.ete_cubacel_devices (
  id uuid PRIMARY KEY,
  status text NOT NULL,
  last_seen_at timestamptz
);

CREATE TABLE private.ete_cubacel_events (
  id uuid PRIMARY KEY,
  device_id uuid NOT NULL,
  fingerprint text NOT NULL UNIQUE,
  sender text NOT NULL DEFAULT 'ETECSA',
  amount numeric NOT NULL,
  currency text NOT NULL DEFAULT 'CUP',
  sender_phone text NOT NULL,
  package_name text NOT NULL DEFAULT 'com.android.messaging',
  message_time_ms bigint NOT NULL,
  posted_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending',
  match_reason text,
  matched_order_id uuid UNIQUE,
  matched_at timestamptz,
  last_attempt_at timestamptz,
  message_time_source text NOT NULL DEFAULT 'messaging_style_arrival',
  CONSTRAINT ete_cubacel_events_status_check CHECK(status IN ('pending','matched','ambiguous','conflict','rejected'))
);

CREATE TABLE private.transfer_cup_events (
  id uuid PRIMARY KEY,
  device_id uuid NOT NULL,
  fingerprint text NOT NULL UNIQUE,
  source_sender text NOT NULL DEFAULT 'PAGOxMOVIL',
  amount numeric NOT NULL,
  currency text NOT NULL DEFAULT 'CUP',
  sender_phone text,
  recipient_account_hash text NOT NULL,
  recipient_account_last4 text NOT NULL,
  transaction_reference text NOT NULL,
  operation_date date NOT NULL,
  package_name text NOT NULL DEFAULT 'cu.transfermovil',
  message_time_ms bigint NOT NULL,
  posted_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL DEFAULT 'pending',
  candidate_order_id uuid UNIQUE,
  match_reason text,
  credit_verified_at timestamptz,
  credit_verified_by uuid,
  bank_credit_event_ref text,
  matched_at timestamptz,
  last_attempt_at timestamptz,
  message_time_source text NOT NULL DEFAULT 'messaging_style_arrival',
  CONSTRAINT transfer_cup_events_status_check CHECK(status IN ('pending','matched','awaiting_credit_verification','manual_review_missing_sender_phone','manual_review_unknown_recipient','manual_review_recipient_mismatch','ambiguous','conflict','rejected'))
);

CREATE TABLE private.enzona_cup_events (
  id uuid PRIMARY KEY,
  device_id uuid NOT NULL,
  fingerprint text NOT NULL,
  amount numeric NOT NULL,
  currency text NOT NULL,
  transaction_reference text NOT NULL,
  posted_at timestamptz NOT NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  status text NOT NULL,
  match_reason text
);

CREATE TABLE private.ete_cubacel_audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_id uuid,
  order_id uuid,
  device_id uuid,
  action text NOT NULL,
  reason text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE private.transfer_cup_audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  event_id uuid,
  order_id uuid,
  device_id uuid,
  action text NOT NULL,
  reason text,
  details jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE private.transfer_cup_recipient_accounts (
  account_hash text PRIMARY KEY,
  bank_code text NOT NULL,
  status text NOT NULL
);

INSERT INTO public.wallet_settings(id,cup_per_corona,mobile_units_per_corona,usdt_network,usdt_address)
VALUES (1,1200,255,'BNB Smart Chain (BEP20)','0x1111111111111111111111111111111111111111');

INSERT INTO public.payment_methods(name,active,instructions) VALUES
  ('Transferencia CUP',true,'Tarjeta: 1234567890123456; móvil a confirmar: +5350000000'),
  ('EnZona',true,'Cuenta EnZona verificada; referencia y captura obligatorias'),
  ('Bolsa MiTransfer',true,'Cuenta MiTransfer configurada; referencia y captura'),
  ('iPhone',true,'Banca Remota configurada; captura completa'),
  ('Saldo móvil',true,'Número: +5350000000'),
  ('USDT',true,'Red BNB Smart Chain (BEP20) y dirección configuradas');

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
$function$;

CREATE OR REPLACE FUNCTION private.is_admin()
RETURNS boolean LANGUAGE sql STABLE
AS $function$
  SELECT coalesce(auth.uid() IS NOT NULL,false)
$function$;

CREATE OR REPLACE FUNCTION private.ete_cubacel_arrival_match_at(
  p_message_time_ms bigint,p_source text,p_posted_at timestamptz
) RETURNS timestamptz
LANGUAGE sql IMMUTABLE
AS $function$
  SELECT CASE WHEN p_source='messaging_style_arrival' THEN to_timestamp(p_message_time_ms::double precision/1000.0) ELSE NULL END
$function$;

CREATE OR REPLACE FUNCTION private.transfer_cup_order_date_matches(p_created_at timestamptz,p_operation_date date)
RETURNS boolean LANGUAGE sql IMMUTABLE
AS $function$
  SELECT true
$function$;

CREATE OR REPLACE FUNCTION private.transfer_cup_current_receiver_account()
RETURNS jsonb LANGUAGE sql STABLE
AS $function$
  SELECT jsonb_build_object('account_hash',repeat('a',64),'last_four','1234','bank_code','BANDEC')
$function$;

-- Existing wallet validator trigger body: exact patch points from production.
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
  SELECT * INTO v_settings FROM public.wallet_settings WHERE id=1;
  IF NOT FOUND THEN RAISE EXCEPTION 'La configuración de Coronas no está disponible.'; END IF;
  v_rate:=v_settings.cup_per_corona;
  v_units_per_corona:=v_settings.mobile_units_per_corona;
  IF NEW.payment_method='Transferencia CUP' AND NEW.currency='CUP' THEN
    NEW.exchange_rate:=v_rate;
    NEW.credited_amount:=floor((NEW.amount/v_rate)*100)/100;
  ELSIF NEW.payment_method='USDT' AND NEW.currency='USDT' THEN
    NEW.exchange_rate:=1;
    NEW.credited_amount:=NEW.amount;
  ELSIF NEW.payment_method='Saldo móvil' AND NEW.currency='MOBILE' THEN
    NEW.exchange_rate:=v_units_per_corona;
    NEW.credited_amount:=floor((NEW.amount/v_units_per_corona)*100)/100;
  ELSE
    RAISE EXCEPTION 'Método o moneda de recarga no válido.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.payment_methods pm
    WHERE pm.name = NEW.payment_method
      AND pm.active IS TRUE
      AND nullif(trim(pm.instructions),'') IS NOT NULL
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
$function$;

CREATE OR REPLACE FUNCTION private.submit_wallet_deposit_proofs(
  p_deposit_id uuid,p_proof_paths text[],p_reference text DEFAULT NULL,
  p_sender_phone text DEFAULT NULL,p_txid text DEFAULT NULL,p_network text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_deposit public.wallet_deposits%rowtype;
  v_reference text:=nullif(upper(regexp_replace(btrim(coalesce(p_reference,'')),'[[:space:]]+','','g')),'');
  v_phone text:=nullif(btrim(coalesce(p_sender_phone,'')),'');
  v_txid text:=nullif(lower(btrim(coalesce(p_txid,''))),'');
  v_reference_scope text;
BEGIN
  SELECT * INTO v_deposit FROM public.wallet_deposits WHERE id=p_deposit_id;
  if v_deposit.payment_method in ('Transferencia CUP','Saldo móvil') then
    if v_deposit.payment_method='Transferencia CUP'
       and (v_reference is null or length(v_reference)<3 or length(v_reference)>100) then
      raise exception 'Escribe el número de transferencia del banco.';
    end if;
    if v_deposit.payment_method='Saldo móvil' and v_phone is null then
      raise exception 'Escribe el teléfono desde el que enviaste el saldo móvil.';
    end if;
    if v_reference is not null then
      v_reference_scope:=case when v_deposit.payment_method='Transferencia CUP' then 'CUP' else 'MOBILE' end;
      perform pg_advisory_xact_lock(hashtextextended('castle-payment-reference:'||v_reference_scope||':'||v_reference,0));
      if v_deposit.payment_reference is not null
         and upper(regexp_replace(v_deposit.payment_reference,'[[:space:]]+','','g'))<>v_reference then
        raise exception 'La referencia ya quedó registrada en esta solicitud.';
      end if;
      if exists (
        select 1 from public.wallet_deposits d
        where d.id<>p_deposit_id and d.payment_method=v_deposit.payment_method
          and upper(regexp_replace(coalesce(d.payment_reference,''),'[[:space:]]+','','g'))=v_reference
      ) then raise exception 'Esa referencia ya fue utilizada en otra solicitud de recarga.'; end if;
      if exists (
        select 1 from public.orders o
        where o.payment_method=v_deposit.payment_method
          and upper(regexp_replace(coalesce(o.payment_reference,''),'[[:space:]]+','','g'))=v_reference
          and o.status in ('payment_review','processing','completed','rejected')
      ) then raise exception 'Esa referencia ya fue utilizada en un pedido directo.'; end if;
    end if;
  elsif v_deposit.payment_method = 'USDT' then
    if v_txid is null then raise exception 'Falta TxID.'; end if;
  end if;
  UPDATE public.wallet_deposits
  SET proof_path=p_proof_paths[1],
      payment_reference=case when v_deposit.payment_method='USDT' then v_txid else v_reference end,
      sender_phone = case when v_deposit.payment_method in ('Transferencia CUP','Saldo móvil') then v_phone else null end,
      status='payment_review'
  WHERE id=p_deposit_id;
  RETURN jsonb_build_object('success',true);
END;
$function$;

CREATE OR REPLACE FUNCTION private.lock_wallet_deposit_after_failed_submission(
  p_deposit_id uuid,p_reference text,p_sender_phone text,p_txid text,p_network text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_deposit public.wallet_deposits%rowtype;
  v_phone text:=nullif(btrim(coalesce(p_sender_phone,'')),'');
BEGIN
  SELECT * INTO v_deposit FROM public.wallet_deposits WHERE id=p_deposit_id;
  UPDATE public.wallet_deposits
  SET sender_phone=CASE WHEN v_deposit.payment_method IN ('Transferencia CUP','Saldo móvil') THEN v_phone ELSE NULL END,
      status='payment_review'
  WHERE id=p_deposit_id;
  RETURN jsonb_build_object('success',true);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_review_wallet_deposit(
  p_deposit_id uuid,p_approve boolean,p_note text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  v_deposit public.wallet_deposits%rowtype;
  v_welcome_bonus numeric(14,4):=0;
BEGIN
  SELECT * INTO v_deposit FROM public.wallet_deposits WHERE id=p_deposit_id FOR UPDATE;
  IF p_approve THEN
      IF v_deposit.payment_method = 'Transferencia CUP'
         AND (v_deposit.payment_reference IS NULL OR v_deposit.sender_phone IS NULL) THEN
        RAISE EXCEPTION 'Faltan los datos de verificación de la transferencia CUP.';
      END IF;

      IF v_deposit.payment_method = 'Saldo móvil'
         AND v_deposit.sender_phone IS NULL THEN
        RAISE EXCEPTION 'Falta el teléfono de origen del saldo móvil.';
      END IF;
    UPDATE public.wallet_deposits
    SET status = 'approved',
        welcome_bonus_amount = v_welcome_bonus,
        reviewed_at=now(),
        reviewed_by=auth.uid()
    WHERE id=p_deposit_id;
  END IF;
  RETURN jsonb_build_object('success',true);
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
  v_duplicate record;
  v_count integer:=0;
  v_payment_at timestamptz;
BEGIN
  SELECT * INTO v_event FROM private.ete_cubacel_events WHERE id=p_event_id FOR UPDATE;
  IF v_event.status <> 'pending' THEN
    RETURN jsonb_build_object('status', v_event.status, 'order_id', v_event.matched_order_id);
  END IF;
  PERFORM 1 FROM private.ete_cubacel_devices WHERE id=v_event.device_id AND status='active';
  v_payment_at := private.ete_cubacel_arrival_match_at(v_event.message_time_ms,v_event.message_time_source,v_event.posted_at);
  -- Count all eligible game orders before checking wallet deposits.
  SELECT count(*)::integer INTO v_count
  FROM public.orders o
  WHERE o.payment_method='Saldo móvil'
    AND o.payment_source='direct'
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
    AND o.central_one_status='not_submitted'
    AND round(o.price,2)=v_event.amount
    AND o.payment_reported_amount IS NULL
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''),'[^0-9]','','g'))=10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''),'[^0-9]','','g'),2)='53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''),'[^0-9]','','g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''),'[^0-9]','','g')
      END
    )=v_event.sender_phone
    AND o.created_at BETWEEN v_payment_at-interval '60 minutes'
                         AND v_payment_at+interval '60 minutes';
  UPDATE private.ete_cubacel_events
  SET last_attempt_at = now(), match_reason = NULL
  WHERE id = p_event_id;
  RETURN jsonb_build_object('status','pending');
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
  v_duplicate record;
  v_count integer:=0;
  v_current jsonb;
BEGIN
  SELECT * INTO v_event FROM private.transfer_cup_events WHERE id=p_event_id FOR UPDATE;
  IF v_event.status <> 'pending' THEN
    RETURN jsonb_build_object(
      'status', v_event.status,
      'order_id', v_event.candidate_order_id,
      'credit_verified', v_event.credit_verified_at IS NOT NULL
    );
  END IF;
  PERFORM 1 FROM private.ete_cubacel_devices WHERE id=v_event.device_id AND status='active';
  v_current := private.transfer_cup_current_receiver_account();
  IF v_current IS NULL
     OR v_event.recipient_account_hash IS DISTINCT FROM v_current->>'account_hash'
     OR v_event.recipient_account_last4 IS DISTINCT FROM v_current->>'last_four'
     OR v_current->>'bank_code' IS DISTINCT FROM 'BANDEC'
     OR NOT EXISTS (
       SELECT 1 FROM private.transfer_cup_recipient_accounts a
       WHERE a.account_hash=v_event.recipient_account_hash
         AND a.bank_code='BANDEC' AND a.status='active'
     ) THEN
    RETURN jsonb_build_object('status','manual_review_recipient_mismatch');
  END IF;
  IF v_event.sender_phone IS NULL THEN
    RETURN jsonb_build_object('status','manual_review_missing_sender_phone');
  END IF;
  SELECT count(*)::integer INTO v_count
  FROM public.orders o
  WHERE o.payment_method='Transferencia CUP'
    AND o.payment_submethod='transfermovil'
    AND o.payment_source='direct'
    AND o.status IN ('pending','payment_review')
    AND o.payment_confirmation_source IS NULL
    AND o.payment_confirmation_transfer_event_id IS NULL
    AND o.payment_confirmation_event_id IS NULL
    AND o.payment_confirmed_at IS NULL
    AND o.payment_confirmed_by IS NULL
    AND o.paid_at IS NULL
    AND o.central_one_order_id IS NULL
    AND o.central_one_submitted_at IS NULL
    AND o.central_one_idempotency_key IS NULL
    AND o.central_one_status='not_submitted'
    AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')),'[[:space:]]+','','g'))=v_event.transaction_reference
    AND round(coalesce(o.price,0),2)=v_event.amount
    AND o.payment_reported_amount IS NULL
    AND (
      CASE
        WHEN length(regexp_replace(coalesce(o.payment_sender_phone,''),'[^0-9]','','g'))=10
          AND left(regexp_replace(coalesce(o.payment_sender_phone,''),'[^0-9]','','g'),2)='53'
        THEN substring(regexp_replace(coalesce(o.payment_sender_phone,''),'[^0-9]','','g') FROM 3)
        ELSE regexp_replace(coalesce(o.payment_sender_phone,''),'[^0-9]','','g')
      END
    )=v_event.sender_phone
    AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date);
  UPDATE private.transfer_cup_events
  SET last_attempt_at=now(),match_reason=NULL WHERE id=p_event_id;
  IF v_count=0 THEN
    SELECT count(*)::integer INTO v_count
    FROM public.orders o
    WHERE o.payment_method='Transferencia CUP'
      AND o.payment_submethod='transfermovil'
      AND o.payment_source='direct'
      AND o.status IN ('pending','payment_review')
      AND upper(regexp_replace(btrim(coalesce(o.payment_reference,'')),'[[:space:]]+','','g'))=v_event.transaction_reference
      AND round(coalesce(o.price,0),2)=v_event.amount
      AND o.payment_sender_phone IS DISTINCT FROM v_event.sender_phone
      AND private.transfer_cup_order_date_matches(o.created_at,v_event.operation_date);
    IF v_count>0 THEN
      UPDATE private.transfer_cup_events SET status='conflict',match_reason='payer_sender_phone_mismatch'
      WHERE id=p_event_id AND status='pending';
      RETURN jsonb_build_object('status','conflict','reason','payer_sender_phone_mismatch');
    END IF;
    UPDATE private.transfer_cup_events
    SET match_reason = 'no_exact_order_yet'
    WHERE id = p_event_id AND status = 'pending';
    RETURN jsonb_build_object('status','pending','reason','no_exact_order_yet');
  END IF;
  IF v_count > 1 THEN
    RETURN jsonb_build_object('status','ambiguous','reason','multiple_order_candidates');
  END IF;
  RETURN jsonb_build_object('status','pending');
END;
$function$;

CREATE OR REPLACE FUNCTION private.ete_cubacel_reconcile_order_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_event_id uuid;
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
    SELECT e.id FROM private.ete_cubacel_events e WHERE e.status='pending'
  LOOP
    PERFORM private.ete_cubacel_reconcile_event(v_event_id);
  END LOOP;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_order_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE v_event_id uuid;
BEGIN
  IF NEW.payment_method <> 'Transferencia CUP'
     OR NEW.payment_source <> 'direct'
     OR NEW.payment_submethod IS DISTINCT FROM 'transfermovil'
     OR NEW.payment_reference IS NULL THEN
    RETURN NEW;
  END IF;
  FOR v_event_id IN
    SELECT e.id FROM private.transfer_cup_events e WHERE e.status='pending'
  LOOP
    PERFORM private.transfer_cup_reconcile_event(v_event_id);
  END LOOP;
  RETURN NEW;
END;
$function$;

-- Both CTEs deliberately preserve the exact deployed text fragments that the
-- migration extends with the deposit link.
CREATE OR REPLACE FUNCTION public.ete_cubacel_device_financial_summary(
  p_device_id uuid,p_from_ms bigint,p_to_ms bigint,p_limit integer DEFAULT 100
) RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path TO ''
AS $function$
SELECT jsonb_build_object(
  'totals',(
    WITH event_rows AS (
      SELECT e.id AS event_id,e.fingerprint,'ete_cubacel'::text AS source,e.amount,e.currency,
        right(e.sender_phone,4) AS sender_last4,NULL::text AS recipient_last4,NULL::text AS transaction_reference,
        e.posted_at,e.received_at,e.status,e.match_reason AS reason,e.matched_order_id AS linked_order_id
      FROM private.ete_cubacel_events e
      UNION ALL
      SELECT e.id,e.fingerprint,'transfer_cup'::text,e.amount,e.currency,right(coalesce(e.sender_phone,''),4),
        e.recipient_account_last4,e.transaction_reference,e.posted_at,e.received_at,e.status,e.match_reason,e.candidate_order_id
      FROM private.transfer_cup_events e
      UNION ALL
      SELECT e.id,e.fingerprint,'enzona_cup'::text,e.amount,e.currency,NULL::text,NULL::text,
        e.transaction_reference,e.posted_at,e.received_at,e.status,e.match_reason,NULL::uuid
      FROM private.enzona_cup_events e
    ),
    enriched AS (
      SELECT e.*,o.order_code,o.status AS order_status,o.central_one_status,
        false AS web_order_confirmed
      FROM event_rows e LEFT JOIN public.orders o ON o.id=e.linked_order_id
    )
    SELECT coalesce(jsonb_agg(jsonb_build_object('order_code',e.order_code,'order_status',e.order_status,'central_one_status',e.central_one_status,'web_order',false)),'[]'::jsonb)
    FROM enriched e
  ),
  'events',(
    WITH event_rows AS (
      SELECT e.id AS event_id,e.fingerprint,'ete_cubacel'::text AS source,e.amount,e.currency,
        right(e.sender_phone,4) AS sender_last4,NULL::text AS recipient_last4,NULL::text AS transaction_reference,
        e.posted_at,e.received_at,e.status,e.match_reason AS reason,e.matched_order_id AS linked_order_id
      FROM private.ete_cubacel_events e
      UNION ALL
      SELECT e.id,e.fingerprint,'transfer_cup'::text,e.amount,e.currency,right(coalesce(e.sender_phone,''),4),
        e.recipient_account_last4,e.transaction_reference,e.posted_at,e.received_at,e.status,e.match_reason,e.candidate_order_id
      FROM private.transfer_cup_events e
      UNION ALL
      SELECT e.id,e.fingerprint,'enzona_cup'::text,e.amount,e.currency,NULL::text,NULL::text,
        e.transaction_reference,e.posted_at,e.received_at,e.status,e.match_reason,NULL::uuid
      FROM private.enzona_cup_events e
    ),
    enriched AS (
      SELECT e.*,o.order_code,o.status AS order_status,o.central_one_status,
        false AS web_order_confirmed
      FROM event_rows e LEFT JOIN public.orders o ON o.id=e.linked_order_id
    )
    SELECT coalesce(jsonb_agg(jsonb_build_object('order_code',e.order_code,'order_status',e.order_status,'central_one_status',e.central_one_status,'web_order',false)),'[]'::jsonb)
    FROM enriched e
  )
);
$function$;

CREATE TRIGGER validate_wallet_deposit_before_insert
BEFORE INSERT ON public.wallet_deposits
FOR EACH ROW EXECUTE FUNCTION public.validate_wallet_deposit_request();

CREATE TRIGGER wallet_deposit_customer_review_lock
BEFORE UPDATE ON public.wallet_deposits
FOR EACH ROW EXECUTE FUNCTION private.guard_customer_wallet_deposit_after_review();

GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.submit_wallet_deposit_proofs(uuid,text[],text,text,text,text) TO authenticated;
GRANT SELECT,UPDATE ON public.wallet_deposits TO authenticated;

CREATE UNIQUE INDEX wallet_deposits_transfer_reference_unique
  ON public.wallet_deposits(upper(regexp_replace(trim(payment_reference),'[[:space:]]+','','g')))
  WHERE payment_method='Transferencia CUP' AND payment_reference IS NOT NULL AND trim(payment_reference)<>'';
