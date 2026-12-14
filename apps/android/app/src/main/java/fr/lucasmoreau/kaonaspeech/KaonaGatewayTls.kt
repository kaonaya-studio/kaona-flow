package fr.lucasmoreau.kaonaspeech

import java.io.IOException
import java.net.HttpURLConnection
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.CertificateException
import java.security.cert.X509Certificate
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import javax.net.ssl.HostnameVerifier
import javax.net.ssl.HttpsURLConnection
import javax.net.ssl.SSLContext
import javax.net.ssl.SSLSession
import javax.net.ssl.SSLSocketFactory
import javax.net.ssl.X509TrustManager

/**
 * TLS épinglé vers la passerelle du PC (appairage v3).
 *
 * Le PC sert un certificat auto-signé qui ne porte pas son adresse IP : aucune autorité, aucune
 * vérification du nom d'hôte. Seul compte SHA-256(DER du certificat feuille) == empreinte reçue
 * dans le QR Code (hex minuscule). L'épinglage s'applique connexion par connexion ([pin]), jamais
 * comme réglage global de l'app : les autres hôtes gardent la vérification normale du système.
 */
object KaonaGatewayTls {

    private val FP_RE = Regex("^[0-9a-f]{64}$")
    private val factories = ConcurrentHashMap<String, SSLSocketFactory>()

    /** Empreinte en hex minuscule si elle est bien formée (64 caractères), sinon null. */
    fun normalizeFingerprint(raw: String?): String? {
        val fp = raw?.trim()?.lowercase(Locale.ROOT).orEmpty()
        return if (FP_RE.matches(fp)) fp else null
    }

    fun fingerprintOf(der: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(der).joinToString("") { "%02x".format(it.toInt() and 0xff) }

    /** Nombre de groupes de 4 caractères de l'empreinte courte affichée par le PC. */
    const val FINGERPRINT_GROUPS = 4
    private val GROUP_RE = Regex("^[0-9A-F]{4}$")

    /** Groupe demandé à l'utilisateur, tiré au hasard une fois par dialogue. */
    fun randomFingerprintGroup(): Int = SecureRandom().nextInt(FINGERPRINT_GROUPS)

    /**
     * Vrai si [typed] (4 caractères hexadécimaux ASCII, casse et espaces ignorés) est le
     * groupe [group] (0 à 3) de l'empreinte courte de [fingerprint], telle que le PC l'affiche.
     * Un lien reçu hors de l'app (autre app, page web, message) ne prouve rien : l'utilisateur
     * recopie depuis l'écran du PC un morceau que le dialogue n'affiche pas.
     */
    fun fingerprintGroupMatches(fingerprint: String, group: Int, typed: String?): Boolean {
        val fp = normalizeFingerprint(fingerprint) ?: return false
        if (group !in 0 until FINGERPRINT_GROUPS) return false
        val clean = typed.orEmpty().filter { !it.isWhitespace() }.uppercase(Locale.ROOT)
        if (!GROUP_RE.matches(clean)) return false
        val expected = fp.substring(group * 4, group * 4 + 4).uppercase(Locale.ROOT)
        return MessageDigest.isEqual(expected.toByteArray(Charsets.US_ASCII), clean.toByteArray(Charsets.US_ASCII))
    }

    /** 16 premiers caractères en majuscules, groupés par 4 : « AB12 CD34 EF56 7890 » (comme le PC). */
    fun shortFingerprint(fp: String): String {
        val head = fp.trim().uppercase(Locale.ROOT).take(16)
        return head.chunked(4).joinToString(" ")
    }

    private fun matches(cert: X509Certificate?, fingerprint: String): Boolean {
        if (cert == null) return false
        val der = try {
            cert.encoded
        } catch (_: Exception) {
            return false
        } ?: return false
        return MessageDigest.isEqual(
            fingerprintOf(der).toByteArray(Charsets.US_ASCII),
            fingerprint.toByteArray(Charsets.US_ASCII)
        )
    }

    /** N'accepte que le certificat feuille dont l'empreinte est [fingerprint] ; rien d'autre. */
    class PinnedTrustManager(fingerprint: String) : X509TrustManager {
        private val fp: String = normalizeFingerprint(fingerprint)
            ?: throw IllegalArgumentException("invalid fingerprint")

        override fun checkServerTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            if (chain == null || chain.isEmpty()) throw CertificateException("Kaona gateway: empty certificate chain")
            if (!matches(chain[0], fp)) throw CertificateException("Kaona gateway: certificate does not match the paired PC")
        }

        override fun checkClientTrusted(chain: Array<out X509Certificate>?, authType: String?) {
            throw CertificateException("Kaona gateway: client certificates are not accepted")
        }

        override fun getAcceptedIssuers(): Array<X509Certificate> = emptyArray()
    }

    /**
     * Le certificat ne porte pas l'IP du PC : le nom d'hôte ne peut pas être vérifié. Ce vérificateur
     * ne s'appuie donc que sur l'épinglage, en recontrôlant l'empreinte du certificat de la session.
     */
    class PinnedHostnameVerifier(fingerprint: String) : HostnameVerifier {
        private val fp: String = normalizeFingerprint(fingerprint)
            ?: throw IllegalArgumentException("invalid fingerprint")

        override fun verify(hostname: String?, session: SSLSession?): Boolean {
            val first = try {
                session?.peerCertificates?.firstOrNull()
            } catch (_: Exception) {
                null
            }
            return matches(first as? X509Certificate, fp)
        }
    }

    fun socketFactory(fingerprint: String): SSLSocketFactory {
        val fp = normalizeFingerprint(fingerprint) ?: throw IllegalArgumentException("invalid fingerprint")
        return factories.getOrPut(fp) {
            val ctx = SSLContext.getInstance("TLS")
            ctx.init(null, arrayOf(PinnedTrustManager(fp)), SecureRandom())
            ctx.socketFactory
        }
    }

    /**
     * Épingle [conn] (à appeler avant de se connecter). Lève une IOException si la connexion n'est
     * pas en HTTPS ou si l'empreinte est invalide : jamais de repli en clair.
     */
    @Throws(IOException::class)
    fun pin(conn: HttpURLConnection, fingerprint: String) {
        val fp = normalizeFingerprint(fingerprint) ?: throw IOException("Kaona gateway: invalid pinned fingerprint")
        val https = conn as? HttpsURLConnection ?: throw IOException("Kaona gateway: pinned connection must use https")
        https.sslSocketFactory = socketFactory(fp)
        https.hostnameVerifier = PinnedHostnameVerifier(fp)
        // Corps lu brut pour vérifier sa signature : pas de décompression transparente.
        https.setRequestProperty("Accept-Encoding", "identity")
        https.instanceFollowRedirects = false
    }
}
