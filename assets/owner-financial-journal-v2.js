(function () {
  "use strict";

  const ASSETS = new Set(["CUP", "MOBILE", "QUSD", "USDT", "CORONA"]);
  const RATE_SOURCES = new Set([
    "base_currency",
    "contractual_parity",
    "actual_transaction",
    "provider_api",
    "owner_observed",
    "market_quote",
    "estimated",
  ]);
  const RATE_QUALITIES = new Set(["confirmed", "partial", "estimated"]);
  const AMOUNT_SCALE = 8;
  const RATE_SCALE = 12;
  const FUNCTIONAL_SCALE = 8;
  const AMOUNT_FACTOR = 10n ** BigInt(AMOUNT_SCALE);
  const RATE_FACTOR = 10n ** BigInt(RATE_SCALE);
  const PRODUCT_DIVISOR = 10n ** BigInt(AMOUNT_SCALE + RATE_SCALE - FUNCTIONAL_SCALE);

  function parseFixed(value, scale, maxIntegerDigits) {
    if (value === null || value === undefined) return null;
    const raw = String(value).trim();
    const match = /^(0|[1-9][0-9]*)(?:\.([0-9]+))?$/.exec(raw);
    if (!match) return null;
    const integer = match[1];
    const fraction = match[2] || "";
    if (integer.length > maxIntegerDigits || fraction.length > scale) return null;
    const padded = fraction.padEnd(scale, "0");
    const digits = (integer + padded).replace(/^0+(?=[0-9])/, "");
    try {
      return BigInt(digits || "0");
    } catch (_) {
      return null;
    }
  }

  function formatFixed(value, scale) {
    const negative = value < 0n;
    const absolute = negative ? -value : value;
    const factor = 10n ** BigInt(scale);
    const integer = (absolute / factor).toString();
    const fraction = (absolute % factor).toString().padStart(scale, "0").replace(/0+$/, "");
    return (negative ? "-" : "") + integer + (fraction ? "." + fraction : "");
  }

  function multiplyToFunctional(amount, rate) {
    // PostgreSQL numeric round() uses ties away from zero; all journal inputs are positive.
    const product = amount * rate;
    let rounded = product / PRODUCT_DIVISOR;
    const remainder = product % PRODUCT_DIVISOR;
    if (remainder * 2n >= PRODUCT_DIVISOR) rounded += 1n;
    return rounded;
  }

  function normalizeTimestamp(value) {
    if (typeof value !== "string" || !value.trim()) return null;
    const parsed = Date.parse(value);
    if (!Number.isFinite(parsed)) return null;
    return new Date(parsed).toISOString();
  }

  function stableSourceKey(source, reference, phase) {
    const sourceValue = String(source || "").trim().toLowerCase();
    const referenceValue = String(reference || "").trim();
    const phaseValue = String(phase || "").trim().toLowerCase();
    if (!/^[a-z0-9_-]{2,40}$/.test(sourceValue)) return null;
    if (!/^[A-Za-z0-9:_-]{3,48}$/.test(referenceValue)) return null;
    if (!/^[a-z0-9_-]{3,24}$/.test(phaseValue)) return null;
    const key = `owner-finance:v2:${sourceValue}:${referenceValue}:${phaseValue}`;
    return key.length <= 120 ? key : null;
  }

  function reciprocalRateToScale(exchangeRate) {
    const sourceUnits = parseFixed(exchangeRate, RATE_SCALE, 12);
    if (sourceUnits === null || sourceUnits <= 0n) return null;
    const numerator = RATE_FACTOR * RATE_FACTOR;
    let rateUnits = numerator / sourceUnits;
    const remainder = numerator % sourceUnits;
    if (remainder * 2n >= sourceUnits) rateUnits += 1n;
    return rateUnits > 0n ? rateUnits : null;
  }

  function validatePostedWalletAdvance(order,purchase,transaction,entries,reversals,coronaAccountId,advanceAccountId) {
    if (!transaction || transaction.transaction_type !== "customer_advance" ||
        transaction.ledger_version !== 2 ||
        transaction.external_source !== "wallet_transactions" ||
        transaction.external_reference !== purchase.id ||
        transaction.metadata?.order_reference !== String(order.order_code || order.id)) {
      return "El anticipo original no coincide con esta orden y su débito de cartera.";
    }
    if (!Array.isArray(entries) || entries.length !== 2) {
      return "El anticipo original no contiene exactamente las dos partidas esperadas.";
    }
    if (!Array.isArray(reversals)) {
      return "Debe comprobarse que el anticipo original no fue revertido.";
    }
    if (reversals.some((row) => row && row.reversal_of === transaction.id)) {
      return "El anticipo original ya fue revertido y no puede reutilizarse.";
    }

    const purchaseAmount = parseFixed(purchase.amount,AMOUNT_SCALE,16);
    if (purchaseAmount === null || purchaseAmount <= 0n) {
      return "El importe del débito original de cartera no es válido.";
    }
    const amount = formatFixed(purchaseAmount,AMOUNT_SCALE);
    const functional = formatFixed(purchaseAmount,FUNCTIONAL_SCALE);
    const corona = entries.find((entry) =>
      entry && entry.account_id === coronaAccountId && entry.asset_code === "CORONA" && entry.side === "debit");
    const advance = entries.find((entry) =>
      entry && entry.account_id === advanceAccountId && entry.asset_code === "USDT" && entry.side === "credit");

    if (!corona || !advance || entries.some((entry) => !entry || entry.transaction_id !== transaction.id)) {
      return "Las partidas del anticipo no corresponden a las cuentas de Coronas y anticipo USDT.";
    }
    for (const [entry,label,side,asset,source] of [
      [corona,"obligación Corona","debit","CORONA","contractual_parity"],
      [advance,"anticipo USDT","credit","USDT","base_currency"],
    ]) {
      if (entry.side !== side || entry.asset_code !== asset ||
          parseFixed(entry.native_amount,AMOUNT_SCALE,16) !== purchaseAmount ||
          parseFixed(entry.fx_rate_to_usdt,RATE_SCALE,12) !== RATE_FACTOR ||
          parseFixed(entry.functional_amount_usdt,FUNCTIONAL_SCALE,16) !== purchaseAmount ||
          entry.rate_source !== source || entry.rate_quality !== "confirmed") {
        return `La partida de ${label} no coincide exactamente con el débito original.`;
      }
    }
    if (corona.id === advance.id || corona.account_id === advance.account_id ||
        formatFixed(purchaseAmount,AMOUNT_SCALE) !== amount ||
        formatFixed(purchaseAmount,FUNCTIONAL_SCALE) !== functional) {
      return "Las partidas del anticipo no forman un asiento válido.";
    }
    return null;
  }

  function validatePostedDirectPaymentAdvance(order,posting,fx,transaction,entries,reversals,assetAccountId,advanceAccountId) {
    const expectedSource = posting.asset_code === "MOBILE" ? "ete_cubacel" : "transfermovil";
    const expectedTable = posting.asset_code === "MOBILE"
      ? "private.ete_cubacel_events"
      : "private.transfer_cup_events";
    if (!transaction ||
        transaction.transaction_type !== "payment_received" ||
        transaction.ledger_version !== 2 ||
        transaction.external_source !== expectedSource ||
        transaction.external_reference !== posting.source_id ||
        transaction.metadata?.order_reference !== String(order.order_code || order.id) ||
        transaction.metadata?.phase !== "direct_payment_to_pending_order_advance") {
      return "El anticipo del pago directo no coincide con el evento y pedido originales.";
    }
    if (posting.source_system !== expectedSource || posting.source_table !== expectedTable ||
        posting.posting_type !== "payment_received" || posting.order_id !== order.id) {
      return "La evidencia canónica ya no coincide con el origen de pago del pedido.";
    }
    if (!Array.isArray(entries) || entries.length !== 2) {
      return "El anticipo directo no contiene exactamente las dos partidas esperadas.";
    }
    if (!Array.isArray(reversals)) {
      return "Debe comprobarse que el anticipo directo no fue revertido.";
    }
    if (reversals.some((row) => row && row.reversal_of === transaction.id)) {
      return "El anticipo directo original ya fue revertido.";
    }

    const amountUnits = parseFixed(posting.amount,AMOUNT_SCALE,16);
    const rateUnits = parseFixed(fx.rate_to_usdt,RATE_SCALE,12);
    if (amountUnits === null || amountUnits <= 0n || rateUnits === null || rateUnits <= 0n) {
      return "El importe o la tasa originales del anticipo directo no son válidos.";
    }
    const functionalUnits = multiplyToFunctional(amountUnits,rateUnits);
    if (functionalUnits <= 0n) return "El equivalente funcional del anticipo directo no es válido.";

    const assetLine = entries.find((entry) =>
      entry && entry.account_id === assetAccountId &&
      entry.asset_code === posting.asset_code && entry.side === "debit");
    const advanceLine = entries.find((entry) =>
      entry && entry.account_id === advanceAccountId &&
      entry.asset_code === posting.asset_code && entry.side === "credit");
    if (!assetLine || !advanceLine ||
        entries.some((entry) => !entry || entry.transaction_id !== transaction.id)) {
      return "Las partidas del anticipo directo no corresponden al activo y al pasivo del pedido.";
    }

    for (const [entry,label,side] of [
      [assetLine,"activo recibido","debit"],
      [advanceLine,"anticipo del pedido","credit"],
    ]) {
      if (entry.side !== side ||
          parseFixed(entry.native_amount,AMOUNT_SCALE,16) !== amountUnits ||
          parseFixed(entry.fx_rate_to_usdt,RATE_SCALE,12) !== rateUnits ||
          parseFixed(entry.functional_amount_usdt,FUNCTIONAL_SCALE,16) !== functionalUnits ||
          entry.rate_source !== fx.rate_source ||
          entry.rate_quality !== fx.rate_quality ||
          normalizeTimestamp(entry.rate_observed_at) !== normalizeTimestamp(fx.rate_observed_at)) {
        return `La partida de ${label} no conserva el importe, tasa y calidad del pago original.`;
      }
    }
    if (assetLine.id === advanceLine.id || assetLine.account_id === advanceLine.account_id ||
        assetLine.asset_code !== advanceLine.asset_code) {
      return "Las partidas del anticipo directo no forman un asiento válido.";
    }
    return null;
  }

  function buildDirectPaymentSaleRecognitionPayload(input) {
    const data = input || {};
    const order = data.order || {};
    const candidate = data.paymentCandidate || {};
    const posting = candidate.posting || {};
    const fx = data.fxEvidence || {};
    const advanceJournalTransaction = data.advanceJournalTransaction || {};
    const advanceJournalEntries = data.advanceJournalEntries;
    const advanceReversalTransactions = data.advanceReversalTransactions;
    const accounts = data.accounts || {};
    const fail = (error) => ({payload:null,error,debit_usdt:null,credit_usdt:null});

    if (candidate.eligible !== true || candidate.status !== "ready_for_accounting_review") {
      return fail("El evento de pago original no conserva una conciliación exacta y elegible.");
    }
    if (!order.id || !isNonEmpty(order.order_code) ||
        order.payment_source !== "direct" ||
        order.payment_confirmed_by !== null && order.payment_confirmed_by !== undefined ||
        !isNonEmptyTimestamp(order.payment_confirmed_at) ||
        !isNonEmpty(order.proof_path) ||
        order.player_id_validated !== true ||
        !isNonEmptyTimestamp(order.player_id_validated_at)) {
      return fail("El pedido directo no conserva comprobante, confirmación automática y validación vigente del jugador.");
    }
    if (order.status !== "completed" || order.central_one_status !== "completed") {
      return fail("La venta directa solo se reconoce cuando pedido y Central One están ambos completados.");
    }
    if (order.central_one_response?.external_payment_refund_review?.required === true ||
        order.central_one_response?.wallet_refund?.refunded === true) {
      return fail("El pedido directo tiene una devolución o revisión de reembolso pendiente.");
    }

    const providerReference = order.central_one_order_id || order.central_one_reference_code || order.central_one_request_id;
    const occurredAt = normalizeTimestamp(order.central_one_checked_at);
    if (!isNonEmpty(providerReference) || !occurredAt) {
      return fail("Falta la referencia del proveedor o la hora observada de entrega.");
    }

    const expectedSource = posting.asset_code === "MOBILE" ? "ete_cubacel" : "transfermovil";
    const expectedTable = posting.asset_code === "MOBILE"
      ? "private.ete_cubacel_events"
      : "private.transfer_cup_events";
    const expectedMethod = posting.asset_code === "MOBILE" ? "Saldo móvil" : "Transferencia CUP";
    const orderEventId = posting.asset_code === "MOBILE"
      ? order.payment_confirmation_event_id
      : order.payment_confirmation_transfer_event_id;
    if (posting.source_system !== expectedSource ||
        posting.source_table !== expectedTable ||
        posting.posting_type !== "payment_received" ||
        posting.order_id !== order.id ||
        orderEventId !== posting.source_id ||
        posting.currency !== "CUP" ||
        !["MOBILE","CUP"].includes(posting.asset_code) ||
        order.payment_confirmation_source !== expectedSource ||
        order.payment_method !== expectedMethod ||
        (posting.asset_code === "CUP" && order.payment_submethod !== "transfermovil") ||
        !isNonEmpty(order.proof_path) ||
        !isNonEmptyTimestamp(posting.occurred_at)) {
      return fail("El origen, evento enlazado, unidad y evidencia del pago directo ya no coinciden con el pedido.");
    }
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(String(posting.source_id || ""))) {
      return fail("El evento original de pago no tiene un identificador válido.");
    }

    const nativeAmount = parseFixed(posting.amount,AMOUNT_SCALE,16);
    const orderAmount = parseFixed(order.price,AMOUNT_SCALE,16);
    if (nativeAmount === null || nativeAmount <= 0n || orderAmount === null || nativeAmount !== orderAmount) {
      return fail("El importe original del pago ya no coincide exactamente con el precio del pedido.");
    }

    if (fx.asset_code !== posting.asset_code) return fail("La tasa original no corresponde al activo recibido.");
    const rateUnits = parseFixed(fx.rate_to_usdt,RATE_SCALE,12);
    const rateSource = String(fx.rate_source || "");
    const rateQuality = String(fx.rate_quality || "");
    const rateProofReference = String(fx.proof_reference || "").trim();
    const rateObservedAt = normalizeTimestamp(fx.rate_observed_at);
    if (rateUnits === null || rateUnits <= 0n ||
        !RATE_SOURCES.has(rateSource) || rateSource === "base_currency" ||
        rateSource === "contractual_parity" ||
        !RATE_QUALITIES.has(rateQuality) || !rateObservedAt) {
      return fail("Falta una tasa histórica válida para valorar la venta directa.");
    }
    if (rateQuality === "confirmed" && rateProofReference.length < 4) {
      return fail("La tasa confirmada necesita su referencia de evidencia de conversión.");
    }
    if (rateSource === "estimated" && rateQuality !== "estimated") {
      return fail("La tasa estimada debe conservar calidad estimated.");
    }
    if (Date.parse(rateObservedAt) > Date.parse(posting.occurred_at) + 5 * 60 * 1000) {
      return fail("La tasa histórica se observó después del pago original.");
    }

    const assetAccount = resolveJournalAccount((accounts.assetAccounts || {})[posting.asset_code],posting.asset_code,["asset"],"activo recibido");
    const advanceAccount = resolveJournalAccount((accounts.customerAdvanceAccounts || {})[posting.asset_code],posting.asset_code,["liability"],"anticipo del pedido");
    const revenueAccount = resolveJournalAccount(accounts.salesRevenueAccount,"USDT",["revenue"],"ingresos por ventas");
    if (assetAccount.error) return fail(assetAccount.error);
    if (advanceAccount.error) return fail(advanceAccount.error);
    if (revenueAccount.error) return fail(revenueAccount.error);

    const advanceError = validatePostedDirectPaymentAdvance(
      order,posting,fx,advanceJournalTransaction,advanceJournalEntries,advanceReversalTransactions,
      assetAccount.id,advanceAccount.id
    );
    if (advanceError) return fail(advanceError);

    const functionalAmount = multiplyToFunctional(nativeAmount,rateUnits);
    if (functionalAmount <= 0n) return fail("El importe funcional de la venta no es válido.");
    const nativeAmountText = formatFixed(nativeAmount,AMOUNT_SCALE);
    const functionalAmountText = formatFixed(functionalAmount,FUNCTIONAL_SCALE);
    const key = stableSourceKey("central_one",String(order.id),"delivery_completed");
    if (!key) return fail("No se pudo crear la clave idempotente de la venta directa.");

    return buildJournalPayload({
      header:{
        transaction_type:"sale_recognition",
        description:posting.asset_code === "MOBILE"
          ? "Venta pagada con saldo móvil reconocida tras entrega de Central One"
          : "Venta pagada por Transfermóvil reconocida tras entrega de Central One",
        occurred_at:occurredAt,
        external_source:"central_one_order",
        external_reference:String(providerReference),
        idempotency_key:key,
        metadata:{
          order_reference:String(order.order_code || order.id),
          payment_source:"direct",
          original_payment_source:expectedSource,
          original_payment_event_id:posting.source_id,
          delivery_time_basis:"central_one_completion_observed_at",
          valuation_quality:rateQuality,
          valuation_rate_source:rateSource,
          valuation_rate_observed_at:rateObservedAt,
          ...(rateProofReference ? {rate_proof_reference:rateProofReference} : {}),
          cogs_status:"unconfirmed_provider_cost_not_included",
        },
      },
      lines:[
        {
          account_id:advanceAccount.id,asset_code:posting.asset_code,side:"debit",amount:nativeAmountText,
          fx_rate_to_usdt:formatFixed(rateUnits,RATE_SCALE),
          rate_source:rateSource,rate_quality:rateQuality,rate_observed_at:rateObservedAt,
          memo:"Liquida el anticipo del pago directo con la misma unidad y valoración histórica recibidas.",
        },
        {
          account_id:revenueAccount.id,asset_code:"USDT",side:"credit",amount:functionalAmountText,
          fx_rate_to_usdt:"1",rate_source:"base_currency",rate_quality:rateQuality,
          rate_observed_at:occurredAt,
          memo:"Ingreso funcional calculado usando la valoración histórica del pago; conserva su calidad original.",
        },
      ],
    });
  }

  function buildWalletOrderRefundPayload(input) {
    const data = input || {};
    const order = data.order || {};
    const purchase = data.walletTransaction || {};
    const refund = data.refundTransaction || {};
    const advanceJournalTransaction = data.advanceJournalTransaction || {};
    const advanceJournalEntries = data.advanceJournalEntries;
    const advanceReversalTransactions = data.advanceReversalTransactions;
    const saleJournalTransactions = data.saleJournalTransactions;
    const accounts = data.accounts || {};
    const fail = (error) => ({payload:null,error,debit_usdt:null,credit_usdt:null});

    // Validate the original purchase without treating the expected refund row as a conflict.
    const purchaseError = validateWalletPurchaseEvidence(order,purchase,[],true);
    if (purchaseError) return fail(purchaseError);

    const terminalStatuses = ["failed","cancelled","rejected"];
    if (!terminalStatuses.includes(order.status) || !terminalStatuses.includes(order.central_one_status)) {
      return fail("La devolución solo se reconoce con pedido y Central One en estado fallido, cancelado o rechazado.");
    }
    const providerReference = order.central_one_order_id || order.central_one_reference_code || order.central_one_request_id;
    const refundConfirmed = order.central_one_response?.refund?.refunded === true ||
      order.central_one_response?.refund?.refunded === "true";
    const walletRefund = order.central_one_response?.wallet_refund || {};
    if (!refundConfirmed || !isNonEmpty(order.central_one_order_id)) {
      return fail("Central One no conserva una confirmación verificable de devolución para este pedido.");
    }
    if (walletRefund.refunded !== true || walletRefund.currency !== "USD") {
      return fail("La base aún no confirma que la devolución se haya acreditado en la cartera del cliente.");
    }
    if (!Array.isArray(saleJournalTransactions)) {
      return fail("Debe comprobarse el diario para descartar una venta reconocida previamente.");
    }
    if (saleJournalTransactions.some((tx) => tx && tx.transaction_type === "sale_recognition" &&
        tx.ledger_version === 2 && tx.external_source === "central_one_order" &&
        tx.external_reference === providerReference)) {
      return fail("El pedido ya tiene una venta reconocida; requiere reversión explícita de esa venta antes del reembolso.");
    }

    const refundId = String(refund.id || "").trim();
    const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    if (!uuid.test(refundId) ||
        refund.order_id !== order.id ||
        refund.user_id !== order.user_id ||
        refund.kind !== "refund" ||
        refund.currency !== "USD") {
      return fail("La devolución de cartera no coincide con el pedido, propietario o tipo de movimiento.");
    }
    const purchaseAmount = parseFixed(purchase.amount,AMOUNT_SCALE,16);
    const refundAmount = parseFixed(refund.amount,AMOUNT_SCALE,16);
    if (purchaseAmount === null || refundAmount === null || purchaseAmount !== refundAmount) {
      return fail("El importe restaurado en cartera no coincide con el débito original.");
    }
    const walletRefundAmount = parseFixed(walletRefund.credited_amount,AMOUNT_SCALE,16);
    if (walletRefundAmount === null || walletRefundAmount !== refundAmount) {
      return fail("El importe de la confirmación de wallet_refund no coincide con el movimiento acreditado.");
    }
    const occurredAt = normalizeTimestamp(refund.created_at);
    if (!occurredAt) return fail("Falta la fecha del abono de devolución en cartera.");

    const advanceAccount = resolveJournalAccount(accounts.customerAdvanceUsdtAccount,"USDT",["liability"],"anticipo USDT");
    const coronaAccount = resolveJournalAccount(accounts.coronaLiabilityAccount,"CORONA",["liability"],"obligación de Coronas");
    if (advanceAccount.error) return fail(advanceAccount.error);
    if (coronaAccount.error) return fail(coronaAccount.error);
    const advanceError = validatePostedWalletAdvance(
      order,purchase,advanceJournalTransaction,advanceJournalEntries,advanceReversalTransactions,
      coronaAccount.id,advanceAccount.id
    );
    if (advanceError) return fail(advanceError);

    const key = stableSourceKey("wallet_refund",refundId,"advance_refund");
    if (!key) return fail("No se pudo crear la clave idempotente de la devolución.");

    const amount = formatFixed(refundAmount,AMOUNT_SCALE);
    return buildJournalPayload({
      header:{
        transaction_type:"refund",
        description:"Reembolso a la cartera tras devolución confirmada del pedido",
        occurred_at:occurredAt,
        external_source:"wallet_transactions",
        external_reference:refundId,
        idempotency_key:key,
        metadata:{
          order_reference:String(order.order_code || order.id),
          provider_refund_confirmed:true,
          provider_refund_value_not_represented:true,
          phase:"restore_corona_liability_from_wallet_refund",
          cogs_status:"no_sale_recognition",
        },
      },
      lines:[
        {
          account_id:advanceAccount.id,asset_code:"USDT",side:"debit",amount,
          fx_rate_to_usdt:"1",rate_source:"base_currency",rate_quality:"confirmed",
          rate_observed_at:occurredAt,
          memo:"Cancela el anticipo del pedido fallido.",
        },
        {
          account_id:coronaAccount.id,asset_code:"CORONA",side:"credit",amount,
          fx_rate_to_usdt:"1",rate_source:"contractual_parity",rate_quality:"confirmed",
          rate_observed_at:occurredAt,
          memo:"Restaura la obligación de Coronas después del abono exacto en la cartera.",
        },
      ],
    });
  }

  function resolveJournalAccount(reference, expectedAsset, allowedClasses, label) {
    if (!reference || typeof reference !== "object" || Array.isArray(reference)) {
      return {id:null,error:`Falta la ficha contable de ${label}.`};
    }
    const id = String(reference.account_id || reference.id || "").trim();
    const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    if (!uuid.test(id)) return {id:null,error:`El identificador de ${label} no es válido.`};
    if (reference.asset_code !== expectedAsset) {
      return {id:null,error:`La cuenta de ${label} no utiliza la unidad ${expectedAsset}.`};
    }
    if (!allowedClasses.includes(reference.account_class)) {
      return {id:null,error:`La clasificación de ${label} no es válida.`};
    }
    if (reference.is_active !== true || reference.is_posting_enabled !== true) {
      return {id:null,error:`La cuenta de ${label} está inactiva o bloqueada para contabilización.`};
    }
    return {id,error:null};
  }

  function buildDirectPaymentAdvancePayload(input) {
    const data = input || {};
    const order = data.order || {};
    const candidate = data.paymentCandidate || {};
    const fx = data.fxEvidence || {};
    const accounts = data.accounts || {};
    const fail = (error) => ({payload:null,error,debit_usdt:null,credit_usdt:null});

    if (candidate.eligible !== true || candidate.status !== "ready_for_accounting_review" ||
        !candidate.posting || candidate.posting.posting_type !== "payment_received") {
      return fail("El evento de pago no ha superado la conciliación de origen.");
    }
    const posting = candidate.posting;
    if (!order.id || posting.order_id !== order.id ||
        order.payment_source !== "direct" ||
        order.payment_confirmed_by !== null && order.payment_confirmed_by !== undefined ||
        !isNonEmptyTimestamp(order.payment_confirmed_at) ||
        order.status !== "processing") {
      return fail("El pedido no conserva una confirmación automática directa válida.");
    }
    if (posting.currency !== "CUP" ||
        !["CUP","MOBILE"].includes(posting.asset_code) ||
        !isNonEmptyTimestamp(posting.occurred_at) ||
        !isNonEmptyTimestamp(order.payment_confirmed_at)) {
      return fail("La unidad o fecha del pago directo no es válida.");
    }
    const expectedSource = posting.asset_code === "MOBILE" ? "ete_cubacel" : "transfermovil";
    const expectedTable = posting.asset_code === "MOBILE"
      ? "private.ete_cubacel_events"
      : "private.transfer_cup_events";
    const expectedMethod = posting.asset_code === "MOBILE" ? "Saldo móvil" : "Transferencia CUP";
    const orderEventId = posting.asset_code === "MOBILE"
      ? order.payment_confirmation_event_id
      : order.payment_confirmation_transfer_event_id;
    if (posting.source_system !== expectedSource ||
        posting.source_table !== expectedTable ||
        orderEventId !== posting.source_id ||
        order.payment_confirmation_source !== expectedSource ||
        order.payment_method !== expectedMethod ||
        (posting.asset_code === "CUP" && order.payment_submethod !== "transfermovil")) {
      return fail("El origen, submétodo, evento enlazado y activo nativo del pago no son coherentes.");
    }
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(String(posting.source_id || ""))) {
      return fail("El identificador del evento de pago no es válido.");
    }
    const amount = parseFixed(posting.amount,AMOUNT_SCALE,16);
    const orderAmount = parseFixed(order.price,AMOUNT_SCALE,16);
    if (amount === null || amount <= 0n || orderAmount === null || amount !== orderAmount) {
      return fail("El importe del evento ya no coincide con el precio del pedido.");
    }
    if (!isNonEmpty(posting.source_system) || !isNonEmpty(posting.source_id)) {
      return fail("El evento conciliado no tiene identidad de origen estable.");
    }

    if (fx.asset_code !== posting.asset_code) {
      return fail("La tasa histórica no corresponde a la unidad recibida.");
    }
    const rateUnits = parseFixed(fx.rate_to_usdt,RATE_SCALE,12);
    const rateSource = String(fx.rate_source || "");
    const rateQuality = String(fx.rate_quality || "");
    const rateProofReference = String(fx.proof_reference || "").trim();
    const rateObservedAt = normalizeTimestamp(fx.rate_observed_at);
    if (rateUnits === null || rateUnits <= 0n ||
        !RATE_SOURCES.has(rateSource) || rateSource === "base_currency" ||
        rateSource === "contractual_parity" ||
        !RATE_QUALITIES.has(rateQuality) || !rateObservedAt) {
      return fail("Falta una tasa histórica válida y su calidad/fuente explícita.");
    }
    if (rateQuality === "confirmed" &&
        (rateProofReference.length < 4 || rateProofReference.length > 120)) {
      return fail("Una tasa confirmada necesita una referencia de evidencia de conversión.");
    }
    if (rateSource === "estimated" && rateQuality !== "estimated") {
      return fail("Una tasa estimada debe mantener calidad estimated.");
    }
    if (Date.parse(rateObservedAt) > Date.parse(posting.occurred_at) + 5 * 60 * 1000) {
      return fail("La tasa no puede observarse después del pago.");
    }

    const assetAccount = resolveJournalAccount((accounts.assetAccounts || {})[posting.asset_code],posting.asset_code,["asset"],"activo recibido");
    const advanceAccount = resolveJournalAccount((accounts.customerAdvanceAccounts || {})[posting.asset_code],posting.asset_code,["liability"],"anticipo del pedido");
    if (assetAccount.error) return fail(assetAccount.error);
    if (advanceAccount.error) return fail(advanceAccount.error);
    const key = stableSourceKey(posting.source_system,posting.source_id,"payment_received");
    if (!key) return fail("No se pudo crear la clave idempotente del pago.");
    const nativeAmount = formatFixed(amount,AMOUNT_SCALE);

    return buildJournalPayload({
      header:{
        transaction_type:"payment_received",
        description:posting.asset_code === "MOBILE"
          ? "Pago directo recibido como saldo móvil Cubacel"
          : "Pago directo recibido por Transferencia CUP",
        occurred_at:normalizeTimestamp(posting.occurred_at),
        external_source:posting.source_system,
        external_reference:posting.source_id,
        idempotency_key:key,
        metadata:{
          order_reference:String(order.order_code || order.id),
          source_evidence_quality:String(posting.evidence_quality || "matched_payment_event"),
          verification_policy:String(posting.verification_policy || "exact_source_event_match"),
          rate_quality:rateQuality,
          rate_source:rateSource,
          rate_observed_at:rateObservedAt,
          ...(rateProofReference ? {rate_proof_reference:rateProofReference} : {}),
          phase:"direct_payment_to_pending_order_advance",
        },
      },
      lines:[
        {
          account_id:assetAccount.id,asset_code:posting.asset_code,side:"debit",amount:nativeAmount,
          fx_rate_to_usdt:formatFixed(rateUnits,RATE_SCALE),
          rate_source:rateSource,rate_quality:rateQuality,rate_observed_at:rateObservedAt,
          memo:"Activo recibido por el método de pago directo; importe nativo del evento conciliado.",
        },
        {
          account_id:advanceAccount.id,asset_code:posting.asset_code,side:"credit",amount:nativeAmount,
          fx_rate_to_usdt:formatFixed(rateUnits,RATE_SCALE),
          rate_source:rateSource,rate_quality:rateQuality,rate_observed_at:rateObservedAt,
          memo:"Anticipo del pedido; no es ingreso hasta que se confirme la entrega.",
        },
      ],
    });
  }

  function validateWalletPurchaseEvidence(order, walletTransaction, refundTransactions, allowExistingWalletRefund = false) {
    if (!order || !walletTransaction) return "Falta el pedido o el movimiento original de cartera.";
    if (!Array.isArray(refundTransactions)) return "Debe comprobarse la ausencia de reembolsos del pedido antes de contabilizar.";
    if (refundTransactions.some((row) => row && row.kind === "refund" && row.order_id === order.id &&
        row.user_id === order.user_id && row.currency === "USD")) {
      return "El pedido tiene un reembolso registrado y no debe generar un nuevo anticipo.";
    }
    if (!allowExistingWalletRefund && order.central_one_response?.wallet_refund?.refunded === true) {
      return "El pedido ya registra una devolución confirmada a la cartera.";
    }
    const orderId = String(order.id || "").trim();
    const userId = String(order.user_id || "").trim();
    const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    if (!uuid.test(orderId) || !uuid.test(userId)) return "El pedido o propietario no tiene un identificador válido.";
    if (!uuid.test(String(walletTransaction.id || "")) ||
        walletTransaction.order_id !== orderId ||
        walletTransaction.user_id !== userId ||
        walletTransaction.kind !== "purchase" ||
        walletTransaction.currency !== "USD") {
      return "El débito de cartera no coincide con el pedido, cliente o tipo de movimiento.";
    }
    const walletAmount = parseFixed(walletTransaction.amount, AMOUNT_SCALE, 16);
    const orderPrice = parseFixed(order.price, AMOUNT_SCALE, 16);
    if (walletAmount === null || orderPrice === null || walletAmount <= 0n || walletAmount !== orderPrice) {
      return "El importe debitado de la cartera no coincide exactamente con orders.price.";
    }
    if (!isNonEmptyTimestamp(walletTransaction.created_at)) {
      return "Falta la fecha del débito original de cartera.";
    }
    if (order.payment_source !== "wallet" ||
        order.payment_method !== "Saldo de Tienda El Castillo" ||
        order.payment_confirmed_by !== userId ||
        !isNonEmptyTimestamp(order.payment_confirmed_at) ||
        !isNonEmptyTimestamp(order.paid_at)) {
      return "El pedido no conserva la confirmación original de una compra con cartera.";
    }
    if (order.wallet_refund_amount === null || order.wallet_refund_amount === undefined ||
        !parseFixed(order.wallet_refund_amount, AMOUNT_SCALE, 16) ||
        parseFixed(order.wallet_refund_amount, AMOUNT_SCALE, 16) !== orderPrice) {
      return "La instantánea de valor de devolución no coincide con el débito original de cartera.";
    }
    return null;
  }

  function buildWalletOrderAdvancePayload(input) {
    const data = input || {};
    const order = data.order || {};
    const purchase = data.walletTransaction || {};
    const refundTransactions = data.refundTransactions;
    const accounts = data.accounts || {};
    const fail = (error) => ({payload:null,error,debit_usdt:null,credit_usdt:null});

    const evidenceError = validateWalletPurchaseEvidence(order,purchase,refundTransactions);
    if (evidenceError) return fail(evidenceError);
    if (order.status !== "processing") return fail("Solo se reclasifica como anticipo un pedido pagado en procesamiento.");
    if (["completed","failed","cancelled","rejected"].includes(order.central_one_status)) {
      return fail("El estado final del proveedor no admite crear un anticipo pendiente.");
    }
    const coronaAccount = resolveJournalAccount(accounts.coronaLiabilityAccount,"CORONA",["liability"],"obligación de Coronas");
    const advanceAccount = resolveJournalAccount(accounts.customerAdvanceUsdtAccount,"USDT",["liability"],"anticipo USDT");
    if (coronaAccount.error) return fail(coronaAccount.error);
    if (advanceAccount.error) return fail(advanceAccount.error);

    const amount = formatFixed(parseFixed(purchase.amount,AMOUNT_SCALE,16),AMOUNT_SCALE);
    const occurredAt = normalizeTimestamp(purchase.created_at);
    const key = stableSourceKey("wallet_purchase",purchase.id || order.id,"customer_advance");
    if (!key) return fail("No se pudo crear la clave idempotente del anticipo.");

    return buildJournalPayload({
      header:{
        transaction_type:"customer_advance",
        description:"Compra con Coronas: reclasificación del saldo consumido a anticipo del pedido",
        occurred_at:occurredAt,
        external_source:"wallet_transactions",
        external_reference:String(purchase.id || order.id),
        idempotency_key:key,
        metadata:{
          order_reference:String(order.order_code || order.id),
          phase:"wallet_debit_to_pending_order_advance",
          cogs_status:"not_available_until_provider_charge_is_verified",
        },
      },
      lines:[
        {
          account_id:coronaAccount.id,asset_code:"CORONA",side:"debit",amount,
          fx_rate_to_usdt:"1",rate_source:"contractual_parity",rate_quality:"confirmed",
          rate_observed_at:occurredAt,
          memo:"Reduce la obligación de Coronas gastadas por el cliente.",
        },
        {
          account_id:advanceAccount.id,asset_code:"USDT",side:"credit",amount,
          fx_rate_to_usdt:"1",rate_source:"base_currency",rate_quality:"confirmed",
          rate_observed_at:occurredAt,
          memo:"Crea el anticipo del pedido que aún no se ha entregado.",
        },
      ],
    });
  }

  function buildWalletOrderSaleRecognitionPayload(input) {
    const data = input || {};
    const order = data.order || {};
    const purchase = data.walletTransaction || {};
    const refundTransactions = data.refundTransactions;
    const advanceJournalTransaction = data.advanceJournalTransaction || {};
    const advanceJournalEntries = data.advanceJournalEntries;
    const advanceReversalTransactions = data.advanceReversalTransactions;
    const accounts = data.accounts || {};
    const fail = (error) => ({payload:null,error,debit_usdt:null,credit_usdt:null});

    const evidenceError = validateWalletPurchaseEvidence(order,purchase,refundTransactions);
    if (evidenceError) return fail(evidenceError);
    if (order.status !== "completed" || order.central_one_status !== "completed") {
      return fail("La venta solo se reconoce cuando pedido y Central One están ambos completados.");
    }
    const providerReference = order.central_one_order_id || order.central_one_reference_code || order.central_one_request_id;
    if (!isNonEmpty(providerReference) || !isNonEmptyTimestamp(order.central_one_checked_at)) {
      return fail("Falta la referencia del proveedor o la hora observada de entrega.");
    }
    const advanceAccount = resolveJournalAccount(accounts.customerAdvanceUsdtAccount,"USDT",["liability"],"anticipo USDT");
    const revenueAccount = resolveJournalAccount(accounts.salesRevenueAccount,"USDT",["revenue"],"ingresos por ventas");
    const coronaAccount = resolveJournalAccount(accounts.coronaLiabilityAccount,"CORONA",["liability"],"obligación de Coronas");
    if (advanceAccount.error) return fail(advanceAccount.error);
    if (revenueAccount.error) return fail(revenueAccount.error);
    if (coronaAccount.error) return fail(coronaAccount.error);
    const advanceError = validatePostedWalletAdvance(
      order,purchase,advanceJournalTransaction,advanceJournalEntries,advanceReversalTransactions,
      coronaAccount.id,advanceAccount.id
    );
    if (advanceError) return fail(advanceError);

    const amount = formatFixed(parseFixed(purchase.amount,AMOUNT_SCALE,16),AMOUNT_SCALE);
    const occurredAt = normalizeTimestamp(order.central_one_checked_at);
    const orderReference = String(order.id);
    const key = stableSourceKey("central_one",orderReference,"delivery_completed");
    if (!key) return fail("No se pudo crear la clave idempotente del reconocimiento de venta.");

    return buildJournalPayload({
      header:{
        transaction_type:"sale_recognition",
        description:"Venta reconocida tras entrega confirmada por Central One",
        occurred_at:occurredAt,
        external_source:"central_one_order",
        external_reference:String(providerReference),
        idempotency_key:key,
        metadata:{
          order_reference:String(order.order_code || order.id),
          payment_source:"wallet",
          delivery_time_basis:"central_one_completion_observed_at",
          cogs_status:"unconfirmed_provider_cost_not_included",
          provider_reference:String(providerReference),
        },
      },
      lines:[
        {
          account_id:advanceAccount.id,asset_code:"USDT",side:"debit",amount,
          fx_rate_to_usdt:"1",rate_source:"base_currency",rate_quality:"confirmed",
          rate_observed_at:occurredAt,
          memo:"Liquida el anticipo generado cuando se consumió la cartera.",
        },
        {
          account_id:revenueAccount.id,asset_code:"USDT",side:"credit",amount,
          fx_rate_to_usdt:"1",rate_source:"base_currency",rate_quality:"confirmed",
          rate_observed_at:occurredAt,
          memo:"Venta reconocida al observar la entrega completada.",
        },
      ],
    });
  }

  function isNonEmpty(value) {
    return typeof value === "string" && value.trim().length > 0;
  }

  function isNonEmptyTimestamp(value) {
    return typeof value === "string" && value.trim().length > 0 &&
      Number.isFinite(Date.parse(value));
  }

  function buildCoronaDepositPayload(input) {
    const data = input || {};
    const deposit = data.deposit || {};
    const walletTransaction = data.walletTransaction || {};
    const accounts = data.accounts || {};
    const fail = (error) => ({
      payload: null,
      error,
      debit_usdt: null,
      credit_usdt: null,
    });

    const depositId = String(deposit.id || "").trim();
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(depositId)) {
      return fail("La recarga no tiene un identificador válido.");
    }
    if (deposit.status !== "approved") return fail("Solo se puede preparar el asiento de una recarga aprobada.");

    const methodCurrency = {
      "Transferencia CUP": "CUP",
      "Saldo móvil": "MOBILE",
      "USDT": "USDT",
    };
    const currency = String(deposit.currency || "").toUpperCase();
    if (!methodCurrency[deposit.payment_method] || methodCurrency[deposit.payment_method] !== currency) {
      return fail("El método de recarga y la moneda original no coinciden.");
    }

    const occurredAt = normalizeTimestamp(deposit.reviewed_at);
    const rateObservedAt = normalizeTimestamp(deposit.created_at);
    if (!occurredAt || !rateObservedAt) return fail("Faltan las fechas verificables de creación y aprobación de la recarga.");

    const nativeAmount = parseFixed(deposit.amount, AMOUNT_SCALE, 16);
    const creditedAmount = parseFixed(deposit.credited_amount, AMOUNT_SCALE, 16);
    const bonusAmount = parseFixed(deposit.welcome_bonus_amount === null || deposit.welcome_bonus_amount === undefined ? "0" : deposit.welcome_bonus_amount, AMOUNT_SCALE, 16);
    if (nativeAmount === null || nativeAmount <= 0n) return fail("El importe recibido no es válido.");
    if (creditedAmount === null || creditedAmount <= 0n) return fail("El crédito base de Coronas no es válido.");
    if (bonusAmount === null || bonusAmount < 0n) return fail("El bono de bienvenida no es válido.");

    const expectedWalletAmount = creditedAmount + bonusAmount;
    const walletAmount = parseFixed(walletTransaction.amount, AMOUNT_SCALE, 16);
    const uuidPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
    const reviewerId = String(deposit.reviewed_by || "").trim();
    const walletCreatedAt = normalizeTimestamp(walletTransaction.created_at);
    if (!uuidPattern.test(String(walletTransaction.id || "")) ||
        !walletCreatedAt ||
        Math.abs(Date.parse(walletCreatedAt) - Date.parse(occurredAt)) > 5 * 60 * 1000) {
      return fail("El movimiento de cartera no conserva su ID o fecha de creación junto a la aprobación.");
    }
    if (walletTransaction.deposit_id !== depositId ||
        walletTransaction.kind !== "deposit" ||
        walletTransaction.currency !== "USD" ||
        walletAmount === null ||
        walletAmount !== expectedWalletAmount) {
      return fail("El movimiento USD acreditado en la cartera no coincide con la recarga aprobada.");
    }
    if (!uuidPattern.test(String(deposit.user_id || "")) ||
        !uuidPattern.test(reviewerId)) {
      return fail("La recarga o el administrador que la aprobó no conservan una referencia válida.");
    }
    if (walletTransaction.user_id !== deposit.user_id) {
      return fail("La recarga y su movimiento de cartera no pertenecen al mismo cliente.");
    }

    const assetAccount = resolveJournalAccount((accounts.assetAccounts || {})[currency],currency,["asset"],"activo recibido");
    const liabilityAccount = resolveJournalAccount(accounts.coronaLiabilityAccount,"CORONA",["liability"],"obligación de Coronas");
    const promotionAccount = bonusAmount > 0n
      ? resolveJournalAccount(accounts.promotionExpenseAccount,"USDT",["expense"],"gasto promocional")
      : {id:null,error:null};
    if (assetAccount.error) return fail(assetAccount.error);
    if (liabilityAccount.error) return fail(liabilityAccount.error);
    if (promotionAccount.error) return fail(promotionAccount.error);
    const conversionClearingAccount = accounts.conversionClearingAccount
      ? resolveJournalAccount(accounts.conversionClearingAccount,"USDT",["clearing"],"cuenta puente de conversión")
      : {id:null,error:"Falta la cuenta puente para diferencias de conversión pendientes de conciliar."};


    let rateUnits;
    let rateSource;
    if (currency === "USDT") {
      const exchangeRate = parseFixed(deposit.exchange_rate, RATE_SCALE, 12);
      if (exchangeRate !== RATE_FACTOR) return fail("La recarga USDT debe conservar una tasa de 1:1.");
      rateUnits = RATE_FACTOR;
      rateSource = "base_currency";
    } else {
      rateUnits = reciprocalRateToScale(deposit.exchange_rate);
      if (rateUnits === null) return fail("La tasa de recarga CUP/MOBILE no es válida.");
      rateSource = "owner_observed";
    }

    const rate = formatFixed(rateUnits, RATE_SCALE);
    // The deposit exchange_rate proves the customer-credit pricing snapshot,
    // not the owner's independently realizable FX value for CUP/MOBILE.
    // Keep those valuations partial until a real conversion reference is captured.
    const assetRateQuality = currency === "USDT" ? "confirmed" : "partial";
    const lines = [
      {
        account_id: assetAccount.id,
        asset_code: currency,
        side: "debit",
        amount: formatFixed(nativeAmount, AMOUNT_SCALE),
        fx_rate_to_usdt: rate,
        rate_source: rateSource,
        rate_quality: assetRateQuality,
        rate_observed_at: rateObservedAt,
        memo: currency === "USDT"
          ? "Activo recibido en USDT; unidad funcional base."
          : "Activo recibido. Tasa aplicada al crédito del cliente; valoración del activo en USDT parcial hasta evidencia de conversión.",
      },
      {
        account_id: liabilityAccount.id,
        asset_code: "CORONA",
        side: "credit",
        amount: formatFixed(creditedAmount + bonusAmount, AMOUNT_SCALE),
        fx_rate_to_usdt: "1",
        rate_source: "contractual_parity",
        rate_quality: "confirmed",
        rate_observed_at: occurredAt,
        memo: "Crédito base más bono aprobado; obligación total con el cliente.",
      },
    ];

    if (bonusAmount > 0n) {
      lines.push({
        account_id: promotionAccount.id,
        asset_code: "USDT",
        side: "debit",
        amount: formatFixed(bonusAmount, AMOUNT_SCALE),
        fx_rate_to_usdt: "1",
        rate_source: "base_currency",
        rate_quality: "confirmed",
        rate_observed_at: occurredAt,
        memo: "Bono de bienvenida; no es efectivo recibido.",
      });
    }

    const nativeFunctional = multiplyToFunctional(nativeAmount, rateUnits);
    const conversionDifference = nativeFunctional - creditedAmount;
    if (conversionDifference !== 0n) {
      if (conversionClearingAccount.error) return fail(conversionClearingAccount.error);
      lines.push({
        account_id: conversionClearingAccount.id,
        asset_code: "USDT",
        side: conversionDifference > 0n ? "credit" : "debit",
        amount: formatFixed(conversionDifference > 0n ? conversionDifference : -conversionDifference, FUNCTIONAL_SCALE),
        fx_rate_to_usdt: "1",
        rate_source: "base_currency",
        rate_quality: "confirmed",
        rate_observed_at: occurredAt,
        memo: "Residuo entre el activo recibido y el crédito Corona redondeado; pendiente de conciliación, no se reconoce como beneficio.",
      });
    }

    const key = stableSourceKey("wallet_deposit", depositId, "corona_deposit");
    if (!key) return fail("No se pudo crear la clave idempotente de la recarga.");

    return buildJournalPayload({
      header: {
        transaction_type: "corona_deposit",
        description: "Recarga de Coronas aprobada",
        occurred_at: occurredAt,
        external_source: "wallet_deposits",
        external_reference: depositId,
        idempotency_key: key,
        metadata: {
          source_currency: currency,
          payment_method: deposit.payment_method,
          time_basis: "deposit_approval_observed_at",
          credited_amount_corona: formatFixed(creditedAmount, AMOUNT_SCALE),
          welcome_bonus_amount_corona: formatFixed(bonusAmount, AMOUNT_SCALE),
          exchange_rate_snapshot: String(deposit.exchange_rate),
          valuation_basis: currency === "USDT" ? "base_currency" : "customer_credit_rate_snapshot_partial_fx",
        },
      },
      lines,
    });
  }

  function buildJournalPayload(input) {
    const data = input || {};
    const header = data.header || {};
    const rows = data.lines;
    const fail = (error) => ({
      payload: null,
      error,
      debit_usdt: null,
      credit_usdt: null,
    });

    if (!Array.isArray(rows) || rows.length < 2 || rows.length > 32) {
      return fail("El asiento necesita entre dos y 32 líneas.");
    }

    const transactionType = String(header.transaction_type || "").trim();
    const description = String(header.description || "").trim();
    const occurredAt = normalizeTimestamp(header.occurred_at);
    const externalSource = header.external_source ? String(header.external_source).trim() : null;
    const externalReference = header.external_reference ? String(header.external_reference).trim() : null;
    const idempotencyKey = String(header.idempotency_key || "").trim();
    const metadata = header.metadata === undefined ? {} : header.metadata;

    if (!transactionType || transactionType.length > 40) return fail("Falta el tipo de asiento.");
    if (description.length < 3 || description.length > 240) return fail("La descripción debe tener entre 3 y 240 caracteres.");
    if (!occurredAt) return fail("La fecha del asiento no es válida.");
    if (idempotencyKey.length < 8 || idempotencyKey.length > 120) return fail("La clave de idempotencia no es válida.");
    if (externalSource && externalSource.length > 80) return fail("El origen externo es demasiado largo.");
    if (externalReference && externalReference.length > 120) return fail("La referencia externa es demasiado larga.");
    if (!metadata || typeof metadata !== "object" || Array.isArray(metadata)) return fail("Los metadatos deben ser un objeto.");

    const accountIds = new Set();
    const normalizedLines = [];
    let debitTotal = 0n;
    let creditTotal = 0n;

    for (const [index, row] of rows.entries()) {
      if (!row || typeof row !== "object" || Array.isArray(row)) {
        return fail(`La línea ${index + 1} no es válida.`);
      }
      const accountId = String(row.account_id || "").trim();
      if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(accountId)) {
        return fail(`La cuenta de la línea ${index + 1} no tiene un UUID válido.`);
      }
      if (accountIds.has(accountId)) return fail("Una cuenta solo puede aparecer una vez por asiento.");
      accountIds.add(accountId);

      const asset = String(row.asset_code || "").toUpperCase();
      if (!ASSETS.has(asset)) return fail(`Unidad no admitida en la línea ${index + 1}.`);
      const side = String(row.side || "").toLowerCase();
      if (side !== "debit" && side !== "credit") return fail(`Débito o crédito inválido en la línea ${index + 1}.`);

      const amountUnits = parseFixed(row.amount, AMOUNT_SCALE, 16);
      if (amountUnits === null || (amountUnits === 0n && transactionType !== "opening_balance")) {
        return fail(`Importe nativo no válido en la línea ${index + 1}.`);
      }
      const rateUnits = parseFixed(row.fx_rate_to_usdt, RATE_SCALE, 12);
      if (rateUnits === null || rateUnits <= 0n) return fail(`Tasa a USDT no válida en la línea ${index + 1}.`);

      const rateSource = String(row.rate_source || "");
      const rateQuality = String(row.rate_quality || "");
      if (!RATE_SOURCES.has(rateSource)) return fail(`Fuente de tasa no admitida en la línea ${index + 1}.`);
      if (!RATE_QUALITIES.has(rateQuality)) return fail(`Calidad de tasa no admitida en la línea ${index + 1}.`);
      if (rateSource === "estimated" && rateQuality !== "estimated") {
        return fail("Una tasa estimada debe conservar calidad estimated.");
      }
      if (asset === "USDT" && (rateUnits !== RATE_FACTOR || rateSource !== "base_currency")) {
        return fail("USDT debe valorarse exactamente a 1 con fuente base_currency.");
      }
      if (asset === "CORONA" && (rateUnits !== RATE_FACTOR || rateSource !== "contractual_parity")) {
        return fail("Corona debe conservar la paridad contractual 1:1.");
      }
      if (rateSource === "base_currency" && asset !== "USDT") {
        return fail("base_currency solo puede utilizarse para USDT.");
      }
      if (rateSource === "contractual_parity" && asset !== "CORONA") {
        return fail("contractual_parity solo puede utilizarse para Corona.");
      }

      const rateObservedAt = normalizeTimestamp(row.rate_observed_at);
      if (!rateObservedAt) return fail(`Falta la fecha de observación de la tasa en la línea ${index + 1}.`);
      if (Date.parse(rateObservedAt) > Date.parse(occurredAt) + 5 * 60 * 1000) {
        return fail("Una tasa no puede observarse después del hecho contable.");
      }

      if (row.memo !== undefined && row.memo !== null && String(row.memo).length > 240) {
        return fail(`La nota de la línea ${index + 1} supera los 240 caracteres.`);
      }

      const functionalUnits = multiplyToFunctional(amountUnits, rateUnits);
      if (amountUnits > 0n && functionalUnits === 0n) {
        return fail("Una línea no puede redondearse a cero USDT funcional.");
      }
      if (side === "debit") debitTotal += functionalUnits;
      else creditTotal += functionalUnits;

      normalizedLines.push({
        account_id: accountId,
        side,
        amount: formatFixed(amountUnits, AMOUNT_SCALE),
        fx_rate_to_usdt: formatFixed(rateUnits, RATE_SCALE),
        rate_source: rateSource,
        rate_quality: rateQuality,
        rate_observed_at: rateObservedAt,
        ...(row.memo ? { memo: String(row.memo) } : {}),
      });
    }

    if (debitTotal !== creditTotal) {
      return {
        payload: null,
        error: "El asiento no cuadra en USDT funcional.",
        debit_usdt: formatFixed(debitTotal, FUNCTIONAL_SCALE),
        credit_usdt: formatFixed(creditTotal, FUNCTIONAL_SCALE),
      };
    }

    const payload = {
      transaction_type: transactionType,
      description,
      occurred_at: occurredAt,
      external_source: externalSource,
      external_reference: externalReference,
      idempotency_key: idempotencyKey,
      lines: normalizedLines,
      metadata,
    };
    return {
      payload,
      error: null,
      debit_usdt: formatFixed(debitTotal, FUNCTIONAL_SCALE),
      credit_usdt: formatFixed(creditTotal, FUNCTIONAL_SCALE),
    };
  }

  window.castleOwnerFinancialJournalV2 = {
    parseFixed,
    formatFixed,
    multiplyToFunctional,
    stableSourceKey,
    buildJournalPayload,
    reciprocalRateToScale,
    buildCoronaDepositPayload,
    buildWalletOrderAdvancePayload,
    buildWalletOrderSaleRecognitionPayload,
    buildDirectPaymentAdvancePayload,
    buildWalletOrderRefundPayload,
    buildDirectPaymentSaleRecognitionPayload,
  };
})();
