package cu.tiendaelcastillo.etecsa

import android.content.Context
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

data class CubacelHttpResult(
    val statusCode: Int,
    val body: JSONObject
)

object CubacelApiClient {
    fun post(context: Context, payload: JSONObject): CubacelHttpResult {
        val endpoint = BuildConfig.CUBACEL_SUPABASE_URL.trimEnd('/') +
            "/functions/v1/ete-cubacel-api"
        require(endpoint.startsWith("https://")) { "La conexión del lector debe usar HTTPS." }
        require(BuildConfig.CUBACEL_SUPABASE_ANON_KEY.isNotBlank()) {
            "Falta la clave pública de conexión del lector."
        }

        val connection = (URL(endpoint).openConnection() as HttpURLConnection).apply {
            requestMethod = "POST"
            connectTimeout = 15000
            readTimeout = 20000
            doOutput = true
            setRequestProperty("apikey", BuildConfig.CUBACEL_SUPABASE_ANON_KEY)
            setRequestProperty("Content-Type", "application/json; charset=utf-8")
            setRequestProperty("Accept", "application/json")
        }

        try {
            connection.outputStream.use { output ->
                output.write(payload.toString().toByteArray(Charsets.UTF_8))
            }
            val status = connection.responseCode
            val stream = if (status in 200..299) connection.inputStream else connection.errorStream
            val raw = stream?.bufferedReader(Charsets.UTF_8)?.use { it.readText() }.orEmpty()
            val body = runCatching { JSONObject(raw) }.getOrElse { JSONObject() }
            return CubacelHttpResult(status, body)
        } finally {
            connection.disconnect()
        }
    }
}
