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
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.provider.Telephony
import android.service.notification.NotificationListenerService
import android.text.InputType
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

class MainActivity : Activity() {
    private lateinit var statusView: TextView
    private lateinit var eventsView: TextView
    private lateinit var detailView: TextView
    private lateinit var pairingCodeInput: EditText
    private lateinit var pairButton: Button
    private lateinit var syncButton: Button
    private lateinit var reconnectButton: Button
    private lateinit var retryRejectedButton: Button
    private lateinit var eventSearchInput: EditText
    private lateinit var searchEventsButton: Button
    private lateinit var showRecentEventsButton: Button
    private lateinit var financialSummaryView: TextView
    private lateinit var financialRefreshButton: Button
    private lateinit var notificationPermissionButton: Button
    private var selectedFinancialPeriod: String = PERIOD_30_DAYS
    private var financialSummaryGeneration: Int = 0
    private val financialRefreshHandler = Handler(Looper.getMainLooper())
    private val financialRefreshRunnable = Runnable { refreshFinancialSummary() }
    private var activeEventSearch: String? = null
    private var eventSearchGeneration: Int = 0

    private val updateReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            renderStatus()
            renderEvents()
            if (intent?.action == EtecsaNotificationListener.ACTION_FINANCIAL_REFRESH) {
                scheduleFinancialSummaryRefresh()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ReaderAlertManager.ensureChannels(this)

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
            text = "Lector de pagos"
            textSize = 26f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, 0, 0, dp(8))
        })
        content.addView(TextView(this).apply {
            text = "Mantén Mensajes como aplicación SMS predeterminada. No configures este lector como app SMS: solo debes concederle acceso a notificaciones. Detecta avisos entrantes de Cubacel y Transfermóvil y guarda avisos EnZona firmados. EnZona no confirma pagos ni autoriza recargas: requiere una comprobación independiente del abono a la cuenta de la tienda. Las consultas de Últimas Operaciones sirven para auditoría manual."
            textSize = 15f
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

        content.addView(TextView(this).apply {
            text = "Resumen financiero"
            textSize = 20f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, dp(12), 0, dp(6))
        }, marginParams(bottom = 4))
        content.addView(TextView(this).apply {
            text = "Consulta los avisos ETECSA, Transfermóvil y EnZona capturados por este teléfono y cuáles se vincularon a pedidos web. No es la contabilidad completa: no incluye ventas en efectivo, métodos no reconocidos ni compras pagadas con Coronas."
            textSize = 13f
            setTextColor(0xFF526274.toInt())
            setPadding(0, 0, 0, dp(8))
        }, marginParams(bottom = 4))
        val periodRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
        }
        listOf(
            "Hoy" to PERIOD_TODAY,
            "7 días" to PERIOD_7_DAYS,
            "30 días" to PERIOD_30_DAYS,
            "Todo" to PERIOD_ALL
        ).forEach { (label, period) ->
            periodRow.addView(Button(this).apply {
                text = label
                textSize = 12f
                setPadding(dp(3), 0, dp(3), 0)
                setOnClickListener {
                    selectedFinancialPeriod = period
                    scheduleFinancialSummaryRefresh(0L)
                }
            }, LinearLayout.LayoutParams(0, dp(44), 1f))
        }
        content.addView(periodRow, marginParams(bottom = 8))
        financialSummaryView = TextView(this).apply {
            text = "El resumen se consulta al servidor cuando este teléfono está conectado. El historial local sigue disponible sin Internet."
            textSize = 14f
            setTextColor(0xFF25364A.toInt())
            setPadding(dp(12), dp(12), dp(12), dp(12))
            setBackgroundColor(0xFFF4F7FA.toInt())
        }
        content.addView(financialSummaryView, marginParams(bottom = 8))
        financialRefreshButton = Button(this).apply {
            text = "Actualizar resumen financiero"
            setOnClickListener { refreshFinancialSummary() }
        }
        content.addView(financialRefreshButton, marginParams(bottom = 12))
        notificationPermissionButton = Button(this).apply {
            text = "Activar avisos del lector"
            setOnClickListener { requestNotificationPermission() }
        }
        content.addView(notificationPermissionButton, marginParams(bottom = 12))

        content.addView(Button(this).apply {
            text = "Abrir acceso a notificaciones"
            setOnClickListener {
                startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
            }
        }, marginParams(bottom = 8))

        reconnectButton = Button(this).apply {
            text = "Reintentar conexión del lector"
            setOnClickListener { retryNotificationListenerBinding() }
        }
        content.addView(reconnectButton, marginParams(bottom = 8))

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
            text = "Conectar este teléfono"
            textSize = 18f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, dp(4), 0, dp(8))
        })
        pairingCodeInput = EditText(this).apply {
            hint = "Código de emparejamiento del panel administrador"
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS
            setSingleLine(true)
            textSize = 15f
        }
        content.addView(pairingCodeInput, marginParams(bottom = 8))

        pairButton = Button(this).apply {
            text = "Emparejar teléfono"
            setOnClickListener { pairDevice() }
        }
        content.addView(pairButton, marginParams(bottom = 8))

        syncButton = Button(this).apply {
            text = "Sincronizar eventos pendientes"
            setOnClickListener {
                CubacelSyncScheduler.enqueueNow(this@MainActivity)
                detailView.text = "Se ha priorizado la sincronización. Se ejecutará cuando Android tenga Internet; el servidor evitará duplicar eventos ya recibidos."
            }
        }
        content.addView(syncButton, marginParams(bottom = 8))

        retryRejectedButton = Button(this).apply {
            text = "Reintentar avisos rechazados"
            setOnClickListener {
                val retryCount = try {
                    CubacelLocalStore(this@MainActivity).retryRejectedEvents()
                } catch (_: Exception) {
                    detailView.text = "No se pudo preparar la cola cifrada para reintentar. Los avisos se conservaron."
                    return@setOnClickListener
                }
                renderStatus()
                renderEvents()
                if (retryCount > 0) {
                    CubacelSyncScheduler.enqueueNow(this@MainActivity)
                    detailView.text = "Se reencolaron $retryCount aviso(s) rechazado(s). Se enviarán de nuevo con una firma nueva. Esta acción no crea pedidos ni acredita pagos."
                } else {
                    detailView.text = "No hay avisos rechazados que necesiten reintento."
                }
            }
        }
        content.addView(retryRejectedButton, marginParams(bottom = 16))

        content.addView(TextView(this).apply {
            text = "Estado de conexión y sincronización"
            textSize = 18f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, dp(4), 0, dp(8))
        })
        detailView = TextView(this).apply {
            textSize = 14f
            setTextColor(0xFF25364A.toInt())
            setPadding(dp(12), dp(12), dp(12), dp(12))
            setBackgroundColor(0xFFF4F7FA.toInt())
        }
        content.addView(detailView, marginParams(bottom = 16))

        content.addView(TextView(this).apply {
            text = "Buscar en el historial de ingresos"
            textSize = 18f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, dp(4), 0, dp(8))
        })
        content.addView(TextView(this).apply {
            text = "Busca cobros de la web y también ingresos de perfumes u otras ventas: teléfono, fecha, importe o referencia. Solo aparecen avisos que este lector haya reconocido y guardado."
            textSize = 13f
            setTextColor(0xFF526274.toInt())
            setPadding(0, 0, 0, dp(8))
        })
        eventSearchInput = EditText(this).apply {
            hint = "Teléfono, fecha, importe o referencia"
            inputType = InputType.TYPE_CLASS_TEXT
            setSingleLine(true)
            textSize = 15f
            filters = arrayOf(android.text.InputFilter.LengthFilter(100))
        }
        content.addView(eventSearchInput, marginParams(bottom = 8))

        searchEventsButton = Button(this).apply {
            text = "Buscar en todos los avisos"
            setOnClickListener {
                val query = eventSearchInput.text?.toString()?.trim().orEmpty()
                if (query.isBlank()) {
                    detailView.text = "Escribe un teléfono, fecha, importe o referencia para buscar en el historial."
                    return@setOnClickListener
                }
                activeEventSearch = query
                renderEvents()
            }
        }
        content.addView(searchEventsButton, marginParams(bottom = 8))

        showRecentEventsButton = Button(this).apply {
            text = "Mostrar avisos recientes"
            setOnClickListener {
                activeEventSearch = null
                eventSearchInput.setText("")
                renderEvents()
            }
        }
        content.addView(showRecentEventsButton, marginParams(bottom = 16))

        content.addView(TextView(this).apply {
            text = "Avisos de pago guardados en este teléfono"
            textSize = 18f
            setTextColor(0xFF12345A.toInt())
            setPadding(0, dp(4), 0, dp(8))
        })
        eventsView = TextView(this).apply {
            textSize = 14f
            setTextColor(0xFF25364A.toInt())
            setPadding(dp(12), dp(12), dp(12), dp(12))
            setBackgroundColor(0xFFF4F7FA.toInt())
        }
        content.addView(eventsView, marginParams(bottom = 16))

        content.addView(TextView(this).apply {
            text = "Seguridad: se guardan y sincronizan avisos validados de ETECSA y PAGOxMOVIL. Los avisos EnZona reconocidos se guardan como eventos normalizados, cifrados localmente y firmados por el dispositivo; se sincronizan por una ruta independiente y quedan pendientes. EnZona no confirma pagos ni autoriza recargas hasta disponer de una comprobación independiente del abono a la cuenta de la tienda. Las consultas de Últimas Operaciones PAGOxMOVIL se detectan solo para diagnóstico/auditoría y no se convierten en eventos de pago. El contenido completo del SMS y el número completo de la cuenta bancaria no se conservan ni se transmiten; la cuenta receptora PAGOxMOVIL se resume en un hash y sus últimos cuatro dígitos. Cada evento compatible se cifra y firma en el teléfono. PAGOxMOVIL confirma automáticamente solo cuando coinciden la cuenta receptora configurada, el importe, la referencia única y un pedido elegible con captura almacenada e ID de jugador validado."
            textSize = 13f
            setTextColor(0xFF526274.toInt())
        })

        scroll.addView(content)
        root.addView(scroll, ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        setContentView(root)

        CubacelSyncScheduler.ensurePeriodic(this)
        renderStatus()
        renderEvents()
        updateNotificationPermissionControl()
        scheduleFinancialSummaryRefresh(800L)
    }

    override fun onStart() {
        super.onStart()
        val filter = IntentFilter(EtecsaNotificationListener.ACTION_SMS_UPDATED).apply {
            addAction(EtecsaNotificationListener.ACTION_FINANCIAL_REFRESH)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            registerReceiver(updateReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION")
            registerReceiver(updateReceiver, filter)
        }
    }

    override fun onStop() {
        financialRefreshHandler.removeCallbacks(financialRefreshRunnable)
        runCatching { unregisterReceiver(updateReceiver) }
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        if (isPaired()) CubacelSyncScheduler.enqueue(this)
        renderStatus()
        renderEvents()
        updateNotificationPermissionControl()
        scheduleFinancialSummaryRefresh(400L)
    }

    @Deprecated("Deprecated in Android API 33")
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_POST_NOTIFICATIONS) {
            updateNotificationPermissionControl()
            renderStatus()
        }
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= 33 &&
            !ReaderAlertManager.hasNotificationPermission(this)) {
            requestPermissions(
                arrayOf(android.Manifest.permission.POST_NOTIFICATIONS),
                REQUEST_POST_NOTIFICATIONS
            )
        }
    }

    private fun updateNotificationPermissionControl() {
        if (!::notificationPermissionButton.isInitialized) return
        notificationPermissionButton.visibility =
            if (Build.VERSION.SDK_INT >= 33 && !ReaderAlertManager.hasNotificationPermission(this)) {
                View.VISIBLE
            } else {
                View.GONE
            }
    }

    private fun scheduleFinancialSummaryRefresh(delayMs: Long = 1200L) {
        if (!::financialSummaryView.isInitialized) return
        financialRefreshHandler.removeCallbacks(financialRefreshRunnable)
        financialRefreshHandler.postDelayed(financialRefreshRunnable, delayMs)
    }

    private fun financialPeriodRange(): Pair<Long, Long> {
        val now = System.currentTimeMillis()
        val upperBound = now + 1L
        if (selectedFinancialPeriod == PERIOD_ALL) return 0L to upperBound
        val calendar = Calendar.getInstance().apply {
            timeInMillis = now
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }
        when (selectedFinancialPeriod) {
            PERIOD_7_DAYS -> calendar.add(Calendar.DAY_OF_YEAR, -6)
            PERIOD_30_DAYS -> calendar.add(Calendar.DAY_OF_YEAR, -29)
        }
        return calendar.timeInMillis to upperBound
    }

    private fun financialPeriodLabel(): String = when (selectedFinancialPeriod) {
        PERIOD_TODAY -> "Hoy"
        PERIOD_7_DAYS -> "Últimos 7 días"
        PERIOD_ALL -> "Todo el historial"
        else -> "Últimos 30 días"
    }

    private fun refreshFinancialSummary() {
        if (!::financialSummaryView.isInitialized || !::financialRefreshButton.isInitialized) return
        if (!isPaired()) {
            financialSummaryView.text = "Empareja primero este teléfono para consultar los ingresos del lector."
            financialRefreshButton.isEnabled = false
            return
        }
        if (!ReaderAlertManager.hasValidatedInternet(this)) {
            financialSummaryView.text = "Sin Internet validado. El lector conserva los avisos localmente; el resumen se actualizará cuando vuelva la conexión. No se ha borrado ningún movimiento."
            financialRefreshButton.isEnabled = true
            return
        }
        val generation = ++financialSummaryGeneration
        val (fromMs, toMs) = financialPeriodRange()
        financialRefreshButton.isEnabled = false
        financialSummaryView.text = "Consultando los movimientos recibidos por este teléfono…"
        Thread {
            val result = runCatching {
                val identity = CubacelDeviceIdentity(this@MainActivity)
                val envelope = identity.signFinancialSummary(fromMs, toMs, 100)
                CubacelApiClient.post(
                    this@MainActivity,
                    JSONObject().put("action", "device_financial_summary").put("envelope", envelope)
                )
            }
            runOnUiThread {
                if (generation != financialSummaryGeneration) return@runOnUiThread
                financialRefreshButton.isEnabled = true
                result.onSuccess { response ->
                    val summary = response.body.optJSONObject("summary")
                    if (response.statusCode in 200..299 && response.body.optBoolean("ok") && summary != null) {
                        val localStore = CubacelLocalStore(this@MainActivity)
                        // The customer may create the web order after the SMS was first stored.
                        // Refresh its local searchable order/deposit link from the signed, device-scoped server summary.
                        runCatching { localStore.refreshServerPaymentLinks(summary.optJSONArray("events") ?: org.json.JSONArray()) }
                        val localPending = runCatching { localStore.countPendingEvents() }.getOrDefault(0)
                        val localRejected = runCatching { localStore.countRejectedEvents() }.getOrDefault(0)
                        financialSummaryView.text = PaymentFinancialSummary.formatServerResponse(
                            summary, financialPeriodLabel(), localPending, localRejected
                        )
                    } else {
                        val message = response.body.optString("message").takeUnless { it.isBlank() || it == "null" }
                            ?: "El servidor no devolvió un resumen válido."
                        financialSummaryView.text =
                            "No se pudo actualizar el resumen: $message\n\nEl historial local se mantiene disponible. Los avisos sin pedido asociado no se clasifican como ventas externas."
                    }
                }.onFailure { error ->
                    financialSummaryView.text =
                        "No se pudo consultar el resumen: " + (error.message ?: "error de conexión") +
                            ". Los avisos capturados permanecen guardados en el teléfono."
                }
            }
        }.start()
    }

    private fun retryNotificationListenerBinding() {
        val listenerSettings = Settings.Secure
            .getString(contentResolver, "enabled_notification_listeners")
            .orEmpty()
        val enabled = listenerSettings.split(':').any { flat ->
            ComponentName.unflattenFromString(flat)?.packageName == packageName
        }
        if (!enabled) {
            detailView.text = "Primero concede el acceso a notificaciones al Lector de pagos. No cambies la aplicación SMS predeterminada."
            return
        }

        reconnectButton.isEnabled = false
        detailView.text = "Solicitando a Android que vuelva a conectar el servicio lector…"
        runCatching {
            NotificationListenerService.requestRebind(
                ComponentName(this, EtecsaNotificationListener::class.java)
            )
        }.onFailure {
            detailView.text = "Android no aceptó el reintento. Conserva los datos y revisaremos los ajustes del teléfono."
        }

        Handler(Looper.getMainLooper()).postDelayed({
            renderStatus()
            renderEvents()
        }, 2500L)
    }

    private fun pairDevice() {
        val code = pairingCodeInput.text?.toString()?.trim().orEmpty()
        if (code.isBlank()) {
            detailView.text = "Escribe el código de emparejamiento que se genera desde el panel administrador."
            return
        }

        pairButton.isEnabled = false
        detailView.text = "Comprobando el código y registrando la clave pública del teléfono…"

        Thread {
            val result = runCatching {
                val identity = CubacelDeviceIdentity(this)
                val payload = JSONObject()
                    .put("action", "pair_device")
                    .put("device_id", identity.deviceId())
                    .put("pairing_code", code)
                    .put("public_key_base64", identity.publicKeyBase64())
                CubacelApiClient.post(this, payload)
            }

            runOnUiThread {
                pairButton.isEnabled = true
                result.onSuccess { response ->
                    if (response.statusCode in 200..299 && response.body.optBoolean("ok")) {
                        val fingerprint = response.body.optString("fingerprint")
                        getSharedPreferences(
                            CubacelSyncWorker.PREFS_NAME,
                            MODE_PRIVATE
                        ).edit()
                            .putBoolean(CubacelSyncWorker.KEY_PAIRED, true)
                            .putString(KEY_DEVICE_FINGERPRINT, fingerprint)
                            .putString(CubacelSyncWorker.KEY_SYNC_STATUS, "dispositivo_emparejado")
                            .apply()
                        pairingCodeInput.setText("")
                        detailView.text = "Teléfono emparejado correctamente. La clave privada permanece en Android Keystore. Se iniciará la sincronización de los avisos pendientes."
                        CubacelSyncScheduler.enqueue(this)
                        renderStatus()
                        renderEvents()
                    } else {
                        detailView.text = response.body.optString(
                            "message",
                            "No se pudo emparejar el teléfono. Comprueba el código y su caducidad."
                        )
                    }
                }.onFailure { error ->
                    detailView.text = error.message ?: "No se pudo conectar con el servidor."
                }
            }
        }.start()
    }

    private fun isPaired(): Boolean =
        getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
            .getBoolean(CubacelSyncWorker.KEY_PAIRED, false)

    private fun renderStatus() {
        val listenerSettings = Settings.Secure
            .getString(contentResolver, "enabled_notification_listeners")
            .orEmpty()
        val enabled = listenerSettings.split(':').any { flat ->
            ComponentName.unflattenFromString(flat)?.packageName == packageName
        }

        val smsSource = SmsNotificationSourceResolver.resolve(this)
        val defaultSmsPackage = smsSource.packageName
        val smsLabel = if (defaultSmsPackage.isNullOrBlank()) {
            "No detectada"
        } else {
            val appLabel = try {
                val appInfo = packageManager.getApplicationInfo(defaultSmsPackage, 0)
                packageManager.getApplicationLabel(appInfo).toString()
            } catch (_: PackageManager.NameNotFoundException) {
                defaultSmsPackage
            }
            val detectionLabel = when (smsSource.detectionMethod) {
                SmsNotificationSourceResolver.SOURCE_TELEPHONY -> "API SMS de Android"
                SmsNotificationSourceResolver.SOURCE_SEND_TO -> "manejador predeterminado de SMS"
                else -> "origen SMS"
            }
            "$appLabel ($defaultSmsPackage) · $detectionLabel"
        }

        val prefs = getSharedPreferences(EtecsaNotificationListener.PREFS_NAME, MODE_PRIVATE)
        val serviceConnected = EtecsaNotificationListener.isConnected
        val lastEventAt = prefs.getLong(EtecsaNotificationListener.KEY_LAST_EVENT_AT, 0L)
        val lastReaderStatus = prefs.getString(EtecsaNotificationListener.KEY_LAST_STATUS, "sin_avisos")
        val appVersion = try {
            packageManager.getPackageInfo(packageName, 0).versionName ?: "desconocida"
        } catch (_: Exception) {
            "desconocida"
        }
        val identity = CubacelDeviceIdentity(this)
        val identityStatus = runCatching { identity.publicKeyFingerprint().take(16) }
            .getOrElse { "No disponible" }

        val pairedPrefs = getSharedPreferences(CubacelSyncWorker.PREFS_NAME, MODE_PRIVATE)
        val paired = pairedPrefs.getBoolean(CubacelSyncWorker.KEY_PAIRED, false)
        val syncStatus = pairedPrefs.getString(CubacelSyncWorker.KEY_SYNC_STATUS, "sin_sincronizacion")
        val lastSyncAt = pairedPrefs.getLong(CubacelSyncWorker.KEY_LAST_SYNC_AT, 0L)
        val lastHeartbeatAt = pairedPrefs.getLong(CubacelSyncWorker.KEY_LAST_HEARTBEAT_AT, 0L)
        val synced = pairedPrefs.getInt(CubacelSyncWorker.KEY_LAST_SYNC_ACCEPTED, 0)
        val localStore = runCatching { CubacelLocalStore(this) }.getOrNull()
        val pendingLocal = runCatching { localStore?.countPendingEvents() ?: -1 }.getOrDefault(-1)
        val rejectedLocal = runCatching { localStore?.countRejectedEvents() ?: -1 }.getOrDefault(-1)
        val notificationPermissionGranted = ReaderAlertManager.hasNotificationPermission(this)

        statusView.text = buildString {
            append("Acceso a notificaciones: ")
            append(if (enabled) "ACTIVADO" else "PENDIENTE")
            append("\nServicio lector: ")
            append(if (enabled && serviceConnected) "CONECTADO" else if (enabled) "ESPERANDO CONEXIÓN" else "NO ACTIVO")
            append("\nAplicación SMS predeterminada: ")
            append(smsLabel)
            append("\nDispositivo emparejado: ")
            append(if (paired) "SÍ" else "NO")
            append("\nAvisos de conexión: ")
            append(if (notificationPermissionGranted) "ACTIVADOS" else "PERMISO PENDIENTE")
            append("\nÚltimo contacto validado por el servidor: ")
            append(if (lastHeartbeatAt > 0L) formatDate(lastHeartbeatAt) else "Todavía no verificado")
            append("\nAvisos pendientes de envío: ")
            append(if (pendingLocal >= 0) pendingLocal else "No disponible")
            append("\nAvisos rechazados conservados: ")
            append(if (rejectedLocal >= 0) rejectedLocal else "No disponible")
            append("\nHuella de clave del teléfono: ")
            append(identityStatus)
            append("\nVersión instalada: ")
            append(appVersion)
            append("\nAndroid: ")
            append(Build.VERSION.RELEASE)
            if (lastEventAt > 0L) {
                append("\nÚltimo aviso reconocido: ")
                append(formatDate(lastEventAt))
            }
            append("\nÚltimo resultado del lector: ")
            append(readerStatusLabel(lastReaderStatus))
        }

        pairingCodeInput.visibility = if (paired) View.GONE else View.VISIBLE
        pairButton.visibility = if (paired) View.GONE else View.VISIBLE
        notificationPermissionButton.visibility =
            if (Build.VERSION.SDK_INT >= 33 && !notificationPermissionGranted) View.VISIBLE else View.GONE
        reconnectButton.isEnabled = enabled && !serviceConnected
        val listenerReady = enabled && serviceConnected
        pairButton.isEnabled = !paired && listenerReady && !defaultSmsPackage.isNullOrBlank()
        syncButton.isEnabled = paired
        retryRejectedButton.visibility = if (paired && rejectedLocal > 0) View.VISIBLE else View.GONE
        retryRejectedButton.isEnabled = paired && rejectedLocal > 0

        detailView.text = when {
            !enabled ->
                "Paso 1: activa «Lector de pagos · Pruebas» en el acceso a notificaciones de Android. Mantén Mensajes como app SMS predeterminada; no selecciones este lector como app SMS. Sin el permiso de notificaciones no podemos recibir avisos de Mensajes."
            !serviceConnected ->
                "El permiso está concedido, pero Android aún no ha conectado el servicio. Deja esta app sin restricciones de batería y activa el autoinicio en Xiaomi. Después pulsa «Reintentar conexión del lector».\\nAvisos pendientes de envío: " +
                    (if (pendingLocal >= 0) pendingLocal.toString() else "No disponible")
            defaultSmsPackage.isNullOrBlank() ->
                "Android no ha devuelto un manejador SMS predeterminado. En Ajustes > Aplicaciones > Apps predeterminadas > SMS, selecciona Mensajes. Este lector nunca debe ser la app SMS predeterminada. La app inspecciona notificaciones de Mensajes; no lee la bandeja SMS."
            !paired ->
                "El lector ya puede recibir notificaciones. En el panel administrador abre Pagos > Lector ETECSA, genera un código de un solo uso y escríbelo aquí para vincular este teléfono a producción."
            rejectedLocal > 0 ->
                "El servidor rechazó $rejectedLocal aviso(s). Se conservaron cifrados en este teléfono. Revisa el motivo de cada aviso antes de volver a enviarlo."
            lastSyncAt > 0L ->
                "Último intento de sincronización local: " + formatDate(lastSyncAt) +
                    ".\nÚltimo contacto validado por el servidor: " +
                    (if (lastHeartbeatAt > 0L) formatDate(lastHeartbeatAt) else "Todavía no verificado") +
                    ".\nEventos aceptados en la última ejecución: " + synced +
                    ".\nEventos que aún esperan sincronización: " +
                    (if (pendingLocal >= 0) pendingLocal.toString() else "No disponible") +
                    ".\nEstado: " + syncStatusLabel(syncStatus) + "."
            else ->
                "Teléfono emparejado. Los avisos pendientes se sincronizarán cuando exista conexión a Internet."
        }
    }

    private fun renderEvents() {
        val query = activeEventSearch?.trim().orEmpty()
        val requestGeneration = ++eventSearchGeneration
        val store = try {
            CubacelLocalStore(this)
        } catch (_: Exception) {
            eventsView.text = "No se pudo abrir el historial cifrado. No se borró ni se envió ningún registro."
            return
        }

        if (query.isNotBlank()) {
            eventsView.text = "Buscando en todos los avisos guardados…"
            Thread {
                val result = runCatching { store.searchEvents(query, SEARCH_RESULT_LIMIT) }
                runOnUiThread {
                    if (requestGeneration != eventSearchGeneration) return@runOnUiThread
                    result.onSuccess { events ->
                        renderEventList(events, query)
                    }.onFailure {
                        eventsView.text = "No se pudo buscar en el historial cifrado. Los avisos se conservaron."
                    }
                }
            }.start()
            return
        }

        val events = try {
            store.readEvents()
        } catch (_: Exception) {
            eventsView.text = "No se pudo descifrar la cola local. No se borró ni se envió ningún registro."
            return
        }
        renderEventList(events, null)
    }

    private fun renderEventList(events: org.json.JSONArray, query: String?) {
        if (events.length() == 0) {
            eventsView.text = if (query.isNullOrBlank()) {
                "Todavía no se ha guardado ningún aviso reconocido."
            } else {
                "No se encontraron avisos guardados que coincidan con «$query». Prueba con el teléfono completo, otra forma de escribir la fecha o la referencia."
            }
            return
        }

        eventsView.text = buildString {
            if (query.isNullOrBlank()) {
                append("Avisos recientes guardados en este teléfono.\n")
            } else {
                append("Resultados para «$query»: ")
                append(events.length())
                append(if (events.length() == SEARCH_RESULT_LIMIT) " o más coincidencias (se muestran las más recientes).\n" else " coincidencia(s).\n")
            }
            append("Estos ingresos pueden pertenecer a pedidos web o a ventas externas; aparecer aquí no los convierte en pagos de un pedido.\n\n")

            for (index in 0 until events.length()) {
                val event = events.optJSONObject(index) ?: continue
                if (index > 0) append("\n\n──────────────\n\n")

                when (event.optString("eventType")) {
                    "transfer_cup" -> {
                        append("Transferencia CUP · PAGOxMOVIL\n")
                        append("Importe: ")
                        append(event.optString("amount"))
                        append(" CUP\n")
                        append("Nro. Transacción: ")
                        append(event.optString("transactionReference"))
                        append("\nMóvil del remitente: ")
                        append(event.optString("senderPhone").takeUnless { it == "null" || it.isBlank() }
                            ?: "No incluido en el aviso")
                        append("\nCuenta receptora: •••• ")
                        append(event.optString("recipientAccountLast4"))
                        append("\nFecha de operación: ")
                        append(event.optString("operationDate"))
                        append("\nNotificación: ")
                        append(event.optString("postedAtLabel"))
                        append("\nEstado: ")
                        append(transferCupStateLabel(event))
                    }
                    "enzona_cup" -> {
                        append("Transferencia CUP · EnZona\n")
                        append("Importe: ")
                        append(event.optString("amount"))
                        append(" CUP\n")
                        append("Nro. Transacción: ")
                        append(event.optString("transactionReference"))
                        append("\nNotificación: ")
                        append(event.optString("postedAtLabel"))
                        append("\nEstado: ")
                        append(enzonaStateLabel(event))
                    }
                    else -> {
                        append("Saldo móvil · ")
                        append(event.optString("sender").takeUnless { it.isBlank() || it == "null" } ?: "ETECSA")
                        append("\nImporte recibido: ")
                        append(event.optString("amount"))
                        append(" CUP\n")
                        append("Número remitente: ")
                        append(event.optString("senderPhone").takeUnless { it == "null" || it.isBlank() }
                            ?: "No incluido en el aviso")
                        append("\nNotificación: ")
                        append(event.optString("postedAtLabel"))
                        append("\nEstado: ")
                        append(etecsaStateLabel(event))
                    }
                }
                append("\nID: ")
                append(event.optString("eventId").take(16))
                append("…")
            }
        }
    }

    private fun enzonaStateLabel(event: JSONObject): String {
        return when (event.optString("localState")) {
            "rejected" -> serverRejectionLabel(event)
                ?: "Aviso rechazado; se conserva cifrado para revisión. No se acreditó ningún pedido."
            "accepted" -> "Aviso recibido y guardado; requiere comprobación independiente del abono. No confirma pedidos ni autoriza recargas."
            else -> "Aviso guardado cifrado; pendiente de sincronización y comprobación independiente. No confirma pedidos."
        }
    }

    private fun readerStatusLabel(status: String?): String = when (status) {
        "historial_págoxmovil_detectado_revision_muestra" ->
            "Consulta «Últimas Operaciones» PAGOxMOVIL detectada; falta validar una muestra real."
        "aviso_enzona_formato_referencia_detectado_revision_muestra" ->
            "EnZona: formato de referencia detectado (importe y No.); falta validar el aviso real y la cuenta receptora. No acredita pedidos."
        "aviso_enzona_detectado_revision_muestra" ->
            "Aviso EnZona detectado, pero no coincide con el formato de referencia conocido; falta validar otra muestra real."
        "aviso_transfermovil_recibido" ->
            "Aviso Transfermóvil recibido."
        "aviso_transfermovil_sin_movil_remitente_revision_manual" ->
            "Aviso Transfermóvil recibido sin móvil remitente."
        "evento_etecsa_reconocido" ->
            "Aviso entrante ETECSA reconocido."
        "aviso_sms_no_reconocido" ->
            "Aviso no reconocido; el contenido no se guardó."
        "servicio_conectado" ->
            "Servicio lector conectado."
        "servicio_desconectado" ->
            "Servicio lector desconectado."
        else -> status?.takeIf { it.isNotBlank() } ?: "Sin avisos recientes."
    }

    private fun syncStatusLabel(status: String?): String = when (status) {
        "sin_sincronizacion" -> "Aún no se ha realizado ninguna sincronización."
        "dispositivo_no_autorizado" -> "El servidor no autorizó este lector. No se enviaron avisos; revisa el emparejamiento."
        "error_contacto_servidor" -> "No se pudo verificar el contacto con el servidor; se reintentará."
        "sin_eventos_pendientes" -> "Cola local vacía y contacto con el servidor verificado."
        "eventos_enviados" -> "El servidor recibió los avisos de la última ejecución."
        "cola_pendiente_reintento" -> "Quedan más avisos en cola; se continuará automáticamente."
        "eventos_rechazados_revisar" -> "Hay avisos rechazados que requieren revisión."
        "error_temporal_servidor" -> "El servidor no respondió correctamente; se reintentará."
        "error_temporal_conexion" -> "La conexión se interrumpió; se reintentará cuando haya Internet."
        "error_lectura_cola_cifrada" -> "No se pudo abrir la cola cifrada; los registros no se borraron."
        "error_descifrado_eventos" -> "No se pudo descifrar un lote; se volverá a intentar."
        else -> status?.takeIf { it.isNotBlank() } ?: "Estado de sincronización no disponible."
    }

    private fun etecsaStateLabel(event: JSONObject): String {
        val localState = event.optString("localState")
        val serverStatus = event.optString("serverStatus")
        val reason = event.optString("serverReason")
        if (!event.optString("serverDepositId").isNullOrBlank() && event.optString("serverDepositId") != "null") {
            return "Recarga de Coronas acreditada automáticamente en la cartera."
        }
        if (event.optBoolean("creditVerified") || serverStatus == "matched") {
            return "Pago verificado por el servidor; el pedido puede continuar hacia la recarga protegida."
        }
        if (localState == "accepted") {
            return when (serverStatus) {
                "manual_review_untrusted_message_timestamp" ->
                    "Aviso recibido por el servidor, pero no se acreditó automáticamente porque Android no aportó una hora original fiable. Requiere revisión."
                "manual_review_possible_delayed_delivery" ->
                    "El SMS podría corresponder a un pedido anterior con el mismo móvil e importe. No se acreditó automáticamente; requiere revisión para evitar asignar el pago al pedido equivocado."
                "pending" -> when (reason) {
                    "no_exact_order_yet" ->
                        "Aviso recibido; aún no existe un pedido único con importe y móvil compatibles. El servidor volverá a conciliarlo."
                    "order_waiting_for_proof_or_player_validation" ->
                        "Pago detectado, pero el pedido todavía espera que la captura esté almacenada y el ID del jugador validado."
                    else -> "Aviso recibido por el servidor; el pago aún no está conciliado."
                }
                "ambiguous", "conflict" ->
                    "Hay más de una coincidencia o un conflicto. No se autorizó ninguna recarga; requiere revisión."
                else -> "Aviso recibido por el servidor; la acreditación todavía no está confirmada."
            }
        }
        return when (localState) {
            "local_only", "pending", "retry" ->
                "Guardado cifrado en el teléfono; pendiente de sincronización."
            "rejected" ->
                serverRejectionLabel(event)
                    ?: "El servidor rechazó el aviso. Se conserva cifrado en el teléfono para revisión."
            else -> "Estado del aviso no identificado; el registro local se conserva."
        }
    }

    private fun transferCupStateLabel(event: JSONObject): String {
        val hasSender = !event.isNull("senderPhone") && event.optString("senderPhone").isNotBlank()
        val serverStatus = event.optString("serverStatus")
        val serverReason = event.optString("serverReason")
        if (!event.optString("serverDepositId").isNullOrBlank() && event.optString("serverDepositId") != "null") {
            return "Recarga de Coronas acreditada automáticamente en la cartera."
        }
        if (event.optBoolean("creditVerified") || serverStatus == "matched") {
            return "Pago confirmado por el servidor; el pedido pasó a la cola protegida de recarga."
        }

        if (event.optString("localState") == "accepted") {
            return when (serverStatus) {
                "manual_review_recipient_mismatch" ->
                    "No coincide la tarjeta destinataria con la configurada en la web. No se acreditó el pago."
                "manual_review_unknown_recipient" ->
                    "La tarjeta destinataria todavía no está autorizada. No se acreditó el pago."
                "manual_review_missing_sender_phone" ->
                    "El aviso PAGOxMOVIL no incluye el móvil remitente obligatorio. Se guardó para revisión manual; no se acreditó."
                "conflict" -> when (serverReason) {
                    "payer_sender_phone_mismatch" ->
                        "El móvil remitente del aviso no coincide con el que indicó el cliente. No se acreditó; requiere revisión."
                    else -> "Existe un conflicto en los datos del aviso. No se autorizó ninguna recarga; requiere revisión."
                }
                "ambiguous" ->
                    "Hay más de un pedido compatible. No se autorizó ninguna recarga; requiere revisión."
                "pending" -> when (serverReason) {
                    "no_exact_order_yet" ->
                        "Aviso PAGOxMOVIL recibido y guardado; todavía no existe un pedido con la misma tarjeta destinataria, importe y referencia. Se volverá a conciliar automáticamente."
                    "order_waiting_for_proof_or_player_validation" ->
                        "Los datos del pago coinciden, pero el pedido aún necesita que la captura esté almacenada en el servidor y que el ID del jugador esté validado. No se enviará antes de cumplir ambos requisitos."
                    "candidate_disappeared" ->
                        "El pedido compatible cambió mientras se conciliaba. El servidor conservará el aviso y volverá a intentarlo."
                    else -> if (hasSender) {
                        "Aviso recibido; esperando un pedido con tarjeta, importe y referencia exactos. También se comprueba el móvil."
                    } else {
                        "Aviso PAGOxMOVIL sin móvil remitente; queda para revisión manual y no puede acreditar automáticamente."
                    }
                }
                else ->
                    if (hasSender) {
                        "Aviso recibido por el servidor; se están comprobando tarjeta, importe, referencia y móvil remitente."
                    } else {
                        "Aviso sin móvil remitente; requiere revisión manual y no se enviará una recarga automáticamente."
                    }
            }
        }

        return when (event.optString("localState")) {
            "rejected" -> serverRejectionLabel(event)
                ?: "Evento rechazado por el servidor; se conserva cifrado para revisión."
            "local_only", "pending", "retry" -> "Pendiente de sincronización segura."
            else -> if (hasSender) {
                "Esperando sincronización y conciliación segura del pago."
            } else {
                "Esperando sincronización segura. Si el aviso no incluye el móvil remitente obligatorio, quedará para revisión manual."
            }
        }
    }

    private fun serverRejectionLabel(event: JSONObject): String? {
        val message = event.optString("localRejectionMessage")
            .takeIf { it.isNotBlank() && it != "null" }
        val httpStatus = event.optInt("localRejectionHttpStatus", 0)
        if (message == null && httpStatus <= 0) return null
        val statusLabel = if (httpStatus > 0) "HTTP $httpStatus: " else ""
        val reason = message ?: "El servidor no devolvió un detalle del rechazo."
        return "Servidor rechazó el aviso ($statusLabel$reason). Se conserva cifrado en el teléfono; no se acreditó ningún pedido."
    }

    private fun localStateLabel(state: String): String = when (state) {
        "local_only" -> "Guardado cifrado; pendiente de envío"
        "pending", "retry" -> "Pendiente de sincronización"
        "accepted" -> "Recibido por el servidor; conciliación en curso"
        "rejected" -> "Rechazado por el servidor; requiere revisión"
        else -> "Estado no identificado"
    }

    private fun formatDate(timestamp: Long): String =
        SimpleDateFormat("dd/MM/yyyy HH:mm:ss", Locale("es", "CU")).format(Date(timestamp))

    private fun marginParams(bottom: Int = 0): LinearLayout.LayoutParams =
        LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT,
            ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply {
            bottomMargin = dp(bottom)
        }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    companion object {
        private const val KEY_DEVICE_FINGERPRINT = "device_fingerprint"
        private const val REQUEST_POST_NOTIFICATIONS = 7406
        private const val PERIOD_TODAY = "today"
        private const val PERIOD_7_DAYS = "7d"
        private const val PERIOD_30_DAYS = "30d"
        private const val PERIOD_ALL = "all"
        private const val SEARCH_RESULT_LIMIT = 200
    }
}
