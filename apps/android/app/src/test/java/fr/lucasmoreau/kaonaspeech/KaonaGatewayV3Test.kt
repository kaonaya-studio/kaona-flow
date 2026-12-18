package fr.lucasmoreau.kaonaspeech

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import java.io.File
import java.math.BigInteger
import java.security.Principal
import java.security.PublicKey
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.Date

/**
 * Appairage v3 : mêmes vecteurs que engine/tests/test_mobile_signing.py et les tests
 * Swift, TLS épinglé, lien v3 et réponse d'inscription.
 * Gradle lance les tests JVM depuis le dossier du module (apps/android/app).
 */
class KaonaGatewayV3Test {

    private val vectorsRelative = "engine/tests/vectors/gateway_v3.json"

    /** ../../../engine/... depuis apps/android/app ; repli : remonter les dossiers parents. */
    private fun vectors(): JSONObject {
        val start = File(System.getProperty("user.dir") ?: ".").absoluteFile
        val direct = File(start, "../../../$vectorsRelative")
        if (direct.isFile) return JSONObject(direct.readText(Charsets.UTF_8))
        var dir: File? = start
        while (dir != null) {
            val candidate = File(dir, vectorsRelative)
            if (candidate.isFile) return JSONObject(candidate.readText(Charsets.UTF_8))
            dir = dir.parentFile
        }
        fail("Vecteurs introuvables : $vectorsRelative (cherché depuis $start et ses parents). Lancer les tests depuis le dépôt.")
        throw IllegalStateException()
    }

    private fun unhex(hex: String): ByteArray =
        ByteArray(hex.length / 2) { i -> hex.substring(2 * i, 2 * i + 2).toInt(16).toByte() }

    // ------------------------------------------------------------------ signatures (vecteurs)

    @Test
    fun requestSignaturesMatchTheSharedVectors() {
        val reqs = vectors().getJSONArray("requests")
        assertTrue(reqs.length() > 0)
        for (i in 0 until reqs.length()) {
            val v = reqs.getJSONObject(i)
            val sig = KaonaGatewaySigner.signatureV2(
                v.getString("secret"),
                v.getString("device_id"),
                v.getString("method"),
                v.getString("path"),
                v.getString("timestamp"),
                v.getString("nonce"),
                unhex(v.getString("body_hex"))
            )
            assertEquals("request #$i", v.getString("signature"), sig)
        }
    }

    @Test
    fun responseSignaturesMatchTheSharedVectors() {
        val resps = vectors().getJSONArray("responses")
        assertTrue(resps.length() > 0)
        for (i in 0 until resps.length()) {
            val v = resps.getJSONObject(i)
            val deviceId = if (v.isNull("device_id")) null else v.getString("device_id")
            val body = unhex(v.getString("body_hex"))
            val sig = KaonaGatewaySigner.responseSignature(
                v.getString("secret"), v.getString("nonce"), v.getInt("status"), body, deviceId
            )
            assertEquals("response #$i", v.getString("signature"), sig)
            // La même signature, reçue en en-tête (majuscules tolérées), est acceptée.
            assertTrue(
                KaonaGatewaySigner.isResponseAuthentic(
                    v.getString("signature").uppercase(), v.getInt("status"), body,
                    v.getString("nonce"), v.getString("secret"), deviceId
                )
            )
        }
    }

    @Test
    fun fingerprintMatchesTheSharedVector() {
        val fp = vectors().getJSONObject("fingerprint")
        assertEquals(fp.getString("sha256_hex"), KaonaGatewayTls.fingerprintOf(unhex(fp.getString("cert_der_hex"))))
    }

    // ------------------------------------------------------------------ règle des réponses

    private val secret = "kaona-device-secret-0123456789abcdefghijkl"
    private val deviceId = "0123456789abcdef0123456789abcdef"
    private val nonce = "00112233445566778899aabbccddeeff"
    private val body = "{\"ok\":true}".toByteArray(Charsets.UTF_8)

    @Test
    fun v3RejectsA2xxWithoutOrWithAWrongSignature() {
        assertFalse(KaonaGatewaySigner.isResponseAuthentic(null, 200, body, nonce, secret, deviceId))
        assertFalse(KaonaGatewaySigner.isResponseAuthentic("", 204, body, nonce, secret, deviceId))
        val good = KaonaGatewaySigner.responseSignature(secret, nonce, 200, body, deviceId)
        assertTrue(KaonaGatewaySigner.isResponseAuthentic(good, 200, body, nonce, secret, deviceId))
        // Autre corps, autre statut, autre nonce, signature v1 ou mauvais secret : refusés.
        assertFalse(KaonaGatewaySigner.isResponseAuthentic(good, 200, "{\"ok\":false}".toByteArray(), nonce, secret, deviceId))
        assertFalse(KaonaGatewaySigner.isResponseAuthentic(good, 201, body, nonce, secret, deviceId))
        assertFalse(KaonaGatewaySigner.isResponseAuthentic(good, 200, body, "ffeeddccbbaa99887766554433221100", secret, deviceId))
        val v1 = KaonaGatewaySigner.responseSignature(secret, nonce, 200, body, null)
        assertFalse(KaonaGatewaySigner.isResponseAuthentic(v1, 200, body, nonce, secret, deviceId))
        assertFalse(KaonaGatewaySigner.isResponseAuthentic(good, 200, body, nonce, secret + "x", deviceId))
        assertFalse(KaonaGatewaySigner.isResponseAuthentic("not-hex", 200, body, nonce, secret, deviceId))
    }

    @Test
    fun unsignedErrorsAndOldV1PcsAreStillRead() {
        // Erreurs (401, 429...) : non signées, lues seulement pour leur motif.
        assertTrue(KaonaGatewaySigner.isResponseAuthentic(null, 401, body, nonce, secret, deviceId))
        // v1 : en-tête absent accepté (PC ancien), présent mais faux refusé.
        assertTrue(KaonaGatewaySigner.isResponseAuthentic(null, 200, body, nonce, secret, null))
        assertFalse(KaonaGatewaySigner.isResponseAuthentic("0".repeat(64), 200, body, nonce, secret, null))
        val v1 = KaonaGatewaySigner.responseSignature(secret, nonce, 200, body, null)
        assertTrue(KaonaGatewaySigner.isResponseAuthentic(v1, 200, body, nonce, secret, null))
    }

    // ------------------------------------------------------------------ TLS épinglé

    /** Certificat minimal : seul getEncoded() compte pour l'épinglage. */
    private class FakeCert(private val der: ByteArray) : X509Certificate() {
        override fun getEncoded(): ByteArray = der.copyOf()
        override fun checkValidity() {}
        override fun checkValidity(date: Date?) {}
        override fun getVersion(): Int = 3
        override fun getSerialNumber(): BigInteger = BigInteger.ONE
        override fun getIssuerDN(): Principal = Principal { "CN=test" }
        override fun getSubjectDN(): Principal = Principal { "CN=test" }
        override fun getNotBefore(): Date = Date(0)
        override fun getNotAfter(): Date = Date(0)
        override fun getTBSCertificate(): ByteArray = ByteArray(0)
        override fun getSignature(): ByteArray = ByteArray(0)
        override fun getSigAlgName(): String = "none"
        override fun getSigAlgOID(): String = "0.0"
        override fun getSigAlgParams(): ByteArray? = null
        override fun getIssuerUniqueID(): BooleanArray? = null
        override fun getSubjectUniqueID(): BooleanArray? = null
        override fun getKeyUsage(): BooleanArray? = null
        override fun getBasicConstraints(): Int = -1
        override fun verify(key: PublicKey?) {}
        override fun verify(key: PublicKey?, sigProvider: String?) {}
        override fun toString(): String = "FakeCert"
        override fun getPublicKey(): PublicKey? = null
        override fun hasUnsupportedCriticalExtension(): Boolean = false
        override fun getCriticalExtensionOIDs(): MutableSet<String>? = null
        override fun getNonCriticalExtensionOIDs(): MutableSet<String>? = null
        override fun getExtensionValue(oid: String?): ByteArray? = null
    }

    private val der = unhex("3003020101")
    private val derFp = "1b65f68a522c858715f5dd951cd0402dc16691778814bf0759822b7a257421d0"

    @Test
    fun trustManagerAcceptsOnlyThePinnedCertificate() {
        val tm = KaonaGatewayTls.PinnedTrustManager(derFp)
        tm.checkServerTrusted(arrayOf(FakeCert(der)), "ECDHE_ECDSA")
        // Empreinte en majuscules dans le stockage : normalisée.
        KaonaGatewayTls.PinnedTrustManager(derFp.uppercase()).checkServerTrusted(arrayOf(FakeCert(der)), "RSA")
        assertEquals(0, tm.acceptedIssuers.size)
    }

    @Test
    fun trustManagerRefusesAnotherCertificate() {
        val tm = KaonaGatewayTls.PinnedTrustManager(derFp)
        expectCertificateException { tm.checkServerTrusted(arrayOf(FakeCert(unhex("3003020102"))), "RSA") }
        // Le bon certificat ailleurs que dans la feuille ne suffit pas.
        expectCertificateException {
            tm.checkServerTrusted(arrayOf(FakeCert(unhex("3003020102")), FakeCert(der)), "RSA")
        }
        val other = KaonaGatewayTls.PinnedTrustManager("0".repeat(64))
        expectCertificateException { other.checkServerTrusted(arrayOf(FakeCert(der)), "RSA") }
    }

    @Test
    fun trustManagerRefusesAnEmptyChainAndClientCertificates() {
        val tm = KaonaGatewayTls.PinnedTrustManager(derFp)
        expectCertificateException { tm.checkServerTrusted(arrayOf(), "RSA") }
        expectCertificateException { tm.checkServerTrusted(null, "RSA") }
        expectCertificateException { tm.checkClientTrusted(arrayOf(FakeCert(der)), "RSA") }
    }

    @Test
    fun invalidPinnedFingerprintIsRefusedUpFront() {
        for (bad in listOf("", "abc", "g".repeat(64), "0".repeat(63))) {
            try {
                KaonaGatewayTls.PinnedTrustManager(bad)
                fail("accepted fingerprint '$bad'")
            } catch (_: IllegalArgumentException) {
            }
        }
    }

    @Test
    fun shortFingerprintLooksLikeThePc() {
        assertEquals("1B65 F68A 522C 8587", KaonaGatewayTls.shortFingerprint(derFp))
    }

    private fun expectCertificateException(block: () -> Unit) {
        try {
            block()
            fail("certificate accepted")
        } catch (_: CertificateException) {
        }
    }

    // ------------------------------------------------------------------ lien v3

    private fun v3(host: String = "192.168.5.10", port: String? = "18768", fp: String = derFp, extra: String = "") =
        "kaonaspeech://pair?v=3&host=$host" + (port?.let { "&port=$it" } ?: "") + "&fp=$fp&pc=Bureau%20Camille$extra"

    @Test
    fun parsesAValidV3Link() {
        val link = KaonaConfigStore.parsePairingUri(v3()) as? KaonaConfigStore.PairingLink.V3
        assertNotNull(link)
        assertEquals("192.168.5.10", link!!.host)
        assertEquals(18768, link.port)
        assertEquals(derFp, link.fingerprint)
        assertEquals("Bureau Camille", link.pcName)
        // Empreinte en majuscules : mise en minuscules ; plage CGNAT acceptée.
        val upper = KaonaConfigStore.parsePairingUri(v3(host = "100.101.102.103", fp = derFp.uppercase()))
            as? KaonaConfigStore.PairingLink.V3
        assertEquals(derFp, upper?.fingerprint)
        assertEquals("100.101.102.103", upper?.host)
    }

    @Test
    fun v3LinkWithAnInvalidFingerprintIsRefused() {
        for (fp in listOf("", "abc", derFp.dropLast(1), derFp + "0", "z" + derFp.drop(1))) {
            assertNull(fp, KaonaConfigStore.parsePairingUri(v3(fp = fp)))
        }
        assertNull(KaonaConfigStore.parsePairingUri("kaonaspeech://pair?v=3&host=192.168.5.10&port=18768&pc=PC"))
        // Un lien v3 invalide ne retombe jamais sur l'ancien format, même avec un psk.
        assertNull(KaonaConfigStore.parsePairingUri(v3(fp = "abc", extra = "&psk=secret")))
    }

    @Test
    fun v3LinkToAPublicOrOddHostIsRefused() {
        for (host in listOf("8.8.8.8", "example.com", "100.128.0.1", "172.32.0.1", "evil.com%3F.local", "")) {
            assertNull(host, KaonaConfigStore.parsePairingUri(v3(host = host)))
        }
    }

    @Test
    fun v3LinkPortIsRequiredAndBounded() {
        assertNull(KaonaConfigStore.parsePairingUri(v3(port = null)))
        assertNull(KaonaConfigStore.parsePairingUri(v3(port = "0")))
        assertNull(KaonaConfigStore.parsePairingUri(v3(port = "65536")))
        assertNull(KaonaConfigStore.parsePairingUri(v3(port = "abc")))
    }

    @Test
    fun duplicateKeysKeepTheFirstValue() {
        val link = KaonaConfigStore.parsePairingUri(v3(extra = "&host=8.8.8.8&fp=${"0".repeat(64)}"))
            as? KaonaConfigStore.PairingLink.V3
        assertEquals("192.168.5.10", link?.host)
        assertEquals(derFp, link?.fingerprint)
        // Le premier `host` public l'emporte sur un second privé : refusé.
        assertNull(KaonaConfigStore.parsePairingUri("kaonaspeech://pair?v=3&host=8.8.8.8&host=192.168.5.1&port=18768&fp=$derFp"))
    }

    @Test
    fun unknownVersionIsRefused() {
        assertNull(KaonaConfigStore.parsePairingUri("kaonaspeech://pair?v=4&host=192.168.5.10&port=18768&fp=$derFp"))
    }

    // ------------------------------------------------------------------ inscription

    private val link = KaonaConfigStore.PairingLink.V3("192.168.5.10", 18768, derFp, "PC")

    @Test
    fun enrollmentCodeKeepsOnlyEightDigits() {
        assertEquals("12345678", KaonaGatewayEnrollment.normalizeCode(" 1234 5678 "))
        assertEquals("12345678", KaonaGatewayEnrollment.normalizeCode("1234-5678"))
        assertNull(KaonaGatewayEnrollment.normalizeCode("1234567"))
        assertNull(KaonaGatewayEnrollment.normalizeCode("123456789"))
        assertNull(KaonaGatewayEnrollment.normalizeCode(null))
    }

    @Test
    fun enrollmentSuccessIsCheckedAgainstTheLink() {
        val ok = JSONObject()
            .put("ok", true)
            .put("device_id", deviceId)
            .put("secret", secret.padEnd(43, 'x'))
            .put("pc", "Bureau")
            .put("fingerprint", derFp)
            .put("port", 18768)
            .put("tailscale_hosts", org.json.JSONArray().put("8.8.8.8").put("100.64.1.2"))
        val res = KaonaGatewayEnrollment.parseResponse(200, ok.toString(), link)
        assertTrue(res is KaonaGatewayEnrollment.Result.Success)
        res as KaonaGatewayEnrollment.Result.Success
        assertEquals(deviceId, res.deviceId)
        assertEquals("Bureau", res.pcName)
        assertEquals(18768, res.port)
        assertEquals("100.64.1.2", res.tailscaleHost) // l'adresse publique est ignorée

        val otherFp = JSONObject(ok.toString()).put("fingerprint", "0".repeat(64))
        val mismatch = KaonaGatewayEnrollment.parseResponse(200, otherFp.toString(), link)
        assertEquals("fingerprint_mismatch", (mismatch as KaonaGatewayEnrollment.Result.Failure).reason)

        val shortSecret = JSONObject(ok.toString()).put("secret", "short")
        assertTrue(KaonaGatewayEnrollment.parseResponse(200, shortSecret.toString(), link) is KaonaGatewayEnrollment.Result.Failure)
        val badId = JSONObject(ok.toString()).put("device_id", "xyz")
        assertTrue(KaonaGatewayEnrollment.parseResponse(200, badId.toString(), link) is KaonaGatewayEnrollment.Result.Failure)
    }

    @Test
    fun enrollmentErrorsKeepThePcDetail() {
        val res = KaonaGatewayEnrollment.parseResponse(
            401, "{\"ok\":false,\"reason\":\"bad_code\",\"detail\":\"Code incorrect.\"}", link
        ) as KaonaGatewayEnrollment.Result.Failure
        assertEquals("bad_code", res.reason)
        assertEquals("Code incorrect.", res.detail)
        val noBody = KaonaGatewayEnrollment.parseResponse(502, "", link) as KaonaGatewayEnrollment.Result.Failure
        assertEquals("http_502", noBody.reason)
        assertNull(noBody.detail)
    }

    // --- Groupe de l'empreinte saisi depuis l'écran du PC ---

    @Test
    fun fingerprintGroupMatchesOnlyTheRequestedGroup() {
        val fp = "0123456789abcdef" + "0".repeat(48)
        assertTrue(KaonaGatewayTls.fingerprintGroupMatches(fp, 0, "0123"))
        assertTrue(KaonaGatewayTls.fingerprintGroupMatches(fp, 1, "4567"))
        assertTrue(KaonaGatewayTls.fingerprintGroupMatches(fp, 2, " 89ab "))
        assertTrue(KaonaGatewayTls.fingerprintGroupMatches(fp, 3, "CDEF"))
        assertTrue(KaonaGatewayTls.fingerprintGroupMatches(fp.uppercase(), 3, "cdef"))
        // Un autre groupe, un groupe hors limites, une saisie trop courte ou non hexadécimale : refus.
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, 0, "4567"))
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, 4, "0000"))
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, -1, "0123"))
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, 0, "012"))
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, 0, "01234"))
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, 0, null))
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, 0, ""))
        // Chiffres non ASCII (arabes-indiens, pleine chasse) : refus.
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, 0, "\u0660\u0661\u0662\u0663"))
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches(fp, 0, "\uff10\uff11\uff12\uff13"))
        // Empreinte mal formée : refus.
        assertFalse(KaonaGatewayTls.fingerprintGroupMatches("0123", 0, "0123"))
    }

    @Test
    fun randomFingerprintGroupStaysInRange() {
        val seen = HashSet<Int>()
        repeat(400) {
            val g = KaonaGatewayTls.randomFingerprintGroup()
            assertTrue(g in 0 until KaonaGatewayTls.FINGERPRINT_GROUPS)
            seen.add(g)
        }
        assertEquals(KaonaGatewayTls.FINGERPRINT_GROUPS, seen.size)
    }
}
