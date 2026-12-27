package cu.tiendaelcastillo.etecsa

import java.math.BigDecimal
import java.math.RoundingMode
import java.security.MessageDigest
import java.util.Locale

/**
 * Strict parser for the inbound EnZona notification format supplied by the owner.
 * EnZona notices identify a payment by amount and operation reference; they do not
 * expose the BANDEC recipient-card fields used by PAGOxMOVIL.
 *
 * Only the exact observed inbound format is accepted. Unknown variants stay local
 * diagnostics until a real sample is reviewed.
 */
object EnzonaSmsParser {
    private const val EXPECTED_SENDER = "EnZona"

    private val incomingPattern = Regex(
        "^ENZONA\\s+transferencia\\s+recibida\\s+Importe\\s*:\\s*([0-9]+(?:[.,][0-9]{2}))\\s+CUP\\s+No\\.\\s*:\\s*([A-Z0-9]{8,32})$",
        RegexOption.IGNORE_CASE
    )

    data class IncomingPayment(
        val amount: String,
        val transactionReference: String
    )

    fun parse(senderTitle: CharSequence?, body: CharSequence?): IncomingPayment? {
        if (!senderTitle?.toString().orEmpty().trim().equals(EXPECTED_SENDER, ignoreCase = true)) {
            return null
        }

        val normalized = body?.toString()?.replace(Regex("\\s+"), " ")?.trim().orEmpty()
        if (normalized.isEmpty()) return null

        val match = incomingPattern.matchEntire(normalized) ?: return null
        val amount = try {
            BigDecimal(match.groupValues[1].replace(',', '.'))
                .setScale(2, RoundingMode.UNNECESSARY)
                .takeIf { it > BigDecimal.ZERO }
                ?.toPlainString()
                ?: return null
        } catch (_: Exception) {
            return null
        }

        return IncomingPayment(
            amount = amount,
            transactionReference = match.groupValues[2].uppercase(Locale.ROOT)
        )
    }

    /** Stable across notification reposts; amount is separately compared server-side. */
    fun fingerprint(packageName: String, transactionReference: String): String {
        require(packageName.matches(Regex("[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+")) && packageName.length <= 255)
        val reference = transactionReference.uppercase(Locale.ROOT)
        require(reference.matches(Regex("[A-Z0-9]{8,32}")))
        val source = listOf(packageName, reference).joinToString("|")
        return MessageDigest.getInstance("SHA-256")
            .digest(source.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
    }
}
