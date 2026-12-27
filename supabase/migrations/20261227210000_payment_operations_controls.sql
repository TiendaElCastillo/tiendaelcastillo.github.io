-- Private emergency control for all new Central One dispatches.
-- Status refreshes for orders already submitted remain available while paused.

CREATE TABLE IF NOT EXISTS private.central_one_dispatch_control (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton IS TRUE),
  paused boolean NOT NULL DEFAULT false,
  reason text,
  updated_by uuid REFERENCES public.profiles(id) ON DELETE SET NULL,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT central_one_dispatch_control_reason_check CHECK (
    (paused IS TRUE AND length(btrim(coalesce(reason, ''))) BETWEEN 5 AND 300)
    OR (paused IS FALSE AND reason IS NULL)
  )
);

INSERT INTO private.central_one_dispatch_control(singleton, paused, reason)
VALUES (true, false, NULL)
ON CONFLICT (singleton) DO NOTHING;

ALTER TABLE private.central_one_dispatch_control ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.central_one_dispatch_control FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS private.central_one_dispatch_control_audit (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  paused boolean NOT NULL,
  reason text,
  changed_by uuid NOT NULL REFERENCES public.profiles(id),
  changed_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT central_one_dispatch_control_audit_reason_check CHECK (
    (paused IS TRUE AND length(btrim(coalesce(reason, ''))) BETWEEN 5 AND 300)
    OR (paused IS FALSE AND reason IS NULL)
  )
);

ALTER TABLE private.central_one_dispatch_control_audit ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.central_one_dispatch_control_audit FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.central_one_dispatch_control_get(p_admin_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_control private.central_one_dispatch_control%ROWTYPE;
BEGIN
  IF coalesce(auth.jwt()->>'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Acceso interno no autorizado.' USING ERRCODE = '42501';
  END IF;

  IF p_admin_id IS NOT NULL AND NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = p_admin_id
      AND p.role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Se requiere una cuenta administradora válida.' USING ERRCODE = '42501';
  END IF;

  SELECT *
  INTO v_control
  FROM private.central_one_dispatch_control
  WHERE singleton IS TRUE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'El control global de despacho no está inicializado.';
  END IF;

  RETURN jsonb_build_object(
    'paused', v_control.paused,
    'reason', v_control.reason,
    'updated_by', v_control.updated_by,
    'updated_at', v_control.updated_at
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.central_one_dispatch_control_set(
  p_admin_id uuid,
  p_paused boolean,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_reason text := nullif(btrim(coalesce(p_reason, '')), '');
  v_control private.central_one_dispatch_control%ROWTYPE;
BEGIN
  IF coalesce(auth.jwt()->>'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Acceso interno no autorizado.' USING ERRCODE = '42501';
  END IF;

  IF p_admin_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = p_admin_id
      AND p.role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Se requiere una cuenta administradora válida.' USING ERRCODE = '42501';
  END IF;

  IF p_paused IS NULL THEN
    RAISE EXCEPTION 'Debes indicar si el despacho queda pausado.';
  END IF;

  IF p_paused IS TRUE AND (v_reason IS NULL OR length(v_reason) NOT BETWEEN 5 AND 300) THEN
    RAISE EXCEPTION 'Al pausar el despacho debes explicar el motivo (entre 5 y 300 caracteres).';
  END IF;

  IF p_paused IS FALSE THEN
    v_reason := NULL;
  END IF;

  INSERT INTO private.central_one_dispatch_control(
    singleton, paused, reason, updated_by, updated_at
  )
  VALUES (true, p_paused, v_reason, p_admin_id, now())
  ON CONFLICT (singleton) DO UPDATE
  SET paused = EXCLUDED.paused,
      reason = EXCLUDED.reason,
      updated_by = EXCLUDED.updated_by,
      updated_at = EXCLUDED.updated_at
  RETURNING * INTO v_control;

  INSERT INTO private.central_one_dispatch_control_audit(
    paused, reason, changed_by, changed_at
  )
  VALUES (v_control.paused, v_control.reason, p_admin_id, v_control.updated_at);

  RETURN jsonb_build_object(
    'paused', v_control.paused,
    'reason', v_control.reason,
    'updated_by', v_control.updated_by,
    'updated_at', v_control.updated_at
  );
END;
$function$;

-- Admin-only, recent and bounded ETECSA event history.
-- The function deliberately returns only the last four digits of sender_phone
-- and no SMS text, complete phone number, notification payload or device secret.
CREATE OR REPLACE FUNCTION public.ete_cubacel_list_events(p_admin_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.jwt()->>'role', '') <> 'service_role' THEN
    RAISE EXCEPTION 'Acceso interno no autorizado.' USING ERRCODE = '42501';
  END IF;

  IF p_admin_id IS NULL OR NOT EXISTS (
    SELECT 1
    FROM public.profiles p
    WHERE p.id = p_admin_id
      AND p.role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Se requiere una cuenta administradora válida.' USING ERRCODE = '42501';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(
      jsonb_build_object(
        'event_id', recent.id,
        'amount', recent.amount,
        'currency', recent.currency,
        'sender_last4', right(regexp_replace(coalesce(recent.sender_phone, ''), '[^0-9]', '', 'g'), 4),
        'posted_at', recent.posted_at,
        'received_at', recent.received_at,
        'status', recent.status,
        'match_reason', left(coalesce(recent.match_reason, ''), 160),
        'order_id', recent.matched_order_id,
        'order_code', recent.order_code,
        'order_status', recent.order_status,
        'last_attempt_at', recent.last_attempt_at
      )
      ORDER BY recent.received_at DESC NULLS LAST
    )
    FROM (
      SELECT
        e.id,
        e.amount,
        e.currency,
        e.sender_phone,
        e.posted_at,
        e.received_at,
        e.status,
        e.match_reason,
        e.matched_order_id,
        e.last_attempt_at,
        o.order_code,
        o.status AS order_status
      FROM private.ete_cubacel_events e
      LEFT JOIN public.orders o ON o.id = e.matched_order_id
      ORDER BY e.received_at DESC NULLS LAST
      LIMIT 100
    ) recent
  ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.central_one_dispatch_control_get(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.central_one_dispatch_control_set(uuid, boolean, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.ete_cubacel_list_events(uuid) FROM PUBLIC, anon, authenticated;

GRANT EXECUTE ON FUNCTION public.central_one_dispatch_control_get(uuid) TO service_role;
GRANT EXECUTE ON FUNCTION public.central_one_dispatch_control_set(uuid, boolean, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_list_events(uuid) TO service_role;
