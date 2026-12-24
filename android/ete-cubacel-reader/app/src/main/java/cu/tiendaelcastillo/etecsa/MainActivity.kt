package cu.tiendaelcastillo.etecsa

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.provider.Telephony
import android.view.ViewGroup
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONArray
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : Activity() {
    private lateinit var statusView: TextView
    private lateinit var eventsView: TextView
    private lateinit var detailView: TextView

    private val updateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            renderStatus()
            renderEvents()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(24), dp(20), dp(24))
        }
        val scroll = ScrollView(this)
        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(0, 0, 0, dp(12))
        }

        content.addView(TextView(this).apply {
            text = "Lector ETECSA"
            textSize = 26f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, 0, 0, dp(8))
        })
        content.addView(TextView(this).apply {
            text = "Diagnóstico del teléfono: comprueba los permisos y reconoce únicamente los avisos entrantes de ETECSA."
            textSize = 16f
            setTextColor(0xFF35465A.toInt())
            setPadding(0, 0, 0, dp(16))
        })

        statusView = TextView(this).apply {
            textSize = 14f
            setTextColor(0xFF17324D.toInt())
            setPadding(dp(12), dp(12), dp(12), dp(12))
            setBackgroundColor(0xFFEAF2FA.toInt())
        }
        content.addView(statusView, marginParams(bottom = 12))

        content.addView(Button(this).apply {
            text = "Abrir acceso a notificaciones"
            setOnClickListener {
                startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
            }
        }, marginParams(bottom = 8))

        content.addView(Button(this).apply {
            text = "Elegir aplicación SMS predeterminada"
            setOnClickListener {
                try {
                    startActivity(Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS))
                } catch (_: Exception) {
                    startActivity(Intent(Settings.ACTION_SETTINGS))
                }
            }
        }, marginParams(bottom = 16))

        content.addView(TextView(this).apply {
            text = "Último diagnóstico"
            textSize = 18f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, dp(6), 0, dp(8))
        })
        detailView = TextView(this).apply {
            textSize = 14f
            setTextColor(0xFF25364A.toInt())
            setPadding(dp(12), dp(12), dp(12), dp(12))
            setBackgroundColor(0xFFF4F7FA.toInt())
        }
        content.addView(detailView, marginParams(bottom = 16))

        content.addView(TextView(this).apply {
            text = "Mensajes ETECSA reconocidos en este teléfono"
            textSize = 18f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, dp(6), 0, dp(8))
        })
        eventsView = TextView(this).apply {
            textSize = 15f
            setTextColor(0xFF25364A.toInt())
            setPadding(dp(12), dp(12), dp(12), dp(12))
            setBackgroundColor(0xFFF4F7FA.toInt())
        }
        content.addView(eventsView, marginParams(bottom = 12))

        content.addView(Button(this).apply {
            text = "Borrar ejemplos guardados en este teléfono"
            setOnClickListener {
                runCatching { CubacelLocalStore(this@MainActivity).clear() }
                getSharedPreferences(EtecsaNotificationListener.PREFS_NAME, MODE_PRIVATE)
                    .edit()
                    .remove(EtecsaNotificationListener.KEY_LAST_EVENT_AT)
                    .apply()
                renderEvents()
                renderStatus()
            }
        }, marginParams(bottom = 16))

        content.addView(TextView(this).apply {
            text = "Privacidad: esta compilación es solo de diagnóstico. No lee la bandeja de SMS, no solicita RECEIVE_SMS, no usa Internet, no envía información y no autoriza pagos ni recargas. Cifra localmente los eventos y conserva solo los avisos ETECSA reconocidos. El identificador mostrado es una huella pública; la clave privada permanece en Android Keystore."
            textSize = 13f
            setTextColor(0xFF526274.toInt())
        })

        scroll.addView(content)
        root.addView(scroll, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        setContentView(root)
        renderStatus()
        renderEvents()
    }

    override fun onStart() {
        super.onStart()
        val filter = IntentFilter(EtecsaNotificationListener.ACTION_SMS_UPDATED)
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(updateReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(updateReceiver, filter)
        }
    }

    override fun onStop() {
        runCatching { unregisterReceiver(updateReceiver) }
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        renderStatus()
        renderEvents()
    }

    private fun renderStatus() {
        val listenerSettings = Settings.Secure
            .getString(contentResolver, "enabled_notification_listeners")
            .orEmpty()
        val enabled = listenerSettings.split(':').any { flat ->
            ComponentName.unflattenFromString(flat)?.packageName == packageName
        }

        val defaultSmsPackage = Telephony.Sms.getDefaultSmsPackage(this)
        val smsLabel = if (defaultSmsPackage.isNullOrBlank()) {
            "No detectada"
        } else {
            try {
                val appInfo = packageManager.getApplicationInfo(defaultSmsPackage, 0)
                packageManager.getApplicationLabel(appInfo).toString() + " (" + defaultSmsPackage + ")"
            } catch (_: PackageManager.NameNotFoundException) {
                defaultSmsPackage
            }
        }

        val prefs = getSharedPreferences(EtecsaNotificationListener.PREFS_NAME, MODE_PRIVATE)
        val serviceConnected = EtecsaNotificationListener.isConnected
        val lastEventAt = prefs.getLong(EtecsaNotificationListener.KEY_LAST_EVENT_AT, 0L)
        val appVersion = try {
            packageManager.getPackageInfo(packageName, 0).versionName ?: "desconocida"
        } catch (_: Exception) {
            "desconocida"
        }
        val identityStatus = runCatching {
            CubacelDeviceIdentity(this).publicKeyFingerprint().take(16)
        }.getOrElse { "No disponible" }

        statusView.text = buildString {
            append("Acceso a notificaciones: ")
            append(if (enabled) "ACTIVADO" else "PENDIENTE")
            append("\nServicio lector: ")
            append(if (enabled && serviceConnected) "CONECTADO" else if (enabled) "ESPERANDO CONEXIÓN" else "NO ACTIVO")
            append("\nAplicación SMS predeterminada: ")
            append(smsLabel)
            append("\nIdentidad segura del dispositivo: ")
            append(identityStatus)
            append("\nVersión instalada: ")
            append(appVersion)
            append("\nAndroid: ")
            append(Build.VERSION.RELEASE)
            if (lastEventAt > 0L) {
                append("\nÚltimo aviso reconocido: ")
                append(SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU")).format(Date(lastEventAt)))
            }
        }

        val lastStatus = prefs.getString(EtecsaNotificationListener.KEY_LAST_STATUS, "sin_diagnostico")
        detailView.text = when {
            defaultSmsPackage.isNullOrBlank() ->
                "Android aún no identifica la aplicación SMS. Esta compilación ya incluye la declaración de visibilidad necesaria para Android 11 y posteriores. Comprueba que instalaste esta versión y vuelve a abrirla."
            !enabled ->
                "Falta activar el acceso a notificaciones para Lector ETECSA (prueba)."
            !serviceConnected ->
                "El permiso está activado, pero Android todavía no ha conectado el servicio lector. Vuelve a abrir esta pantalla; si continúa así, revisaremos los ajustes de batería y autoinicio de Xiaomi."
            lastStatus == "evento_etecsa_reconocido" ->
                "El último aviso entrante superó el filtro ETECSA y se guardó localmente."
            lastStatus == "aviso_duplicado_ignorado" ->
                "Se detectó una notificación repetida y se evitó guardarla otra vez."
            lastStatus == "aviso_sms_no_reconocido" ->
                "Llegó una notificación de la aplicación SMS, pero no coincidió con el formato entrante ETECSA conocido. No se guardó su contenido."
            lastStatus == "aplicacion_sms_no_detectada" ->
                "No se pudo consultar cuál es la aplicación SMS predeterminada."
            lastStatus == "error_almacenamiento_cifrado" ->
                "Se reconoció un aviso válido, pero no se pudo guardar de forma cifrada. No se enviará ni confirmará nada."
            else ->
                "Todavía no hay un aviso ETECSA reconocido. No hagas ninguna transferencia para probar; esperaremos un mensaje que llegue normalmente."
        }
    }

    private fun renderEvents() {
        val events = try {
            CubacelLocalStore(this).readEvents()
        } catch (_: Exception) {
            eventsView.text = "No se pudo descifrar la cola local. Conservamos los datos originales y no se enviará ni confirmará ningún pago."
            return
        }
        if (events.length() == 0) {
            eventsView.text = "Todavía no se ha detectado ningún SMS entrante con remitente ETECSA."
            return
        }

        eventsView.text = buildString {
            for (index in 0 until events.length()) {
                val event = events.optJSONObject(index) ?: continue
                if (index > 0) append("\n\n──────────────\n\n")
                append("Remitente: ETECSA\n")
                append("Importe recibido: ")
                append(event.optString("amount"))
                append(" CUP\n")
                append("Número remitente: ")
                append(event.optString("senderPhone"))
                append("\nNotificación: ")
                append(event.optString("postedAtLabel"))
                append("\nID local: ")
                append(event.optString("eventId").take(16))
                append("…")
            }
        }
    }

    private fun marginParams(bottom: Int = 0): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(bottom)
        }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
