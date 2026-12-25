package cu.tiendaelcastillo.etecsa

import java.math.BigDecimal
import java.math.RoundingMode
import java.util.Locale

/**
 * Diagnostic-only recognizer for the single EnZona sample supplied by the owner.
 *
 * This format is not yet independently validated. It contains an amount and
 * an operation reference, but no recipient account, sender identity or operation
 * date. Its output must never be stored as a payment event or used to authorize
 * an order.
 */
object EnzonaSmsParser {
    private const val EXPECTED_SENDER = "EnZona"

    private val incomingCandidate = Regex(
        "^ENZONA\\s+transferencia\\s+recibida\\s+Importe\\s*:\\s*([0-9]+(?:[.,][0-9]{2}))\\s+CUP\\s+No\\.\\s*:\\s*([A-Z0-9]{8,32})$",
        RegexOption.IGNORE_CASE
    )

    data class DiagnosticCandidate(
        val amount: String,
        val transactionReference: String
    )

    /**
     * Returns a diagnostic candidate only. This method has no payment-eligible
     * flag and deliberately does not create or enqueue any payment event.
     */
    fun parse(senderTitle: CharSequence?, body: CharSequence?): DiagnosticCandidate? {
        if (!senderTitle?.toString().orEmpty().trim().equals(EXPECTED_SENDER, ignoreCase = true)) {
            return null
        }

        val normalized = body?.toString()?.replace(Regex("\\s+"), " ")?.trim().orEmpty()
        if (normalized.isEmpty()) return null

        val match = incomingCandidate.matchEntire(normalized) ?: return null
        val amount = try {
            BigDecimal(match.groupValues[1].replace(',', '.'))
                .setScale(2, RoundingMode.UNNECESSARY)
                .takeIf { it > BigDecimal.ZERO }
                ?.toPlainString()
                ?: return null
        } catch (_: Exception) {
            return null
        }

        return DiagnosticCandidate(
            amount = amount,
            transactionReference = match.groupValues[2].uppercase(Locale.ROOT)
        )
    }
}
