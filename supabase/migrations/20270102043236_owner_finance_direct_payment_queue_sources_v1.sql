CREATE OR REPLACE FUNCTION owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl(
  p_admin_id uuid,
  p_limit integer DEFAULT 100,
  p_offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_total bigint;
  v_orders jsonb;
  v_ete_events jsonb;
  v_transfer_events jsonb;
  v_has_more boolean;
BEGIN
  -- Only the Edge Function's server-held service_role JWT may call this API.
  -- Function EXECUTE is also revoked from PUBLIC, anon and authenticated.
  IF coalesce(auth.jwt() ->> 'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'not authorized' USING ERRCODE = '42501';
  END IF;

  -- Revalidate current server-controlled authorization on every read.
  IF p_admin_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.profiles AS profile
    WHERE profile.id = p_admin_id
      AND profile.role = 'admin'
  ) THEN
    RAISE EXCEPTION 'admin authorization required' USING ERRCODE = '42501';
  END IF;

  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 200
     OR p_offset IS NULL OR p_offset < 0 OR p_offset > 10000 THEN
    RAISE EXCEPTION 'invalid page bounds' USING ERRCODE = '22023';
  END IF;

  SELECT count(*)
  INTO v_total
  FROM public.orders AS order_row
  LEFT JOIN private.ete_cubacel_events AS ete
    ON ete.id = order_row.payment_confirmation_event_id
     AND order_row.payment_confirmation_source = 'ete_cubacel'
  LEFT JOIN private.transfer_cup_events AS transfer_event
    ON transfer_event.id = order_row.payment_confirmation_transfer_event_id
     AND order_row.payment_confirmation_source = 'transfermovil'
  WHERE order_row.payment_confirmation_source IN ('ete_cubacel', 'transfermovil');

  v_has_more := v_total > (p_offset::bigint + p_limit::bigint);

  WITH candidate_rows AS (
    SELECT
      order_row.id,
      coalesce(
        ete.posted_at,
        transfer_event.posted_at,
        order_row.payment_confirmed_at,
        order_row.created_at
      ) AS sort_at
    FROM public.orders AS order_row
    LEFT JOIN private.ete_cubacel_events AS ete
      ON ete.id = order_row.payment_confirmation_event_id
     AND order_row.payment_confirmation_source = 'ete_cubacel'
    LEFT JOIN private.transfer_cup_events AS transfer_event
      ON transfer_event.id = order_row.payment_confirmation_transfer_event_id
     AND order_row.payment_confirmation_source = 'transfermovil'
    WHERE order_row.payment_confirmation_source IN ('ete_cubacel', 'transfermovil')
  ),
  page AS (
    SELECT candidate_rows.id
    FROM candidate_rows
    ORDER BY candidate_rows.sort_at DESC NULLS LAST, candidate_rows.id DESC
    LIMIT p_limit
    OFFSET p_offset
  )
  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', order_row.id,
        'status', order_row.status,
        'central_one_status', order_row.central_one_status,
        'central_one_order_id', order_row.central_one_order_id,
        'central_one_reference_code', order_row.central_one_reference_code,
        'central_one_request_id', order_row.central_one_request_id,
        'central_one_checked_at', order_row.central_one_checked_at,
        'created_at', order_row.created_at,
        'payment_confirmed_at', order_row.payment_confirmed_at,
        'order_code', order_row.order_code,
        'price', order_row.price,
        'payment_source', order_row.payment_source,
        'payment_method', order_row.payment_method,
        'payment_submethod', order_row.payment_submethod,
        'payment_confirmed_by', order_row.payment_confirmed_by,
        'proof_path', order_row.proof_path,
        'payment_reference', order_row.payment_reference,
        'payment_sender_phone', order_row.payment_sender_phone,
        'payment_reported_amount', order_row.payment_reported_amount,
        'player_id_validated', order_row.player_id_validated,
        'player_id_validated_at', order_row.player_id_validated_at,
        'payment_confirmation_source', order_row.payment_confirmation_source,
        'payment_confirmation_event_id', order_row.payment_confirmation_event_id,
        'payment_confirmation_transfer_event_id', order_row.payment_confirmation_transfer_event_id,
        'payment_confirmation_enzona_event_id', order_row.payment_confirmation_enzona_event_id
      )
      ORDER BY page.id
    ),
    '[]'::jsonb
  )
  INTO v_orders
  FROM page
  JOIN public.orders AS order_row ON order_row.id = page.id;

  WITH candidate_rows AS (
    SELECT
      order_row.id,
      coalesce(
        ete.posted_at,
        transfer_event.posted_at,
        order_row.payment_confirmed_at,
        order_row.created_at
      ) AS sort_at
    FROM public.orders AS order_row
    LEFT JOIN private.ete_cubacel_events AS ete
      ON ete.id = order_row.payment_confirmation_event_id
     AND order_row.payment_confirmation_source = 'ete_cubacel'
    LEFT JOIN private.transfer_cup_events AS transfer_event
      ON transfer_event.id = order_row.payment_confirmation_transfer_event_id
     AND order_row.payment_confirmation_source = 'transfermovil'
    WHERE order_row.payment_confirmation_source IN ('ete_cubacel', 'transfermovil')
  ),
  page AS (
    SELECT candidate_rows.id
    FROM candidate_rows
    ORDER BY candidate_rows.sort_at DESC NULLS LAST, candidate_rows.id DESC
    LIMIT p_limit
    OFFSET p_offset
  )
  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', event_row.id,
        'status', event_row.status,
        'matched_order_id', event_row.matched_order_id,
        'sender', event_row.sender,
        'amount', event_row.amount,
        'currency', event_row.currency,
        'posted_at', event_row.posted_at,
        'received_at', event_row.received_at,
        'sender_phone', event_row.sender_phone
      )
    ),
    '[]'::jsonb
  )
  INTO v_ete_events
  FROM page
  JOIN public.orders AS order_row ON order_row.id = page.id
  JOIN private.ete_cubacel_events AS event_row
    ON event_row.id = order_row.payment_confirmation_event_id
  WHERE order_row.payment_confirmation_source = 'ete_cubacel';

  WITH candidate_rows AS (
    SELECT
      order_row.id,
      coalesce(
        ete.posted_at,
        transfer_event.posted_at,
        order_row.payment_confirmed_at,
        order_row.created_at
      ) AS sort_at
    FROM public.orders AS order_row
    LEFT JOIN private.ete_cubacel_events AS ete
      ON ete.id = order_row.payment_confirmation_event_id
     AND order_row.payment_confirmation_source = 'ete_cubacel'
    LEFT JOIN private.transfer_cup_events AS transfer_event
      ON transfer_event.id = order_row.payment_confirmation_transfer_event_id
     AND order_row.payment_confirmation_source = 'transfermovil'
    WHERE order_row.payment_confirmation_source IN ('ete_cubacel', 'transfermovil')
  ),
  page AS (
    SELECT candidate_rows.id
    FROM candidate_rows
    ORDER BY candidate_rows.sort_at DESC NULLS LAST, candidate_rows.id DESC
    LIMIT p_limit
    OFFSET p_offset
  )
  SELECT coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', event_row.id,
        'status', event_row.status,
        'candidate_order_id', event_row.candidate_order_id,
        'source_sender', event_row.source_sender,
        'amount', event_row.amount,
        'currency', event_row.currency,
        'transaction_reference', event_row.transaction_reference,
        'credit_verified_at', event_row.credit_verified_at,
        'bank_credit_event_ref', event_row.bank_credit_event_ref,
        'posted_at', event_row.posted_at,
        'received_at', event_row.received_at,
        'sender_phone', event_row.sender_phone
      )
    ),
    '[]'::jsonb
  )
  INTO v_transfer_events
  FROM page
  JOIN public.orders AS order_row ON order_row.id = page.id
  JOIN private.transfer_cup_events AS event_row
    ON event_row.id = order_row.payment_confirmation_transfer_event_id
  WHERE order_row.payment_confirmation_source = 'transfermovil';

  RETURN jsonb_build_object(
    'orders', v_orders,
    'ete_events', v_ete_events,
    'transfer_events', v_transfer_events,
    'has_more', v_has_more
  );
END
$function$;

-- The sensitive implementation lives in a dedicated, non-exposed schema.
-- service_role may resolve and execute this one function but has no direct
-- SELECT privilege on either source inbox.
CREATE SCHEMA IF NOT EXISTS owner_finance_private AUTHORIZATION postgres;
REVOKE ALL ON SCHEMA owner_finance_private FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA owner_finance_private TO service_role;
REVOKE ALL ON FUNCTION owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl(uuid, integer, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl(uuid, integer, integer)
  TO service_role;

-- PostgREST exposes only this SECURITY INVOKER wrapper in public. It has no
-- extra privileges; its caller must already be service_role and the isolated
-- implementation rechecks the service JWT and current admin profile.
CREATE OR REPLACE FUNCTION public.owner_finance_direct_payment_queue_sources_v1(
  p_admin_id uuid,
  p_limit integer DEFAULT 100,
  p_offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT owner_finance_private.owner_finance_direct_payment_queue_sources_v1_impl($1, $2, $3);
$function$;

REVOKE ALL ON FUNCTION public.owner_finance_direct_payment_queue_sources_v1(uuid, integer, integer)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.owner_finance_direct_payment_queue_sources_v1(uuid, integer, integer)
  TO service_role;
