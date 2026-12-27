#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

# Use a dedicated database because CI runs the other PostgreSQL integration
# scripts in the same service container.
T_TEST_DATABASE="direct_payment_refund_policy_test"
export PGDATABASE=postgres
dropdb --if-exists "$T_TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$T_TEST_DATABASE"
export PGDATABASE="$T_TEST_DATABASE"
trap 'dropdb --if-exists "$T_TEST_DATABASE" >/dev/null 2>&1 || true' EXIT

psql -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS public;
CREATE SCHEMA IF NOT EXISTS storage;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END
$roles$;

CREATE TABLE public.profiles (
  id uuid PRIMARY KEY,
  role text NOT NULL
);

CREATE TABLE storage.objects (
  bucket_id text NOT NULL,
  name text NOT NULL,
  PRIMARY KEY(bucket_id,name)
);

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL,
  order_code text NOT NULL,
  status text NOT NULL,
  central_one_status text NOT NULL,
  central_one_order_id uuid NOT NULL,
  central_one_response jsonb NOT NULL DEFAULT '{}'::jsonb,
  payment_source text NOT NULL,
  payment_method text NOT NULL,
  price numeric(12,2) NOT NULL,
  wallet_refund_amount numeric(12,4),
  paid_at timestamptz,
  payment_confirmed_at timestamptz,
  payment_confirmed_by uuid,
  proof_path text,
  admin_notes text
);

CREATE TABLE public.wallet_transactions (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  order_id uuid NOT NULL,
  kind text NOT NULL,
  amount numeric(12,4) NOT NULL,
  currency text NOT NULL,
  description text NOT NULL
);
CREATE UNIQUE INDEX wallet_transactions_one_refund_per_order
  ON public.wallet_transactions(order_id)
  WHERE kind='refund';

-- The minimal pre-migration implementation mirrors the wallet and direct
-- payment branches and includes the exact insertion point used by migration.
CREATE OR REPLACE FUNCTION public.refund_wallet_order_after_provider_refund(
  p_order_id uuid,
  p_provider_order_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_order public.orders%rowtype;
  v_existing public.wallet_transactions%rowtype;
  v_refund_amount numeric(12,2);
  v_description text;
  v_direct_payment_verified boolean := false;
BEGIN
  IF current_user NOT IN ('service_role','postgres') THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  SELECT * INTO v_order FROM public.orders
  WHERE id=p_order_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pedido local no encontrado.'; END IF;
  IF v_order.central_one_order_id IS DISTINCT FROM p_provider_order_id THEN
    RAISE EXCEPTION 'La orden del proveedor no coincide.';
  END IF;
  IF v_order.central_one_status NOT IN ('failed','cancelled','rejected')
     OR v_order.status NOT IN ('failed','cancelled','rejected') THEN
    RAISE EXCEPTION 'El proveedor no ha confirmado el fallo.';
  END IF;
  IF coalesce(v_order.central_one_response->'refund'->>'refunded','false') <> 'true' THEN
    RAISE EXCEPTION 'Central One todavía no confirma la devolución.';
  END IF;

  IF v_order.payment_source = 'wallet'
     AND v_order.payment_method = 'Saldo de Tienda El Castillo' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.wallet_transactions
      WHERE order_id=p_order_id AND user_id=v_order.user_id
        AND kind='purchase' AND currency='USD' AND amount=v_order.price
    ) THEN
      RAISE EXCEPTION 'No encontramos el débito original de la billetera.';
    END IF;
    v_refund_amount := v_order.price;
    v_description := 'Devolución automática de compra con saldo de tienda';

  ELSIF v_order.payment_source = 'direct'
        AND v_order.payment_method IN ('Transferencia CUP','Saldo móvil','USDT') THEN
    IF v_order.paid_at IS NULL
       OR v_order.payment_confirmed_at IS NULL
       OR v_order.proof_path IS NULL
       OR NOT EXISTS (
         SELECT 1 FROM storage.objects proof
         WHERE proof.bucket_id='payment-proofs'
           AND proof.name=v_order.proof_path
       )
       OR NOT EXISTS (
         SELECT 1 FROM public.profiles admin_profile
         WHERE admin_profile.id=v_order.payment_confirmed_by
           AND admin_profile.role='admin'
       ) THEN
      RAISE EXCEPTION 'El pago externo no tiene verificación suficiente.';
    END IF;

    v_direct_payment_verified := true;
    IF NOT v_direct_payment_verified THEN
      RAISE EXCEPTION 'El pago directo no tiene confirmación verificable.';
    END IF;

    v_refund_amount := v_order.wallet_refund_amount;
    v_description := 'Devolución a la wallet de pago externo';
  ELSE
    RAISE EXCEPTION 'Origen o método de pago no admitido.';
  END IF;

  SELECT * INTO v_existing FROM public.wallet_transactions
  WHERE order_id=p_order_id AND kind='refund' LIMIT 1;
  IF NOT FOUND THEN
    INSERT INTO public.wallet_transactions(user_id,order_id,kind,amount,currency,description)
    VALUES(v_order.user_id,p_order_id,'refund',v_refund_amount,'USD',v_description)
    ON CONFLICT (order_id) WHERE kind='refund' DO NOTHING;
    SELECT * INTO v_existing FROM public.wallet_transactions
    WHERE order_id=p_order_id AND kind='refund' LIMIT 1;
  END IF;

  IF NOT FOUND OR v_existing.user_id IS DISTINCT FROM v_order.user_id
     OR v_existing.amount IS DISTINCT FROM v_refund_amount
     OR v_existing.currency IS DISTINCT FROM 'USD' THEN
    RAISE EXCEPTION 'El movimiento de devolución no coincide con el pedido.';
  END IF;

  UPDATE public.orders
  SET central_one_response = coalesce(central_one_response,'{}'::jsonb)
    || jsonb_build_object('wallet_refund',jsonb_build_object(
      'refunded',true,'credited_amount',v_existing.amount,'currency','USD'))
  WHERE id=p_order_id;

  RETURN jsonb_build_object(
    'ok',true,'refunded',true,
    'credited_amount',v_existing.amount,'currency',v_existing.currency
  );
END;
$function$;
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227130000_require_explicit_resolution_for_direct_payment_refunds.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO public.profiles(id,role)
VALUES ('11111111-1111-4111-8111-111111111111','admin');

INSERT INTO storage.objects(bucket_id,name)
VALUES ('payment-proofs','proof/direct.webp');

INSERT INTO public.orders(
 id,user_id,order_code,status,central_one_status,central_one_order_id,
 central_one_response,payment_source,payment_method,price,wallet_refund_amount,
 paid_at,payment_confirmed_at,payment_confirmed_by,proof_path
)
VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1','22222222-2222-4222-8222-222222222222',
  'EC-DIRECT-001','failed','failed','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1',
  '{"refund":{"refunded":true}}','direct','Transferencia CUP',190.00,0.1600,
  now(),now(),'11111111-1111-4111-8111-111111111111','proof/direct.webp'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','22222222-2222-4222-8222-222222222222',
  'EC-WALLET-001','failed','failed','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2',
  '{"refund":{"refunded":true}}','wallet','Saldo de Tienda El Castillo',1.50,1.5000,
  now(),now(),NULL,NULL),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3','22222222-2222-4222-8222-222222222222',
  'EC-LEGACY-001','failed','failed','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb3',
  '{"refund":{"refunded":true}}','direct','Transferencia CUP',190.00,0.1600,
  now(),now(),'11111111-1111-4111-8111-111111111111','proof/direct.webp');

INSERT INTO public.wallet_transactions(user_id,order_id,kind,amount,currency,description)
VALUES ('22222222-2222-4222-8222-222222222222',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','purchase',1.5000,'USD','Compra original'),
       ('22222222-2222-4222-8222-222222222222',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3','refund',0.1600,'USD','Crédito histórico ya realizado');

-- A new refund of an externally paid order must not create wallet credit.
DO $test$
DECLARE v_result jsonb; v_count integer; v_notes text; v_response jsonb;
BEGIN
  v_result := public.refund_wallet_order_after_provider_refund(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
  );
  IF v_result->>'refunded' <> 'false'
     OR v_result->>'requires_manual_resolution' <> 'true'
     OR v_result->>'reason' <> 'external_payment_refund_requires_manual_resolution' THEN
    RAISE EXCEPTION 'External payment refund was not held for manual resolution: %',v_result;
  END IF;

  SELECT count(*) INTO v_count FROM public.wallet_transactions
  WHERE order_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1' AND kind='refund';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'Direct payment was automatically credited to the internal wallet';
  END IF;

  SELECT admin_notes,central_one_response INTO v_notes,v_response
  FROM public.orders WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  IF v_notes NOT LIKE '%Pendiente de devolver al cliente%'
     OR v_response->'external_payment_refund_review'->>'required' <> 'true'
     OR v_response->'external_payment_refund_review'->>'provider_refunded' <> 'true'
     OR v_response->'wallet_refund'->>'refunded' <> 'false' THEN
    RAISE EXCEPTION 'External refund manual-review metadata was not saved';
  END IF;

  v_result := public.refund_wallet_order_after_provider_refund(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'
  );
  IF v_result->>'already_processed' <> 'true' THEN
    RAISE EXCEPTION 'Repeated supplier poll did not return the existing manual case';
  END IF;

  SELECT count(*) INTO v_count FROM public.wallet_transactions
  WHERE order_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1' AND kind='refund';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'Repeated supplier poll created an internal wallet credit';
  END IF;
END;
$test$;

-- Wallet-funded orders keep the existing automatic refund behavior.
DO $test$
DECLARE v_result jsonb; v_amount numeric;
BEGIN
  v_result := public.refund_wallet_order_after_provider_refund(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2'
  );
  IF v_result->>'refunded' <> 'true' THEN
    RAISE EXCEPTION 'Wallet-funded order no longer receives an automatic refund: %',v_result;
  END IF;

  SELECT amount INTO v_amount FROM public.wallet_transactions
  WHERE order_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2' AND kind='refund';
  IF v_amount IS DISTINCT FROM 1.5000::numeric THEN
    RAISE EXCEPTION 'Wallet refund amount changed unexpectedly: %',v_amount;
  END IF;
END;
$test$;

-- Preserve a legacy direct-payment credit rather than reversing a customer's
-- balance or adding a second refund after the policy change.
DO $test$
DECLARE v_result jsonb; v_count integer;
BEGIN
  v_result := public.refund_wallet_order_after_provider_refund(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb3'
  );
  IF v_result->>'refunded' <> 'true'
     OR v_result->>'already_processed' <> 'true'
     OR v_result->>'reason' <> 'existing_direct_payment_wallet_credit_preserved' THEN
    RAISE EXCEPTION 'Existing direct-payment wallet credit was not preserved: %',v_result;
  END IF;

  SELECT count(*) INTO v_count FROM public.wallet_transactions
  WHERE order_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa3' AND kind='refund';
  IF v_count <> 1 THEN
    RAISE EXCEPTION 'Legacy refund was duplicated or removed';
  END IF;
END;
$test$;

SELECT 'PASS: external payments require manual/original-channel resolution; wallet purchases still refund automatically' AS integration_test;
SQL
