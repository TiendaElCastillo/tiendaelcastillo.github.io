package cu.tiendaelcastillo.etecsa

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class PaymentEventSearchTest {
    @Test
    fun findsTransferBySenderPhoneWithOrWithoutCubaCountryCode() {
        val fields = listOf("PAGOxMOVIL", "56527286", "100.00", "2026-12-29")

        assertTrue(PaymentEventSearch.matches("56527286", fields))
        assertTrue(PaymentEventSearch.matches("5356527286", fields))
        assertTrue(PaymentEventSearch.matches("56 527 286", fields))
    }

    @Test
    fun findsDateInDayFirstOrIsoFormat() {
        val fields = listOf("29/12/2026 15:01:23", "2026-12-29")

        assertTrue(PaymentEventSearch.matches("29/12/2026", fields))
        assertTrue(PaymentEventSearch.matches("2026-12-29", fields))
    }

    @Test
    fun findsAmountAndTransactionReference() {
        val fields = listOf("100.00", "KW602FUY9H999", "CUP", "PAGOxMOVIL")

        assertTrue(PaymentEventSearch.matches("100", fields))
        assertTrue(PaymentEventSearch.matches("KW602FUY9H999", fields))
    }

    @Test
    fun searchesIncomeNotAssociatedWithWebsiteOrders() {
        val perfumeSale = listOf(
            "PAGOxMOVIL",
            "5650000001",
            "2500.00",
            "PERFUME-VENTA-002",
            "no_exact_order_yet"
        )
        val mobileBalanceSale = listOf(
            "ETECSA",
            "5350000001",
            "120.00",
            "29/12/2026 16:30:00"
        )

        // These records have no web order ID. They remain searchable by the
        // actual fields captured from the receipt, regardless of their business purpose.
        assertTrue(PaymentEventSearch.matches("5650000001", perfumeSale))
        assertTrue(PaymentEventSearch.matches("PERFUME-VENTA-002", perfumeSale))
        assertTrue(PaymentEventSearch.matches("2500", perfumeSale))
        assertTrue(PaymentEventSearch.matches("5350000001", mobileBalanceSale))
        assertTrue(PaymentEventSearch.matches("120", mobileBalanceSale))
    }

    @Test
    fun findsWebOrderCodeAndServerOrderIdAfterLateReconciliation() {
        val linkedNotice = listOf(
            "ETECSA",
            "56527286",
            "120.00",
            "TEC-10482",
            "4f3d91d2-9b7c-4d54-a6f7-6deba5c2d0f1"
        )
        assertTrue(PaymentEventSearch.matches("TEC-10482", linkedNotice))
        assertTrue(PaymentEventSearch.matches("4f3d91d2-9b7c-4d54-a6f7-6deba5c2d0f1", linkedNotice))
    }

    @Test
    fun findsAutomaticCoronasDepositLinkWithoutClassifyingItAsAGameOrder() {
        val walletNotice = listOf(
            "ETECSA",
            "56527286",
            "255.00",
            "serverDepositId: 2a7c9d18-72a4-4f7e-9bc3-c3ca8f85d201"
        )
        assertTrue(PaymentEventSearch.matches("2a7c9d18-72a4-4f7e-9bc3-c3ca8f85d201", walletNotice))
        assertTrue(PaymentEventSearch.matches("255", walletNotice))
    }

    @Test
    fun searchesRecognizedIncomeSourcesByTheirHumanReadableMethodNames() {
        val transferTerms = PaymentEventSearch.typeSearchTerms("transfer_cup", "PAGOxMOVIL")
        val enzonaTerms = PaymentEventSearch.typeSearchTerms("enzona_cup", "EnZona")
        val cubacelTerms = PaymentEventSearch.typeSearchTerms("", "ETECSA")

        assertTrue(PaymentEventSearch.matches("transfermovil", transferTerms))
        assertTrue(PaymentEventSearch.matches("bandec", transferTerms))
        assertTrue(PaymentEventSearch.matches("enzona", enzonaTerms))
        assertTrue(PaymentEventSearch.matches("saldo móvil", cubacelTerms))
        assertTrue(PaymentEventSearch.matches("cubacel", cubacelTerms))
    }

    @Test
    fun ignoresAccentsAndLetterCase() {
        assertTrue(
            PaymentEventSearch.matches(
                "transfermovil",
                listOf("Transfermóvil", "CUP")
            )
        )
    }

    @Test
    fun doesNotMatchUnrelatedEvents() {
        assertFalse(
            PaymentEventSearch.matches(
                "99999999",
                listOf("56527286", "100.00", "KW602FUY9H999")
            )
        )
    }

    @Test
    fun blankSearchMatchesAllExistingCapturedFields() {
        assertTrue(PaymentEventSearch.matches("   ", listOf("ETECSA", "120.00")))
    }
}
