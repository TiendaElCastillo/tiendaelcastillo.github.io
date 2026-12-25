package cu.tiendaelcastillo.etecsa

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class EnzonaSmsParserTest {
    private val sample = "ENZONA transferencia recibida Importe: 700.00 CUP No.: D7M70sRlkv1z"

    @Test
    fun recognizesTheOwnerSuppliedSampleAsDiagnosticCandidateOnly() {
        val parsed = EnzonaSmsParser.parse("EnZona", sample)

        assertNotNull(parsed)
        assertEquals("700.00", parsed!!.amount)
        assertEquals("D7M70SRLKV1Z", parsed.transactionReference)
    }

    @Test
    fun requiresTheExactEnzonaSenderTitle() {
        assertNull(EnzonaSmsParser.parse("PAGOxMOVIL", sample))
        assertNull(EnzonaSmsParser.parse("5350000000", sample))
        assertNull(EnzonaSmsParser.parse(null, sample))
    }

    @Test
    fun rejectsOutgoingOrNonCUPMessages() {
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
    fun rejectsMissingMalformedOrAdditionalFieldsUntilARealFormatIsValidated() {
        assertNull(EnzonaSmsParser.parse("EnZona", "ENZONA transferencia recibida Importe: 700.00 CUP"))
        assertNull(EnzonaSmsParser.parse("EnZona", "ENZONA transferencia recibida Importe: 700 CUP No.: D7M70sRlkv1z"))
        assertNull(EnzonaSmsParser.parse("EnZona", "ENZONA transferencia recibida Importe: 0.00 CUP No.: D7M70sRlkv1z"))
        assertNull(EnzonaSmsParser.parse("EnZona", "$sample Titular: Nombre Apellido"))
    }

    @Test
    fun rejectsEmptyBodiesAndShortReferences() {
        assertNull(EnzonaSmsParser.parse("EnZona", ""))
        assertNull(EnzonaSmsParser.parse("EnZona", "ENZONA transferencia recibida Importe: 700.00 CUP No.: ABC12"))
    }
}
