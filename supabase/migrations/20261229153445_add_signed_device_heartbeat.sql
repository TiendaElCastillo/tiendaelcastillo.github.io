-- Verify that the paired Android reader can reach production even when no
-- payment notices are waiting. This heartbeat never creates or confirms a
-- payment and is rate-limited by the reader to one call every four minutes.
CREATE OR REPLACE FUNCTION public.ete_cubacel_device_heartbeat(
  p_device_id uuid,
  p_nonce uuid,
  p_fingerprint text,
  p_created_at timestamptz
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_rows integer;
  v_now timestamptz := now();
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  IF p_device_id IS NULL OR p_nonce IS NULL
     OR p_fingerprint IS NULL OR p_fingerprint !~ '^[a-f0-9]{64}$'
     OR p_created_at IS NULL
     OR abs(extract(epoch FROM (v_now - p_created_at))) > 300 THEN
    RAISE EXCEPTION 'La comprobación del lector no es válida o ha caducado.';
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
    RETURN jsonb_build_object(
      'ok',true,
      'active',true,
      'duplicate',true,
      'last_seen_at',v_device.last_seen_at
    );
  END IF;

  UPDATE private.ete_cubacel_devices
  SET last_seen_at = v_now
  WHERE id = p_device_id AND status = 'active';

  RETURN jsonb_build_object(
    'ok',true,
    'active',true,
    'duplicate',false,
    'last_seen_at',v_now
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.ete_cubacel_device_heartbeat(uuid,uuid,text,timestamptz)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_device_heartbeat(uuid,uuid,text,timestamptz)
  TO service_role;
