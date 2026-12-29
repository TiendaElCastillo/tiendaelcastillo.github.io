package cu.tiendaelcastillo.etecsa

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import org.json.JSONObject
import java.math.BigDecimal
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.util.UUID

/**
 * Per-install device identity. The RSA private key is generated in Android Keystore
 * and is never exportable. The server stores only the public key and can revoke it.
 */
class CubacelDeviceIdentity(context: Context) {
    private val preferences = context.applicationContext
        .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun deviceId(): String {
        val existing = preferences.getString(KEY_DEVICE_ID, null)
        if (!existing.isNullOrBlank()) return existing
        val generated = UUID.randomUUID().toString()
        preferences.edit().putString(KEY_DEVICE_ID, generated).apply()
        return generated
    }

    fun publicKeyBase64(): String {
        val publicKey = getOrCreateKeyPair().public.encoded
        return Base64.encodeToString(publicKey, Base64.NO_WRAP)
    }

    fun publicKeyFingerprint(): String {
        val digest = java.security.MessageDigest.getInstance("SHA-256")
            .digest(getOrCreateKeyPair().public.encoded)
        return digest.joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
    }

    /** Signed device check-in used even when no payment events are pending. */
    fun signHeartbeat(): JSONObject {
        val id = deviceId()
        val nonce = UUID.randomUUID().toString()
        val createdAt = System.currentTimeMillis().toString()
        val canonical = listOf(
            DEVICE_HEARTBEAT_SIGNING_VERSION,
            id,
            nonce,
            createdAt
        ).joinToString("\n")
        val signature = Signature.getInstance(SIGNATURE_ALGORITHM).apply {
            initSign(getOrCreateKeyPair().private)
            update(canonical.toByteArray(Charsets.UTF_8))
        }.sign()
        return JSONObject().apply {
            put("deviceId", id)
            put("nonce", nonce)
            put("createdAt", createdAt)
            put("signatureAlgorithm", SIGNATURE_ALGORITHM)
            put("signature", Base64.encodeToString(signature, Base64.NO_WRAP))
        }
    }

    /** Signs a read-only financial-summary query for this paired device. */
    fun signFinancialSummary(fromMs: Long, toMs: Long, limit: Int = 100): JSONObject {
        require(fromMs >= 0L && toMs > fromMs) { "El período del resumen no es válido." }
        require(limit in 1..200) { "El límite del resumen no es válido." }
        val id = deviceId()
        val nonce = UUID.randomUUID().toString()
        val createdAt = System.currentTimeMillis().toString()
        val fromValue = fromMs.toString()
        val toValue = toMs.toString()
        val limitValue = limit.toString()
        val canonical = listOf(
            FINANCIAL_SUMMARY_SIGNING_VERSION, id, nonce, createdAt,
            fromValue, toValue, limitValue
        ).joinToString("\n")
        val signature = Signature.getInstance(SIGNATURE_ALGORITHM).apply {
            initSign(getOrCreateKeyPair().private)
            update(canonical.toByteArray(Charsets.UTF_8))
        }.sign()
        return JSONObject().apply {
            put("deviceId", id)
            put("nonce", nonce)
            put("createdAt", createdAt)
            put("fromMs", fromValue)
            put("toMs", toValue)
            put("limit", limit)
            put("signatureAlgorithm", SIGNATURE_ALGORITHM)
            put("signature", Base64.encodeToString(signature, Base64.NO_WRAP))
        }
    }

    /**
     * Creates an envelope whose canonical fields are shared with core.mjs.
     * The event's postedAt is its original Android notification time; createdAt
     * is the current request time, so offline queue delivery does not break replay checks.
     */
    fun signEvent(event: JSONObject): JSONObject {
        val id = deviceId()
        val nonce = UUID.randomUUID().toString()
        val createdAt = System.currentTimeMillis().toString()

        val eventId = event.optString("eventId")
        val sender = event.optString("sender")
        val amount = normalizeAmount(event.optString("amount"))
        val currency = event.optString("currency")
        val senderPhone = normalizePhone(event.optString("senderPhone"))
        val packageName = event.optString("packageName")
        val messageTime = event.optLong("messageTime", -1L).toString()
        val storedMessageTimeSource = event.optString("messageTimeSource", "")
        val isLegacyEvent = storedMessageTimeSource.isBlank()
        val messageTimeSource = if (isLegacyEvent) "legacy_unknown" else storedMessageTimeSource
        val signatureVersion = if (isLegacyEvent) 1 else 2
        val postedAt = event.optLong("postedAt", -1L).toString()

        require(eventId.matches(Regex("[a-fA-F0-9]{64}"))) { "Huella de evento no válida." }
        require(sender == "ETECSA" && currency == "CUP") { "El evento no es un aviso ETECSA válido." }
        require(amount != null) { "El importe del evento no es válido." }
        require(senderPhone != null) { "El teléfono del evento no es válido." }
        require(packageName.matches(Regex("[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+")) && packageName.length <= 255) {
            "La aplicación SMS de origen no es válida."
        }
        require(messageTime.toLongOrNull()?.let { it > 0L } == true) {
            "La hora original del SMS no es válida."
        }
        val expectedFingerprint = if (isLegacyEvent) {
            sha256Fingerprint(listOf(packageName, amount ?: "", senderPhone ?: "", messageTime))
        } else {
            sha256Fingerprint(listOf(packageName, amount ?: "", senderPhone ?: "", messageTime, messageTimeSource))
        }
        require(expectedFingerprint == eventId.lowercase()) { "La huella no coincide con el SMS firmado." }
        require(isLegacyEvent || messageTimeSource in MESSAGE_TIME_SOURCES) {
            "El origen de la hora del SMS no es válido."
        }
        require(postedAt.toLongOrNull()?.let { it > 0L } == true) { "La hora del aviso no es válida." }

        val canonical = if (isLegacyEvent) {
            listOf(
                LEGACY_ETE_SIGNING_VERSION,
                id,
                nonce,
                createdAt,
                eventId,
                sender,
                amount,
                currency,
                senderPhone,
                packageName,
                messageTime,
                postedAt
            ).joinToString("\n")
        } else {
            listOf(
                SIGNING_VERSION,
                id,
                nonce,
                createdAt,
                eventId,
                sender,
                amount,
                currency,
                senderPhone,
                packageName,
                messageTimeSource,
                messageTime,
                postedAt
            ).joinToString("\n")
        }

        val signature = Signature.getInstance(SIGNATURE_ALGORITHM).apply {
            initSign(getOrCreateKeyPair().private)
            update(canonical.toByteArray(Charsets.UTF_8))
        }.sign()

        return JSONObject().apply {
            put("deviceId", id)
            put("nonce", nonce)
            put("createdAt", createdAt)
            put("event", event)
            put("signatureAlgorithm", SIGNATURE_ALGORITHM)
            put("signatureVersion", signatureVersion)
            put("signature", Base64.encodeToString(signature, Base64.NO_WRAP))
        }
    }

    /**
     * Signs a normalized PAGOxMOVIL recipient notice. The receiver account is
     * represented only by its SHA-256 hash; the full account number never leaves
     * TransfermovilSmsParser and is never stored in the event queue.
     */
    fun signTransferEvent(event: JSONObject): JSONObject {
        val id = deviceId()
        val nonce = UUID.randomUUID().toString()
        val createdAt = System.currentTimeMillis().toString()

        val eventId = event.optString("eventId")
        val sender = event.optString("sender")
        val amount = normalizeAmount(event.optString("amount"))
        val currency = event.optString("currency")
        val senderPhone = if (event.isNull("senderPhone")) null
            else normalizePhone(event.optString("senderPhone"))
        val accountHash = event.optString("recipientAccountHash")
        val reference = event.optString("transactionReference").uppercase()
        val operationDate = event.optString("operationDate")
        val packageName = event.optString("packageName")
        val messageTime = event.optLong("messageTime", -1L).toString()
        val storedMessageTimeSource = event.optString("messageTimeSource", "")
        val isLegacyEvent = storedMessageTimeSource.isBlank()
        val messageTimeSource = if (isLegacyEvent) "legacy_unknown" else storedMessageTimeSource
        val signatureVersion = if (isLegacyEvent) 1 else 2
        val postedAt = event.optLong("postedAt", -1L).toString()

        require(event.optString("eventType") == "transfer_cup") { "El evento no es una transferencia CUP." }
        require(eventId.matches(Regex("[a-f0-9]{64}"))) { "Huella de transferencia no válida." }
        require(sender == "PAGOxMOVIL" && currency == "CUP") { "El remitente o moneda no son válidos." }
        require(amount != null) { "El importe de la transferencia no es válido." }
        require(accountHash.matches(Regex("[a-f0-9]{64}"))) { "La cuenta receptora no está protegida correctamente." }
        require(reference.matches(Regex("[A-Z0-9]{8,32}"))) { "La referencia bancaria no es válida." }
        require(operationDate.matches(Regex("\\d{4}-\\d{2}-\\d{2}"))) { "La fecha de la operación no es válida." }
        require(senderPhone == null || senderPhone.matches(Regex("[56]\\d{7}"))) {
            "El teléfono remitente no es válido."
        }
        require(packageName.matches(Regex("[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+")) && packageName.length <= 255) {
            "La aplicación SMS de origen no es válida."
        }
        require(messageTime.toLongOrNull()?.let { it > 0L } == true) {
            "La hora original del SMS no es válida."
        }
        require(isLegacyEvent || messageTimeSource in MESSAGE_TIME_SOURCES) {
            "El origen de la hora del aviso no es válido."
        }
        require(postedAt.toLongOrNull()?.let { it > 0L } == true) {
            "La hora del aviso no es válida."
        }

        val legacyReferenceFingerprint = sha256Fingerprint(listOf(packageName, accountHash, reference))
        val legacyDetailedFingerprint = sha256Fingerprint(
            listOf(packageName, accountHash, operationDate, reference, amount ?: "", senderPhone.orEmpty(), messageTime)
        )
        val v2Fingerprint = sha256Fingerprint(
            listOf(packageName, accountHash, operationDate, reference, amount ?: "", senderPhone.orEmpty(), messageTime, messageTimeSource)
        )
        val expectedFingerprintMatches = if (isLegacyEvent) {
            eventId in setOf(legacyReferenceFingerprint, legacyDetailedFingerprint)
        } else {
            eventId == v2Fingerprint
        }
        require(expectedFingerprintMatches) { "La huella no coincide con la transferencia firmada." }

        val canonical = if (isLegacyEvent) {
            listOf(
                LEGACY_TRANSFER_CUP_SIGNING_VERSION,
                id,
                nonce,
                createdAt,
                eventId,
                sender,
                amount,
                currency,
                senderPhone ?: "",
                accountHash,
                event.optString("recipientAccountLast4"),
                reference,
                operationDate,
                packageName,
                messageTime,
                postedAt
            ).joinToString("\n")
        } else {
            listOf(
                TRANSFER_CUP_SIGNING_VERSION,
                id,
                nonce,
                createdAt,
                eventId,
                sender,
                amount,
                currency,
                senderPhone ?: "",
                accountHash,
                event.optString("recipientAccountLast4"),
                reference,
                operationDate,
                packageName,
                messageTimeSource,
                messageTime,
                postedAt
            ).joinToString("\n")
        }

        val signature = Signature.getInstance(SIGNATURE_ALGORITHM).apply {
            initSign(getOrCreateKeyPair().private)
            update(canonical.toByteArray(Charsets.UTF_8))
        }.sign()

        return JSONObject().apply {
            put("deviceId", id)
            put("nonce", nonce)
            put("createdAt", createdAt)
            put("event", event)
            put("signatureAlgorithm", SIGNATURE_ALGORITHM)
            put("signatureVersion", signatureVersion)
            put("signature", Base64.encodeToString(signature, Base64.NO_WRAP))
        }
    }

    /** Signs the normalized EnZona incoming-notification fields with the paired Keystore key. */
    fun signEnzonaEvent(event: JSONObject): JSONObject {
        val id = deviceId()
        val nonce = UUID.randomUUID().toString()
        val createdAt = System.currentTimeMillis().toString()

        val eventId = event.optString("eventId").lowercase()
        val sender = event.optString("sender")
        val amount = normalizeAmount(event.optString("amount"))
        val currency = event.optString("currency")
        val reference = event.optString("transactionReference").uppercase()
        val packageName = event.optString("packageName")
        val messageTime = event.optLong("messageTime", -1L).toString()
        val postedAt = event.optLong("postedAt", -1L).toString()

        require(event.optString("eventType") == "enzona_cup") { "El evento no es una transferencia EnZona." }
        require(eventId.matches(Regex("[a-f0-9]{64}"))) { "Huella EnZona no válida." }
        require(sender == "EnZona" && currency == "CUP") { "El remitente o moneda EnZona no son válidos." }
        require(amount != null) { "El importe del aviso EnZona no es válido." }
        require(reference.matches(Regex("[A-Z0-9]{8,32}"))) { "El número de operación EnZona no es válido." }
        require(packageName.matches(Regex("[A-Za-z0-9_]+(\\.[A-Za-z0-9_]+)+")) && packageName.length <= 255) {
            "La aplicación SMS de origen no es válida."
        }
        require(messageTime.toLongOrNull()?.let { it > 0L } == true) { "La hora original del SMS no es válida." }
        require(postedAt.toLongOrNull()?.let { it > 0L } == true) { "La hora del aviso no es válida." }

        val expectedFingerprint = java.security.MessageDigest.getInstance("SHA-256")
            .digest(listOf(packageName, reference).joinToString("|").toByteArray(Charsets.UTF_8))
            .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
        require(expectedFingerprint == eventId) { "La huella no coincide con la referencia EnZona." }

        val canonical = listOf(
            ENZONA_CUP_SIGNING_VERSION,
            id,
            nonce,
            createdAt,
            eventId,
            sender,
            amount,
            currency,
            reference,
            packageName,
            messageTime,
            postedAt
        ).joinToString("\n")

        val signature = Signature.getInstance(SIGNATURE_ALGORITHM).apply {
            initSign(getOrCreateKeyPair().private)
            update(canonical.toByteArray(Charsets.UTF_8))
        }.sign()

        return JSONObject().apply {
            put("deviceId", id)
            put("nonce", nonce)
            put("createdAt", createdAt)
            put("event", event)
            put("signatureAlgorithm", SIGNATURE_ALGORITHM)
            put("signature", Base64.encodeToString(signature, Base64.NO_WRAP))
        }
    }

    private fun getOrCreateKeyPair(): KeyPair {
        val keyStore = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        val existingPrivate = keyStore.getKey(KEY_ALIAS, null) as? PrivateKey
        val existingCertificate = keyStore.getCertificate(KEY_ALIAS)
        if (existingPrivate != null && existingCertificate != null) {
            return KeyPair(existingCertificate.publicKey, existingPrivate)
        }

        val generator = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_RSA, ANDROID_KEYSTORE)
        generator.initialize(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_SIGN
            )
                .setDigests(KeyProperties.DIGEST_SHA256)
                .setSignaturePaddings(KeyProperties.SIGNATURE_PADDING_RSA_PKCS1)
                .setKeySize(2048)
                .build()
        )
        return generator.generateKeyPair()
    }

    private fun normalizePhone(value: String): String? {
        val digits = value.filter { it.isDigit() }
        val national = if (digits.startsWith("53") && digits.length == 10) digits.drop(2) else digits
        return national.takeIf { it.matches(Regex("[56]\\d{7}")) }
    }

    private fun normalizeAmount(value: String): String? {
        return try {
            val amount = BigDecimal(value.replace(',', '.')).setScale(2, java.math.RoundingMode.UNNECESSARY)
            amount.takeIf { it > BigDecimal.ZERO }?.toPlainString()
        } catch (_: Exception) {
            null
        }
    }

    companion object {
        const val LEGACY_ETE_SIGNING_VERSION = "ETE_CUBACEL_EVENT_V1"
        const val SIGNING_VERSION = "ETE_CUBACEL_EVENT_V2"
        const val LEGACY_TRANSFER_CUP_SIGNING_VERSION = "TRANSFER_CUP_EVENT_V1"
        const val TRANSFER_CUP_SIGNING_VERSION = "TRANSFER_CUP_EVENT_V2"
        private val MESSAGE_TIME_SOURCES = setOf(
            NotificationMessageTimeResolver.SOURCE_MESSAGING_STYLE_ARRIVAL,
            NotificationMessageTimeResolver.SOURCE_NOTIFICATION_WHEN,
            NotificationMessageTimeResolver.SOURCE_NOTIFICATION_POSTED
        )
        const val ENZONA_CUP_SIGNING_VERSION = "ENZONA_CUP_EVENT_V1"
        const val DEVICE_HEARTBEAT_SIGNING_VERSION = "ETE_CUBACEL_DEVICE_HEARTBEAT_V1"
        const val FINANCIAL_SUMMARY_SIGNING_VERSION = "ETE_CUBACEL_FINANCIAL_SUMMARY_V1"

        private fun sha256Fingerprint(parts: List<String>): String {
            return java.security.MessageDigest.getInstance("SHA-256")
                .digest(parts.joinToString("|").toByteArray(Charsets.UTF_8))
                .joinToString("") { byte -> "%02x".format(byte.toInt() and 0xff) }
        }
        const val SIGNATURE_ALGORITHM = "SHA256withRSA"

        private const val PREFS_NAME = "ete_cubacel_device_identity"
        private const val KEY_DEVICE_ID = "device_id"
        private const val KEY_ALIAS = "tienda_el_castillo_cubacel_device_sign_v1"
        private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    }
}
