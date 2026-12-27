package cu.tiendaelcastillo.etecsa

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Telephony

data class SmsNotificationSource(
    val packageName: String?,
    val detectionMethod: String
) {
    val isDetected: Boolean
        get() = !packageName.isNullOrBlank()
}

/**
 * Resolves the SMS notification publisher without reading the SMS database.
 *
 * The public Telephony API is authoritative. Some OEM builds do not expose its
 * result consistently to third-party apps, so we also ask Android to resolve
 * the default smsto: handler. MATCH_DEFAULT_ONLY is important: an arbitrary
 * installed messaging app or the system chooser must never be accepted.
 */
object SmsNotificationSourceResolver {
    const val SOURCE_TELEPHONY = "telephony_sms_api"
    const val SOURCE_SEND_TO = "default_smsto_handler"
    const val SOURCE_NONE = "not_detected"

    fun resolve(context: Context): SmsNotificationSource {
        val telephonyPackage = runCatching {
            Telephony.Sms.getDefaultSmsPackage(context)
        }.getOrNull()?.trim()?.takeIf { it.isNotEmpty() }

        if (telephonyPackage != null) {
            return SmsNotificationSource(telephonyPackage, SOURCE_TELEPHONY)
        }

        val sendToIntent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:"))
        val resolved = runCatching {
            context.packageManager.resolveActivity(
                sendToIntent,
                PackageManager.MATCH_DEFAULT_ONLY
            )
        }.getOrNull()

        val activityInfo = resolved?.activityInfo
        val fallbackPackage = selectDefaultSmsFallback(
            activityInfo?.packageName,
            activityInfo?.name,
            context.packageName
        )

        return if (fallbackPackage != null) {
            SmsNotificationSource(fallbackPackage, SOURCE_SEND_TO)
        } else {
            SmsNotificationSource(null, SOURCE_NONE)
        }
    }

    internal fun selectDefaultSmsFallback(
        packageName: String?,
        activityName: String?,
        ownPackage: String
    ): String? {
        val candidate = packageName?.trim().orEmpty()
        val activity = activityName?.lowercase().orEmpty()

        if (candidate.isBlank()) return null
        if (candidate == ownPackage || candidate == "android") return null
        if (activity.contains("resolver") || activity.contains("chooser")) return null

        return candidate
    }
}
