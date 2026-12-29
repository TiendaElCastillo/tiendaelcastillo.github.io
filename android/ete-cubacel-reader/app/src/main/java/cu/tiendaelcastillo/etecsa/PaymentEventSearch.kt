package cu.tiendaelcastillo.etecsa

import java.text.Normalizer
import java.util.Locale

/**
 * Search helper for already-captured payment notices.
 *
 * It operates only on normalized fields supplied by the encrypted local store;
 * it never reads the SMS inbox or stores the original message body.
 */
internal object PaymentEventSearch {
    /**
     * Human-readable aliases let the owner search by the way an income is
     * described in the app, not by an internal enum stored with the event.
     */
    fun typeSearchTerms(eventType: String, sender: String): List<String> {
        val terms = linkedSetOf<String>()
        if (eventType.isNotBlank()) terms.add(eventType)
        if (sender.isNotBlank()) terms.add(sender)

        when {
            eventType == "transfer_cup" -> terms.addAll(
                listOf("Transferencia CUP", "Transfermóvil", "Transfermovil", "PAGOxMOVIL", "BANDEC")
            )
            eventType == "enzona_cup" || sender.equals("EnZona", ignoreCase = true) ->
                terms.addAll(listOf("Transferencia CUP", "EnZona"))
            sender.equals("ETECSA", ignoreCase = true) ->
                terms.addAll(listOf("Saldo móvil", "Saldo movil", "Cubacel", "ETECSA"))
        }
        return terms.toList()
    }

    fun matches(query: String, searchableValues: List<String>): Boolean {
        val normalizedQuery = normalizeText(query)
        if (normalizedQuery.isBlank()) return true

        val normalizedValues = searchableValues
            .asSequence()
            .filter { it.isNotBlank() && it != "null" }
            .map(::normalizeText)
            .toList()

        val textNeedles = linkedSetOf(normalizedQuery)
        textNeedles.addAll(dateVariants(normalizedQuery))

        if (normalizedValues.any { value ->
                textNeedles.any { needle -> needle.isNotBlank() && value.contains(needle) }
            }) {
            return true
        }

        val queryDigits = digitsOnly(normalizedQuery)
        if (queryDigits.length >= MIN_NUMERIC_QUERY_LENGTH) {
            val phoneNeedles = linkedSetOf(queryDigits)
            if (queryDigits.length == 10 && queryDigits.startsWith(CUBA_COUNTRY_CODE)) {
                phoneNeedles.add(queryDigits.drop(CUBA_COUNTRY_CODE.length))
            }

            val numericValues = searchableValues
                .asSequence()
                .filter { it.isNotBlank() && it != "null" }
                .map(::digitsOnly)
                .filter { it.isNotBlank() }
                .toList()

            if (numericValues.any { value ->
                    phoneNeedles.any { needle -> value.contains(needle) }
                }) {
                return true
            }
        }

        return false
    }

    private fun dateVariants(query: String): Set<String> {
        val variants = linkedSetOf<String>()
        val dayFirst = Regex("""^(\d{1,2})[/.-](\d{1,2})[/.-](\d{4})$""")
            .matchEntire(query)
        if (dayFirst != null) {
            val day = dayFirst.groupValues[1].padStart(2, '0')
            val month = dayFirst.groupValues[2].padStart(2, '0')
            val year = dayFirst.groupValues[3]
            variants.add("$year-$month-$day")
            variants.add("$day/$month/$year")
        }

        val iso = Regex("""^(\d{4})-(\d{2})-(\d{2})$""").matchEntire(query)
        if (iso != null) {
            variants.add("${iso.groupValues[3]}/${iso.groupValues[2]}/${iso.groupValues[1]}")
        }
        return variants
    }

    private fun normalizeText(value: String): String =
        Normalizer.normalize(value, Normalizer.Form.NFD)
            .replace(Regex("\\p{Mn}+"), "")
            .lowercase(Locale.ROOT)
            .trim()

    private fun digitsOnly(value: String): String = value.filter(Char::isDigit)

    private const val CUBA_COUNTRY_CODE = "53"
    private const val MIN_NUMERIC_QUERY_LENGTH = 3
}
