-- Atomic direct-checkout proof upload.
-- This migration is intentionally additive: the existing wallet/Coronas,
-- Central One, order-validation and submit_payment_proof functions remain intact.

CREATE TABLE IF NOT EXISTS private.direct_order_proof_uploads (
  order_id uuid PRIMARY KEY,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  object_path text NOT NULL UNIQUE,
  content_type text NOT NULL CHECK (content_type = 'image/webp'),
  file_size bigint NOT NULL CHECK (file_size BETWEEN 1 AND 5242880),
  state text NOT NULL DEFAULT 'ready' CHECK (state IN ('ready', 'attached')),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '24 hours'),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  attached_at timestamptz
);

ALTER TABLE private.direct_order_proof_uploads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE private.direct_order_proof_uploads FROM PUBLIC, anon, authenticated;

CREATE INDEX IF NOT EXISTS direct_order_proof_uploads_expiry_idx
  ON private.direct_order_proof_uploads (expires_at)
  WHERE state = 'ready';

CREATE OR REPLACE FUNCTION private.can_upload_direct_order_proof(p_object_path text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT auth.uid() IS NOT NULL
     AND EXISTS (
       SELECT 1
       FROM private.direct_order_proof_uploads d
       WHERE d.user_id = auth.uid()
         AND d.object_path = p_object_path
         AND d.state = 'ready'
         AND d.expires_at > now()
     );
$function$;

REVOKE ALL ON FUNCTION private.can_upload_direct_order_proof(text) FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT EXECUTE ON FUNCTION private.can_upload_direct_order_proof(text) TO authenticated;

CREATE OR REPLACE FUNCTION public.prepare_direct_order_proof(
  p_order_id uuid,
  p_content_type text,
  p_file_size bigint
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_order public.orders%rowtype;
  v_draft private.direct_order_proof_uploads%rowtype;
  v_object_path text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Debes iniciar sesión para preparar el comprobante.';
  END IF;

  IF p_order_id IS NULL THEN
    RAISE EXCEPTION 'No se pudo identificar este intento de compra. Actualiza la página y vuelve a intentarlo.';
  END IF;

  IF p_content_type IS DISTINCT FROM 'image/webp'
     OR p_file_size IS NULL
     OR p_file_size < 1
     OR p_file_size > 5242880 THEN
    RAISE EXCEPTION 'La captura preparada no es válida o supera el límite de 5 MB.';
  END IF;

  v_object_path := v_uid::text || '/' || p_order_id::text || '/' || p_order_id::text || '.webp';

  SELECT * INTO v_draft
  FROM private.direct_order_proof_uploads d
  WHERE d.order_id = p_order_id
    AND d.user_id = v_uid
  FOR UPDATE;

  IF FOUND AND v_draft.state = 'attached' THEN
    SELECT * INTO v_order
    FROM public.orders o
    WHERE o.id = p_order_id
      AND o.user_id = v_uid;

    IF FOUND AND v_order.proof_path = v_draft.object_path THEN
      RETURN jsonb_build_object(
        'order_id', p_order_id,
        'object_path', v_draft.object_path,
        'already_attached', true,
        'status', v_order.status,
        'order_code', v_order.order_code
      );
    END IF;

    RAISE EXCEPTION 'El intento ya fue utilizado y requiere revisión de la tienda.';
  END IF;

  SELECT * INTO v_order
  FROM public.orders o
  WHERE o.id = p_order_id
    AND o.user_id = v_uid
  FOR UPDATE;

  IF FOUND THEN
    IF v_order.payment_source <> 'direct'
       OR v_order.status <> 'pending'
       OR v_order.proof_path IS NOT NULL
       OR v_order.paid_at IS NOT NULL
       OR v_order.payment_confirmed_at IS NOT NULL
       OR v_order.central_one_order_id IS NOT NULL
       OR v_order.central_one_submitted_at IS NOT NULL
       OR v_order.central_one_idempotency_key IS NOT NULL
       OR coalesce(v_order.central_one_status, 'not_submitted') <> 'not_submitted' THEN
      RAISE EXCEPTION 'Este pedido ya tiene actividad o no admite otro comprobante.';
    END IF;
  ELSIF EXISTS (
    SELECT 1 FROM public.orders o WHERE o.id = p_order_id
  ) THEN
    RAISE EXCEPTION 'No se pudo reservar este identificador de compra.';
  END IF;

  INSERT INTO private.direct_order_proof_uploads (
    order_id, user_id, object_path, content_type, file_size,
    state, expires_at, updated_at
  )
  VALUES (
    p_order_id, v_uid, v_object_path, p_content_type, p_file_size,
    'ready', now() + interval '24 hours', now()
  )
  ON CONFLICT (order_id) DO UPDATE
  SET object_path = EXCLUDED.object_path,
      content_type = EXCLUDED.content_type,
      file_size = EXCLUDED.file_size,
      state = 'ready',
      expires_at = now() + interval '24 hours',
      updated_at = now()
  WHERE private.direct_order_proof_uploads.user_id = v_uid
    AND private.direct_order_proof_uploads.state = 'ready'
  RETURNING * INTO v_draft;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pudo reservar de forma segura la subida. Reintenta el mismo intento.';
  END IF;

  RETURN jsonb_build_object(
    'order_id', p_order_id,
    'object_path', v_draft.object_path,
    'already_attached', false,
    'expires_at', v_draft.expires_at
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.prepare_direct_order_proof(uuid, text, bigint) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.prepare_direct_order_proof(uuid, text, bigint) TO authenticated;

CREATE OR REPLACE FUNCTION public.create_direct_order_with_payment_proof(
  p_order_id uuid,
  p_product_id uuid,
  p_player_id text,
  p_player_name text,
  p_payment_method text,
  p_player_id_validation_token uuid,
  p_privacy_policy_version text,
  p_reference text,
  p_sender_phone text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_draft private.direct_order_proof_uploads%rowtype;
  v_order public.orders%rowtype;
  v_metadata jsonb;
  v_result jsonb;
  v_created boolean := false;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Debes iniciar sesión para enviar el comprobante.';
  END IF;

  IF p_order_id IS NULL
     OR p_product_id IS NULL
     OR p_player_id IS NULL
     OR length(btrim(p_player_id)) < 3
     OR length(btrim(p_player_id)) > 64
     OR p_payment_method IS NULL
     OR p_payment_method NOT IN ('Transferencia CUP', 'Saldo móvil', 'USDT') THEN
    RAISE EXCEPTION 'Los datos del pedido no son válidos.';
  END IF;

  SELECT * INTO v_draft
  FROM private.direct_order_proof_uploads d
  WHERE d.order_id = p_order_id
    AND d.user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No encontramos una preparación válida para este comprobante. Vuelve a adjuntar la captura.';
  END IF;

  IF v_draft.state = 'attached' THEN
    SELECT * INTO v_order
    FROM public.orders o
    WHERE o.id = p_order_id
      AND o.user_id = v_uid;

    IF FOUND AND v_order.proof_path = v_draft.object_path THEN
      RETURN jsonb_build_object(
        'order_id', v_order.id,
        'order_code', v_order.order_code,
        'status', v_order.status,
        'already_processed', true,
        'order_created', false
      );
    END IF;

    RAISE EXCEPTION 'Este intento ya fue procesado y no se puede reutilizar.';
  END IF;

  IF v_draft.state <> 'ready' OR v_draft.expires_at <= now() THEN
    RAISE EXCEPTION 'La preparación del comprobante caducó. Vuelve a adjuntar la captura.';
  END IF;

  SELECT so.metadata INTO v_metadata
  FROM storage.objects so
  WHERE so.bucket_id = 'payment-proofs'
    AND so.name = v_draft.object_path;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No encontramos la captura en el almacenamiento. No se creó ningún pedido; vuelve a subirla.';
  END IF;

  IF coalesce(v_metadata->>'mimetype', '') <> v_draft.content_type
     OR coalesce(v_metadata->>'size', '') !~ '^[0-9]+$'
     OR (v_metadata->>'size')::bigint IS DISTINCT FROM v_draft.file_size THEN
    RAISE EXCEPTION 'La captura almacenada no coincide con el archivo preparado. Vuelve a adjuntarla.';
  END IF;

  SELECT * INTO v_order
  FROM public.orders o
  WHERE o.id = p_order_id
    AND o.user_id = v_uid
  FOR UPDATE;

  IF FOUND THEN
    -- Legacy pending rows can be completed without creating a second order.
    IF v_order.payment_source <> 'direct'
       OR v_order.status <> 'pending'
       OR v_order.proof_path IS NOT NULL
       OR v_order.product_id IS DISTINCT FROM p_product_id
       OR v_order.player_id IS DISTINCT FROM btrim(p_player_id)
       OR v_order.payment_method IS DISTINCT FROM p_payment_method THEN
      RAISE EXCEPTION 'El pedido existente no coincide con los datos de esta compra.';
    END IF;
  ELSE
    IF EXISTS (SELECT 1 FROM public.orders o WHERE o.id = p_order_id) THEN
      RAISE EXCEPTION 'No se pudo utilizar este identificador de pedido.';
    END IF;

    INSERT INTO public.orders (
      id, user_id, product_id, player_id, player_name,
      payment_method, status, player_id_validation_token,
      privacy_consent_at, privacy_policy_version
    )
    VALUES (
      p_order_id, v_uid, p_product_id, btrim(p_player_id),
      nullif(btrim(coalesce(p_player_name, '')), ''),
      p_payment_method, 'pending', p_player_id_validation_token,
      now(), left(coalesce(p_privacy_policy_version, '2026-11-06-v1'), 64)
    );

    v_created := true;
  END IF;

  -- This existing function retains all current payment-reference, sender-phone,
  -- duplicate-payment, storage-path and status-transition validations.
  v_result := private.submit_payment_proof(
    p_order_id,
    v_draft.object_path,
    CASE WHEN p_payment_method IN ('Transferencia CUP', 'USDT') THEN p_reference ELSE NULL END,
    CASE WHEN p_payment_method = 'USDT' THEN NULL ELSE p_sender_phone END,
    NULL
  );

  UPDATE private.direct_order_proof_uploads
  SET state = 'attached',
      attached_at = now(),
      expires_at = now(),
      updated_at = now()
  WHERE order_id = p_order_id
    AND user_id = v_uid
    AND state = 'ready';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No se pudo confirmar la asociación del comprobante.';
  END IF;

  RETURN v_result || jsonb_build_object(
    'already_processed', false,
    'order_created', v_created
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.create_direct_order_with_payment_proof(uuid, uuid, text, text, text, uuid, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_direct_order_with_payment_proof(uuid, uuid, text, text, text, uuid, text, text, text) TO authenticated;

DROP POLICY IF EXISTS "Customers upload prepared direct proofs" ON storage.objects;
CREATE POLICY "Customers upload prepared direct proofs"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'payment-proofs'
  AND private.can_upload_direct_order_proof(name)
);

DROP POLICY IF EXISTS "Customers replace prepared direct proofs" ON storage.objects;
CREATE POLICY "Customers replace prepared direct proofs"
ON storage.objects
FOR UPDATE
TO authenticated
USING (
  bucket_id = 'payment-proofs'
  AND private.can_upload_direct_order_proof(name)
)
WITH CHECK (
  bucket_id = 'payment-proofs'
  AND private.can_upload_direct_order_proof(name)
);
