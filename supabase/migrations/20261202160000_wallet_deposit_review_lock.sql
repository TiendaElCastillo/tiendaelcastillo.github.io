-- Freeze wallet-deposit customer changes immediately after first submission.
-- A failed image upload still becomes a read-only payment_review request so the
-- store owner can verify the payment manually without letting the customer retry.

CREATE OR REPLACE FUNCTION private.guard_customer_wallet_deposit_after_review()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF OLD.status = 'payment_review'
     AND (SELECT auth.uid()) = OLD.user_id THEN
    RAISE EXCEPTION 'Esta recarga ya fue enviada a revisión y no admite cambios ni comprobantes adicionales.';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS wallet_deposit_customer_review_lock ON public.wallet_deposits;
CREATE TRIGGER wallet_deposit_customer_review_lock
BEFORE UPDATE ON public.wallet_deposits
FOR EACH ROW
EXECUTE FUNCTION private.guard_customer_wallet_deposit_after_review();

CREATE OR REPLACE FUNCTION private.lock_wallet_deposit_after_failed_submission(
  p_deposit_id uuid,
  p_reference text DEFAULT NULL::text,
  p_sender_phone text DEFAULT NULL::text,
  p_txid text DEFAULT NULL::text,
  p_network text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_deposit public.wallet_deposits%rowtype;
  v_reference text := nullif(upper(regexp_replace(btrim(coalesce(p_reference,'')),'[[:space:]]+','','g')),'');
  v_txid text := nullif(lower(btrim(coalesce(p_txid,''))),'');
  v_phone text := nullif(btrim(coalesce(p_sender_phone,'')),'');
  v_reference_scope text;
  v_uploaded_path text;
  v_inserted integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Debes iniciar sesión.';
  END IF;

  SELECT * INTO v_deposit
  FROM public.wallet_deposits
  WHERE id = p_deposit_id AND user_id = v_uid
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No encontramos la recarga en tu cuenta.';
  END IF;

  IF v_deposit.status <> 'pending' THEN
    RAISE EXCEPTION 'Esta recarga ya fue enviada a revisión y no admite cambios.';
  END IF;

  IF v_deposit.payment_method IN ('Transferencia CUP','Saldo móvil') THEN
    IF v_phone IS NULL
       OR v_phone !~ '^[+]?[0-9 ().-]{8,20}$'
       OR length(regexp_replace(v_phone,'[^0-9]','','g')) NOT BETWEEN 8 AND 15 THEN
      RAISE EXCEPTION 'No se pudo guardar un teléfono de origen válido.';
    END IF;

    IF v_deposit.payment_method = 'Transferencia CUP'
       AND (v_reference IS NULL OR length(v_reference) < 3 OR length(v_reference) > 100) THEN
      RAISE EXCEPTION 'No se pudo guardar una referencia bancaria válida.';
    END IF;

    IF v_reference IS NOT NULL THEN
      v_reference_scope := CASE
        WHEN v_deposit.payment_method = 'Transferencia CUP' THEN 'CUP'
        ELSE 'MOBILE'
      END;

      PERFORM pg_advisory_xact_lock(
        hashtextextended('castle-payment-reference:' || v_reference_scope || ':' || v_reference,0)
      );

      IF v_deposit.payment_reference IS NOT NULL
         AND upper(regexp_replace(v_deposit.payment_reference,'[[:space:]]+','','g')) <> v_reference THEN
        RAISE EXCEPTION 'La referencia ya quedó registrada en esta solicitud.';
      END IF;

      IF EXISTS (
        SELECT 1
        FROM public.wallet_deposits d
        WHERE d.id <> p_deposit_id
          AND d.payment_method = v_deposit.payment_method
          AND upper(regexp_replace(coalesce(d.payment_reference,''),'[[:space:]]+','','g')) = v_reference
      ) THEN
        RAISE EXCEPTION 'Esa referencia ya fue utilizada en otra solicitud de recarga.';
      END IF;

      IF EXISTS (
        SELECT 1
        FROM public.orders o
        WHERE o.payment_method = v_deposit.payment_method
          AND upper(regexp_replace(coalesce(o.payment_reference,''),'[[:space:]]+','','g')) = v_reference
          AND o.status IN ('payment_review','processing','completed','rejected')
      ) THEN
        RAISE EXCEPTION 'Esa referencia ya fue utilizada en un pedido directo.';
      END IF;
    END IF;

  ELSIF v_deposit.payment_method = 'USDT' THEN
    IF v_txid IS NULL OR v_txid !~ '^[a-f0-9]{64}$' THEN
      RAISE EXCEPTION 'El TxID debe tener 64 caracteres hexadecimales.';
    END IF;

    IF upper(coalesce(p_network,'')) NOT IN ('BNB SMART CHAIN (BEP20)','BEP20') THEN
      RAISE EXCEPTION 'La red debe ser BNB Smart Chain (BEP20).';
    END IF;

    PERFORM pg_advisory_xact_lock(
      hashtextextended('castle-payment-reference:USDT:' || v_txid,0)
    );

    IF v_deposit.txid IS NOT NULL AND lower(v_deposit.txid) <> v_txid THEN
      RAISE EXCEPTION 'El TxID ya quedó registrado en esta solicitud.';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.wallet_deposits d
      WHERE d.id <> p_deposit_id AND lower(coalesce(d.txid,'')) = v_txid
    ) THEN
      RAISE EXCEPTION 'Ese TxID ya fue utilizado en otra solicitud de recarga.';
    END IF;

    IF EXISTS (
      SELECT 1
      FROM public.orders o
      WHERE o.payment_method = 'USDT'
        AND lower(coalesce(o.payment_reference,'')) = v_txid
        AND o.status IN ('payment_review','processing','completed','rejected')
    ) THEN
      RAISE EXCEPTION 'Ese TxID ya fue utilizado en un pedido directo.';
    END IF;
  ELSE
    RAISE EXCEPTION 'Método de recarga no válido.';
  END IF;

  -- If the image reached Storage but association failed, keep the first valid
  -- object attached for admin review. Otherwise lock the request without a proof.
  SELECT so.name INTO v_uploaded_path
  FROM storage.objects so
  WHERE so.bucket_id = 'payment-proofs'
    AND (storage.foldername(so.name))[1] = v_uid::text
    AND (storage.foldername(so.name))[2] = p_deposit_id::text
    AND so.name ~ ('^' || v_uid::text || '/' || p_deposit_id::text || '/[a-f0-9-]{36}[.](jpg|jpeg|png|webp)$')
  ORDER BY so.created_at ASC
  LIMIT 1;

  IF v_uploaded_path IS NOT NULL THEN
    INSERT INTO public.wallet_deposit_proofs(deposit_id,user_id,proof_path)
    VALUES (p_deposit_id,v_uid,v_uploaded_path)
    ON CONFLICT (deposit_id,proof_path) DO NOTHING;
    GET DIAGNOSTICS v_inserted = ROW_COUNT;
  END IF;

  UPDATE public.wallet_deposits
  SET proof_path = coalesce(proof_path,v_uploaded_path),
      payment_reference = CASE WHEN v_deposit.payment_method = 'USDT' THEN v_txid ELSE v_reference END,
      sender_phone = CASE WHEN v_deposit.payment_method IN ('Transferencia CUP','Saldo móvil') THEN v_phone ELSE NULL END,
      txid = CASE WHEN v_deposit.payment_method = 'USDT' THEN v_txid ELSE NULL END,
      network = CASE WHEN v_deposit.payment_method = 'USDT' THEN 'BNB Smart Chain (BEP20)' ELSE NULL END,
      status = 'payment_review'
  WHERE id = p_deposit_id AND user_id = v_uid;

  RETURN jsonb_build_object(
    'deposit_id',p_deposit_id,
    'status','payment_review',
    'proofs_received',v_inserted
  );
END;
$function$;

REVOKE ALL ON FUNCTION private.lock_wallet_deposit_after_failed_submission(uuid,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION private.lock_wallet_deposit_after_failed_submission(uuid,text,text,text,text) TO authenticated;

CREATE OR REPLACE FUNCTION public.lock_wallet_deposit_after_failed_submission(
  p_deposit_id uuid,
  p_reference text DEFAULT NULL::text,
  p_sender_phone text DEFAULT NULL::text,
  p_txid text DEFAULT NULL::text,
  p_network text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE sql
SET search_path TO ''
AS $function$
  SELECT private.lock_wallet_deposit_after_failed_submission($1,$2,$3,$4,$5);
$function$;

REVOKE ALL ON FUNCTION public.lock_wallet_deposit_after_failed_submission(uuid,text,text,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.lock_wallet_deposit_after_failed_submission(uuid,text,text,text,text) TO authenticated;

-- Customer uploads for wallet deposits are permitted only before the first
-- successful submission. Direct-order proof behavior stays unchanged.
DROP POLICY IF EXISTS "Customers upload proof for own pending orders" ON storage.objects;
CREATE POLICY "Customers upload proof for own pending orders"
ON storage.objects
FOR INSERT
TO authenticated
WITH CHECK (
  bucket_id = 'payment-proofs'
  AND (storage.foldername(name))[1] = (SELECT auth.uid())::text
  AND (
    EXISTS (
      SELECT 1
      FROM public.orders o
      WHERE o.id::text = (storage.foldername(objects.name))[2]
        AND o.user_id = (SELECT auth.uid())
        AND o.status IN ('pending','payment_review')
        AND o.payment_source = 'direct'
    )
    OR EXISTS (
      SELECT 1
      FROM public.wallet_deposits d
      WHERE d.id::text = (storage.foldername(objects.name))[2]
        AND d.user_id = (SELECT auth.uid())
        AND d.status = 'pending'
    )
  )
);

CREATE OR REPLACE FUNCTION public.admin_review_wallet_deposit(
  p_deposit_id uuid,
  p_approve boolean,
  p_note text DEFAULT NULL::text
)
RETURNS jsonb
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
DECLARE
  v_deposit public.wallet_deposits%rowtype;
  v_note text := nullif(trim(coalesce(p_note,'')),'');
  v_manual_verified boolean := coalesce(p_approve,false)
    AND coalesce(p_note,'') LIKE 'VERIFICADO_MANUALMENTE:%';
  v_has_proof boolean := false;
  v_has_previous_deposit boolean := false;
  v_welcome_bonus numeric(14,4) := 0;
BEGIN
  IF NOT private.is_admin() THEN
    RAISE EXCEPTION 'No autorizado.';
  END IF;

  IF p_approve IS NULL THEN
    RAISE EXCEPTION 'Selecciona aprobar o rechazar.';
  END IF;

  SELECT * INTO v_deposit
  FROM public.wallet_deposits
  WHERE id = p_deposit_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Recarga no encontrada.';
  END IF;

  IF v_deposit.status <> 'payment_review' THEN
    RAISE EXCEPTION 'La recarga debe estar en revisión y no puede acreditarse dos veces.';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.wallet_deposit_proofs p
    WHERE p.deposit_id = p_deposit_id
  ) INTO v_has_proof;

  IF p_approve AND NOT v_has_proof AND NOT v_manual_verified THEN
    RAISE EXCEPTION 'No hay comprobantes asociados. Para aprobar sin captura debes confirmar la verificación manual.';
  END IF;

  IF p_approve AND v_manual_verified AND v_has_proof THEN
    RAISE EXCEPTION 'Esta recarga ya tiene comprobantes. Usa la aprobación normal después de revisarlos.';
  END IF;

  IF p_approve THEN
    IF coalesce(v_deposit.credited_amount,0) < 1 THEN
      RAISE EXCEPTION 'El importe a acreditar no cumple el mínimo de 1 Corona.';
    END IF;

    IF NOT v_manual_verified THEN
      IF v_deposit.payment_method = 'Transferencia CUP'
         AND (v_deposit.payment_reference IS NULL OR v_deposit.sender_phone IS NULL) THEN
        RAISE EXCEPTION 'Faltan los datos de verificación de la transferencia CUP.';
      END IF;

      IF v_deposit.payment_method = 'Saldo móvil'
         AND v_deposit.sender_phone IS NULL THEN
        RAISE EXCEPTION 'Falta el teléfono de origen del saldo móvil.';
      END IF;
    ELSIF v_deposit.payment_method = 'USDT'
       AND (
         v_deposit.txid IS NULL
         OR v_deposit.txid !~ '^[a-f0-9]{64}$'
         OR v_deposit.network <> 'BNB Smart Chain (BEP20)'
         OR coalesce(v_deposit.recipient_address,'') !~* '^0x[a-f0-9]{40}$'
       ) THEN
      RAISE EXCEPTION 'Para aprobar manualmente USDT se necesita un TxID válido y una dirección BEP20 verificable.';
    END IF;

    PERFORM pg_advisory_xact_lock(
      hashtextextended('castle-wallet-first-deposit:' || v_deposit.user_id::text,0)
    );

    SELECT EXISTS (
      SELECT 1
      FROM public.wallet_transactions
      WHERE user_id = v_deposit.user_id
        AND kind = 'deposit'
        AND currency = 'USD'
    ) INTO v_has_previous_deposit;

    IF NOT v_has_previous_deposit THEN
      v_welcome_bonus := round(v_deposit.credited_amount * 0.03,4);
    END IF;

    INSERT INTO public.wallet_transactions(
      user_id,deposit_id,kind,amount,currency,description
    )
    VALUES (
      v_deposit.user_id,
      p_deposit_id,
      'deposit',
      v_deposit.credited_amount + v_welcome_bonus,
      'USD',
      CASE
        WHEN v_welcome_bonus > 0 THEN
          CASE
            WHEN v_deposit.payment_method = 'Transferencia CUP' THEN 'Primera recarga CUP aprobada + bono del 3 % sin límite'
            WHEN v_deposit.payment_method = 'Saldo móvil' THEN 'Primera recarga de saldo móvil aprobada + bono del 3 % sin límite'
            ELSE 'Primera recarga USDT BEP20 aprobada + bono del 3 % sin límite'
          END
        ELSE
          CASE
            WHEN v_deposit.payment_method = 'Transferencia CUP' THEN 'Recarga por transferencia CUP aprobada'
            WHEN v_deposit.payment_method = 'Saldo móvil' THEN 'Recarga de saldo móvil aprobada'
            ELSE 'Recarga USDT BEP20 aprobada'
          END
      END
    );

    UPDATE public.wallet_deposits
    SET status = 'approved',
        welcome_bonus_amount = v_welcome_bonus,
        admin_notes = nullif(v_note,''),
        reviewed_at = now(),
        reviewed_by = auth.uid()
    WHERE id = p_deposit_id;
  ELSE
    IF v_note IS NULL OR length(v_note) < 5 THEN
      RAISE EXCEPTION 'Es obligatorio explicar el motivo del rechazo (mínimo 5 caracteres).';
    END IF;

    UPDATE public.wallet_deposits
    SET status = 'rejected',
        admin_notes = v_note,
        reviewed_at = now(),
        reviewed_by = auth.uid()
    WHERE id = p_deposit_id;
  END IF;

  RETURN jsonb_build_object(
    'deposit_id',p_deposit_id,
    'status',CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
    'credited_amount',CASE WHEN p_approve THEN v_deposit.credited_amount ELSE 0 END,
    'welcome_bonus_amount',CASE WHEN p_approve THEN v_welcome_bonus ELSE 0 END,
    'referral_bonus_amount',0
  );
END;
$function$;

-- Freeze any already-submitted wallet request that never received a proof.
UPDATE public.wallet_deposits d
SET status = 'payment_review',
    admin_notes = COALESCE(
      NULLIF(btrim(d.admin_notes),''),
      'Solicitud bloqueada tras el intento de envío: no quedó guardado el comprobante. Requiere verificación manual.'
    )
WHERE d.status = 'pending'
  AND d.proof_path IS NULL
  AND NOT EXISTS (
    SELECT 1 FROM public.wallet_deposit_proofs p WHERE p.deposit_id = d.id
  );
