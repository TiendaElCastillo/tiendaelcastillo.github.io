package cu.tiendaelcastillo.etecsa

import java.security.MessageDigest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TransfermovilSmsParserTest {
    private val account = "0000000000000001"
    private val withPhone =
        "El titular del telefono 5350000001 le ha realizado una transferencia a la cuenta " +
            "$account de 4000.00 CUP. Nro. Transaccion TESTCUP00000001. Fecha: 22/12/2026."
    private val withoutPhone =
        "Se ha realizado una transferencia a la cuenta $account de 1700.00 CUP. " +
            "Nro. Transaccion TESTCUP00000002. Fecha: 24/12/2026."

    @Test
    fun parsesIncomingNoticeWithSenderPhone() {
        val parsed = TransfermovilSmsParser.parse("PAGOxMOVIL", withPhone)

        assertNotNull(parsed)
        assertEquals("4000.00", parsed!!.amount)
        assertEquals("50000001", parsed.senderPhone)
        assertEquals("0001", parsed.recipientAccountLast4)
        assertEquals("TESTCUP00000001", parsed.transactionReference)
        assertEquals("2026-12-22", parsed.operationDate)
        assertTrue(parsed.autoEligible)

        val expectedHash = MessageDigest.getInstance("SHA-256")
            .digest(account.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
        assertEquals(expectedHash, parsed.recipientAccountHash)
    }

    @Test
    fun retainsNoticeWithoutSenderPhoneForManualReviewOnly() {
        val parsed = TransfermovilSmsParser.parse("PAGOxMOVIL", withoutPhone)

        assertNotNull(parsed)
        assertEquals("1700.00", parsed!!.amount)
        assertNull(parsed.senderPhone)
        assertEquals("TESTCUP00000002", parsed.transactionReference)
        assertEquals(false, parsed.autoEligible)
    }

    @Test
    fun fingerprintSeparatesTrustedArrivalFromFallbackTimeSources() {
        val parsed = TransfermovilSmsParser.parse("PAGOxMOVIL", withPhone)!!
        val trusted = TransfermovilSmsParser.fingerprint(
            "com.android.messaging", parsed.recipientAccountHash, parsed.transactionReference,
            parsed.amount, parsed.senderPhone, parsed.operationDate, 1797962400000L,
            "messaging_style_arrival"
        )
        val fallback = TransfermovilSmsParser.fingerprint(
            "com.android.messaging", parsed.recipientAccountHash, parsed.transactionReference,
            parsed.amount, parsed.senderPhone, parsed.operationDate, 1797962400000L,
            "notification_posted"
        )
        assertTrue(trusted != fallback)
    }

    @Test
    fun rejectsOutgoingTransferNotices() {
        val outgoing =
            "Usted ha transferido 1700.00 CUP a la cuenta $account. " +
                "Nro. Transaccion TESTCUP00000002. Fecha: 24/12/2026."

        assertNull(TransfermovilSmsParser.parse("PAGOxMOVIL", outgoing))
        assertNull(TransfermovilSmsParser.parse("ETECSA", withPhone))
    }

    @Test
    fun doesNotAutoParseMiTransferPhoneDestinationNotice() {
        val phoneDestination =
            "PAGOxMOVIL transferencia recibida Importe: 700.00 CUP. " +
                "Número de teléfono: 5350000001. Nro. Transaccion TESTCUP00000003. " +
                "Fecha: 25/12/2026."

        // MiTransfer also uses the PAGOxMOVIL sender, but its phone destination
        // is not a Transfermóvil recipient card. Keep it manual until its format
        // is explicitly implemented and validated with a real sample.
        assertNull(TransfermovilSmsParser.parse("PAGOxMOVIL", phoneDestination))
    }

    @Test
    fun rejectsMessagesWithMissingReferenceOrInvalidDate() {
        val missingReference =
            "Se ha realizado una transferencia a la cuenta $account de 1700.00 CUP. " +
                "Fecha: 24/12/2026."
        val invalidDate =
            "Se ha realizado una transferencia a la cuenta $account de 1700.00 CUP. " +
                "Nro. Transaccion TESTCUP00000002. Fecha: 32/12/2026."

        assertNull(TransfermovilSmsParser.parse("PAGOxMOVIL", missingReference))
        assertNull(TransfermovilSmsParser.parse("PAGOxMOVIL", invalidDate))
    }

    @Test
    fun doesNotTreatLastOperationsHistoryAsSingleIncomingTransfer() {
        val history =
            "Últimas Operaciones\n" +
                "Fecha: 24/12/2026\n" +
                "Servicio: TRAN\n" +
                "Operación: CR\n" +
                "Monto: 1700.00\n" +
                "Moneda: CUP\n" +
                "Número de Transacción: TESTCUP00000002"

        assertNull(TransfermovilSmsParser.parse("PAGOxMOVIL", history))
    }

    @Test
    fun stableFingerprintDeduplicatesTheSameOriginalMessage() {
        val parsed = TransfermovilSmsParser.parse("PAGOxMOVIL", withPhone)!!
        val first = TransfermovilSmsParser.fingerprint(
            "com.android.messaging", parsed.recipientAccountHash, parsed.transactionReference,
            parsed.amount, parsed.senderPhone, parsed.operationDate, 1797962400000L
        )
        val repost = TransfermovilSmsParser.fingerprint(
            "com.android.messaging", parsed.recipientAccountHash, parsed.transactionReference,
            parsed.amount, parsed.senderPhone, parsed.operationDate, 1797962400000L
        )
        assertEquals(first, repost)
        assertEquals(64, first.length)
    }

    @Test
    fun fingerprintSeparatesReferenceReuseOnAnotherDateOrMessage() {
        val parsed = TransfermovilSmsParser.parse("PAGOxMOVIL", withPhone)!!
        val original = TransfermovilSmsParser.fingerprint(
            "com.android.messaging", parsed.recipientAccountHash, parsed.transactionReference,
            parsed.amount, parsed.senderPhone, parsed.operationDate, 1797962400000L
        )
        val nextDay = TransfermovilSmsParser.fingerprint(
            "com.android.messaging", parsed.recipientAccountHash, parsed.transactionReference,
            parsed.amount, parsed.senderPhone, "2026-12-23", 1798048800000L
        )
        val anotherMessage = TransfermovilSmsParser.fingerprint(
            "com.android.messaging", parsed.recipientAccountHash, parsed.transactionReference,
            parsed.amount, parsed.senderPhone, parsed.operationDate, 1797962460000L
        )
        assertTrue(original != nextDay)
        assertTrue(original != anotherMessage)
    }
}
