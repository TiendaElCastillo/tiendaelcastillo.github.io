package cu.tiendaelcastillo.etecsa

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class EnzonaSmsParserTest {
    private val sample = "ENZONA transferencia recibida Importe: 700.00 CUP No.: D7M70sRlkv1z"

    @Test
    fun parsesTheObservedIncomingEnzonaNotice() {
        val parsed = EnzonaSmsParser.parse("EnZona", sample)

        assertNotNull(parsed)
        assertEquals("700.00", parsed!!.amount)
        assertEquals("D7M70SRLKV1Z", parsed.transactionReference)
    }

    @Test
    fun requiresTheExactEnzonaNotificationTitle() {
        assertNull(EnzonaSmsParser.parse("PAGOxMOVIL", sample))
        assertNull(EnzonaSmsParser.parse("5350000000", sample))
        assertNull(EnzonaSmsParser.parse(null, sample))
    }

    @Test
    fun rejectsOutgoingOrNonCupNotifications() {
        assertNull(
            EnzonaSmsParser.parse(
                "EnZona",
                "ENZONA transferencia enviada Importe: 700.00 CUP No.: D7M70sRlkv1z"
            )
        )
        assertNull(
            EnzonaSmsParser.parse(
                "EnZona",
                "ENZONA transferencia recibida Importe: 700.00 USD No.: D7M70sRlkv1z"
            )
        )
    }

    @Test
    fun rejectsMalformedOrAdditionalFieldsUntilARealVariantIsReviewed() {
        assertNull(EnzonaSmsParser.parse("EnZona", ""))
        assertNull(EnzonaSmsParser.parse("EnZona", "ENZONA transferencia recibida Importe: 700 CUP No.: D7M70sRlkv1z"))
        assertNull(EnzonaSmsParser.parse("EnZona", "ENZONA transferencia recibida Importe: 0.00 CUP No.: D7M70sRlkv1z"))
        assertNull(EnzonaSmsParser.parse("EnZona", "$sample Titular: Nombre Apellido"))
        assertNull(EnzonaSmsParser.parse("EnZona", "ENZONA transferencia recibida Importe: 700.00 CUP"))
        assertNull(EnzonaSmsParser.parse("EnZona", "ENZONA transferencia recibida Importe: 700.00 CUP No.: ABC12"))
    }

    @Test
    fun fingerprintIsStableForTheSameAppAndOperationReference() {
        val first = EnzonaSmsParser.fingerprint("com.android.messaging", "D7M70sRlkv1z")
        val repost = EnzonaSmsParser.fingerprint("com.android.messaging", "D7M70SRLKV1Z")
        val otherReference = EnzonaSmsParser.fingerprint("com.android.messaging", "A7M70SRLKV1Z")

        assertEquals(first, repost)
        assertNotEquals(first, otherReference)
    }
}
