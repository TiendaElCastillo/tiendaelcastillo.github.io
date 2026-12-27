package cu.tiendaelcastillo.etecsa

import android.content.Context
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
            CubacelSyncScheduler.enqueueContinuation(applicationContext, 60)
            return Result.success()
        }

        val pending = try {
            store.readPendingEvents(BATCH_SIZE)
        } catch (_: Exception) {
            preferences.edit().putString(KEY_SYNC_STATUS, "error_descifrado_eventos").apply()
            CubacelSyncScheduler.enqueueContinuation(applicationContext, 60)
            return Result.success()
        }

        if (pending.length() == 0) {
            preferences.edit()
                .putString(KEY_SYNC_STATUS, "sin_eventos_pendientes")
                .putLong(KEY_LAST_SYNC_AT, System.currentTimeMillis())
                .apply()
            return Result.success()
        }

        var accepted = 0
        var rejected = 0

        for (index in 0 until pending.length()) {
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
                    CubacelSyncScheduler.enqueueContinuation(applicationContext, 30)
                    return Result.success()
                }
            } catch (_: Exception) {
                runCatching { store.markRetry(eventId) }
                preferences.edit()
                    .putString(KEY_SYNC_STATUS, "error_temporal_conexion")
                    .apply()
                CubacelSyncScheduler.enqueueContinuation(applicationContext, 30)
                return Result.success()
            }
        }

        preferences.edit()
            .putString(
                KEY_SYNC_STATUS,
                when {
                    rejected > 0 -> "eventos_rechazados_revisar"
                    accepted > 0 -> "eventos_enviados"
                    else -> "sin_cambios"
                }
            )
            .putInt(KEY_LAST_SYNC_ACCEPTED, accepted)
            .putInt(KEY_LAST_SYNC_REJECTED, rejected)
            .putLong(KEY_LAST_SYNC_AT, System.currentTimeMillis())
            .apply()

        // Check the queue again after processing: a notification may have arrived
        // while this worker was sending its batch. Continue immediately until empty.
        if (store.hasPendingEvents()) {
            CubacelSyncScheduler.enqueueContinuation(applicationContext)
        }
        return Result.success()
    }

    companion object {
        const val PREFS_NAME = "ete_cubacel_device_identity"
        const val KEY_PAIRED = "device_paired"
        const val KEY_SYNC_STATUS = "sync_status"
        const val KEY_LAST_SYNC_AT = "last_sync_at"
        const val KEY_LAST_SYNC_ACCEPTED = "last_sync_accepted"
        const val KEY_LAST_SYNC_REJECTED = "last_sync_rejected"
        const val BATCH_SIZE = 10
    }
}
