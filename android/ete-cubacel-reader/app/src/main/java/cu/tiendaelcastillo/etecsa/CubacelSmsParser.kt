package cu.tiendaelcastillo.etecsa

import java.math.BigDecimal

/** Local-only parser for the exact ETECSA balance-received notification. */
object CubacelSmsParser {
    private val incomingPattern = Regex(
        "^Usted\\s+ha\\s+recibido\\s+([0-9]+(?:[.,][0-9]{1,2})?)\\s+CUP\\s+del\\s+numero\\s+(\\d{8})(?:\\b|\\.)",
        RegexOption.IGNORE_CASE
    )
    private val outgoingPattern = Regex("^Usted\\s+ha\\s+transferido\\b", RegexOption.IGNORE_CASE)

    data class IncomingTransfer(
        val amount: String,
        val senderPhone: String,
        val normalizedBody: String
    )

    fun parse(senderTitle: CharSequence?, body: CharSequence?): IncomingTransfer? {
        if (senderTitle?.toString()?.trim() != "ETECSA") return null
        val normalizedBody = body?.toString()?.replace(Regex("\\s+"), " ")?.trim().orEmpty()
        if (normalizedBody.isEmpty() || outgoingPattern.containsMatchIn(normalizedBody)) return null

        val match = incomingPattern.find(normalizedBody) ?: return null
        val amountRaw = match.groupValues[1].replace(',', '.')
        val senderPhone = match.groupValues[2]
        if (!senderPhone.matches(Regex("[56]\\d{7}"))) return null

        val amount = try {
            BigDecimal(amountRaw).setScale(2).toPlainString()
        } catch (_: NumberFormatException) {
            return null
        }
        if (amount == "0.00" || amount.startsWith("-")) return null

        return IncomingTransfer(
            amount = amount,
            senderPhone = senderPhone,
            normalizedBody = normalizedBody
        )
    }
}
