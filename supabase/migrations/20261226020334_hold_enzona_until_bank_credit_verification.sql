-- EnZona notifications identify amount and operation reference, but do not
-- identify the beneficiary card. Keep the signed notice for diagnostics and
-- manual review; do not confirm the order or dispatch a provider purchase until
-- an independent bank-credit signal is implemented and verified.
BEGIN;

CREATE OR REPLACE FUNCTION private.enzona_cup_reconcile_event(p_event_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_event private.enzona_cup_events%rowtype;
  v_device_active boolean;
BEGIN
  SELECT * INTO v_event
  FROM private.enzona_cup_events
  WHERE id = p_event_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Evento EnZona no encontrado.';
  END IF;

  IF v_event.status <> 'pending' THEN
    RETURN jsonb_build_object(
      'status', v_event.status,
      'order_id', v_event.candidate_order_id,
      'credit_verified', false,
      'reason', coalesce(v_event.match_reason, 'event_not_pending')
    );
  END IF;

  SELECT EXISTS (
    SELECT 1
    FROM private.ete_cubacel_devices d
    WHERE d.id = v_event.device_id
      AND d.status = 'active'
  ) INTO v_device_active;

  IF NOT v_device_active THEN
    UPDATE private.enzona_cup_events
    SET status = 'rejected',
        match_reason = 'device_revoked_before_match',
        last_attempt_at = now()
    WHERE id = p_event_id
      AND status = 'pending';

    INSERT INTO private.enzona_cup_audit(event_id, device_id, action, reason)
    VALUES (
      p_event_id,
      v_event.device_id,
      'event_rejected',
      'device_revoked_before_match'
    );

    RETURN jsonb_build_object(
      'status', 'rejected',
      'reason', 'device_revoked_before_match',
      'credit_verified', false
    );
  END IF;

  -- The observed EnZona SMS contains an amount and operation reference, but no
  -- destination card/account. The notification phone can be a worker's phone,
  -- so amount + reference alone cannot prove that the merchant's bank account
  -- received the funds. Never mark the event matched from this SMS alone.
  IF v_event.match_reason IS DISTINCT FROM 'awaiting_independent_bank_credit_confirmation' THEN
    INSERT INTO private.enzona_cup_audit(
      event_id,
      device_id,
      action,
      reason,
      details
    )
    VALUES (
      p_event_id,
      v_event.device_id,
      'event_held_for_bank_credit_verification',
      'enzona_sms_does_not_identify_beneficiary_account',
      jsonb_build_object(
        'amount_cup', v_event.amount,
        'transaction_reference', v_event.transaction_reference,
        'credit_verified', false
      )
    );
  END IF;

  UPDATE private.enzona_cup_events
  SET last_attempt_at = now(),
      candidate_order_id = NULL,
      matched_at = NULL,
      match_reason = 'awaiting_independent_bank_credit_confirmation'
  WHERE id = p_event_id
    AND status = 'pending';

  RETURN jsonb_build_object(
    'status', 'pending',
    'reason', 'awaiting_independent_bank_credit_confirmation',
    'credit_verified', false,
    'message', 'El aviso EnZona se guardó, pero no confirma el abono a la cuenta de la tienda.'
  );
END;
$function$;

-- Defense in depth: even if an event is manually or accidentally marked
-- matched by older code, the automated claim path cannot dispatch it.
CREATE OR REPLACE FUNCTION public.claim_central_one_enzona_order(
  p_order_id uuid,
  p_event_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.jwt()->>'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  RETURN jsonb_build_object(
    'claim_status', 'blocked',
    'code', 'enzona_bank_credit_not_verified',
    'message', 'EnZona requiere una señal independiente del abono bancario antes de autorizar la recarga.'
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.enzona_cup_reconcile_event(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION private.enzona_cup_reconcile_event(uuid) TO service_role;

REVOKE ALL ON FUNCTION public.claim_central_one_enzona_order(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_central_one_enzona_order(uuid, uuid) TO service_role;

COMMIT;
