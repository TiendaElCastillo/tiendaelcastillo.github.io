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
}
