package cu.tiendaelcastillo.etecsa

import android.content.Context
import android.content.Intent
import android.os.SystemClock
import androidx.work.CoroutineWorker
import androidx.work.WorkerParameters
import org.json.JSONObject

class CubacelSyncWorker(
    appContext: Context,
    params: WorkerParameters
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        val preferences = applicationContext.getSharedPreferences(
            PREFS_NAME,
            Context.MODE_PRIVATE
        )
        if (!preferences.getBoolean(KEY_PAIRED, false)) {
            preferences.edit().putString(KEY_SYNC_STATUS, "dispositivo_no_emparejado").apply()
            return Result.success()
        }

        val store = try {
            CubacelLocalStore(applicationContext)
        } catch (_: Exception) {
            preferences.edit().putString(KEY_SYNC_STATUS, "error_lectura_cola_cifrada").apply()
            return Result.retry()
        }

        // Verify the signed production connection even when no payment notices
        // are waiting to upload. The heartbeat never creates or confirms a payment.
        if (!ReaderAlertManager.hasValidatedInternet(applicationContext)) {
            preferences.edit().putString(KEY_SYNC_STATUS, "sin_internet_validado").apply()
            return Result.retry()
        }

        val readerDiagnostics = applicationContext.getSharedPreferences(
            EtecsaNotificationListener.PREFS_NAME, Context.MODE_PRIVATE
        )
        val lastListenerConnectedAt = readerDiagnostics.getLong(
            EtecsaNotificationListener.KEY_LAST_LISTENER_CONNECTED_AT, 0L
        )
        if (!EtecsaNotificationListener.isConnected && lastListenerConnectedAt > 0L &&
            System.currentTimeMillis() - lastListenerConnectedAt >= READER_CONNECTION_STALE_MS) {
            ReaderAlertManager.readerDisconnected(applicationContext)
        } else if (EtecsaNotificationListener.isConnected) {
            ReaderAlertManager.readerConnected(applicationContext)
        }

        var heartbeatOk = false
        var heartbeatUnauthorized = false
        var heartbeatAttempted = false
        val lastHeartbeatAt = preferences.getLong(KEY_LAST_HEARTBEAT_AT, 0L)
        if (lastHeartbeatAt > 0L &&
            System.currentTimeMillis() - lastHeartbeatAt < HEARTBEAT_INTERVAL_MS) {
            heartbeatOk = true
        } else {
            heartbeatAttempted = true
            try {
                val identity = CubacelDeviceIdentity(applicationContext)
                val request = JSONObject()
                    .put("action", "device_heartbeat")
                    .put("envelope", identity.signHeartbeat())
                val response = CubacelApiClient.post(applicationContext, request)
                heartbeatOk = response.statusCode in 200..299 &&
                    response.body.optBoolean("ok") &&
                    response.body.optBoolean("active")
                heartbeatUnauthorized = response.statusCode == 401 || response.statusCode == 403
                if (heartbeatOk) {
                    preferences.edit()
                        .putLong(KEY_LAST_HEARTBEAT_AT, System.currentTimeMillis())
                        .apply()
                }
            } catch (_: Exception) {
                heartbeatOk = false
            }
        }

        if (heartbeatUnauthorized) {
            ReaderAlertManager.deviceRevoked(applicationContext)
            preferences.edit()
                .putString(KEY_SYNC_STATUS, "dispositivo_no_autorizado")
                .putLong(KEY_LAST_SYNC_AT, System.currentTimeMillis())
                .apply()
            return Result.success()
        }

        if (heartbeatAttempted) {
            if (heartbeatOk) {
                preferences.edit().putInt(KEY_HEARTBEAT_FAILURE_COUNT, 0).apply()
                ReaderAlertManager.serverAvailable(applicationContext)
                ReaderAlertManager.deviceAuthorized(applicationContext)
            } else {
                val failures = preferences.getInt(KEY_HEARTBEAT_FAILURE_COUNT, 0) + 1
                preferences.edit().putInt(KEY_HEARTBEAT_FAILURE_COUNT, failures).apply()
                if (failures >= 2 && ReaderAlertManager.hasValidatedInternet(applicationContext)) {
                    ReaderAlertManager.serverUnavailable(applicationContext)
                }
            }
        }

        var accepted = 0
        var rejected = 0
        var batchesProcessed = 0
        var morePending = false
        var timeBudgetReached = false
        val runStartedAt = SystemClock.elapsedRealtime()

        while (
            batchesProcessed < MAX_BATCHES_PER_RUN &&
            SystemClock.elapsedRealtime() - runStartedAt < MAX_RUN_TIME_MS
        ) {
            val pending = try {
                store.readPendingEvents(BATCH_SIZE)
            } catch (_: Exception) {
                preferences.edit().putString(KEY_SYNC_STATUS, "error_descifrado_eventos").apply()
                return Result.retry()
            }

            if (pending.length() == 0) break

            for (index in 0 until pending.length()) {
                if (isStopped) return Result.success()
                if (SystemClock.elapsedRealtime() - runStartedAt >= MAX_RUN_TIME_MS) {
                    timeBudgetReached = true
                    break
                }
                val event = pending.optJSONObject(index) ?: continue
                val eventId = event.optString("eventId")
                if (eventId.isBlank()) continue

                try {
                    val identity = CubacelDeviceIdentity(applicationContext)
                    val eventType = event.optString("eventType")
                    val envelope = when (eventType) {
                        "transfer_cup" -> identity.signTransferEvent(event)
                        "enzona_cup" -> identity.signEnzonaEvent(event)
                        else -> identity.signEvent(event)
                    }
                    val action = when (eventType) {
                        "transfer_cup" -> "sync_transfer_event"
                        "enzona_cup" -> "sync_enzona_event"
                        else -> "sync_event"
                    }
                    val payload = JSONObject()
                        .put("action", action)
                        .put("envelope", envelope)
                    val response = CubacelApiClient.post(applicationContext, payload)

                    if (response.statusCode in 200..299 &&
                        response.body.optBoolean("ok") &&
                        response.body.optBoolean("accepted")) {
                        val serverStatus = response.body.optString("status", "accepted")
                        val eventType = pending.optJSONObject(index)?.optString("eventType").orEmpty()
                        val creditVerified = eventType != "enzona_cup" &&
                            (response.body.optBoolean("credit_verified") || serverStatus == "matched")
                        val serverReason = response.body.optString("reason").takeIf { it.isNotBlank() }
                        val serverMessage = response.body.optString("message").takeIf { it.isNotBlank() }
                        val serverOrderId = response.body.optString("order_id")
                            .takeIf { it.matches(Regex("[0-9a-fA-F-]{36}")) }
                        val serverOrderCode = response.body.optString("order_code")
                            .takeIf { it.isNotBlank() && it != "null" }
                        val serverDepositId = response.body.optString("deposit_id")
                            .takeIf { it.matches(Regex("[0-9a-fA-F-]{36}")) }
                        store.markAccepted(
                            eventId, serverStatus, creditVerified,
                            serverReason, serverMessage, serverOrderId, serverOrderCode, serverDepositId
                        )
                        accepted++
                    } else if (
                        response.statusCode in 400..499 &&
                        !HttpRetryPolicy.shouldRetry(response.statusCode)
                    ) {
                        // Authentication/validation/conflict failures are permanent for this
                        // event. Transient 408/425/429 responses must stay queued for retry.
                        val serverMessage = response.body.optString("message")
                            .takeIf { it.isNotBlank() && it != "null" }
                            ?: response.body.optString("error")
                                .takeIf { it.isNotBlank() && it != "null" }
                        store.markRejected(eventId, response.statusCode, serverMessage)
                        rejected++
                    } else {
                        store.markRetry(eventId)
                        preferences.edit()
                            .putString(KEY_SYNC_STATUS, "error_temporal_servidor")
                            .apply()
                        return Result.retry()
                    }
                } catch (_: Exception) {
                    runCatching { store.markRetry(eventId) }
                    preferences.edit()
                        .putString(KEY_SYNC_STATUS, "error_temporal_conexion")
                        .apply()
                    return Result.retry()
                }
            }

            batchesProcessed++
            if (timeBudgetReached || pending.length() < BATCH_SIZE) break
        }

        // A bounded run never holds the Android worker indefinitely. When there
        // is still a backlog, append a fresh connected worker behind this one so
        // normal queue draining does not inherit exponential error backoff.
        morePending = timeBudgetReached
        if (!morePending) {
            morePending = try {
                store.readPendingEvents(1).length() > 0
            } catch (_: Exception) {
                true
            }
        }
        if (isStopped) return Result.success()

        val rejectedLocalCount = runCatching { store.countRejectedEvents() }.getOrDefault(0)
        ReaderAlertManager.rejectedPayments(applicationContext, rejectedLocalCount)

        preferences.edit()
            .putString(
                KEY_SYNC_STATUS,
                when {
                    morePending -> "cola_pendiente_reintento"
                    rejected > 0 -> "eventos_rechazados_revisar"
                    accepted > 0 -> "eventos_enviados"
                    heartbeatOk -> "sin_eventos_pendientes"
                    else -> "error_contacto_servidor"
                }
            )
            .putInt(KEY_LAST_SYNC_ACCEPTED, accepted)
            .putInt(KEY_LAST_SYNC_REJECTED, rejected)
            .putLong(KEY_LAST_SYNC_AT, System.currentTimeMillis())
            .apply()

        // Refresh the foreground screen after the server has ingested/reconciled events.
        applicationContext.sendBroadcast(
            Intent(EtecsaNotificationListener.ACTION_FINANCIAL_REFRESH).setPackage(applicationContext.packageName)
        )

        if (morePending) {
            return try {
                CubacelSyncScheduler.enqueueContinuation(applicationContext)
                Result.success()
            } catch (_: Exception) {
                Result.retry()
            }
        }
        if (!heartbeatOk && accepted == 0 && rejected == 0) return Result.retry()
        return Result.success()
    }

    companion object {
        const val PREFS_NAME = "ete_cubacel_device_identity"
        const val KEY_PAIRED = "device_paired"
        const val KEY_SYNC_STATUS = "sync_status"
        const val KEY_LAST_SYNC_AT = "last_sync_at"
        const val KEY_LAST_HEARTBEAT_AT = "last_heartbeat_at"
        const val KEY_HEARTBEAT_FAILURE_COUNT = "heartbeat_failure_count"
        const val HEARTBEAT_INTERVAL_MS = 4 * 60 * 1000L
        const val READER_CONNECTION_STALE_MS = 20 * 60 * 1000L
        const val KEY_LAST_SYNC_ACCEPTED = "last_sync_accepted"
        const val KEY_LAST_SYNC_REJECTED = "last_sync_rejected"
        const val BATCH_SIZE = 25
        const val MAX_BATCHES_PER_RUN = 4
        const val MAX_RUN_TIME_MS = 7 * 60 * 1000L
    }
}
