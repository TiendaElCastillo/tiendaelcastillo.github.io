package cu.tiendaelcastillo.etecsa

import android.content.Context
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

        var heartbeatFailed = false
        val lastHeartbeatAt = preferences.getLong(KEY_LAST_HEARTBEAT_AT, 0L)
        val now = System.currentTimeMillis()
        if (lastHeartbeatAt <= 0L || now - lastHeartbeatAt >= HEARTBEAT_INTERVAL_MS) {
            try {
                val envelope = CubacelDeviceIdentity(applicationContext).signHeartbeat()
                val payload = JSONObject()
                    .put("action", "device_heartbeat")
                    .put("envelope", envelope)
                val response = CubacelApiClient.post(applicationContext, payload)

                if (response.statusCode in 200..299 &&
                    response.body.optBoolean("ok") &&
                    response.body.optBoolean("accepted") &&
                    response.body.optString("status") == "active") {
                    preferences.edit()
                        .putLong(KEY_LAST_HEARTBEAT_AT, System.currentTimeMillis())
                        .putString(KEY_LAST_HEARTBEAT_STATUS, "conectado")
                        .apply()
                } else if (
                    response.statusCode in 400..499 &&
                    !HttpRetryPolicy.shouldRetry(response.statusCode)
                ) {
                    // A revoked/invalid identity must not cause pending payment
                    // events to be discarded or permanently rejected.
                    preferences.edit()
                        .putString(KEY_LAST_HEARTBEAT_STATUS, "rechazado")
                        .putString(KEY_SYNC_STATUS, "dispositivo_no_activo_servidor")
                        .apply()
                    return Result.success()
                } else {
                    heartbeatFailed = true
                    preferences.edit()
                        .putString(KEY_LAST_HEARTBEAT_STATUS, "error_temporal")
                        .apply()
                }
            } catch (_: Exception) {
                heartbeatFailed = true
                preferences.edit()
                    .putString(KEY_LAST_HEARTBEAT_STATUS, "error_temporal")
                    .apply()
            }
        }

        val store = try {
            CubacelLocalStore(applicationContext)
        } catch (_: Exception) {
            preferences.edit().putString(KEY_SYNC_STATUS, "error_lectura_cola_cifrada").apply()
            return Result.retry()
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
                        val creditVerified = response.body.optBoolean("credit_verified") ||
                            serverStatus == "matched"
                        val serverReason = response.body.optString("reason").takeIf { it.isNotBlank() }
                        val serverMessage = response.body.optString("message").takeIf { it.isNotBlank() }
                        store.markAccepted(
                            eventId,
                            serverStatus,
                            creditVerified,
                            serverReason,
                            serverMessage
                        )
                        accepted++
                    } else if (
                        response.statusCode in 400..499 &&
                        !HttpRetryPolicy.shouldRetry(response.statusCode)
                    ) {
                        // Authentication/validation/conflict failures are permanent for this
                        // event. Transient 408/425/429 responses must stay queued for retry.
                        store.markRejected(eventId)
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

        preferences.edit()
            .putString(
                KEY_SYNC_STATUS,
                when {
                    morePending -> "cola_pendiente_reintento"
                    heartbeatFailed -> "error_latido_servidor"
                    rejected > 0 -> "eventos_rechazados_revisar"
                    accepted > 0 -> "eventos_enviados"
                    else -> "sin_eventos_pendientes"
                }
            )
            .putInt(KEY_LAST_SYNC_ACCEPTED, accepted)
            .putInt(KEY_LAST_SYNC_REJECTED, rejected)
            .putLong(KEY_LAST_SYNC_AT, System.currentTimeMillis())
            .apply()

        if (morePending) {
            return try {
                CubacelSyncScheduler.enqueueContinuation(applicationContext)
                Result.success()
            } catch (_: Exception) {
                Result.retry()
            }
        }
        return if (heartbeatFailed) Result.retry() else Result.success()
    }

    companion object {
        const val PREFS_NAME = "ete_cubacel_device_identity"
        const val KEY_PAIRED = "device_paired"
        const val KEY_SYNC_STATUS = "sync_status"
        const val KEY_LAST_SYNC_AT = "last_sync_at"
        const val KEY_LAST_SYNC_ACCEPTED = "last_sync_accepted"
        const val KEY_LAST_SYNC_REJECTED = "last_sync_rejected"
        const val KEY_LAST_HEARTBEAT_AT = "last_heartbeat_at"
        const val KEY_LAST_HEARTBEAT_STATUS = "last_heartbeat_status"
        const val HEARTBEAT_INTERVAL_MS = 15 * 60 * 1000L
        const val BATCH_SIZE = 25
        const val MAX_BATCHES_PER_RUN = 4
        const val MAX_RUN_TIME_MS = 7 * 60 * 1000L
    }
}
