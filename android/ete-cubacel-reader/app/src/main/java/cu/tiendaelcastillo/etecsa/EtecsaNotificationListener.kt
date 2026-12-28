package cu.tiendaelcastillo.etecsa

import android.app.Notification
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import org.json.JSONArray
import org.json.JSONObject
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Reads only notifications published by Android's configured default SMS app.
 * After an administrator pairs the device, normalized ETECSA event fields are
 * signed and synchronized; full SMS text is never persisted or transmitted.
 */
class EtecsaNotificationListener : NotificationListenerService() {
    private val recoveryHandler = Handler(Looper.getMainLooper())
    private val recoverySyncRunnable = Runnable {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = manager.activeNetwork
        val capabilities = network?.let(manager::getNetworkCapabilities)
        val validatedInternet = capabilities?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        val paired = getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
            .getBoolean(CubacelSyncWorker.KEY_PAIRED, false)
        if (validatedInternet && paired) {
            CubacelSyncScheduler.enqueueNow(this)
        }
    }
    private var recoveryNetworkCallback: ConnectivityManager.NetworkCallback? = null

    private fun registerNetworkRecoveryTrigger() {
        if (recoveryNetworkCallback != null) return
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                scheduleNetworkRecoverySync()
            }

            override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) {
                if (capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)) {
                    scheduleNetworkRecoverySync()
                }
            }
        }
        runCatching {
            manager.registerDefaultNetworkCallback(callback)
            recoveryNetworkCallback = callback
        }
    }

    private fun scheduleNetworkRecoverySync() {
        recoveryHandler.removeCallbacks(recoverySyncRunnable)
        recoveryHandler.postDelayed(recoverySyncRunnable, NETWORK_RECOVERY_SETTLE_MS)
    }

    private fun unregisterNetworkRecoveryTrigger() {
        recoveryHandler.removeCallbacks(recoverySyncRunnable)
        val callback = recoveryNetworkCallback ?: return
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        runCatching { manager.unregisterNetworkCallback(callback) }
        recoveryNetworkCallback = null
    }

    override fun onDestroy() {
        unregisterNetworkRecoveryTrigger()
        super.onDestroy()
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        isConnected = true
        registerNetworkRecoveryTrigger()
        if (getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
                .getBoolean(CubacelSyncWorker.KEY_PAIRED, false)) {
            CubacelSyncScheduler.enqueue(this)
        }
        diagnostics().edit()
            .putBoolean(KEY_LISTENER_CONNECTED, true)
            .putString(KEY_LAST_STATUS, "servicio_conectado")
            .apply()
        notifyUi()
    }

    override fun onListenerDisconnected() {
        unregisterNetworkRecoveryTrigger()
        isConnected = false
        diagnostics().edit()
            .putBoolean(KEY_LISTENER_CONNECTED, false)
            .putString(KEY_LAST_STATUS, "servicio_desconectado")
            .apply()
        notifyUi()
        super.onListenerDisconnected()
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return

        val defaultSmsPackage = SmsNotificationSourceResolver.resolve(this).packageName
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
        val titleCandidates = listOfNotNull(
            extras.getCharSequence(Notification.EXTRA_TITLE),
            extras.getCharSequence(Notification.EXTRA_TITLE_BIG)
        ).distinctBy { it.toString() }

        // Transfermóvil sends recipient alerts from the short sender PAGOxMOVIL.
        // This parser is separate from ETECSA and never treats a notification as bank-credit proof.
        val transferMovil = notificationBodies(extras)
            .asSequence()
            .flatMap { body -> titleCandidates.asSequence().mapNotNull { title ->
                TransfermovilSmsParser.parse(title, body)
            } }
            .firstOrNull()

        if (transferMovil != null) {
            val messageTime = notificationMessageTime(extras, sbn)
            val eventId = TransfermovilSmsParser.fingerprint(
                sbn.packageName,
                transferMovil.recipientAccountHash,
                transferMovil.transactionReference
            )
            val record = JSONObject().apply {
                put("eventType", "transfer_cup")
                put("eventId", eventId)
                put("sender", "PAGOxMOVIL")
                put("amount", transferMovil.amount)
                put("currency", "CUP")
                put("senderPhone", transferMovil.senderPhone ?: JSONObject.NULL)
                put("recipientAccountHash", transferMovil.recipientAccountHash)
                put("recipientAccountLast4", transferMovil.recipientAccountLast4)
                put("transactionReference", transferMovil.transactionReference)
                put("operationDate", transferMovil.operationDate)
                put("packageName", sbn.packageName)
                put("messageTime", messageTime.timestampMillis)
                put("messageTimeSource", messageTime.source)
                put("postedAt", sbn.postTime)
                put("autoEligible", transferMovil.autoEligible)
                put(
                    "postedAtLabel",
                    SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU"))
                        .format(Date(sbn.postTime))
                )
            }

            val inserted = try {
                CubacelLocalStore(this).append(record)
            } catch (_: Exception) {
                diagnostics().edit().putString(KEY_LAST_STATUS, "error_almacenamiento_transfermovil").apply()
                notifyUi()
                return
            }

            if (!inserted) {
                diagnostics().edit().putString(KEY_LAST_STATUS, "aviso_transfermovil_duplicado_ignorado").apply()
                notifyUi()
                return
            }

            if (getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
                    .getBoolean(CubacelSyncWorker.KEY_PAIRED, false)) {
                CubacelSyncScheduler.enqueue(this)
            }

            diagnostics().edit()
                .putLong(KEY_LAST_EVENT_AT, sbn.postTime)
                .putString(
                    KEY_LAST_STATUS,
                    if (transferMovil.autoEligible) "aviso_transfermovil_recibido"
                    else "aviso_transfermovil_sin_movil_remitente_revision_manual"
                )
                .apply()
            notifyUi()
            return
        }

        // PAGOxMOVIL can also return the account holder's "Últimas Operaciones"
        // query. This is a different message from the payer-side notice and may
        // later serve as bank-ledger evidence. Detect it for diagnostics only:
        // the exact transaction-list parser still requires a real sample.
        val bankHistoryNotice = titleCandidates.any {
            it.toString().trim().equals("PAGOxMOVIL", ignoreCase = true)
        } && notificationBodies(extras).any { body ->
            body.toString().contains("Número de Transacción", ignoreCase = true) ||
                body.toString().contains("Ultimas Operaciones", ignoreCase = true) ||
                body.toString().contains("Últimas Operaciones", ignoreCase = true)
        }
        if (bankHistoryNotice) {
            diagnostics().edit()
                .putLong(KEY_LAST_EVENT_AT, sbn.postTime)
                .putString(KEY_LAST_STATUS, "historial_págoxmovil_detectado_revision_muestra")
                .apply()
            notifyUi()
            return
        }

        // EnZona has its own signed queue and reconciliation path. Its notice
        // provides only the CUP amount and operation reference, not a recipient card.
        val enZonaTitle = titleCandidates.firstOrNull {
            it.toString().trim().equals("EnZona", ignoreCase = true)
        }
        if (enZonaTitle != null) {
            val candidate = notificationBodies(extras).firstNotNullOfOrNull { body ->
                EnzonaSmsParser.parse(enZonaTitle, body)
            }
            if (candidate == null) {
                diagnostics().edit()
                    .putLong(KEY_LAST_EVENT_AT, sbn.postTime)
                    .putString(KEY_LAST_STATUS, "aviso_enzona_no_reconocido_revision_manual")
                    .apply()
                notifyUi()
                return
            }

            val messageTime = notificationMessageTime(extras, sbn)
            val eventId = EnzonaSmsParser.fingerprint(
                sbn.packageName,
                candidate.transactionReference
            )
            val record = JSONObject().apply {
                put("eventType", "enzona_cup")
                put("eventId", eventId)
                put("sender", "EnZona")
                put("amount", candidate.amount)
                put("currency", "CUP")
                put("transactionReference", candidate.transactionReference)
                put("packageName", sbn.packageName)
                put("messageTime", messageTime.timestampMillis)
                put("messageTimeSource", messageTime.source)
                put("postedAt", sbn.postTime)
                put(
                    "postedAtLabel",
                    SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU"))
                        .format(Date(sbn.postTime))
                )
            }

            val inserted = try {
                CubacelLocalStore(this).append(record)
            } catch (_: Exception) {
                diagnostics().edit().putString(KEY_LAST_STATUS, "error_almacenamiento_enzona").apply()
                notifyUi()
                return
            }

            if (!inserted) {
                diagnostics().edit().putString(KEY_LAST_STATUS, "aviso_enzona_duplicado_ignorado").apply()
                notifyUi()
                return
            }

            if (getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
                    .getBoolean(CubacelSyncWorker.KEY_PAIRED, false)) {
                CubacelSyncScheduler.enqueue(this)
            }

            diagnostics().edit()
                .putLong(KEY_LAST_EVENT_AT, sbn.postTime)
                .putString(KEY_LAST_STATUS, "aviso_enzona_recibido_pendiente_de_conciliacion")
                .apply()
            notifyUi()
            return
        }

        val transfer = notificationBodies(extras)
            .asSequence()
            .flatMap { body -> titleCandidates.asSequence().mapNotNull { title ->
                CubacelSmsParser.parse(title, body)
            } }
            .firstOrNull()

        if (transfer == null) {
            // Save only a generic diagnostic status, never another SMS or its text.
            diagnostics().edit()
                .putString(KEY_LAST_STATUS, "aviso_sms_no_reconocido")
                .apply()
            notifyUi()
            return
        }

        val messageTime = notificationMessageTime(extras, sbn)
        val eventId = fingerprint(
            sbn.packageName,
            transfer.amount,
            transfer.senderPhone,
            messageTime.timestampMillis
        )
        val prefs = diagnostics()
        // Android can repost/update the same notification. The encrypted store deduplicates by event ID.
        val record = JSONObject().apply {
            put("eventId", eventId)
            put("sender", "ETECSA")
            put("amount", transfer.amount)
            put("currency", "CUP")
            put("senderPhone", transfer.senderPhone)
            put("packageName", sbn.packageName)
            put("messageTime", messageTime.timestampMillis)
                put("messageTimeSource", messageTime.source)
            put("postedAt", sbn.postTime)
            put(
                "postedAtLabel",
                SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU"))
                    .format(Date(sbn.postTime))
            )
        }

        val inserted = try {
            CubacelLocalStore(this).append(record)
        } catch (_: Exception) {
            prefs.edit().putString(KEY_LAST_STATUS, "error_almacenamiento_cifrado").apply()
            notifyUi()
            return
        }
        if (!inserted) {
            prefs.edit().putString(KEY_LAST_STATUS, "aviso_duplicado_ignorado").apply()
            notifyUi()
            return
        }

        if (getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
                .getBoolean(CubacelSyncWorker.KEY_PAIRED, false)) {
            CubacelSyncScheduler.enqueue(this)
        }

        prefs.edit()
            .putLong(KEY_LAST_EVENT_AT, sbn.postTime)
            .putString(KEY_LAST_STATUS, "evento_etecsa_reconocido")
            .apply()
        notifyUi()
    }

    private fun notificationBodies(extras: Bundle): List<CharSequence> {
        val candidates = mutableListOf<CharSequence>()

        extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?.takeIf { it.isNotBlank() }
            ?.let(candidates::add)

        // Some messaging apps expose the full message in MessagingStyle bundles.
        val messages = extras.getParcelableArray(Notification.EXTRA_MESSAGES)
        messages?.mapNotNull { item ->
            (item as? Bundle)?.getCharSequence("text")?.takeIf { it.isNotBlank() }
        }?.forEach(candidates::add)

        val lines = extras.getCharSequenceArray(Notification.EXTRA_TEXT_LINES)
        if (!lines.isNullOrEmpty()) {
            val joined = lines.filterNotNull().joinToString(" ")
            if (joined.isNotBlank()) candidates.add(joined)
        }

        extras.getCharSequence(Notification.EXTRA_TEXT)
            ?.takeIf { it.isNotBlank() }
            ?.let(candidates::add)

        return candidates.distinctBy { it.toString().trim() }
    }

    private fun notificationMessageTime(
        extras: Bundle,
        sbn: StatusBarNotification
    ): NotificationMessageTime {
        val messageTimes = extras.getParcelableArray(Notification.EXTRA_MESSAGES)
            ?.mapNotNull { item ->
                (item as? Bundle)?.getLong("time", 0L)?.takeIf { it > 0L }
            }
            .orEmpty()
        val notificationWhen = sbn.notification?.`when` ?: 0L
        return NotificationMessageTimeResolver.resolve(
            messageTimestamps = messageTimes,
            notificationWhen = notificationWhen,
            notificationPostedAt = sbn.postTime
        )
    }

    private fun fingerprint(
        sourcePackage: String,
        amount: String,
        senderPhone: String,
        messageTime: Long
    ): String {
        val source = listOf(sourcePackage, amount, senderPhone, messageTime.toString())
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
        @Volatile
        var isConnected: Boolean = false
            private set

        const val ACTION_SMS_UPDATED = "cu.tiendaelcastillo.etecsa.SMS_UPDATED"
        const val PREFS_NAME = "ete_cubacel_diagnostic"
        const val KEY_EVENTS = "accepted_events"
        const val KEY_LISTENER_CONNECTED = "listener_connected"
        const val KEY_LAST_STATUS = "last_status"
        const val KEY_LAST_EVENT_AT = "last_event_at"
        const val MAX_LOCAL_EVENTS = 10
        const val NETWORK_RECOVERY_SETTLE_MS = 5000L
    }
}
