package fr.lucasmoreau.kaonaspeech

import java.net.URI

/**
 * Addresses of the online services, read when the app is built (kaona.apiUrl and kaona.relayUrl
 * of local.properties, see app/build.gradle.kts). The repository holds none.
 *
 * A missing or invalid address is "": the feature that needs it is off (no request is sent) and
 * every trust check built on it refuses.
 */
object KaonaServices {

    private var injected: Pair<String, String>? = null

    /** Kaona ID account server (`https://host`), or "". */
    val apiBase: String get() = injected?.first ?: origin(BuildConfig.KAONA_API_URL)

    /** Share relay and bug-report relay (`https://host`), or "". */
    val relayBase: String get() = injected?.second ?: origin(BuildConfig.KAONA_RELAY_URL)

    /** Host of [relayBase], or "". */
    val relayHost: String get() = relayBase.removePrefix("https://")

    val isApiConfigured: Boolean get() = apiBase.isNotEmpty()
    val isRelayConfigured: Boolean get() = relayBase.isNotEmpty()

    /** Replaces the build's addresses (tests); null goes back to them. */
    fun configure(api: String?, relay: String?) {
        injected = if (api == null && relay == null) null else origin(api) to origin(relay)
    }

    /** `https://host` for an https origin without path, credentials, query or a port other than 443; else "". */
    fun origin(raw: String?): String {
        val value = raw?.trim().orEmpty()
        if (value.isEmpty()) return ""
        return try {
            val u = URI(value)
            val host = u.host?.lowercase().orEmpty()
            val okPath = u.rawPath.isNullOrEmpty() || u.rawPath == "/"
            val okPort = u.port == -1 || u.port == 443
            if (u.scheme?.lowercase() == "https" && HOST_RE.matches(host) && u.rawUserInfo == null &&
                okPath && okPort && u.rawQuery == null && u.rawFragment == null
            ) "https://$host" else ""
        } catch (_: Exception) {
            ""
        }
    }

    private val HOST_RE = Regex("^[a-z0-9.-]+\\.[a-z0-9-]+$")
}
