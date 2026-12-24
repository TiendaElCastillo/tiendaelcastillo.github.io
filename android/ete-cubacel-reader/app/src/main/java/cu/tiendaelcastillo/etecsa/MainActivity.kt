package cu.tiendaelcastillo.etecsa

import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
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

class MainActivity : Activity() {
    private lateinit var statusView: TextView
    private lateinit var eventsView: TextView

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
            text = "Prototipo de diagnóstico para comprobar si tu Redmi publica el remitente ETECSA y el texto completo en la notificación SMS."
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
                // Open Android's default-app selector even when no SMS app is selected yet.
                // The previous version did nothing in that exact situation.
                try {
                    startActivity(Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS))
                } catch (_: Exception) {
                    startActivity(Intent(Settings.ACTION_SETTINGS))
                }
            }
        }, marginParams(bottom = 16))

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
                getSharedPreferences(EtecsaNotificationListener.PREFS_NAME, MODE_PRIVATE)
                    .edit().remove(EtecsaNotificationListener.KEY_EVENTS).apply()
                renderEvents()
            }
        }, marginParams(bottom = 16))

        content.addView(TextView(this).apply {
            text = "Privacidad: esta versión no lee la bandeja de SMS, no solicita RECEIVE_SMS, no envía mensajes a Internet y no autoriza pagos ni recargas. El acceso a notificaciones es amplio por diseño de Android, pero el código solo conserva localmente los mensajes entrantes cuyo título sea exactamente ETECSA y cuyo formato sea de saldo recibido."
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
        val listenerSettings = Settings.Secure.getString(contentResolver, "enabled_notification_listeners").orEmpty()
        val enabled = listenerSettings.contains(packageName)
        val defaultSmsPackage = Telephony.Sms.getDefaultSmsPackage(this) ?: "No detectada"
        statusView.text = buildString {
            append("Acceso a notificaciones: ")
            append(if (enabled) "ACTIVADO" else "PENDIENTE")
            append("\nAplicación SMS predeterminada: ")
            append(defaultSmsPackage)
            append("\n\nActiva el acceso, deja que llegue una notificación real de ETECSA y vuelve a esta pantalla.")
        }
    }

    private fun renderEvents() {
        val prefs = getSharedPreferences(EtecsaNotificationListener.PREFS_NAME, MODE_PRIVATE)
        val events = try {
            JSONArray(prefs.getString(EtecsaNotificationListener.KEY_EVENTS, "[]"))
        } catch (_: Exception) {
            JSONArray()
        }
        if (events.length() == 0) {
            eventsView.text = "Todavía no se ha detectado ningún SMS entrante con remitente ETECSA.\n\nNo hagas una transferencia solo para probar esta aplicación. Podemos comprobarla cuando llegue un mensaje real."
            return
        }

        eventsView.text = buildString {
            for (index in 0 until events.length()) {
                val event = events.getJSONObject(index)
                if (index > 0) append("\n\n──────────────\n\n")
                append("Remitente: ETECSA\n")
                append("Importe recibido: ")
                append(event.optString("amount"))
                append(" CUP\n")
                append("Número remitente: ")
                append(event.optString("senderPhone"))
                append("\nNotificación: ")
                append(event.optString("postedAtLabel"))
                append("\nAplicación: ")
                append(event.optString("packageName"))
            }
        }
    }

    private fun marginParams(bottom: Int = 0): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT).apply {
            bottomMargin = dp(bottom)
        }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}
