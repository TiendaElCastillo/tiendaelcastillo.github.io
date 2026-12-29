CREATE TABLE IF NOT EXISTS private.ete_cubacel_heartbeat_nonces (
  device_id uuid NOT NULL REFERENCES private.ete_cubacel_devices(id) ON DELETE CASCADE,
  nonce uuid NOT NULL,
  client_time_ms bigint NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (device_id, nonce)
);

CREATE INDEX IF NOT EXISTS ete_cubacel_heartbeat_nonces_created_at_idx
  ON private.ete_cubacel_heartbeat_nonces(created_at);

REVOKE ALL ON TABLE private.ete_cubacel_heartbeat_nonces
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.ete_cubacel_record_device_heartbeat(
  p_device_id uuid,
  p_nonce uuid,
  p_client_time_ms bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_device private.ete_cubacel_devices%rowtype;
  v_inserted integer := 0;
  v_last_seen_at timestamptz;
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;

  IF p_device_id IS NULL OR p_nonce IS NULL OR p_client_time_ms IS NULL OR p_client_time_ms <= 0 THEN
    RAISE EXCEPTION 'El latido firmado no contiene datos válidos.';
  END IF;

  IF abs(extract(epoch FROM (
    now() - to_timestamp(p_client_time_ms::double precision / 1000.0)
  ))) > 300 THEN
    RAISE EXCEPTION 'El latido firmado está fuera de la ventana temporal permitida.';
  END IF;

  SELECT * INTO v_device
  FROM private.ete_cubacel_devices
  WHERE id = p_device_id
  FOR UPDATE;

  IF NOT FOUND OR v_device.status IS DISTINCT FROM 'active' THEN
    RAISE EXCEPTION 'El lector no está emparejado o fue revocado.';
  END IF;

  DELETE FROM private.ete_cubacel_heartbeat_nonces
  WHERE created_at < now() - interval '7 days';

  INSERT INTO private.ete_cubacel_heartbeat_nonces(device_id, nonce, client_time_ms)
  VALUES (p_device_id, p_nonce, p_client_time_ms)
  ON CONFLICT (device_id, nonce) DO NOTHING;

  GET DIAGNOSTICS v_inserted = ROW_COUNT;

  IF v_inserted = 0 THEN
    RETURN jsonb_build_object(
      'accepted', true,
      'duplicate', true,
      'status', 'active',
      'last_seen_at', v_device.last_seen_at
    );
  END IF;

  UPDATE private.ete_cubacel_devices
  SET last_seen_at = now()
  WHERE id = p_device_id
  RETURNING last_seen_at INTO v_last_seen_at;

  INSERT INTO private.ete_cubacel_audit(device_id, action, reason, details)
  VALUES (
    p_device_id,
    'device_heartbeat',
    'signed_device_presence',
    jsonb_build_object(
      'nonce', p_nonce,
      'client_time_ms', p_client_time_ms
    )
  );

  RETURN jsonb_build_object(
    'accepted', true,
    'duplicate', false,
    'status', 'active',
    'last_seen_at', v_last_seen_at
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.ete_cubacel_record_device_heartbeat(uuid,uuid,bigint)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_record_device_heartbeat(uuid,uuid,bigint)
  TO service_role;
