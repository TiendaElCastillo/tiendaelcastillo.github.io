-- Device-scoped financial dashboard; no payment or dispatch rules are changed.
CREATE OR REPLACE FUNCTION public.ete_cubacel_device_heartbeat(
  p_device_id uuid,p_nonce uuid,p_fingerprint text,p_created_at timestamptz
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE v_device private.ete_cubacel_devices%rowtype; v_rows integer; v_now timestamptz:=now();
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN RAISE EXCEPTION 'Operación interna no autorizada.'; END IF;
  IF p_device_id IS NULL OR p_nonce IS NULL OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_created_at IS NULL OR abs(extract(epoch FROM (v_now-p_created_at)))>300 THEN
    RAISE EXCEPTION 'La comprobación del lector no es válida o ha caducado.';
  END IF;
  SELECT * INTO v_device FROM private.ete_cubacel_devices
  WHERE id=p_device_id AND status='active' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'El lector no está emparejado o fue revocado.'; END IF;
  INSERT INTO private.ete_cubacel_nonces(device_id,nonce,fingerprint)
  VALUES(p_device_id,p_nonce,p_fingerprint) ON CONFLICT DO NOTHING;
  GET DIAGNOSTICS v_rows=ROW_COUNT;
  IF v_rows=0 THEN RETURN jsonb_build_object('ok',true,'active',true,'duplicate',true,'last_seen_at',v_device.last_seen_at); END IF;
  UPDATE private.ete_cubacel_devices SET last_seen_at=v_now WHERE id=p_device_id AND status='active';
  RETURN jsonb_build_object('ok',true,'active',true,'duplicate',false,'last_seen_at',v_now);
END;
$function$;

CREATE OR REPLACE FUNCTION public.ete_cubacel_device_financial_summary(
  p_device_id uuid,p_from_ms bigint,p_to_ms bigint,p_limit integer DEFAULT 100
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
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
      count(*) FILTER(WHERE e.status IN ('pending','awaiting_credit_verification'))::integer AS pending_count,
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
$function$;

REVOKE ALL ON FUNCTION public.ete_cubacel_device_heartbeat(uuid,uuid,text,timestamptz) FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.ete_cubacel_device_financial_summary(uuid,bigint,bigint,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_device_heartbeat(uuid,uuid,text,timestamptz) TO service_role;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_device_financial_summary(uuid,bigint,bigint,integer) TO service_role;
