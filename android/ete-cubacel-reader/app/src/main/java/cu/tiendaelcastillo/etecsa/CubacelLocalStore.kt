package cu.tiendaelcastillo.etecsa

import android.content.ContentValues
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Encrypted local event queue. Event payloads are AES-GCM encrypted with a key
 * generated and retained by Android Keystore. The key never leaves the device.
 */
class CubacelLocalStore(context: Context) {
    private val appContext = context.applicationContext
    private val database = QueueDatabase(appContext)

    init {
        migrateLegacyDiagnosticEvents()
    }

    fun append(event: JSONObject): Boolean = synchronized(PROCESS_LOCK) {
        val eventId = event.optString("eventId")
        require(eventId.isNotBlank()) { "El evento no tiene identificador." }

        val postedAt = event.optLong("postedAt", System.currentTimeMillis())
        val values = ContentValues().apply {
            put(COLUMN_EVENT_ID, eventId)
            put(COLUMN_PAYLOAD, encrypt(event.toString().toByteArray(StandardCharsets.UTF_8)))
            put(COLUMN_POSTED_AT, postedAt)
            put(COLUMN_CREATED_AT, System.currentTimeMillis())
            put(COLUMN_SYNC_STATE, STATE_LOCAL_ONLY)
            put(COLUMN_ATTEMPTS, 0)
        }

        database.writableDatabase.insertWithOnConflict(
            TABLE_EVENTS,
            null,
            values,
            SQLiteDatabase.CONFLICT_IGNORE
        ) != -1L
    }

    fun readEvents(limit: Int = DISPLAY_LIMIT): JSONArray = synchronized(PROCESS_LOCK) {
        val safeLimit = limit.coerceIn(1, MAX_READ_LIMIT)
        val result = JSONArray()
        database.readableDatabase.query(
            TABLE_EVENTS,
            arrayOf(COLUMN_PAYLOAD, COLUMN_SYNC_STATE),
            null,
            null,
            null,
            null,
            "$COLUMN_POSTED_AT DESC, $COLUMN_CREATED_AT DESC",
            safeLimit.toString()
        ).use { cursor ->
            while (cursor.moveToNext()) {
                val payload = cursor.getBlob(0)
                val event = JSONObject(String(decrypt(payload), StandardCharsets.UTF_8))
                event.put("localState", cursor.getString(1))
                result.put(event)
            }
        }
        result
    }

    /**
     * Searches all locally stored captured notices while keeping their payloads encrypted
     * at rest. Only normalized payment fields are compared; original SMS bodies are never stored.
     */
    /**
     * Refreshes local searchable links after the server reconciles an earlier notice
     * when the customer submits a web order later. Only server-returned event fingerprints
     * and order codes are persisted; this never creates or changes a payment.
     */
    fun refreshServerPaymentLinks(serverEvents: JSONArray) = synchronized(PROCESS_LOCK) {
        val db = database.writableDatabase
        for (index in 0 until serverEvents.length()) {
            val linked = serverEvents.optJSONObject(index) ?: continue
            val fingerprint = linked.optString("fingerprint")
            val orderCode = linked.optString("order_code")
            val orderId = linked.optString("order_id")
            val depositId = linked.optString("wallet_deposit_id")
            val validOrder = orderCode.isNotBlank() && orderCode != "null"
            val validDeposit = depositId.matches(Regex("[0-9a-fA-F-]{36}"))
            if (!fingerprint.matches(Regex("[a-f0-9]{64}")) || (!validOrder && !validDeposit)) continue
            val encryptedPayload = db.query(
                TABLE_EVENTS,
                arrayOf(COLUMN_PAYLOAD),
                "$COLUMN_EVENT_ID = ?",
                arrayOf(fingerprint),
                null,
                null,
                null,
                "1"
            ).use { cursor -> if (cursor.moveToFirst()) cursor.getBlob(0) else null } ?: continue
            val event = JSONObject(String(decrypt(encryptedPayload), StandardCharsets.UTF_8))
            if (validOrder) event.put("serverOrderCode", orderCode.take(80)) else event.remove("serverOrderCode")
            if (orderId.matches(Regex("[0-9a-fA-F-]{36}"))) event.put("serverOrderId", orderId) else event.remove("serverOrderId")
            if (validDeposit) event.put("serverDepositId", depositId) else event.remove("serverDepositId")
            val values = ContentValues().apply {
                put(COLUMN_PAYLOAD, encrypt(event.toString().toByteArray(StandardCharsets.UTF_8)))
            }
            db.update(TABLE_EVENTS, values, "$COLUMN_EVENT_ID = ?", arrayOf(fingerprint))
        }
    }

    fun searchEvents(query: String, limit: Int = SEARCH_RESULTS_LIMIT): JSONArray =
        synchronized(PROCESS_LOCK) {
            val safeLimit = limit.coerceIn(1, MAX_SEARCH_RESULTS)
            val result = JSONArray()
            val trimmedQuery = query.trim()
            if (trimmedQuery.isBlank()) return@synchronized result

            database.readableDatabase.query(
                TABLE_EVENTS,
                arrayOf(COLUMN_PAYLOAD, COLUMN_SYNC_STATE),
                null,
                null,
                null,
                null,
                "$COLUMN_POSTED_AT DESC, $COLUMN_CREATED_AT DESC",
                null
            ).use { cursor ->
                while (cursor.moveToNext() && result.length() < safeLimit) {
                    val event = JSONObject(
                        String(decrypt(cursor.getBlob(0)), StandardCharsets.UTF_8)
                    )
                    event.put("localState", cursor.getString(1))

                    val searchableValues = arrayListOf<String>()
                    searchableValues.addAll(
                        PaymentEventSearch.typeSearchTerms(
                            event.optString("eventType"),
                            event.optString("sender")
                        )
                    )
                    listOf(
                        "amount",
                        "currency",
                        "senderPhone",
                        "transactionReference",
                        "operationDate",
                        "postedAtLabel",
                        "recipientAccountLast4",
                        "serverStatus",
                        "serverReason",
                        "serverMessage",
                        "serverOrderCode",
                        "serverOrderId",
                        "serverDepositId",
                        "localRejectionMessage",
                        "localState",
                        "packageName",
                        "messageTimeSource"
                    ).forEach { key ->
                        searchableValues.add(event.optString(key))
                    }

                    if (PaymentEventSearch.matches(trimmedQuery, searchableValues)) {
                        result.put(event)
                    }
                }
            }
            result
        }

    /** Counts unsent local records without decrypting or exposing their payloads. */
    fun countPendingEvents(): Int = synchronized(PROCESS_LOCK) {
        database.readableDatabase.rawQuery(
            "SELECT COUNT(*) FROM $TABLE_EVENTS WHERE $COLUMN_SYNC_STATE IN (?, ?, ?)",
            arrayOf(STATE_LOCAL_ONLY, STATE_PENDING, STATE_RETRY)
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getInt(0) else 0
        }
    }

    /** Counts server-rejected records retained locally for owner review. */
    fun countRejectedEvents(): Int = synchronized(PROCESS_LOCK) {
        database.readableDatabase.rawQuery(
            "SELECT COUNT(*) FROM $TABLE_EVENTS WHERE $COLUMN_SYNC_STATE = ?",
            arrayOf(STATE_REJECTED)
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getInt(0) else 0
        }
    }

    /**
     * Requeues rejected records only after an explicit owner action.
     * The payload stays encrypted; the worker creates a fresh signed request nonce.
     */
    fun retryRejectedEvents(): Int = synchronized(PROCESS_LOCK) {
        val statement = database.writableDatabase.compileStatement(
            "UPDATE $TABLE_EVENTS SET $COLUMN_SYNC_STATE = ?, " +
                "$COLUMN_ATTEMPTS = $COLUMN_ATTEMPTS + 1, $COLUMN_LAST_ATTEMPT_AT = ? " +
                "WHERE $COLUMN_SYNC_STATE = ?"
        )
        statement.bindString(1, STATE_PENDING)
        statement.bindLong(2, System.currentTimeMillis())
        statement.bindString(3, STATE_REJECTED)
        statement.executeUpdateDelete()
    }

    /** Reads only encrypted events still awaiting server acknowledgement. */
    fun readPendingEvents(limit: Int = SYNC_BATCH_LIMIT): JSONArray = synchronized(PROCESS_LOCK) {
        val safeLimit = limit.coerceIn(1, MAX_SYNC_BATCH_LIMIT)
        val result = JSONArray()
        database.readableDatabase.query(
            TABLE_EVENTS,
            arrayOf(COLUMN_EVENT_ID, COLUMN_PAYLOAD),
            "$COLUMN_SYNC_STATE IN (?, ?, ?)",
            arrayOf(STATE_LOCAL_ONLY, STATE_PENDING, STATE_RETRY),
            null,
            null,
            "$COLUMN_POSTED_AT ASC, $COLUMN_CREATED_AT ASC",
            safeLimit.toString()
        ).use { cursor ->
            while (cursor.moveToNext()) {
                result.put(JSONObject(String(decrypt(cursor.getBlob(1)), StandardCharsets.UTF_8)))
            }
        }
        result
    }

    /**
     * Persist the server's reconciliation result inside the encrypted event payload.
     * "accepted" means the server safely received the notice; creditVerified separately
     * indicates whether a unique payment/order match actually confirmed the payment.
     */
    fun markAccepted(
        eventId: String,
        serverStatus: String,
        creditVerified: Boolean,
        serverReason: String? = null,
        serverMessage: String? = null,
        serverOrderId: String? = null,
        serverOrderCode: String? = null,
        serverDepositId: String? = null
    ) = synchronized(PROCESS_LOCK) {
        val db = database.writableDatabase
        val encryptedPayload = db.query(
            TABLE_EVENTS,
            arrayOf(COLUMN_PAYLOAD),
            "$COLUMN_EVENT_ID = ?",
            arrayOf(eventId),
            null,
            null,
            null,
            "1"
        ).use { cursor ->
            if (cursor.moveToFirst()) cursor.getBlob(0) else null
        } ?: return@synchronized

        val event = JSONObject(String(decrypt(encryptedPayload), StandardCharsets.UTF_8))
        event.put("serverStatus", serverStatus.take(80))
        event.put("creditVerified", creditVerified)
        if (!serverOrderId.isNullOrBlank() && serverOrderId.matches(Regex("[0-9a-fA-F-]{36}"))) {
            event.put("serverOrderId", serverOrderId)
        } else {
            event.remove("serverOrderId")
        }
        if (!serverOrderCode.isNullOrBlank()) {
            event.put("serverOrderCode", serverOrderCode.take(80))
        } else {
            event.remove("serverOrderCode")
        }
        if (!serverDepositId.isNullOrBlank() && serverDepositId.matches(Regex("[0-9a-fA-F-]{36}"))) {
            event.put("serverDepositId", serverDepositId)
        } else {
            event.remove("serverDepositId")
        }
        event.remove("localRejectionHttpStatus")
        event.remove("localRejectionMessage")
        if (!serverReason.isNullOrBlank()) event.put("serverReason", serverReason.take(120))
        if (!serverMessage.isNullOrBlank()) event.put("serverMessage", serverMessage.take(300))
        val values = ContentValues().apply {
            put(COLUMN_PAYLOAD, encrypt(event.toString().toByteArray(StandardCharsets.UTF_8)))
            put(COLUMN_SYNC_STATE, STATE_ACCEPTED)
        }
        db.update(TABLE_EVENTS, values, "$COLUMN_EVENT_ID = ?", arrayOf(eventId))
    }

    fun markPending(eventId: String) = updateState(eventId, STATE_PENDING)

    /**
     * Permanently rejected by the server; keep the payload encrypted and retain
     * the HTTP status/message so the owner can diagnose it before a manual retry.
     */
    fun markRejected(eventId: String, httpStatus: Int? = null, serverMessage: String? = null) =
        synchronized(PROCESS_LOCK) {
            val db = database.writableDatabase
            val encryptedPayload = db.query(
                TABLE_EVENTS,
                arrayOf(COLUMN_PAYLOAD),
                "$COLUMN_EVENT_ID = ?",
                arrayOf(eventId),
                null,
                null,
                null,
                "1"
            ).use { cursor ->
                if (cursor.moveToFirst()) cursor.getBlob(0) else null
            } ?: return@synchronized

            val event = JSONObject(String(decrypt(encryptedPayload), StandardCharsets.UTF_8))
            if (httpStatus != null && httpStatus > 0) {
                event.put("localRejectionHttpStatus", httpStatus)
            }
            if (!serverMessage.isNullOrBlank()) {
                event.put("localRejectionMessage", serverMessage.take(300))
            }
            val values = ContentValues().apply {
                put(COLUMN_PAYLOAD, encrypt(event.toString().toByteArray(StandardCharsets.UTF_8)))
                put(COLUMN_SYNC_STATE, STATE_REJECTED)
            }
            db.update(TABLE_EVENTS, values, "$COLUMN_EVENT_ID = ?", arrayOf(eventId))
        }

    fun markRetry(eventId: String) = synchronized(PROCESS_LOCK) {
        database.writableDatabase.execSQL(
            "UPDATE $TABLE_EVENTS SET $COLUMN_SYNC_STATE = ?, " +
                "$COLUMN_ATTEMPTS = $COLUMN_ATTEMPTS + 1, $COLUMN_LAST_ATTEMPT_AT = ? " +
                "WHERE $COLUMN_EVENT_ID = ?",
            arrayOf(STATE_RETRY, System.currentTimeMillis(), eventId)
        )
    }

    fun clear() = synchronized(PROCESS_LOCK) {
        database.writableDatabase.delete(TABLE_EVENTS, null, null)
    }

    private fun updateState(eventId: String, state: String) = synchronized(PROCESS_LOCK) {
        val values = ContentValues().apply {
            put(COLUMN_SYNC_STATE, state)
        }
        database.writableDatabase.update(
            TABLE_EVENTS,
            values,
            "$COLUMN_EVENT_ID = ?",
            arrayOf(eventId)
        )
    }

    private fun migrateLegacyDiagnosticEvents() = synchronized(PROCESS_LOCK) {
        val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (!prefs.contains(KEY_LEGACY_EVENTS)) return@synchronized
        val legacy = try {
            JSONArray(prefs.getString(KEY_LEGACY_EVENTS, "[]"))
        } catch (_: Exception) {
            return@synchronized
        }

        var complete = true
        for (index in 0 until legacy.length()) {
            val event = legacy.optJSONObject(index) ?: continue
            try {
                append(event)
            } catch (_: Exception) {
                complete = false
                break
            }
        }
        if (complete) prefs.edit().remove(KEY_LEGACY_EVENTS).apply()
    }

    private fun encrypt(plaintext: ByteArray): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        return cipher.iv + cipher.doFinal(plaintext)
    }

    private fun decrypt(packed: ByteArray): ByteArray {
        require(packed.size > GCM_IV_BYTES) { "El registro cifrado está incompleto." }
        val iv = packed.copyOfRange(0, GCM_IV_BYTES)
        val ciphertext = packed.copyOfRange(GCM_IV_BYTES, packed.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        return cipher.doFinal(ciphertext)
    }

    private fun getOrCreateKey(): SecretKey {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existing = keyStore.getKey(KEY_ALIAS, null) as? SecretKey
        if (existing != null) return existing

        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build()
        )
        return generator.generateKey()
    }

    private class QueueDatabase(context: Context) :
        SQLiteOpenHelper(context, DATABASE_NAME, null, DATABASE_VERSION) {

        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL(
                "CREATE TABLE $TABLE_EVENTS (" +
                    "$COLUMN_EVENT_ID TEXT PRIMARY KEY NOT NULL, " +
                    "$COLUMN_PAYLOAD BLOB NOT NULL, " +
                    "$COLUMN_POSTED_AT INTEGER NOT NULL, " +
                    "$COLUMN_CREATED_AT INTEGER NOT NULL, " +
                    "$COLUMN_SYNC_STATE TEXT NOT NULL, " +
                    "$COLUMN_ATTEMPTS INTEGER NOT NULL DEFAULT 0, " +
                    "$COLUMN_LAST_ATTEMPT_AT INTEGER)"
            )
            db.execSQL(
                "CREATE INDEX cubacel_events_sync_idx " +
                    "ON $TABLE_EVENTS($COLUMN_SYNC_STATE, $COLUMN_POSTED_AT)"
            )
        }

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) {
            // Future schema changes must use explicit, non-destructive migrations.
        }
    }

    companion object {
        private val PROCESS_LOCK = Any()

        private const val PREFS_NAME = "ete_cubacel_diagnostic"
        private const val KEY_LEGACY_EVENTS = "accepted_events"
        private const val DATABASE_NAME = "cubacel_events.db"
        private const val DATABASE_VERSION = 1
        private const val TABLE_EVENTS = "sms_events"
        private const val COLUMN_EVENT_ID = "event_id"
        private const val COLUMN_PAYLOAD = "payload_encrypted"
        private const val COLUMN_POSTED_AT = "posted_at"
        private const val COLUMN_CREATED_AT = "created_at"
        private const val COLUMN_SYNC_STATE = "sync_state"
        private const val COLUMN_ATTEMPTS = "attempt_count"
        private const val COLUMN_LAST_ATTEMPT_AT = "last_attempt_at"

        private const val STATE_LOCAL_ONLY = "local_only"
        private const val STATE_PENDING = "pending"
        private const val STATE_RETRY = "retry"
        private const val STATE_ACCEPTED = "accepted"
        private const val STATE_REJECTED = "rejected"

        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val KEY_ALIAS = "tienda_el_castillo_ete_cubacel_events_v1"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_IV_BYTES = 12
        private const val GCM_TAG_BITS = 128

        private const val DISPLAY_LIMIT = 100
        private const val MAX_READ_LIMIT = 500
        private const val SEARCH_RESULTS_LIMIT = 200
        private const val MAX_SEARCH_RESULTS = 500
        private const val SYNC_BATCH_LIMIT = 50
        private const val MAX_SYNC_BATCH_LIMIT = 100
    }
}
