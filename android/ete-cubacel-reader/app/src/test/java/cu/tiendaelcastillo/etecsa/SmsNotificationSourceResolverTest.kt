package cu.tiendaelcastillo.etecsa

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SmsNotificationSourceResolverTest {
    @Test
    fun acceptsSmsToHandlerWhenTelephonyApiHasNoVisibleResult() {
        assertEquals(
            "com.google.android.apps.messaging",
            SmsNotificationSourceResolver.selectDefaultSmsFallback(
                "com.google.android.apps.messaging",
                "com.google.android.apps.messaging.ui.ConversationListActivity",
                "cu.tiendaelcastillo.etecsa"
            )
        )
    }

    @Test
    fun rejectsSystemResolverInsteadOfGuessingAnSmsApplication() {
        assertNull(
            SmsNotificationSourceResolver.selectDefaultSmsFallback(
                "android",
                "com.android.internal.app.ResolverActivity",
                "cu.tiendaelcastillo.etecsa"
            )
        )
    }

    @Test
    fun rejectsChooserActivityWhenNoSmsDefaultIsConfigured() {
        assertNull(
            SmsNotificationSourceResolver.selectDefaultSmsFallback(
                "com.android.systemui",
                "com.android.internal.app.ChooserActivity",
                "cu.tiendaelcastillo.etecsa"
            )
        )
    }

    @Test
    fun rejectsTheReaderAppAsItsOwnSmsSource() {
        assertNull(
            SmsNotificationSourceResolver.selectDefaultSmsFallback(
                "cu.tiendaelcastillo.etecsa",
                "cu.tiendaelcastillo.etecsa.MainActivity",
                "cu.tiendaelcastillo.etecsa"
            )
        )
    }

    @Test
    fun rejectsBlankPackageNames() {
        assertNull(
            SmsNotificationSourceResolver.selectDefaultSmsFallback(
                "   ",
                "com.example.MessagesActivity",
                "cu.tiendaelcastillo.etecsa"
            )
        )
    }
}
