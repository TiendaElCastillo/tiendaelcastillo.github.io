package cu.tiendaelcastillo.etecsa

import org.json.JSONArray
import org.json.JSONObject
import java.math.BigDecimal
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

/** Server-calculated totals; never conflates bank CUP transfers with mobile balance. */
object PaymentFinancialSummary {
    private data class SourceLabel(val key: String, val title: String, val unit: String)
    private val sourceLabels = listOf(
        SourceLabel("transfer_cup", "Transfermóvil · Transferencias bancarias", "CUP"),
        SourceLabel("ete_cubacel", "ETECSA · Saldo móvil", "CUP de saldo"),
        SourceLabel("enzona_cup", "EnZona · Avisos pendientes", "CUP")
    )
    private val eventDateFormatter = DateTimeFormatter.ofPattern("dd/MM/yyyy HH:mm", Locale.ROOT)

    fun isConfirmedWebEvent(source: String, status: String, webOrder: Boolean, creditVerified: Boolean, orderCode: String): Boolean =
        source != "enzona_cup" && status == "matched" && webOrder && creditVerified && orderCode.isNotBlank()

    private fun isConfirmedWebEvent(event: JSONObject): Boolean = isConfirmedWebEvent(
        event.optString("source"), event.optString("status"), event.optBoolean("web_order"),
        event.optBoolean("credit_verified"), event.optString("order_code")
    )

    fun formatServerResponse(
        summary: JSONObject,
        periodLabel: String,
        localPendingCount: Int = 0,
        localRejectedCount: Int = 0
    ): String {
        val totals = summary.optJSONObject("totals") ?: JSONObject()
        val events = summary.optJSONArray("events") ?: JSONArray()
        return buildString {
            append("Período: ").append(periodLabel).append("\n")
            append("Resumen consultado al servidor: ")
            append(summary.optString("generated_at").takeUnless { it.isBlank() || it == "null" } ?: "sin fecha")
            append("\nAvisos pendientes solo en este teléfono: ").append(localPendingCount.coerceAtLeast(0))
            append(" · Avisos rechazados conservados localmente: ").append(localRejectedCount.coerceAtLeast(0))
            if (localPendingCount > 0 || localRejectedCount > 0) {
                append("\nEstos avisos locales todavía no forman parte de los totales del servidor.")
            }
            append("\n\nLos importes detectados son avisos de ingreso reconocidos por este lector. Solo se cuentan como pagos de la web los que el servidor enlazó y confirmó con un pedido exacto.\n\n")
            sourceLabels.forEach { source ->
                val bucket = totals.optJSONObject(source.key) ?: JSONObject()
                append(source.title).append("\n")
                append("Avisos detectados: ").append(bucket.optInt("event_count"))
                    .append(" · ").append(amount(bucket.optString("detected_amount"))).append(" ").append(source.unit).append("\n")
                append("Pedidos web confirmados: ").append(bucket.optInt("web_confirmed_count"))
                    .append(" · ").append(amount(bucket.optString("web_confirmed_amount"))).append(" ").append(source.unit).append("\n")
                if (source.key != "enzona_cup") {
                    append("Sin pedido web vinculado: ").append(bucket.optInt("unlinked_count"))
                        .append(" · ").append(amount(bucket.optString("unlinked_amount"))).append(" ").append(source.unit).append("\n")
                }
                append("Pendientes: ").append(bucket.optInt("pending_count"))
                    .append(" · Revisión: ").append(bucket.optInt("review_count")).append("\n\n")
            }
            append("Movimientos recientes del servidor:\n")
            if (events.length() == 0) append("No hay avisos en este período.")
            else {
                val count = minOf(events.length(), 12)
                for (index in 0 until count) {
                    val event = events.optJSONObject(index) ?: continue
                    if (index > 0) append("\n")
                    append("• ").append(sourceName(event.optString("source")))
                        .append(" · ").append(amount(event.optString("amount"))).append(" CUP")
                    val postedAt = runCatching {
                        Instant.parse(event.optString("posted_at"))
                            .atZone(ZoneId.systemDefault())
                            .format(eventDateFormatter)
                    }.getOrNull()
                    if (!postedAt.isNullOrBlank()) append(" · ").append(postedAt)
                    if (isConfirmedWebEvent(event)) {
                        append(" · Web: ").append(event.optString("order_code")).append(" (pago confirmado)")
                    } else if (!event.optString("wallet_deposit_id").isNullOrBlank() &&
                        event.optString("wallet_deposit_id") != "null") {
                        append(" · Recarga de Coronas acreditada en la cartera")
                    } else if (event.optString("source") == "enzona_cup") {
                        append(" · Pendiente de verificación independiente del abono")
                    } else if (event.optString("status") == "pending" && event.isNull("order_code")) {
                        append(" · Sin pedido web vinculado; puede haber llegado antes de crearse el pedido")
                    } else append(" · ").append(statusLabel(event.optString("status")))
                    val phoneLast4 = event.optString("sender_last4")
                    if (phoneLast4.isNotBlank() && phoneLast4 != "null") append(" · Remitente •••• ").append(phoneLast4)
                    val reference = event.optString("transaction_reference")
                    if (reference.isNotBlank() && reference != "null") append(" · Ref. ").append(reference)
                }
                if (events.length() > count) append("\nSe muestran los ").append(count).append(" movimientos más recientes.")
            }
            append("\n\nImportante: este resumen cubre solo avisos ETECSA, Transfermóvil y EnZona reconocidos por este lector; no es la contabilidad completa de la tienda. No incluye ventas en efectivo, métodos que el lector todavía no reconoce ni compras pagadas con Coronas. «Sin pedido web vinculado» no significa automáticamente venta externa; el pedido podría crearse después. EnZona no se presenta como pago confirmado sin la verificación independiente del abono. El saldo móvil se mantiene separado de las transferencias bancarias.")
        }
    }

    private fun sourceName(source: String): String = when (source) {
        "transfer_cup" -> "Transfermóvil"
        "ete_cubacel" -> "Saldo móvil"
        "enzona_cup" -> "EnZona"
        else -> "Ingreso reconocido"
    }

    private fun statusLabel(status: String): String = when (status) {
        "pending" -> "Pendiente de conciliación"
        "matched" -> "Conciliado; falta comprobar el pedido"
        "ambiguous" -> "Coincidencia ambigua"
        "conflict" -> "Conflicto"
        "rejected" -> "Rechazado; revisar"
        "manual_review_missing_sender_phone" -> "Falta móvil remitente"
        "manual_review_recipient_mismatch" -> "Cuenta receptora distinta"
        "manual_review_unknown_recipient" -> "Cuenta no autorizada"
        "awaiting_credit_verification" -> "Pendiente de comprobar abono"
        else -> "Estado: $status"
    }

    private fun amount(value: String): String = runCatching {
        BigDecimal(value.ifBlank { "0" }).setScale(2, java.math.RoundingMode.HALF_UP)
            .stripTrailingZeros().toPlainString()
    }.getOrDefault("0")
}
