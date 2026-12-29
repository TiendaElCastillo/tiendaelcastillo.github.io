package cu.tiendaelcastillo.etecsa

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build

/** Deduplicated health alerts. Notifications never change payment or order states. */
object ReaderAlertManager {
    private const val CHANNEL_ID = "tienda_reader_health"
    private const val PREFS_NAME = "reader_health_alerts"
    private const val KEY_INTERNET = "internet_alert_active"
    private const val KEY_READER = "reader_alert_active"
    private const val KEY_SERVER = "server_alert_active"
    private const val KEY_REVOKED = "device_revoked_alert_active"
    private const val KEY_REJECTED_COUNT = "rejected_alert_count"
    private const val ID_INTERNET = 7401
    private const val ID_READER = 7402
    private const val ID_SERVER = 7403
    private const val ID_REVOKED = 7404
    private const val ID_REJECTED = 7405

    fun ensureChannels(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        manager(context).createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Avisos del lector", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "Avisos cuando el lector pierda conexión o necesite atención."
                enableVibration(true)
            }
        )
    }

    fun hasNotificationPermission(context: Context): Boolean =
        Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    fun hasValidatedInternet(context: Context): Boolean {
        val connectivity = context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        val network = connectivity.activeNetwork ?: return false
        val capabilities = connectivity.getNetworkCapabilities(network) ?: return false
        return capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
    }

    fun internetLost(context: Context) = notifyOnce(
        context, KEY_INTERNET, ID_INTERNET, "Se perdió Internet",
        "El lector conservará los avisos cifrados en el teléfono y los sincronizará al recuperar la conexión."
    )
    fun internetRestored(context: Context) = clear(context, KEY_INTERNET, ID_INTERNET)

    fun readerDisconnected(context: Context) = notifyOnce(
        context, KEY_READER, ID_READER, "El lector se desconectó",
        "Los avisos nuevos podrían no capturarse. Abre el lector y comprueba el permiso de notificaciones y el servicio."
    )
    fun readerConnected(context: Context) = clear(context, KEY_READER, ID_READER)

    fun serverUnavailable(context: Context) = notifyOnce(
        context, KEY_SERVER, ID_SERVER, "No responde el servidor de pagos",
        "El teléfono tiene Internet, pero no se pudo verificar el lector con el servidor. Los avisos locales se conservan."
    )
    fun serverAvailable(context: Context) = clear(context, KEY_SERVER, ID_SERVER)

    fun deviceRevoked(context: Context) = notifyOnce(
        context, KEY_REVOKED, ID_REVOKED, "El lector perdió autorización",
        "El servidor no reconoce este teléfono como dispositivo activo. No se acreditará ningún pago desde este lector."
    )
    fun deviceAuthorized(context: Context) = clear(context, KEY_REVOKED, ID_REVOKED)

    fun rejectedPayments(context: Context, count: Int) {
        val preferences = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (count <= 0) {
            preferences.edit().putInt(KEY_REJECTED_COUNT, 0).apply()
            manager(context).cancel(ID_REJECTED)
            return
        }
        val previousCount = preferences.getInt(KEY_REJECTED_COUNT, 0)
        if (count > previousCount && hasNotificationPermission(context)) {
            preferences.edit().putInt(KEY_REJECTED_COUNT, count).apply()
            post(context, ID_REJECTED, "Avisos de pago para revisar",
                "El servidor conserva $count aviso(s) rechazado(s). Abre el lector para revisar el motivo.")
        }
    }

    private fun notifyOnce(context: Context, key: String, id: Int, title: String, message: String) {
        if (!hasNotificationPermission(context)) return
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (prefs.getBoolean(key, false)) return
        prefs.edit().putBoolean(key, true).apply()
        post(context, id, title, message, ongoing = true)
    }

    private fun clear(context: Context, key: String, id: Int) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE).edit().putBoolean(key, false).apply()
        manager(context).cancel(id)
    }

    private fun post(context: Context, id: Int, title: String, message: String, ongoing: Boolean = false) {
        if (!hasNotificationPermission(context)) return
        ensureChannels(context)
        val openApp = PendingIntent.getActivity(
            context, id,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        val notification = builder.setSmallIcon(R.drawable.ic_reader_notification)
            .setContentTitle(title).setContentText(message)
            .setStyle(Notification.BigTextStyle().bigText(message))
            .setContentIntent(openApp).setAutoCancel(!ongoing)
            .setOnlyAlertOnce(true).setOngoing(ongoing)
            .setCategory(Notification.CATEGORY_STATUS).build()
        runCatching { manager(context).notify(id, notification) }
    }

    private fun manager(context: Context): NotificationManager =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
}
