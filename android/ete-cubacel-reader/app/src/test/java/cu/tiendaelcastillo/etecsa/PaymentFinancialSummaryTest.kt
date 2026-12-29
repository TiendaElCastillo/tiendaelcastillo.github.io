package cu.tiendaelcastillo.etecsa

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PaymentFinancialSummaryTest {
    @Test
    fun confirmedTransferMovilWebOrderCountsAsWebPayment() {
        assertTrue(PaymentFinancialSummary.isConfirmedWebEvent("transfer_cup", "matched", true, true, "TEC-10001"))
    }

    @Test
    fun unlinkedNoticeIsNotAutomaticallyClassifiedAsWebIncome() {
        assertFalse(PaymentFinancialSummary.isConfirmedWebEvent("transfer_cup", "pending", false, false, ""))
    }

    @Test
    fun enzonaIsNeverCountedAsAutomaticallyConfirmedWebPayment() {
        assertFalse(PaymentFinancialSummary.isConfirmedWebEvent("enzona_cup", "matched", true, true, "TEC-10002"))
    }

    @Test
    fun orderCodeWithoutVerifiedCreditIsNotEnough() {
        assertFalse(PaymentFinancialSummary.isConfirmedWebEvent("ete_cubacel", "matched", true, false, "TEC-10003"))
    }

    @Test
    fun formatterReportsLocalPendingNotYetIncludedInServerTotals() {
        val summary = org.json.JSONObject()
            .put("totals", org.json.JSONObject())
            .put("events", org.json.JSONArray())
            .put("generated_at", "2026-12-29T20:00:00Z")
        val text = PaymentFinancialSummary.formatServerResponse(
            summary, "Hoy", localPendingCount = 2, localRejectedCount = 1
        )
        org.junit.Assert.assertTrue(text.contains("Avisos pendientes solo en este teléfono: 2"))
        org.junit.Assert.assertTrue(text.contains("Avisos rechazados conservados localmente: 1"))
        org.junit.Assert.assertTrue(text.contains("todavía no forman parte de los totales del servidor"))
    }
}
