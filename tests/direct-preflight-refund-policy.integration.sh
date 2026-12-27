#!/usr/bin/env bash
set -euo pipefail

: "${PGHOST:=localhost}"
: "${PGPORT:=5432}"
: "${PGUSER:=postgres}"
: "${PGPASSWORD:=postgres}"
: "${PGDATABASE:=postgres}"
export PGHOST PGPORT PGUSER PGPASSWORD PGDATABASE

TEST_DATABASE="direct_preflight_refund_policy_test"
export PGDATABASE=postgres
dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true
createdb "$TEST_DATABASE"
export PGDATABASE="$TEST_DATABASE"
trap 'dropdb --if-exists "$TEST_DATABASE" >/dev/null 2>&1 || true' EXIT

psql -v ON_ERROR_STOP=1 <<'SQL'
CREATE SCHEMA IF NOT EXISTS public;

CREATE TABLE public.orders (
  id uuid PRIMARY KEY,
  user_id uuid NOT NULL,
  order_code text NOT NULL,
  status text NOT NULL,
  payment_source text NOT NULL,
  payment_method text NOT NULL,
  price numeric(12,2) NOT NULL,
  wallet_refund_amount numeric(12,4),
  central_one_status text NOT NULL,
  central_one_error_code text,
  central_one_error_message text,
  central_one_checked_at timestamptz,
  central_one_response jsonb NOT NULL DEFAULT '{}'::jsonb,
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

-- Simplified pre-migration implementation. The direct branch intentionally
-- mirrors the risky production path that credited external payments to wallet.
CREATE OR REPLACE FUNCTION public.admin_cancel_preflight_blocked_order(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  v_order public.orders%rowtype;
  v_refund_amount numeric(12,2);
  v_refund public.wallet_transactions%rowtype;
BEGIN
  SELECT * INTO v_order FROM public.orders WHERE id=p_order_id FOR UPDATE;
  if not found then
    raise exception 'No encontramos ese pedido.';
  end if;
  IF v_order.status <> 'processing' THEN RAISE EXCEPTION 'Estado no válido'; END IF;

  IF v_order.payment_source = 'wallet' THEN
    v_refund_amount := v_order.price;
  ELSIF v_order.payment_source = 'direct' THEN
    v_refund_amount := v_order.wallet_refund_amount;
  ELSE
    RAISE EXCEPTION 'Origen de pago no válido';
  END IF;

  INSERT INTO public.wallet_transactions(user_id,order_id,kind,amount,currency,description)
  VALUES(v_order.user_id,p_order_id,'refund',v_refund_amount,'USD','Reembolso previo al proveedor')
  ON CONFLICT (order_id) WHERE kind='refund' DO NOTHING;

  SELECT * INTO v_refund FROM public.wallet_transactions
  WHERE order_id=p_order_id AND kind='refund';

  UPDATE public.orders
  SET status='cancelled',
      central_one_status='cancelled',
      central_one_error_code='admin_cancelled_before_provider',
      central_one_response=coalesce(central_one_response,'{}'::jsonb)
        || jsonb_build_object('wallet_refund',jsonb_build_object(
          'refunded',true,'credited_amount',v_refund.amount,'currency','USD')),
      admin_notes=concat_ws(E'\n',nullif(admin_notes,''),'Saldo devuelto a Coronas.')
  WHERE id=p_order_id;

  RETURN jsonb_build_object(
    'ok',true,'status','cancelled','automatic_refund',true,
    'refunded',true,'credited_amount',v_refund.amount
  );
END;
$function$;
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261227133000_require_original_channel_for_preflight_direct_refunds.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO public.orders(
 id,user_id,order_code,status,payment_source,payment_method,price,
 wallet_refund_amount,central_one_status
)
VALUES
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1','22222222-2222-4222-8222-222222222222',
  'EC-DIRECT-PREFLIGHT','processing','direct','Transferencia CUP',190.00,0.1600,'retryable'),
 ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2','22222222-2222-4222-8222-222222222222',
  'EC-WALLET-PREFLIGHT','processing','wallet','Saldo de Tienda El Castillo',1.50,1.5000,'retryable');

-- Direct CUP payment: cancel and queue original-channel repayment, never credit Coronas.
DO $test$
DECLARE v_result jsonb; v_count integer; v_response jsonb;
BEGIN
  v_result := public.admin_cancel_preflight_blocked_order('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1');
  IF v_result->>'refunded' <> 'false'
     OR v_result->>'automatic_refund' <> 'false'
     OR v_result->>'requires_manual_resolution' <> 'true'
     OR v_result->>'reason' <> 'external_payment_refund_requires_manual_resolution' THEN
    RAISE EXCEPTION 'Direct preflight payment was not held for original-channel repayment: %',v_result;
  END IF;

  SELECT count(*) INTO v_count FROM public.wallet_transactions
  WHERE order_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1' AND kind='refund';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'Direct preflight payment was credited to Coronas without consent';
  END IF;

  SELECT central_one_response INTO v_response
  FROM public.orders WHERE id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1';
  IF v_response->'external_payment_refund_review'->>'required' <> 'true'
     OR v_response->'external_payment_refund_review'->>'provider_refunded' <> 'false'
     OR v_response->'external_payment_refund_review'->>'status' <> 'pending'
     OR v_response->'external_payment_refund_review'->>'original_payment_method' <> 'Transferencia CUP'
     OR v_response->'wallet_refund'->>'refunded' <> 'false' THEN
    RAISE EXCEPTION 'Direct preflight repayment state was not saved';
  END IF;

  v_result := public.admin_cancel_preflight_blocked_order('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1');
  IF v_result->>'already_processed' <> 'true' THEN
    RAISE EXCEPTION 'Repeated direct preflight action is not idempotent';
  END IF;

  SELECT count(*) INTO v_count FROM public.wallet_transactions
  WHERE order_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1' AND kind='refund';
  IF v_count <> 0 THEN
    RAISE EXCEPTION 'Repeated direct preflight action created a wallet credit';
  END IF;
END;
$test$;

-- Wallet-funded orders retain the existing automatic refund behavior.
DO $test$
DECLARE v_result jsonb; v_count integer; v_amount numeric;
BEGIN
  v_result := public.admin_cancel_preflight_blocked_order('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2');
  IF v_result->>'refunded' <> 'true' OR v_result->>'automatic_refund' <> 'true' THEN
    RAISE EXCEPTION 'Wallet-funded preflight refund was disabled: %',v_result;
  END IF;
  SELECT count(*),max(amount) INTO v_count,v_amount
  FROM public.wallet_transactions
  WHERE order_id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2' AND kind='refund';
  IF v_count <> 1 OR v_amount IS DISTINCT FROM 1.5000::numeric THEN
    RAISE EXCEPTION 'Wallet refund amount or idempotency changed';
  END IF;
END;
$test$;

SELECT 'PASS: direct preflight payments do not become wallet credits; wallet-funded orders still refund automatically' AS integration_test;
SQL
