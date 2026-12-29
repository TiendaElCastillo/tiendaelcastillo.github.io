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

        assertTrue(PaymentEventSearch.matches("perfume", perfumeSale))
        assertTrue(PaymentEventSearch.matches("5350000001", mobileBalanceSale))
        assertTrue(PaymentEventSearch.matches("120", mobileBalanceSale))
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
