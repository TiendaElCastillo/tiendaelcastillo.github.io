package cu.tiendaelcastillo.etecsa

import android.app.Notification
import android.content.Intent
import android.os.Bundle
import android.provider.Telephony
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Local diagnostic reader. It never reads the SMS inbox or sends data to a server.
 * Only notifications published by the configured default SMS app are inspected.
 */
class EtecsaNotificationListener : NotificationListenerService() {
    override fun onListenerConnected() {
        super.onListenerConnected()
        diagnostics().edit()
            .putBoolean(KEY_LISTENER_CONNECTED, true)
            .putString(KEY_LAST_STATUS, "servicio_conectado")
            .apply()
        notifyUi()
    }

    override fun onListenerDisconnected() {
        diagnostics().edit()
            .putBoolean(KEY_LISTENER_CONNECTED, false)
            .putString(KEY_LAST_STATUS, "servicio_desconectado")
            .apply()
        notifyUi()
        super.onListenerDisconnected()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return

        val defaultSmsPackage = Telephony.Sms.getDefaultSmsPackage(this)
        if (defaultSmsPackage.isNullOrBlank()) {
            diagnostics().edit()
                .putString(KEY_LAST_STATUS, "aplicacion_sms_no_detectada")
                .apply()
            notifyUi()
            return
        }

        // Do not inspect notifications from any other application.
        if (sbn.packageName != defaultSmsPackage) return

        val extras = sbn.notification?.extras ?: return
        val title = extras.getCharSequence(Notification.EXTRA_TITLE)
            ?: extras.getCharSequence(Notification.EXTRA_TITLE_BIG)
        val body = notificationBody(extras)
        val transfer = CubacelSmsParser.parse(title, body)

        if (transfer == null) {
            // Save only a generic diagnostic status, never another SMS or its text.
            diagnostics().edit()
                .putString(KEY_LAST_STATUS, "aviso_sms_no_reconocido")
                .apply()
            notifyUi()
            return
        }

        val eventId = fingerprint(
            sbn.packageName,
            sbn.key,
            transfer.amount,
            transfer.senderPhone,
            sbn.postTime
        )
        val prefs = diagnostics()
        val previous = try {
            JSONArray(prefs.getString(KEY_EVENTS, "[]"))
        } catch (_: Exception) {
            JSONArray()
        }

        // Android can repost/update the same notification. Do not duplicate it locally.
        for (index in 0 until previous.length()) {
            if (previous.optJSONObject(index)?.optString("eventId") == eventId) {
                prefs.edit()
                    .putString(KEY_LAST_STATUS, "aviso_duplicado_ignorado")
                    .apply()
                notifyUi()
                return
            }
        }

        val record = JSONObject().apply {
            put("eventId", eventId)
            put("sender", "ETECSA")
            put("amount", transfer.amount)
            put("currency", "CUP")
            put("senderPhone", transfer.senderPhone)
            put("packageName", sbn.packageName)
            put("postedAt", sbn.postTime)
            put(
                "postedAtLabel",
                SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU"))
                    .format(Date(sbn.postTime))
            )
        }

        val next = JSONArray().apply {
            put(record)
            for (index in 0 until minOf(previous.length(), MAX_LOCAL_EVENTS - 1)) {
                val old = previous.optJSONObject(index)
                if (old != null) put(old)
            }
        }

        prefs.edit()
            .putString(KEY_EVENTS, next.toString())
            .putLong(KEY_LAST_EVENT_AT, sbn.postTime)
            .putString(KEY_LAST_STATUS, "evento_etecsa_reconocido")
            .apply()
        notifyUi()
    }

    private fun notificationBody(extras: Bundle): CharSequence {
        val bigText = extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
        if (!bigText.isNullOrBlank()) return bigText

        val text = extras.getCharSequence(Notification.EXTRA_TEXT)
        if (!text.isNullOrBlank()) return text

        val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
        if (!lines.isNullOrEmpty()) {
            val joined = lines.filterNotNull().joinToString(" ")
            if (joined.isNotBlank()) return joined
        }

        // Some messaging apps expose the full conversation as MessagingStyle bundles.
        val messages = extras.getParcelableArray(Notification.EXTRA_MESSAGES)
        val messageText = messages
            ?.mapNotNull { item -> (item as? Bundle)?.getCharSequence("text")?.toString() }
            ?.filter { it.isNotBlank() }
            ?.joinToString(" ")
            .orEmpty()
        return messageText
    }

    private fun fingerprint(
        sourcePackage: String,
        notificationKey: String,
        amount: String,
        senderPhone: String,
        postedAt: Long
    ): String {
        val source = listOf(sourcePackage, notificationKey, amount, senderPhone, postedAt.toString())
            .joinToString("|")
        return MessageDigest.getInstance("SHA-256")
            .digest(source.toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
    }

    private fun diagnostics() =
        getSharedPreferences(PREFS_NAME, MODE_PRIVATE)

    private fun notifyUi() {
        sendBroadcast(Intent(ACTION_SMS_UPDATED).setPackage(packageName))
    }

    companion object {
        const val ACTION_SMS_UPDATED = "cu.tiendaelcastillo.etecsa.SMS_UPDATED"
        const val PREFS_NAME = "ete_cubacel_diagnostic"
        const val KEY_EVENTS = "accepted_events"
        const val KEY_LISTENER_CONNECTED = "listener_connected"
        const val KEY_LAST_STATUS = "last_status"
        const val KEY_LAST_EVENT_AT = "last_event_at"
        const val MAX_LOCAL_EVENTS = 10
    }
}
