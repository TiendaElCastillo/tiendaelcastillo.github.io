-- Admin-only listing for registered Cubacel readers. Public API access is service-role only.
CREATE OR REPLACE FUNCTION public.ete_cubacel_list_devices(p_admin_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF coalesce(auth.jwt()->>'role','') <> 'service_role' THEN
    RAISE EXCEPTION 'Operación interna no autorizada.';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles
    WHERE id = p_admin_id AND role = 'admin'
  ) THEN
    RAISE EXCEPTION 'Solo el administrador puede consultar los lectores.';
  END IF;

  RETURN coalesce((
    SELECT jsonb_agg(
      jsonb_build_object(
        'device_id', d.id,
        'fingerprint', d.fingerprint,
        'status', d.status,
        'paired_at', d.paired_at,
        'last_seen_at', d.last_seen_at,
        'revoked_at', d.revoked_at
      )
      ORDER BY d.paired_at DESC
    )
    FROM private.ete_cubacel_devices d
  ), '[]'::jsonb);
END;
$function$;

REVOKE ALL ON FUNCTION public.ete_cubacel_list_devices(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.ete_cubacel_list_devices(uuid) TO service_role;
