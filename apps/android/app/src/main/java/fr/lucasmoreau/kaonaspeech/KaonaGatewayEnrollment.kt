package fr.lucasmoreau.kaonaspeech

import android.content.Context
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import javax.net.ssl.SSLException

/**
 * Inscription d'un téléphone auprès de la passerelle du PC (appairage v3).
 * Une seule requête, non signée, sur la connexion TLS épinglée sur l'empreinte du QR Code ; le
 * code à 8 chiffres affiché sur le PC fait foi. Le PC renvoie l'identifiant et le secret propres
 * à cet appareil, rangés ensuite par KaonaConfigStore.saveGatewayV3 (Keystore).
 */
object KaonaGatewayEnrollment {

    const val ENROLL_PATH = "/api/mobile/v3/enroll"
    const val CODE_DIGITS = 8
    private const val MIN_SECRET_LENGTH = 43
    private const val MAX_SECRET_LENGTH = 512
    private val DEVICE_ID_RE = Regex("^[0-9a-f]{32}$")
    private val HOST_RE = Regex("^[A-Za-z0-9.-]{1,253}$")

    sealed class Result {
        data class Success(
            val deviceId: String,
            val secret: String,
            val pcName: String,
            val port: Int,
            /** Première adresse de repli VPN valide renvoyée par le PC, ou null. */
            val tailscaleHost: String?
        ) : Result()

        /** [detail] : texte fourni par le PC (en français), à afficher tel quel s'il existe. */
        data class Failure(val reason: String, val detail: String?) : Result()
    }

    /** Ne garde que les chiffres (espaces acceptés à la saisie) ; null s'il n'y en a pas exactement 8. */
    fun normalizeCode(raw: String?): String? {
        val digits = raw.orEmpty().filter { it in '0'..'9' }
        return if (digits.length == CODE_DIGITS) digits else null
    }

    /** Lit la réponse de l'inscription (sans réseau, testable). */
    fun parseResponse(status: Int, body: String, link: KaonaConfigStore.PairingLink.V3): Result {
        val json = try {
            JSONObject(body)
        } catch (_: Exception) {
            null
        }
        if (status != 200) {
            val reason = json?.optString("reason", "")?.trim().orEmpty().ifBlank { "http_$status" }
            val detail = json?.optString("detail", "")?.trim().orEmpty().take(300).ifBlank { null }
            return Result.Failure(reason, detail)
        }
        if (json == null || !json.optBoolean("ok", false)) return Result.Failure("bad_response", null)
        val deviceId = json.optString("device_id", "").trim().lowercase(java.util.Locale.ROOT)
        val secret = json.optString("secret", "")
        if (!DEVICE_ID_RE.matches(deviceId) || secret.length !in MIN_SECRET_LENGTH..MAX_SECRET_LENGTH ||
            secret.any { it.isWhitespace() || it.isISOControl() }
        ) {
            return Result.Failure("bad_response", null)
        }
        // Le PC joint en TLS doit être celui du QR Code : même empreinte annoncée.
        val fp = KaonaGatewayTls.normalizeFingerprint(json.optString("fingerprint", ""))
        if (fp == null || fp != link.fingerprint) return Result.Failure("fingerprint_mismatch", null)
        val port = json.optInt("port", link.port).takeIf { it in 1..65535 } ?: link.port
        var tailscale: String? = null
        val hosts = json.optJSONArray("tailscale_hosts")
        if (hosts != null) {
            for (i in 0 until hosts.length()) {
                val h = hosts.optString(i, "").trim()
                if (HOST_RE.matches(h) && KaonaConfigStore.isPrivateOrTailscaleHost(h)) {
                    tailscale = h
                    break
                }
            }
        }
        val pc = json.optString("pc", "").filter { !it.isISOControl() }.trim().take(64).ifBlank { link.pcName }
        return Result.Success(deviceId, secret, pc, port, tailscale)
    }

    /** POST /api/mobile/v3/enroll sur la connexion épinglée. Bloquant : jamais sur le fil principal. */
    fun enrollBlocking(link: KaonaConfigStore.PairingLink.V3, code: String, deviceName: String): Result {
        val digits = normalizeCode(code) ?: return Result.Failure("bad_code_format", null)
        val body = JSONObject()
            .put("code", digits)
            .put("device_name", deviceName.filter { !it.isISOControl() }.trim().take(64).ifBlank { "Android" })
            .put("platform", "android")
            .toString()
            .toByteArray(Charsets.UTF_8)
        var conn: HttpURLConnection? = null
        return try {
            conn = URL("https://${link.host}:${link.port}$ENROLL_PATH").openConnection() as HttpURLConnection
            KaonaGatewayTls.pin(conn, link.fingerprint)
            conn.requestMethod = "POST"
            conn.connectTimeout = 6000
            conn.readTimeout = 12000
            conn.doOutput = true
            conn.useCaches = false
            conn.setRequestProperty("Content-Type", "application/json")
            conn.setFixedLengthStreamingMode(body.size)
            conn.outputStream.use { it.write(body) }
            val status = conn.responseCode
            val stream = if (status in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.use { it.readBytes() }?.toString(Charsets.UTF_8).orEmpty()
            parseResponse(status, text, link)
        } catch (_: SSLException) {
            // Certificat différent de celui du QR Code (ou TLS impossible) : rien n'a été envoyé en clair.
            Result.Failure("tls_mismatch", null)
        } catch (_: Exception) {
            Result.Failure("network", null)
        } finally {
            conn?.disconnect()
        }
    }

    /**
     * Enregistre l'inscription réussie : secret dans le Keystore, base https://hôte:port, repli
     * mesh VPN, ancien secret v1 effacé. False si le Keystore refuse (rien n'est alors changé).
     */
    fun apply(context: Context, link: KaonaConfigStore.PairingLink.V3, ok: Result.Success): Boolean {
        if (!KaonaConfigStore.saveGatewayV3(context, ok.deviceId, ok.secret, link.fingerprint)) return false
        val cur = KaonaConfigStore.getContinuityConfig(context)
        KaonaConfigStore.saveContinuityConfig(
            context,
            cur.copy(
                host = link.host,
                port = link.port,
                token = "", // ancien secret v1 (psk) effacé
                pcName = ok.pcName,
                tailscaleUrl = ok.tailscaleHost?.let { "https://$it:${ok.port}" } ?: "",
                secure = true
            )
        )
        return true
    }
}
