-- Always move a failed first wallet submission to review, even when its
-- payment reference/TxID is duplicated or a detail was not persisted cleanly.
-- The customer remains read-only; the admin must verify the payment manually.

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
  v_reference text := nullif(upper(regexp_replace(left(btrim(coalesce(p_reference,'')),100),'[[:space:]]+','','g')),'');
  v_txid text := nullif(lower(left(btrim(coalesce(p_txid,'')),128)),'');
  v_phone text := nullif(left(btrim(coalesce(p_sender_phone,'')),20),'');
  v_network text := nullif(left(btrim(coalesce(p_network,'')),64),'');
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

  -- Do not reject the fallback for missing, malformed or duplicated details.
  -- The customer already submitted the payment: preserve bounded values for
  -- the admin to inspect and keep the request locked for manual verification.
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
      payment_reference = CASE
        WHEN v_deposit.payment_method IN ('Transferencia CUP','Saldo móvil') THEN v_reference
        WHEN v_deposit.payment_method = 'USDT' THEN v_txid
        ELSE payment_reference
      END,
      sender_phone = CASE
        WHEN v_deposit.payment_method IN ('Transferencia CUP','Saldo móvil') THEN v_phone
        ELSE NULL
      END,
      txid = CASE WHEN v_deposit.payment_method = 'USDT' THEN v_txid ELSE NULL END,
      network = CASE
        WHEN v_deposit.payment_method = 'USDT'
         AND upper(coalesce(v_network,'')) IN ('BNB SMART CHAIN (BEP20)','BEP20')
          THEN 'BNB Smart Chain (BEP20)'
        WHEN v_deposit.payment_method = 'USDT' THEN v_network
        ELSE NULL
      END,
      status = 'payment_review',
      admin_notes = COALESCE(
        NULLIF(btrim(admin_notes),''),
        'Envío incompleto: verificar manualmente el ingreso y revisar posibles referencias o TxID repetidos antes de aprobar.'
      )
  WHERE id = p_deposit_id AND user_id = v_uid;

  RETURN jsonb_build_object(
    'deposit_id',p_deposit_id,
    'status','payment_review',
    'proofs_received',v_inserted,
    'manual_review_required',true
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
