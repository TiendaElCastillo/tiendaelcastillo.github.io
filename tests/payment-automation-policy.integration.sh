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
CREATE TABLE IF NOT EXISTS public.payment_methods (
  name text,
  active boolean,
  instructions text
);
CREATE TABLE IF NOT EXISTS public.orders (
  id uuid,
  payment_method text,
  payment_submethod text,
  payment_source text,
  status text
);

-- Stub the exact private RPC signature as it exists after the CUP checkout
-- migrations. The migration under test must inject the EnZona recipient guard.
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
  IF true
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

-- Minimal definitions for the three PAGOxMOVIL functions whose generated
-- definitions are patched by the explicit-Transfermóvil migration.
CREATE OR REPLACE FUNCTION private.transfer_cup_reconcile_event(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
  v_order public.orders%rowtype;
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.orders o
    WHERE o.payment_method = 'Transferencia CUP'
      AND o.payment_source = 'direct'
      AND coalesce(o.payment_submethod, 'transfermovil') = 'transfermovil'
  ) THEN
    NULL;
  END IF;
  IF v_order.payment_method IS NULL
     OR coalesce(v_order.payment_submethod, 'transfermovil') IS DISTINCT FROM 'transfermovil' THEN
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
  IF NEW.payment_method IS DISTINCT FROM 'Transferencia CUP'
     OR coalesce(NEW.payment_submethod, 'transfermovil') <> 'transfermovil' THEN
    RETURN NEW;
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.claim_central_one_transfer_cup_order(p_order_id uuid, p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
AS $function$
DECLARE
  v_order public.orders%rowtype;
BEGIN
  IF v_order.payment_method IS DISTINCT FROM 'Transferencia CUP'
     OR coalesce(v_order.payment_submethod, 'transfermovil') <> 'transfermovil'
     OR v_order.status <> 'processing' THEN
    RETURN jsonb_build_object('claim_status','blocked');
  END IF;
  RETURN '{}'::jsonb;
END;
$function$;
SQL

psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261226140000_require_valid_enzona_receiver_details.sql
psql -v ON_ERROR_STOP=1 -f supabase/migrations/20261226142000_require_explicit_transfermovil_for_auto.sql

psql -v ON_ERROR_STOP=1 <<'SQL'
DO $test$
DECLARE
  v_def text;
BEGIN
  SELECT pg_get_functiondef(
    'private.create_direct_order_with_payment_proof(uuid,uuid,text,text,text,uuid,text,text,text,text)'::regprocedure
  ) INTO v_def;
  IF position('WHEN ''enzona'' THEN' in v_def) = 0
     OR position('pm.instructions ~* ''enzona''' in v_def) = 0
     OR position('m[oó]vil a confirmar' in v_def) = 0 THEN
    RAISE EXCEPTION 'EnZona receiver guard was not installed in the checkout RPC.';
  END IF;

  SELECT pg_get_functiondef('private.transfer_cup_reconcile_event(uuid)'::regprocedure) INTO v_def;
  IF position('o.payment_submethod = ''transfermovil''' in v_def) = 0
     OR position('coalesce(o.payment_submethod' in v_def) > 0
     OR position('v_order.payment_submethod IS DISTINCT FROM ''transfermovil''' in v_def) = 0 THEN
    RAISE EXCEPTION 'BANDEC reconciliation is not restricted to an explicit Transfermóvil submethod.';
  END IF;

  SELECT pg_get_functiondef('private.transfer_cup_reconcile_order_trigger()'::regprocedure) INTO v_def;
  IF position('NEW.payment_submethod IS DISTINCT FROM ''transfermovil''' in v_def) = 0
     OR position('coalesce(NEW.payment_submethod' in v_def) > 0 THEN
    RAISE EXCEPTION 'PAGOxMOVIL order trigger still treats a NULL submethod as Transfermóvil.';
  END IF;

  SELECT pg_get_functiondef('public.claim_central_one_transfer_cup_order(uuid,uuid)'::regprocedure) INTO v_def;
  IF position('v_order.payment_submethod IS DISTINCT FROM ''transfermovil''' in v_def) = 0
     OR position('coalesce(v_order.payment_submethod' in v_def) > 0 THEN
    RAISE EXCEPTION 'BANDEC Central One claim still treats a NULL submethod as Transfermóvil.';
  END IF;
END;
$test$;

SELECT 'PASS: EnZona receiver/mobile guard and explicit Transfermóvil-only SQL guards installed' AS integration_test;
SQL
