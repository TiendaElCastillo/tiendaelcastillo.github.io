package cu.tiendaelcastillo.etecsa

import android.app.Notification
import android.content.Intent
import android.os.Bundle
import android.provider.Telephony
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Diagnostic-only listener. It reads notifications from the default SMS app,
 * keeps only valid incoming ETECSA balance messages on this phone, and never
 * sends data to a server. It does not request RECEIVE_SMS permission.
 */
class EtecsaNotificationListener : NotificationListenerService() {
    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return

        val defaultSmsPackage = Telephony.Sms.getDefaultSmsPackage(this) ?: return
        if (sbn.packageName != defaultSmsPackage) return

        val extras = sbn.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)
        val body = notificationBody(extras)
        val transfer = CubacelSmsParser.parse(title, body) ?: return

        val record = JSONObject().apply {
            put("sender", "ETECSA")
            put("amount", transfer.amount)
            put("currency", "CUP")
            put("senderPhone", transfer.senderPhone)
            put("packageName", sbn.packageName)
            put("postedAt", sbn.postTime)
            put("postedAtLabel", SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU")).format(Date(sbn.postTime)))
        }
        storeLocally(record)
        sendBroadcast(Intent(ACTION_SMS_UPDATED).setPackage(packageName))
    }

    private fun notificationBody(extras: Bundle): CharSequence {
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
        if (!bigText.isNullOrBlank()) return bigText

        val text = extras.getCharSequence(Notification.EXTRA_TEXT)
        if (!text.isNullOrBlank()) return text

        val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
        return lines?.filterNotNull()?.joinToString(" ") ?: ""
    }

    private fun storeLocally(record: JSONObject) {
        val prefs = getSharedPreferences(PREFS_NAME, MODE_PRIVATE)
        val previous = try {
            JSONArray(prefs.getString(KEY_EVENTS, "[]"))
        } catch (_: Exception) {
            JSONArray()
        }
        val next = JSONArray()
        next.put(record)
        for (index in 0 until minOf(previous.length(), MAX_LOCAL_EVENTS - 1)) {
            next.put(previous.getJSONObject(index))
        }
        prefs.edit().putString(KEY_EVENTS, next.toString()).apply()
    }

    companion object {
        const val ACTION_SMS_UPDATED = "cu.tiendaelcastillo.etecsa.SMS_UPDATED"
        const val PREFS_NAME = "ete_cubacel_diagnostic"
        const val KEY_EVENTS = "accepted_events"
        const val MAX_LOCAL_EVENTS = 10
    }
}
