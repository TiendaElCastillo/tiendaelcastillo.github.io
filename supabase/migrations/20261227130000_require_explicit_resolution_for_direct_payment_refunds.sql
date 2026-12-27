-- A supplier refund is not permission to convert an external customer's payment
-- into store-wallet credit. Keep direct payments on their original refund path.
-- Wallet-funded orders retain their existing automatic, idempotent wallet refund.
DO $migration$
DECLARE
  v_def text;
  v_anchor text;
  v_insert text;
  v_occurrences integer;
BEGIN
  SELECT pg_get_functiondef(
    'public.refund_wallet_order_after_provider_refund(uuid,uuid)'::regprocedure
  ) INTO v_def;

  IF position('external_payment_refund_requires_manual_resolution' in v_def) > 0 THEN
    RETURN;
  END IF;

  -- This anchor is inside the direct-payment branch, after the original
  -- payment has already passed the manual-admin or signed automatic-event
  -- verification. Insert before the old direct-to-wallet credit amount.
  v_anchor := '    v_refund_amount := v_order.wallet_refund_amount;';
  v_occurrences := (
    length(v_def) - length(replace(v_def, v_anchor, ''))
  ) / length(v_anchor);

  IF v_occurrences <> 1 THEN
    RAISE EXCEPTION
      'Se esperaba una única asignación de devolución directa; se encontraron %.',
      v_occurrences;
  END IF;

  v_insert :=
    E'    -- Preserve any already-issued historical credit; never reverse a customer\'s existing balance automatically.\n' ||
    E'    SELECT * INTO v_existing\n' ||
    E'    FROM public.wallet_transactions\n' ||
    E'    WHERE order_id = p_order_id AND kind = ''refund''\n' ||
    E'    LIMIT 1;\n' ||
    E'    IF FOUND THEN\n' ||
    E'      IF v_existing.user_id IS DISTINCT FROM v_order.user_id\n' ||
    E'         OR v_existing.currency IS DISTINCT FROM ''USD''\n' ||
    E'         OR v_existing.amount IS DISTINCT FROM v_order.wallet_refund_amount THEN\n' ||
    E'        RAISE EXCEPTION ''El movimiento histórico no coincide con el pedido; requiere revisión manual.'';\n' ||
    E'      END IF;\n' ||
    E'      RETURN jsonb_build_object(\n' ||
    E'        ''ok'',true,''refunded'',true,''already_processed'',true,\n' ||
    E'        ''credited_amount'',v_existing.amount,''currency'',v_existing.currency,\n' ||
    E'        ''reason'',''existing_direct_payment_wallet_credit_preserved''\n' ||
    E'      );\n' ||
    E'    END IF;\n' ||
    E'\n' ||
    E'    -- Repeated provider status polls must not duplicate the manual case.\n' ||
    E'    IF coalesce(v_order.central_one_response->''external_payment_refund_review''->>''required'',''false'') = ''true''\n' ||
    E'       AND coalesce(v_order.central_one_response->''external_payment_refund_review''->>''provider_refunded'',''false'') = ''true'' THEN\n' ||
    E'      RETURN jsonb_build_object(\n' ||
    E'        ''ok'',true,''refunded'',false,''already_processed'',true,\n' ||
    E'        ''provider_refunded'',true,''requires_manual_resolution'',true,\n' ||
    E'        ''reason'',''external_payment_refund_requires_manual_resolution''\n' ||
    E'      );\n' ||
    E'    END IF;\n' ||
    E'\n' ||
    E'    UPDATE public.orders\n' ||
    E'    SET central_one_response = coalesce(central_one_response,''{}''::jsonb) ||\n' ||
    E'      jsonb_build_object(\n' ||
    E'        ''external_payment_refund_review'',\n' ||
    E'        jsonb_build_object(\n' ||
    E'          ''required'',true,\n' ||
    E'          ''provider_refunded'',true,\n' ||
    E'          ''status'',''pending'',\n' ||
    E'          ''original_payment_method'',v_order.payment_method,\n' ||
    E'          ''recorded_at'',now(),\n' ||
    E'          ''message'',''Central One confirmó la devolución al comercio. Falta devolver al cliente por el método original o registrar su consentimiento expreso para recibir saldo de la tienda.''\n' ||
    E'        ),\n' ||
    E'        ''wallet_refund'',\n' ||
    E'        jsonb_build_object(\n' ||
    E'          ''refunded'',false,\n' ||
    E'          ''confirmed_by_provider'',true,\n' ||
    E'          ''requires_manual_resolution'',true,\n' ||
    E'          ''reason'',''external_payment_refund_requires_manual_resolution'',\n' ||
    E'          ''original_payment_method'',v_order.payment_method,\n' ||
    E'          ''recorded_at'',now()\n' ||
    E'        )\n' ||
    E'      ),\n' ||
    E'      admin_notes = concat_ws(E''\\n'', nullif(admin_notes, ''''),\n' ||
    E'        ''Central One devolvió el importe al comercio. Pendiente de devolver al cliente por el método original o de obtener su consentimiento expreso para convertirlo en saldo de tienda.'')\n' ||
    E'    WHERE id = p_order_id;\n' ||
    E'\n' ||
    E'    RETURN jsonb_build_object(\n' ||
    E'      ''ok'',true,''refunded'',false,''provider_refunded'',true,\n' ||
    E'      ''requires_manual_resolution'',true,\n' ||
    E'      ''reason'',''external_payment_refund_requires_manual_resolution'',\n' ||
    E'      ''message'',''El proveedor devolvió el dinero al comercio. La devolución al cliente queda pendiente de gestión por el método original o de consentimiento expreso para usar la cartera.''\n' ||
    E'    );\n' ||
    v_anchor;

  v_def := replace(v_def, v_anchor, v_insert);

  IF position('external_payment_refund_requires_manual_resolution' in v_def) = 0
     OR position('existing_direct_payment_wallet_credit_preserved' in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo instalar la protección contra conversión automática de pagos externos.';
  END IF;

  EXECUTE v_def;
END
$migration$;
