package cu.tiendaelcastillo.etecsa

import java.math.BigDecimal
import java.math.RoundingMode
import java.security.MessageDigest
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.time.format.ResolverStyle
import java.util.Locale

/**
 * Strict parser for inbound Transfermóvil recipient notices delivered by PAGOxMOVIL.
 *
 * It accepts only the two observed recipient formats. The sender phone is required
 * by the checkout and therefore must also be present in the incoming bank notice
 * for automatic confirmation. A notice without it is retained for manual review.
 *
 * The full recipient account is hashed immediately and is never returned or stored.
 */
object TransfermovilSmsParser {
    private const val EXPECTED_SENDER = "PAGOxMOVIL"

    private val incomingWithPhone = Regex(
        "^El titular del tel[eé]fono\\s+(\\+?53[56]\\d{7})\\s+le ha realizado una transferencia a la cuenta\\s+(\\d{12,20})\\s+de\\s+([0-9]+(?:[.,][0-9]{1,2})?)\\s+CUP\\b",
        RegexOption.IGNORE_CASE
    )

    private val incomingWithoutPhone = Regex(
        "^Se ha realizado una transferencia a la cuenta\\s+(\\d{12,20})\\s+de\\s+([0-9]+(?:[.,][0-9]{1,2})?)\\s+CUP\\b",
        RegexOption.IGNORE_CASE
    )

    private val outgoing = Regex(
        "^(?:Usted\\s+ha\\s+(?:transferido|realizado|hecho|enviado)|Ha\\s+realizado\\s+una\\s+transferencia\\s+desde)\\b",
        RegexOption.IGNORE_CASE
    )

    private val referencePattern = Regex(
        "\\bNro\\.?\\s*Transacci[oó]n\\s*:?\\s*([A-Z0-9]{8,32})\\b",
        RegexOption.IGNORE_CASE
    )

    private val datePattern = Regex(
        "\\bFecha\\s*:?\\s*(\\d{1,2}/\\d{1,2}/\\d{4})\\b",
        RegexOption.IGNORE_CASE
    )

    private val dateFormatter = DateTimeFormatter
        .ofPattern("d/M/uuuu", Locale.ROOT)
        .withResolverStyle(ResolverStyle.STRICT)

    data class IncomingTransfer(
        val amount: String,
        val senderPhone: String?,
        val recipientAccountHash: String,
        val recipientAccountLast4: String,
        val transactionReference: String,
        val operationDate: String,
        val autoEligible: Boolean
    )

    fun parse(senderTitle: CharSequence?, body: CharSequence?): IncomingTransfer? {
        if (!senderTitle?.toString().orEmpty().trim().equals(EXPECTED_SENDER, ignoreCase = true)) {
            return null
        }

        val normalizedBody = body?.toString()?.replace(Regex("\\s+"), " ")?.trim().orEmpty()
        if (normalizedBody.isEmpty() || outgoing.containsMatchIn(normalizedBody)) return null

        var senderPhone: String? = null
        var recipientAccount: String? = null
        var amountRaw: String? = null

        val withPhone = incomingWithPhone.find(normalizedBody)
        if (withPhone != null) {
            senderPhone = normalizePhone(withPhone.groupValues[1]) ?: return null
            recipientAccount = withPhone.groupValues[2]
            amountRaw = withPhone.groupValues[3]
        } else {
            val withoutPhone = incomingWithoutPhone.find(normalizedBody) ?: return null
            recipientAccount = withoutPhone.groupValues[1]
            amountRaw = withoutPhone.groupValues[2]
        }

        val reference = referencePattern.find(normalizedBody)
            ?.groupValues?.get(1)?.uppercase(Locale.ROOT)
            ?: return null
        val dateRaw = datePattern.find(normalizedBody)?.groupValues?.get(1) ?: return null
        val operationDate = try {
            LocalDate.parse(dateRaw, dateFormatter).toString()
        } catch (_: Exception) {
            return null
        }

        val accountDigits = recipientAccount.filter(Char::isDigit)
        if (accountDigits.length !in 12..20) return null

        val amount = normalizeAmount(amountRaw ?: return null) ?: return null
        val accountHash = MessageDigest.getInstance("SHA-256")
            .digest(accountDigits.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }

        return IncomingTransfer(
            amount = amount,
            senderPhone = senderPhone,
            recipientAccountHash = accountHash,
            recipientAccountLast4 = accountDigits.takeLast(4),
            transactionReference = reference,
            operationDate = operationDate,
            autoEligible = senderPhone != null
        )
    }

    /**
     * Identifies one PAGOxMOVIL operation, not just its reference number.
     * The SMS message timestamp is stable across Android notification reposts;
     * date, amount and sender distinguish a reference reused by a later notice.
     */
    fun fingerprint(
        packageName: String,
        accountHash: String,
        reference: String,
        amount: String,
        senderPhone: String?,
        operationDate: String,
        messageTimeMs: Long,
        messageTimeSource: String = "legacy_unknown"
    ): String {
        require(packageName.matches(Regex("[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+")))
        require(accountHash.matches(Regex("[a-f0-9]{64}")))
        require(reference.matches(Regex("[A-Z0-9]{8,32}")))
        require(amount.matches(Regex("[0-9]+\\.[0-9]{2}")))
        require(senderPhone == null || senderPhone.matches(Regex("[56]\\d{7}")))
        require(operationDate.matches(Regex("\\d{4}-\\d{2}-\\d{2}")))
        require(messageTimeMs > 0L)
        require(messageTimeSource in setOf(
            "messaging_style_arrival",
            "notification_when",
            "notification_posted",
            "legacy_unknown"
        ))
        val value = listOf(
            packageName,
            accountHash,
            operationDate,
            reference,
            amount,
            senderPhone.orEmpty(),
            messageTimeMs.toString(),
            messageTimeSource
        ).joinToString("|")
        return MessageDigest.getInstance("SHA-256")
            .digest(value.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
    }

    private fun normalizePhone(value: String): String? {
        val digits = value.filter(Char::isDigit)
        val national = if (digits.startsWith("53") && digits.length == 10) digits.drop(2) else digits
        return national.takeIf { it.matches(Regex("[56]\\d{7}")) }
    }

    private fun normalizeAmount(value: String): String? {
        return try {
            val amount = BigDecimal(value.replace(',', '.'))
                .setScale(2, RoundingMode.UNNECESSARY)
            amount.takeIf { it > BigDecimal.ZERO }?.toPlainString()
        } catch (_: Exception) {
            null
        }
    }
}
