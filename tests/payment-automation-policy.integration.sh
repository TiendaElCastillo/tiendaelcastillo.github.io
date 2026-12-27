#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

psql -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS private;
CREATE SCHEMA IF NOT EXISTS auth;
CREATE SCHEMA IF NOT EXISTS storage;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END
$roles$;

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS uuid
LANGUAGE sql STABLE
AS $function$
  SELECT nullif(current_setting('request.jwt.claim.sub', true), '')::uuid
$function$;

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  role text NOT NULL
);

CREATE TABLE public.payment_methods (
  id uuid,
  name text NOT NULL,
  active boolean,
  instructions text
);

CREATE TABLE storage.objects (
  bucket_id text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY(bucket_id,name)
);

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  user_id uuid,
  payment_method text,
  payment_submethod text,
  payment_source text,
  status text NOT NULL,
  price numeric,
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
  central_one_idempotency_key text,
  customer_rejection_reason text,
  central_one_status text DEFAULT 'not_submitted',
  created_at timestamptz DEFAULT now()
);

CREATE TABLE private.ete_cubacel_events (
  id uuid PRIMARY KEY,
  status text NOT NULL,
  matched_order_id uuid,
  amount numeric NOT NULL,
  sender_phone text NOT NULL
);

CREATE TABLE private.transfer_cup_events (
  id uuid PRIMARY KEY,
  status text NOT NULL,
  candidate_order_id uuid,
  credit_verified_at timestamptz,
  amount numeric NOT NULL,
  transaction_reference text NOT NULL
);

-- Active checkout RPC signature; the migrations under test patch this function.
CREATE OR REPLACE FUNCTION private.create_direct_order_with_payment_proof(
  p_order_id uuid,
  p_product_id uuid,
  p_player_id text,
  p_player_name text,
  p_payment_method text,
  p_player_id_validation_token uuid,
  p_privacy_policy_version text,
  p_reference text,
  p_sender_phone text,
  p_payment_submethod text
) RETURNS boolean
LANGUAGE plpgsql
AS $function$
DECLARE
  pm public.payment_methods%rowtype;
BEGIN
  IF p_payment_method = 'Transferencia CUP'
     AND (p_payment_submethod IS NULL OR p_payment_submethod NOT IN ('transfermovil','enzona','mitransfer','hipone')) THEN
    RAISE EXCEPTION 'Los datos del pedido no son válidos.';
  END IF;
  SELECT * INTO pm
  FROM public.payment_methods
  WHERE name = CASE p_payment_submethod
    WHEN 'transfermovil' THEN 'Transferencia CUP'
    WHEN 'enzona' THEN 'EnZona'
    WHEN 'mitransfer' THEN 'Bolsa MiTransfer'
    WHEN 'hipone' THEN 'Hipone'
    ELSE p_payment_method
  END
  LIMIT 1;
  IF pm.active IS TRUE
      AND length(btrim(coalesce(pm.instructions,''))) > 0
      AND (CASE p_payment_submethod
        WHEN 'transfermovil' THEN
          pm.instructions ~* 'transfermovil'
        WHEN 'mitransfer' THEN
          pm.instructions ~* 'mitransfer'
        ELSE TRUE
      END) THEN
    RETURN true;
  END IF;
  RETURN false;
END;
$function$;

CREATE OR REPLACE FUNCTION private.prepare_direct_order_proof(
  p_order_id uuid,
  p_content_type text,
  p_file_size bigint,
  p_payment_submethod text
) RETURNS jsonb
LANGUAGE plpgsql
AS $function$
BEGIN
  IF p_payment_submethod IS NOT NULL
     AND p_payment_submethod NOT IN ('transfermovil','enzona','mitransfer','hipone') THEN
    RAISE EXCEPTION 'El submétodo CUP no es válido.';
  END IF;
  RETURN '{}'::jsonb;
END;
$function$;

-- PAGOxMOVIL reconciliation, order-trigger and provider-claim signatures.
CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_event(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE v_order public.orders%rowtype;
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.orders o
    WHERE o.payment_method = 'Transferencia CUP'
      AND o.payment_source = 'direct'
      AND coalesce(o.payment_submethod, 'transfermovil') = 'transfermovil'
  ) THEN NULL; END IF;
  IF coalesce(v_order.payment_submethod, 'transfermovil') IS DISTINCT FROM 'transfermovil' THEN
    NULL;
  END IF;
  RETURN '{}'::jsonb;
END;
$function$;

CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_order_trigger()
RETURNS trigger
LANGUAGE plpgsql
AS $function$
BEGIN
  IF coalesce(NEW.payment_submethod, 'transfermovil') <> 'transfermovil' THEN
    RETURN NEW;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.claim_central_one_transfer_cup_order(p_order_id uuid,p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE v_order public.orders%rowtype;
BEGIN
  IF v_order.payment_method IS DISTINCT FROM 'Transferencia CUP'
     OR coalesce(v_order.payment_submethod, 'transfermovil') <> 'transfermovil'
     OR v_order.status <> 'processing' THEN
    RETURN jsonb_build_object('claim_status','blocked');
  END IF;
  RETURN '{}'::jsonb;
END;
$function$;

-- A pre-existing guard is dynamically hardened by the migration under test.
CREATE OR REPLACE FUNCTION public.guard_order_status_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    NULL;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE TRIGGER orders_test_guard
BEFORE UPDATE ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.guard_order_status_update();
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261226140000_require_valid_enzona_receiver_details.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261226142000_require_explicit_transfermovil_for_auto.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261226150000_secure_manual_payment_review_and_block_auto_override.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261226160000_require_valid_iphone_payment_details.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261226170000_hold_mitransfer_until_flow_validated.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO public.profiles(id,role) VALUES
 ('11111111-1111-4111-8111-111111111111','admin'),
 ('22222222-2222-4222-8222-222222222222','customer');
INSERT INTO public.payment_methods(name,active,instructions) VALUES
 ('Hipone',true,'Aplicación: App bancaria ficticia; Cuenta o tarjeta receptora: 1234567890123456; Pantalla de confirmación: operación exitosa con importe, destino y fecha; adjunta captura.'),
 ('Bolsa MiTransfer',true,'Número de destino: +53 50000000');
INSERT INTO storage.objects(bucket_id,name) VALUES
 ('payment-proofs','proof/enzona.webp'),
 ('payment-proofs','proof/saldo.webp'),
 ('payment-proofs','proof/transfermovil.webp'),
 ('payment-proofs','proof/iphone.webp'),
 ('payment-proofs','proof/mitransfer.webp'),
 ('payment-proofs','proof/usdt.webp'),
 ('payment-proofs','proof/legacy-cup.webp');

-- Run as an authenticated administrator.
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

INSERT INTO public.orders(id,payment_method,payment_submethod,payment_source,status,price,proof_path,payment_reference,payment_sender_phone)
VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1','Transferencia CUP','enzona','direct','payment_review',1200,'proof/enzona.webp','ENZONA123456',NULL),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','Saldo móvil',NULL,'direct','payment_review',1200,'proof/saldo.webp',NULL,'5350000000'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3','Transferencia CUP','transfermovil','direct','payment_review',1200,'proof/transfermovil.webp','BANDEC123456',NULL),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4','Transferencia CUP','hipone','direct','payment_review',1200,'proof/iphone.webp',NULL,NULL),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa5','Transferencia CUP','mitransfer','direct','payment_review',1200,'proof/mitransfer.webp',NULL,NULL),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa6','USDT',NULL,'direct','payment_review',5,'proof/usdt.webp',repeat('a',64),NULL),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa7','Transferencia CUP',NULL,'direct','payment_review',1200,'proof/legacy-cup.webp','LEGACY123456',NULL);

-- EnZona, iPhone, MiTransfer, USDT and a legacy CUP order require explicit
-- admin confirmation; a real receipt is represented by an admin review action.
DO $test$
DECLARE v_result jsonb;
BEGIN
  v_result := public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1','processing',NULL);
  IF v_result->>'success' <> 'true' THEN RAISE EXCEPTION 'EnZona manual confirmation failed'; END IF;

  v_result := public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa4','processing',NULL);
  IF v_result->>'success' <> 'true' THEN RAISE EXCEPTION 'iPhone manual confirmation failed'; END IF;

  v_result := public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa5','processing',NULL);
  IF v_result->>'success' <> 'true' THEN RAISE EXCEPTION 'MiTransfer manual confirmation failed'; END IF;

  v_result := public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa6','processing',NULL);
  IF v_result->>'success' <> 'true' THEN RAISE EXCEPTION 'USDT manual confirmation failed'; END IF;

  v_result := public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa7','processing',NULL);
  IF v_result->>'success' <> 'true' THEN RAISE EXCEPTION 'Legacy CUP manual confirmation failed'; END IF;
END;
$test$;

-- Automatic methods must never be confirmed through the manual admin RPC.
DO $test$
DECLARE v_blocked boolean;
BEGIN
  v_blocked := false;
  BEGIN
    PERFORM public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','processing',NULL);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := position('automáticamente' in SQLERRM) > 0;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Admin RPC did not block manual Saldo móvil confirmation'; END IF;

  v_blocked := false;
  BEGIN
    PERFORM public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3','processing',NULL);
  EXCEPTION WHEN OTHERS THEN
    v_blocked := position('automáticamente' in SQLERRM) > 0;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Admin RPC did not block manual Transfermóvil confirmation'; END IF;
END;
$test$;

-- Automatic ETECSA update: the ETECSA event is private and signed; the
-- reconciliation may run inside the customer's authenticated checkout when
-- the SMS arrived before the order proof, so it must validate the event rather
-- than require auth.uid() to be NULL.
SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
INSERT INTO private.ete_cubacel_events(id,status,matched_order_id,amount,sender_phone)
VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1','pending',NULL,1200,'50000000');
UPDATE public.orders
SET status='processing',
    payment_confirmed_at=now(),
    payment_confirmed_by=NULL,
    paid_at=now(),
    payment_confirmation_source='ete_cubacel',
    payment_confirmation_event_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2';

-- Automatic BANDEC update: even when reconciliation runs in an authenticated
-- checkout session, the event must already be matched and have independently
-- verified receiver credit before the order can be confirmed.
INSERT INTO private.transfer_cup_events(id,status,candidate_order_id,credit_verified_at,amount,transaction_reference)
VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2','matched','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3',now(),1200,'BANDEC123456');
UPDATE public.orders
SET status='processing',
    payment_confirmed_at=now(),
    payment_confirmed_by=NULL,
    paid_at=now(),
    payment_confirmation_source='transfermovil',
    payment_confirmation_transfer_event_id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'
WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3';

-- A direct table update without a trusted event/admin confirmation must fail.
DO $test$
DECLARE v_blocked boolean;
BEGIN
  INSERT INTO public.orders(id,payment_method,payment_source,status,price,proof_path,payment_sender_phone)
  VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa8','Saldo móvil','direct','payment_review',1200,'proof/saldo.webp','5350000000');

  v_blocked := false;
  BEGIN
    UPDATE public.orders SET status='processing', payment_confirmed_at=now()
    WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa8';
  EXCEPTION WHEN OTHERS THEN
    v_blocked := position('evento ETECSA válido' in SQLERRM) > 0;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Direct table update bypassed automatic Saldo móvil confirmation'; END IF;
END;
$test$;

-- A processing order must remain mutable by the Central One status
-- synchronizer. Metadata changes are not status transitions and must not
-- re-run the payment-confirmation gate.
UPDATE public.orders
SET central_one_status='submitted'
WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
DO $test$
DECLARE v_status text;
BEGIN
  SELECT central_one_status INTO v_status
  FROM public.orders
  WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  IF v_status IS DISTINCT FROM 'submitted' THEN
    RAISE EXCEPTION 'Central One status sync was blocked for a confirmed manual order';
  END IF;
END;
$test$;

-- Rejection remains a separate path: customer-visible reason is stored.
SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);
INSERT INTO public.orders(id,payment_method,payment_source,status,price)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa9','Transferencia CUP','direct','pending',1200);
SELECT public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa9','rejected','El importe no coincide con la transferencia.');

-- Non-admin users cannot call the review RPC.
SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $test$
DECLARE v_blocked boolean;
BEGIN
  v_blocked := false;
  BEGIN
    PERFORM public.admin_update_order_status('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa9','rejected','Otro motivo válido');
  EXCEPTION WHEN OTHERS THEN
    v_blocked := position('No tienes permiso' in SQLERRM) > 0;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'Non-admin user was able to call the manual review RPC'; END IF;
END;
$test$;

-- MiTransfer must remain blocked at both proof preparation and order
-- creation even if an administrator accidentally leaves its configuration
-- active with only a destination phone.
SELECT set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',false);
DO $test$
DECLARE v_blocked boolean;
BEGIN
  v_blocked := false;
  BEGIN
    PERFORM private.prepare_direct_order_proof(
      'cccccccc-cccc-4ccc-8ccc-ccccccccccc2','image/webp',1024,'mitransfer'
    );
  EXCEPTION WHEN OTHERS THEN
    v_blocked := position('submétodo CUP no es válido' in SQLERRM) > 0;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'MiTransfer proof preparation was not blocked'; END IF;

  v_blocked := false;
  BEGIN
    PERFORM private.create_direct_order_with_payment_proof(
      'cccccccc-cccc-4ccc-8ccc-ccccccccccc3',
      'dddddddd-dddd-4ddd-8ddd-ddddddddddd1',
      '123456789','Jugador','Transferencia CUP',NULL,'2026-11-06-v1',NULL,NULL,'mitransfer'
    );
  EXCEPTION WHEN OTHERS THEN
    v_blocked := position('Los datos del pedido no son válidos' in SQLERRM) > 0;
  END;
  IF NOT v_blocked THEN RAISE EXCEPTION 'MiTransfer direct order creation was not blocked'; END IF;
END;
$test$;

SELECT set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',false);

-- Server-side iPhone config validation: incomplete details cannot create a
-- direct order even if the client bypasses the disabled selector.
DO $test$
DECLARE
  v_ok boolean;
  v_order_id uuid := 'cccccccc-cccc-4ccc-8ccc-ccccccccccc1';
  v_product_id uuid := 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1';
BEGIN
  UPDATE public.payment_methods
  SET instructions='Cuenta o tarjeta receptora: 1234567890123456; Pantalla de confirmación: operación realizada; adjunta captura.'
  WHERE name='Hipone';
  SELECT private.create_direct_order_with_payment_proof(
    v_order_id,v_product_id,'123456789','Jugador','Transferencia CUP',NULL,'2026-11-06-v1',NULL,NULL,'hipone'
  ) INTO v_ok;
  IF v_ok IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'iPhone accepted an order without the application name';
  END IF;

  UPDATE public.payment_methods
  SET instructions='Aplicación: App bancaria ficticia; Cuenta o tarjeta receptora: 1234567890123456; adjunta captura.'
  WHERE name='Hipone';
  SELECT private.create_direct_order_with_payment_proof(
    v_order_id,v_product_id,'123456789','Jugador','Transferencia CUP',NULL,'2026-11-06-v1',NULL,NULL,'hipone'
  ) INTO v_ok;
  IF v_ok IS DISTINCT FROM false THEN
    RAISE EXCEPTION 'iPhone accepted an order without the confirmation-screen instructions';
  END IF;

  UPDATE public.payment_methods
  SET instructions='Aplicación: App bancaria ficticia; Cuenta o tarjeta receptora: 1234567890123456; Pantalla de confirmación: operación exitosa con importe, destino y fecha; adjunta captura.'
  WHERE name='Hipone';
  SELECT private.create_direct_order_with_payment_proof(
    v_order_id,v_product_id,'123456789','Jugador','Transferencia CUP',NULL,'2026-11-06-v1',NULL,NULL,'hipone'
  ) INTO v_ok;
  IF v_ok IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'iPhone rejected a complete application/receiver/confirmation-screen configuration';
  END IF;
END;
$test$;

SELECT 'PASS: Admin manual review, ETECSA/BANDEC automatic-only rules, proof checks, iPhone setup validation, and separate provider authorization guards' AS integration_test;
SQL
