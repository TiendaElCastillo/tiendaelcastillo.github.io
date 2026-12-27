-- Do not convert an externally paid preflight-blocked order into wallet credit
-- without a recorded customer-consent workflow. Keep direct payments on their
-- original refund channel. Wallet-funded orders retain their automatic refund.
DO $migration$
DECLARE
  v_def text;
  v_anchor text;
  v_insert text;
  v_occurrences integer;
BEGIN
  IF to_regprocedure('public.admin_cancel_preflight_blocked_order(uuid)') IS NULL THEN
    -- Older staging schemas use the conservative implementation from the
    -- original wallet migration, which already refuses wallet credits for
    -- paid direct orders.
    RETURN;
  END IF;

  SELECT pg_get_functiondef(
    'public.admin_cancel_preflight_blocked_order(uuid)'::regprocedure
  ) INTO v_def;

  IF position('external_payment_refund_requires_manual_resolution' in v_def) > 0 THEN
    RETURN;
  END IF;

  -- The production implementation that supports direct stock compensation
  -- reaches this anchor only after verifying payment, product identity and
  -- provider-side unavailability. Insert the no-wallet branch at that point.
  v_anchor := '    v_refund_amount := v_order.wallet_refund_amount;';
  v_occurrences := (
    length(v_def) - length(replace(v_def, v_anchor, ''))
  ) / length(v_anchor);

  IF v_occurrences = 0 THEN
    -- The original conservative function already blocks paid direct-to-wallet
    -- conversion, so there is nothing to change.
    RETURN;
  END IF;

  IF v_occurrences <> 1 THEN
    RAISE EXCEPTION
      'Se esperaba una única asignación de devolución externa; se encontraron %.',
      v_occurrences;
  END IF;

  v_insert :=
    E'    -- External customer payments must not be converted into wallet credit without consent.\n' ||
    E'    IF v_order.payment_source = ''direct'' THEN\n' ||
    E'      IF coalesce(v_order.central_one_response->''external_payment_refund_review''->>''required'',''false'') = ''true'' THEN\n' ||
    E'        RETURN jsonb_build_object(\n' ||
    E'          ''ok'',true,''order_id'',v_order.id,''order_code'',v_order.order_code,\n' ||
    E'          ''status'',''cancelled'',''provider_order_created'',false,\n' ||
    E'          ''automatic_refund'',false,''refunded'',false,\n' ||
    E'          ''already_processed'',true,''requires_manual_resolution'',true,\n' ||
    E'          ''reason'',''external_payment_refund_requires_manual_resolution''\n' ||
    E'        );\n' ||
    E'      END IF;\n' ||
    E'      UPDATE public.orders\n' ||
    E'      SET status = ''cancelled'',\n' ||
    E'          central_one_status = ''cancelled'',\n' ||
    E'          central_one_error_code = ''admin_cancelled_before_provider'',\n' ||
    E'          central_one_error_message = ''El paquete no pudo enviarse al proveedor. La devolución del pago externo debe coordinarse por el método original; no se acreditó saldo de cartera.'',\n' ||
    E'          central_one_checked_at = now(),\n' ||
    E'          central_one_response = coalesce(central_one_response, ''{}''::jsonb) ||\n' ||
    E'            jsonb_build_object(\n' ||
    E'              ''cancelled_before_provider'', true,\n' ||
    E'              ''cancelled_at'', now(),\n' ||
    E'              ''external_payment_refund_review'', jsonb_build_object(\n' ||
    E'                ''required'', true,\n' ||
    E'                ''provider_refunded'', false,\n' ||
    E'                ''status'', ''pending'',\n' ||
    E'                ''original_payment_method'', v_order.payment_method,\n' ||
    E'                ''reason'', ''provider_product_unavailable_before_order'',\n' ||
    E'                ''recorded_at'', now(),\n' ||
    E'                ''message'', ''La recarga no llegó a crearse. La tienda debe devolver el pago externo por el método original; no se acreditó saldo interno.''\n' ||
    E'              ),\n' ||
    E'              ''wallet_refund'', jsonb_build_object(\n' ||
    E'                ''refunded'', false,\n' ||
    E'                ''requires_manual_resolution'', true,\n' ||
    E'                ''reason'', ''external_payment_refund_requires_manual_resolution'',\n' ||
    E'                ''original_payment_method'', v_order.payment_method\n' ||
    E'              )\n' ||
    E'            ),\n' ||
    E'          admin_notes = concat_ws(E''\\n'', nullif(admin_notes, ''''),\n' ||
    E'            ''Paquete agotado antes de crear una orden del proveedor. Pago externo pendiente de devolución por su método original; no se acreditaron Coronas.'')\n' ||
    E'      WHERE id = p_order_id;\n' ||
    E'\n' ||
    E'      RETURN jsonb_build_object(\n' ||
    E'        ''ok'', true,\n' ||
    E'        ''order_id'', v_order.id,\n' ||
    E'        ''order_code'', v_order.order_code,\n' ||
    E'        ''status'', ''cancelled'',\n' ||
    E'        ''provider_order_created'', false,\n' ||
    E'        ''automatic_refund'', false,\n' ||
    E'        ''refunded'', false,\n' ||
    E'        ''requires_manual_resolution'', true,\n' ||
    E'        ''reason'', ''external_payment_refund_requires_manual_resolution''\n' ||
    E'      );\n' ||
    E'    END IF;\n' ||
    v_anchor;

  v_def := replace(v_def, v_anchor, v_insert);

  -- Make the manual-refund queue idempotent before the main state guards run.
  v_anchor := E'  if not found then\\n    raise exception ''No encontramos ese pedido.'';\\n  end if;';
  v_occurrences := (
    length(v_def) - length(replace(v_def, v_anchor, ''))
  ) / length(v_anchor);
  IF v_occurrences <> 1 THEN
    RAISE EXCEPTION 'No se pudo localizar de forma única la comprobación de pedido existente.';
  END IF;

  v_insert := v_anchor ||
    E'\\n\\n  IF coalesce(v_order.central_one_response->''external_payment_refund_review''->>''required'',''false'') = ''true'' THEN\\n' ||
    E'    RETURN jsonb_build_object(\\n' ||
    E'      ''ok'',true,''order_id'',v_order.id,''order_code'',v_order.order_code,\\n' ||
    E'      ''status'',''cancelled'',''provider_order_created'',false,\\n' ||
    E'      ''automatic_refund'',false,''refunded'',false,\\n' ||
    E'      ''already_processed'',true,''requires_manual_resolution'',true,\\n' ||
    E'      ''reason'',''external_payment_refund_requires_manual_resolution''\\n' ||
    E'    );\\n' ||
    E'  END IF;';

  v_def := replace(v_def, v_anchor, v_insert);

  IF position('external_payment_refund_requires_manual_resolution' in v_def) = 0 THEN
    RAISE EXCEPTION 'No se pudo instalar la protección de pagos externos en el reembolso previo al proveedor.';
  END IF;

  EXECUTE v_def;
END
$migration$;
