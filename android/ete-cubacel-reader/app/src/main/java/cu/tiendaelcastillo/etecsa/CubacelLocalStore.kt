package cu.tiendaelcastillo.etecsa

import android.content.Context
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties

/**
 * Encrypted local queue for recognized ETECSA events.
 * The AES key is generated and retained by Android Keystore and never leaves the device.
 */
class CubacelLocalStore(context: Context) {
    private val appContext = context.applicationContext
    private val preferences = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    init {
        migrateLegacyDiagnosticEvents()
    }

    @Synchronized
    fun readEvents(): JSONArray {
        val encoded = preferences.getString(KEY_ENCRYPTED_EVENTS, null) ?: return JSONArray()
        val packed = Base64.decode(encoded, Base64.NO_WRAP)
        require(packed.size > GCM_IV_BYTES) { "La cola cifrada está incompleta." }

        val iv = packed.copyOfRange(0, GCM_IV_BYTES)
        val ciphertext = packed.copyOfRange(GCM_IV_BYTES, packed.size)
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
        val plaintext = cipher.doFinal(ciphertext)
        return JSONArray(String(plaintext, StandardCharsets.UTF_8))
    }

    @Synchronized
    fun append(event: JSONObject): Boolean {
        val current = readEvents()
        val eventId = event.optString("eventId")
        if (eventId.isBlank()) throw IllegalArgumentException("El evento no tiene identificador.")

        for (index in 0 until current.length()) {
            if (current.optJSONObject(index)?.optString("eventId") == eventId) return false
        }

        val next = JSONArray().apply {
            put(event)
            for (index in 0 until minOf(current.length(), MAX_LOCAL_EVENTS - 1)) {
                val previous = current.optJSONObject(index)
                if (previous != null) put(previous)
            }
        }
        writeEvents(next)
        return true
    }

    @Synchronized
    fun clear() {
        preferences.edit()
            .remove(KEY_ENCRYPTED_EVENTS)
            .remove(KEY_LEGACY_EVENTS)
            .apply()
    }

    private fun writeEvents(events: JSONArray) {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val ciphertext = cipher.doFinal(events.toString().toByteArray(StandardCharsets.UTF_8))
        val packed = cipher.iv + ciphertext
        val encoded = Base64.encodeToString(packed, Base64.NO_WRAP)
        preferences.edit()
            .putString(KEY_ENCRYPTED_EVENTS, encoded)
            .remove(KEY_LEGACY_EVENTS)
            .apply()
    }

    private fun migrateLegacyDiagnosticEvents() {
        if (preferences.contains(KEY_ENCRYPTED_EVENTS)) return
        val legacy = preferences.getString(KEY_LEGACY_EVENTS, null) ?: return
        try {
            val events = JSONArray(legacy)
            if (events.length() > 0) writeEvents(events)
            else preferences.edit().remove(KEY_LEGACY_EVENTS).apply()
        } catch (_: Exception) {
            // Preserve the old diagnostic data if migration cannot be completed.
        }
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

    companion object {
        private const val PREFS_NAME = "ete_cubacel_diagnostic"
        private const val KEY_ENCRYPTED_EVENTS = "accepted_events_encrypted_v1"
        private const val KEY_LEGACY_EVENTS = "accepted_events"
        private const val KEY_ALIAS = "tienda_el_castillo_ete_cubacel_events_v1"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_IV_BYTES = 12
        private const val GCM_TAG_BITS = 128
        private const val MAX_LOCAL_EVENTS = 5000
    }
}
