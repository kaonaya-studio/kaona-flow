package fr.lucasmoreau.kaonaspeech

import java.net.HttpURLConnection
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Signature HMAC-SHA256 des requêtes vers la passerelle mobile du PC, et vérification
 * des réponses signées.
 * Doit rester identique à `engine/mobile_signing.py` (mêmes vecteurs : engine/tests/vectors/gateway_v3.json).
 * Le secret d'appairage ne quitte jamais le téléphone.
 *
 * - Appairage v1 (psk) : KAONA-HMAC-V1, sans X-Kaona-Device, HTTP.
 * - Appairage v3 (secret par appareil, TLS épinglé) : KAONA-HMAC-V2 avec X-Kaona-Device.
 */
object KaonaGatewaySigner {
    const val VERSION = "KAONA-HMAC-V1"
    const val VERSION_V2 = "KAONA-HMAC-V2"
    const val RESP_VERSION_V1 = "KAONA-HMAC-V1-RESP"
    const val RESP_VERSION_V2 = "KAONA-HMAC-V2-RESP"
    const val HEADER_RESPONSE_SIGNATURE = "X-Kaona-Response-Signature"
    private val random = SecureRandom()
    private val SIG_RE = Regex("^[0-9a-f]{64}$")

    private fun hex(bytes: ByteArray): String = bytes.joinToString("") { "%02x".format(it.toInt() and 0xff) }

    private fun sha256Hex(body: ByteArray): String = hex(MessageDigest.getInstance("SHA-256").digest(body))

    private fun hmacHex(secret: String, message: String): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(secret.toByteArray(Charsets.UTF_8), "HmacSHA256"))
        return hex(mac.doFinal(message.toByteArray(Charsets.UTF_8)))
    }

    fun signature(secret: String, method: String, path: String, timestamp: String, nonce: String, body: ByteArray): String {
        val canonical = listOf(VERSION, method.uppercase(), path, timestamp, nonce, sha256Hex(body)).joinToString("\n")
        return hmacHex(secret, canonical)
    }

    /** KAONA-HMAC-V2 : comme la v1, avec l'identifiant de l'appareil en deuxième ligne. */
    fun signatureV2(
        secret: String,
        deviceId: String,
        method: String,
        path: String,
        timestamp: String,
        nonce: String,
        body: ByteArray
    ): String {
        val canonical = listOf(VERSION_V2, deviceId, method.uppercase(), path, timestamp, nonce, sha256Hex(body))
            .joinToString("\n")
        return hmacHex(secret, canonical)
    }

    /** Signature attendue d'une réponse : v2 si [deviceId] est donné, sinon v1. */
    fun responseSignature(secret: String, nonce: String, status: Int, body: ByteArray, deviceId: String?): String {
        val parts = if (!deviceId.isNullOrEmpty()) mutableListOf(RESP_VERSION_V2, deviceId) else mutableListOf(RESP_VERSION_V1)
        parts += listOf(nonce, status.toString(), sha256Hex(body))
        return hmacHex(secret, parts.joinToString("\n"))
    }

    /**
     * À appeler avant d'écrire le corps, avec ses octets exacts et le chemin littéral de la route.
     * Avec [deviceId] (appairage v3) : KAONA-HMAC-V2 et X-Kaona-Device ; sinon KAONA-HMAC-V1.
     * Renvoie le nonce de la requête (pour vérifier la réponse), ou null si aucun secret.
     * Un nonce neuf à chaque appel : signer de nouveau à chaque tentative.
     */
    fun sign(conn: HttpURLConnection, secret: String, path: String, body: ByteArray, deviceId: String? = null): String? {
        val key = secret.trim()
        if (key.isEmpty()) return null
        val timestamp = (System.currentTimeMillis() / 1000L).toString()
        val nonceBytes = ByteArray(16).also { random.nextBytes(it) }
        val nonce = hex(nonceBytes)
        conn.setRequestProperty("X-Kaona-Timestamp", timestamp)
        conn.setRequestProperty("X-Kaona-Nonce", nonce)
        val device = deviceId?.trim().orEmpty()
        if (device.isNotEmpty()) {
            conn.setRequestProperty("X-Kaona-Device", device)
            conn.setRequestProperty(
                "X-Kaona-Signature",
                signatureV2(key, device, conn.requestMethod, path, timestamp, nonce, body)
            )
        } else {
            conn.setRequestProperty("X-Kaona-Signature", signature(key, conn.requestMethod, path, timestamp, nonce, body))
        }
        return nonce
    }

    /**
     * Règle de vérification de la réponse, sans réseau (testable) :
     * - en-tête présent : il doit être valide, quelle que soit la version ou le statut ;
     * - en-tête absent : refusé pour une réponse 2xx en appairage v3 ([deviceId] donné), accepté
     *   sinon (PC ancien en v1, ou réponse d'erreur non signée lue seulement pour son motif).
     */
    fun isResponseAuthentic(
        header: String?,
        status: Int,
        body: ByteArray,
        nonce: String,
        secret: String,
        deviceId: String?
    ): Boolean {
        val got = header?.trim()?.lowercase(java.util.Locale.ROOT).orEmpty()
        val v3 = !deviceId.isNullOrEmpty()
        if (got.isEmpty()) return !(v3 && status in 200..299)
        val key = secret.trim()
        if (key.isEmpty() || nonce.isEmpty() || !SIG_RE.matches(got)) return false
        val expected = responseSignature(key, nonce, status, body, deviceId)
        return MessageDigest.isEqual(
            expected.toByteArray(Charsets.US_ASCII),
            got.toByteArray(Charsets.US_ASCII)
        )
    }

    /**
     * Vérifie la réponse de [conn] (statut déjà reçu) avec son corps BRUT [body], avant d'en
     * utiliser le contenu. [nonce] : celui renvoyé par [sign] pour cette requête. [deviceId] donné
     * = appairage v3 (signature obligatoire sur 2xx).
     */
    fun verifyResponse(conn: HttpURLConnection, body: ByteArray, nonce: String?, secret: String, deviceId: String?): Boolean {
        val status = try {
            conn.responseCode
        } catch (_: Exception) {
            return false
        }
        // Sans nonce (v1 sans secret : requête non signée), seule une réponse sans en-tête passe,
        // et jamais une réponse 2xx en v3.
        return isResponseAuthentic(conn.getHeaderField(HEADER_RESPONSE_SIGNATURE), status, body, nonce.orEmpty(), secret, deviceId)
    }
}
