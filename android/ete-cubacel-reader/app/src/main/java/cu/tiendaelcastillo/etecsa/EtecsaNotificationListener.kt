package cu.tiendaelcastillo.etecsa

import android.app.Notification
import android.content.Context
import android.content.ComponentName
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
    private val networkLossCheckRunnable = Runnable {
        if (diagnostics().getBoolean(KEY_INTERNET_EVER_VALIDATED, false) && !hasValidatedInternet()) {
            ReaderAlertManager.internetLost(this)
        }
    }
    private val readerDisconnectRunnable = Runnable {
        if (!isConnected) ReaderAlertManager.readerDisconnected(this)
    }
    private val recoverySyncRunnable = Runnable {
        if (hasValidatedInternet()) {
            diagnostics().edit().putBoolean(KEY_INTERNET_EVER_VALIDATED, true).apply()
            ReaderAlertManager.internetRestored(this)
            val paired = getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
                .getBoolean(CubacelSyncWorker.KEY_PAIRED, false)
            if (paired) CubacelSyncScheduler.enqueueNow(this)
            notifyFinancialSummary()
        } else {
            scheduleNetworkLossAlert()
        }
    }
    private var recoveryNetworkCallback: ConnectivityManager.NetworkCallback? = null

    private fun hasValidatedInternet(): Boolean {
        val manager = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val network = manager.activeNetwork ?: return false
        val capabilities = manager.getNetworkCapabilities(network) ?: return false
        return capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    }

    private fun scheduleNetworkLossAlert() {
        recoveryHandler.removeCallbacks(networkLossCheckRunnable)
        recoveryHandler.postDelayed(networkLossCheckRunnable, NETWORK_LOSS_ALERT_DELAY_MS)
    }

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
                    diagnostics().edit().putBoolean(KEY_INTERNET_EVER_VALIDATED, true).apply()
                    ReaderAlertManager.internetRestored(this@EtecsaNotificationListener)
                    scheduleNetworkRecoverySync()
                } else {
                    scheduleNetworkLossAlert()
                }
            }

            override fun onLost(network: Network) {
                // Recheck the active default network after a delay before alerting.
                // A Wi-Fi-to-mobile handover should not be reported as an outage.
                scheduleNetworkLossAlert()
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
        recoveryHandler.removeCallbacks(networkLossCheckRunnable)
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
        recoveryHandler.removeCallbacks(readerDisconnectRunnable)
        ReaderAlertManager.ensureChannels(this)
        ReaderAlertManager.readerConnected(this)
        diagnostics().edit()
            .putLong(KEY_LAST_LISTENER_CONNECTED_AT, System.currentTimeMillis())
            .putBoolean(KEY_LISTENER_CONNECTED, true)
            .apply()
        if (hasValidatedInternet()) {
            diagnostics().edit().putBoolean(KEY_INTERNET_EVER_VALIDATED, true).apply()
            ReaderAlertManager.internetRestored(this)
        } else if (diagnostics().getBoolean(KEY_INTERNET_EVER_VALIDATED, false)) {
            scheduleNetworkLossAlert()
        }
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
        recoveryHandler.removeCallbacks(readerDisconnectRunnable)
        recoveryHandler.postDelayed(readerDisconnectRunnable, READER_DISCONNECT_ALERT_DELAY_MS)
        notifyUi()
        super.onListenerDisconnected()

        // Android permits requestRebind from this callback after a disconnect.
        // Keep the notification listener ready to resume without user data loss.
        runCatching {
            requestRebind(ComponentName(this, EtecsaNotificationListener::class.java))
        }
    }

    private data class NotificationMessageCandidate(
        val body: CharSequence,
        val messageTime: NotificationMessageTime,
        val titleCandidates: List<CharSequence>
    )

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        if (sbn == null) return

        val defaultSmsPackage = SmsNotificationSourceResolver.resolve(this).packageName
        if (defaultSmsPackage.isNullOrBlank()) {
            diagnostics().edit().putString(KEY_LAST_STATUS, "aplicacion_sms_no_detectada").apply()
            notifyUi()
            return
        }

        // Only process the app the owner has selected as the default SMS app.
        if (sbn.packageName != defaultSmsPackage) return

        val extras = sbn.notification?.extras ?: return
        val titleCandidates = listOfNotNull(
            extras.getCharSequence(Notification.EXTRA_TITLE),
            extras.getCharSequence(Notification.EXTRA_TITLE_BIG)
        ).distinctBy { it.toString() }

        // MessagingStyle may contain several SMS messages delivered together
        // after the device regains cellular coverage. Each message keeps its
        // own original timestamp and sender label; never select only the first.
        val messageCandidates = notificationMessageCandidates(extras, sbn, titleCandidates)
        if (messageCandidates.isEmpty()) {
            diagnostics().edit().putString(KEY_LAST_STATUS, "aviso_sms_no_reconocido").apply()
            notifyUi()
            return
        }

        // A PAGOxMOVIL "Últimas Operaciones" notification is an account-history
        // view, not a new incoming payment. Exclude only the historical item so
        // a different real SMS grouped alongside it can still be processed.
        val bankHistoryCandidates = messageCandidates.filter { candidate ->
            candidate.titleCandidates.any {
                it.toString().trim().equals("PAGOxMOVIL", ignoreCase = true)
            } && (
                candidate.body.toString().contains("Ultimas Operaciones", ignoreCase = true) ||
                candidate.body.toString().contains("Últimas Operaciones", ignoreCase = true)
            )
        }
        val bankHistoryNotice = bankHistoryCandidates.isNotEmpty()
        val paymentMessageCandidates = messageCandidates.filterNot { it in bankHistoryCandidates }
        if (bankHistoryNotice) {
            diagnostics().edit()
                .putLong(KEY_LAST_EVENT_AT, sbn.postTime)
                .putString(KEY_LAST_STATUS, "historial_págoxmovil_detectado_revision_muestra")
                .apply()
        }
        if (paymentMessageCandidates.isEmpty()) {
            notifyUi()
            return
        }

        val store = try {
            CubacelLocalStore(this)
        } catch (_: Exception) {
            diagnostics().edit().putString(KEY_LAST_STATUS, "error_almacenamiento_cifrado").apply()
            notifyUi()
            return
        }

        var insertedCount = 0
        var duplicateCount = 0
        var storageFailed = false

        val transferEvents = paymentMessageCandidates.mapNotNull { candidate ->
            val parsed = candidate.titleCandidates.asSequence()
                .mapNotNull { title -> TransfermovilSmsParser.parse(title, candidate.body) }
                .firstOrNull()
            parsed?.let { candidate to it }
        }.distinctBy { (candidate, transfer) ->
            TransfermovilSmsParser.fingerprint(
                sbn.packageName,
                transfer.recipientAccountHash,
                transfer.transactionReference,
                transfer.amount,
                transfer.senderPhone,
                transfer.operationDate,
                candidate.messageTime.timestampMillis,
                candidate.messageTime.source
            )
        }

        transferEvents.forEach { (candidate, transferMovil) ->
            val eventId = TransfermovilSmsParser.fingerprint(
                sbn.packageName,
                transferMovil.recipientAccountHash,
                transferMovil.transactionReference,
                transferMovil.amount,
                transferMovil.senderPhone,
                transferMovil.operationDate,
                candidate.messageTime.timestampMillis,
                candidate.messageTime.source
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
                put("messageTime", candidate.messageTime.timestampMillis)
                put("messageTimeSource", candidate.messageTime.source)
                put("postedAt", sbn.postTime)
                put("autoEligible", transferMovil.autoEligible)
                put(
                    "postedAtLabel",
                    SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU"))
                        .format(Date(sbn.postTime))
                )
            }
            try {
                if (store.append(record)) insertedCount++ else duplicateCount++
            } catch (_: Exception) {
                storageFailed = true
            }
        }

        val enZonaMessages = paymentMessageCandidates.mapNotNull { candidate ->
            val title = candidate.titleCandidates.firstOrNull {
                it.toString().trim().equals("EnZona", ignoreCase = true)
            } ?: return@mapNotNull null
            EnzonaSmsParser.parse(title, candidate.body)?.let { candidate to it }
        }.distinctBy { (_, event) -> event.transactionReference }

        enZonaMessages.forEach { (candidate, event) ->
            val eventId = EnzonaSmsParser.fingerprint(sbn.packageName, event.transactionReference)
            val record = JSONObject().apply {
                put("eventType", "enzona_cup")
                put("eventId", eventId)
                put("sender", "EnZona")
                put("amount", event.amount)
                put("currency", "CUP")
                put("transactionReference", event.transactionReference)
                put("packageName", sbn.packageName)
                put("messageTime", candidate.messageTime.timestampMillis)
                put("messageTimeSource", candidate.messageTime.source)
                put("postedAt", sbn.postTime)
                put(
                    "postedAtLabel",
                    SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU"))
                        .format(Date(sbn.postTime))
                )
            }
            try {
                if (store.append(record)) insertedCount++ else duplicateCount++
            } catch (_: Exception) {
                storageFailed = true
            }
        }

        val etecsaEvents = paymentMessageCandidates.mapNotNull { candidate ->
            val parsed = candidate.titleCandidates.asSequence()
                .mapNotNull { title -> CubacelSmsParser.parse(title, candidate.body) }
                .firstOrNull()
            parsed?.let { candidate to it }
        }.distinctBy { (candidate, transfer) ->
            fingerprint(
                sbn.packageName,
                transfer.amount,
                transfer.senderPhone,
                candidate.messageTime.timestampMillis,
                candidate.messageTime.source
            )
        }

        etecsaEvents.forEach { (candidate, transfer) ->
            val eventId = fingerprint(
                sbn.packageName,
                transfer.amount,
                transfer.senderPhone,
                candidate.messageTime.timestampMillis,
                candidate.messageTime.source
            )
            val record = JSONObject().apply {
                put("eventId", eventId)
                put("sender", "ETECSA")
                put("amount", transfer.amount)
                put("currency", "CUP")
                put("senderPhone", transfer.senderPhone)
                put("packageName", sbn.packageName)
                put("messageTime", candidate.messageTime.timestampMillis)
                put("messageTimeSource", candidate.messageTime.source)
                put("postedAt", sbn.postTime)
                put(
                    "postedAtLabel",
                    SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU"))
                        .format(Date(sbn.postTime))
                )
            }
            try {
                if (store.append(record)) insertedCount++ else duplicateCount++
            } catch (_: Exception) {
                storageFailed = true
            }
        }

        if (insertedCount > 0 && getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
                .getBoolean(CubacelSyncWorker.KEY_PAIRED, false)) {
            CubacelSyncScheduler.enqueue(this)
        }

        val status = when {
            storageFailed -> "error_almacenamiento_eventos_agrupados"
            insertedCount > 0 -> "avisos_agrupados_guardados_$insertedCount"
            duplicateCount > 0 -> "avisos_agrupados_duplicados_ignorados"
            bankHistoryNotice -> "historial_págoxmovil_detectado_revision_muestra"
            paymentMessageCandidates.any { candidate ->
                candidate.titleCandidates.any { it.toString().trim().equals("EnZona", true) }
            } -> "aviso_enzona_no_reconocido_revision_manual"
            else -> "aviso_sms_no_reconocido"
        }
        diagnostics().edit()
            .putLong(KEY_LAST_EVENT_AT, sbn.postTime)
            .putString(KEY_LAST_STATUS, status)
            .apply()
        notifyUi()
    }

    private fun notificationMessageCandidates(
        extras: Bundle,
        sbn: StatusBarNotification,
        titleCandidates: List<CharSequence>
    ): List<NotificationMessageCandidate> {
        val notificationWhen = sbn.notification?.`when` ?: 0L
        val messageBundles = extras.getParcelableArray(Notification.EXTRA_MESSAGES)
            ?.mapNotNull { it as? Bundle }
            .orEmpty()

        val individualMessages = messageBundles.mapNotNull { bundle ->
            val body = bundle.getCharSequence("text")?.takeIf { it.isNotBlank() }
                ?: return@mapNotNull null
            val sender = bundle.getCharSequence("sender")?.takeIf { it.isNotBlank() }
            val titles = (listOfNotNull(sender) + titleCandidates).distinctBy { it.toString() }
            val messageTimestamp = bundle.getLong("time", 0L)
            val resolvedTime = NotificationMessageTimeResolver.resolve(
                messageTimestamps = listOf(messageTimestamp),
                notificationWhen = notificationWhen,
                notificationPostedAt = sbn.postTime
            )
            NotificationMessageCandidate(body, resolvedTime, titles)
        }.distinctBy { candidate ->
            candidate.body.toString().trim() + "|" +
                candidate.messageTime.timestampMillis + "|" +
                candidate.titleCandidates.joinToString("|") { it.toString() }
        }

        if (individualMessages.isNotEmpty()) return individualMessages

        // Older/default SMS apps may expose only one aggregate body. Keep it as
        // one candidate with an untrusted fallback timestamp; ETECSA then goes
        // to review instead of guessing the original SMS time.
        val fallbackTime = NotificationMessageTimeResolver.resolve(
            messageTimestamps = emptyList(),
            notificationWhen = notificationWhen,
            notificationPostedAt = sbn.postTime
        )
        return notificationBodies(extras).map { body ->
            NotificationMessageCandidate(body, fallbackTime, titleCandidates)
        }
    }

    private fun notificationBodies(extras: Bundle): List<CharSequence> {
        val candidates = mutableListOf<CharSequence>()
        extras.getCharSequence(Notification.EXTRA_BIG_TEXT)
            ?.takeIf { it.isNotBlank() }
            ?.let(candidates::add)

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

    private fun fingerprint(
        sourcePackage: String,
        amount: String,
        senderPhone: String,
        messageTime: Long,
        messageTimeSource: String
    ): String {
        val source = listOf(sourcePackage, amount, senderPhone, messageTime.toString(), messageTimeSource)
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

    private fun notifyFinancialSummary() {
        sendBroadcast(Intent(ACTION_FINANCIAL_REFRESH).setPackage(packageName))
    }

    companion object {
        @Volatile
        var isConnected: Boolean = false
            private set

        const val ACTION_SMS_UPDATED = "cu.tiendaelcastillo.etecsa.SMS_UPDATED"
        const val ACTION_FINANCIAL_REFRESH = "cu.tiendaelcastillo.etecsa.FINANCIAL_REFRESH"
        const val PREFS_NAME = "ete_cubacel_diagnostic"
        const val KEY_EVENTS = "accepted_events"
        const val KEY_LISTENER_CONNECTED = "listener_connected"
        const val KEY_LAST_STATUS = "last_status"
        const val KEY_LAST_EVENT_AT = "last_event_at"
        const val MAX_LOCAL_EVENTS = 10
        const val NETWORK_RECOVERY_SETTLE_MS = 5000L
        const val NETWORK_LOSS_ALERT_DELAY_MS = 15000L
        const val READER_DISCONNECT_ALERT_DELAY_MS = 12000L
        const val KEY_INTERNET_EVER_VALIDATED = "internet_ever_validated"
        const val KEY_LAST_LISTENER_CONNECTED_AT = "last_listener_connected_at"
    }
}
