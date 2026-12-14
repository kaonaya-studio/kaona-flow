package fr.lucasmoreau.kaonaspeech

import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID
import java.util.concurrent.CopyOnWriteArraySet

/**
 * Shared Vault, Appearance, Pairing & Routing Store for Kaona Flow Android (v2.4.0).
 * Synchronizes state across MainActivity, KaonaOverlayBubbleService, KaonaAccessibilityInjectorService,
 * KaonaSpeechIMEService, and KaonaIdClient.
 */
object KaonaConfigStore {

    const val PREFS_NAME = "kaona_speech_prefs"

    data class AccentPreset(
        val id: String,
        val label: String,
        val primaryHex: String,
        val secondaryHex: String
    )

    val ACCENT_PRESETS: List<AccentPreset> = listOf(
        AccentPreset("violet", "Violet", "#8B7CFF", "#5EEAD4"),
        AccentPreset("mint", "Mint", "#34D399", "#2DD4BF"),
        AccentPreset("gold", "Gold", "#FBBF24", "#F59E0B"),
        AccentPreset("coral", "Coral", "#FB7185", "#F97316"),
        AccentPreset("sky", "Sky", "#38BDF8", "#818CF8"),
        AccentPreset("rose", "Rose", "#F472B6", "#C084FC")
    )

    val SURFACE_MODES: List<Pair<String, String>> = listOf(
        "deep_oled" to "Deep OLED",
        "dark_solid" to "Dark Studio",
        "glassmorphism" to "Glassmorphism",
        "translucent" to "Translucent Air",
        "frosted_light" to "Frosted Light"
    )

    data class BubbleAppearance(
        val surfaceMode: String = "glassmorphism",
        val opacity: Float = 0.92f,
        val accentPrimary: String = "#8B7CFF",
        val accentSecondary: String = "#5EEAD4",
        val glowEnabled: Boolean = true,
        val showTargetApp: Boolean = true
    ) {
        val isLightSurface: Boolean get() = surfaceMode == "frosted_light"
        val primaryColorInt: Int get() = parseHexColor(accentPrimary, 0xFF8B7CFF.toInt())
        val secondaryColorInt: Int get() = parseHexColor(accentSecondary, 0xFF5EEAD4.toInt())
        val textColorPrimary: Int get() = if (isLightSurface) 0xFF111827.toInt() else 0xFFF8FAFC.toInt()
        val textColorSecondary: Int get() = if (isLightSurface) 0xFF4B5563.toInt() else 0xFF94A3B8.toInt()
    }

    data class ContinuityConfig(
        val host: String = "",
        val port: Int = 18766,
        val token: String = "",
        val pcName: String = "",
        val tailscaleUrl: String = "",
        val continuityAction: String = "android_cursor", // "android_cursor" | "inject_pc" | "save_note"
        // Appairage v3 actif : la passerelle se joint en https:// épinglé, jamais en clair.
        // Déduit du stockage à la lecture, jamais enregistré à part.
        val secure: Boolean = false
    ) {
        val hasGateway: Boolean get() = host.isNotBlank() || tailscaleUrl.isNotBlank()

        fun buildBaseUrl(): String {
            if (host.isNotBlank()) {
                val trimmed = host.trim().removeSuffix("/")
                return if (trimmed.startsWith("http://") || trimmed.startsWith("https://")) {
                    trimmed
                } else {
                    "${if (secure) "https" else "http"}://$trimmed:$port"
                }
            }
            return tailscaleUrl.trim().removeSuffix("/")
        }
    }

    data class SnippetItem(
        val id: String,
        val trigger: String,
        val expansion: String,
        val updatedAt: Long = System.currentTimeMillis()
    )

    data class VoiceNoteItem(
        val id: String,
        val text: String,
        val source: String = "android",
        val createdAt: Long = System.currentTimeMillis()
    )

    data class DictationHistoryItem(
        val id: String,
        val text: String,
        val targetApp: String,
        val routeUsed: String,
        val latencyMs: Int,
        val createdAt: Long = System.currentTimeMillis()
    )

    private val configListeners = CopyOnWriteArraySet<() -> Unit>()

    fun registerConfigListener(listener: () -> Unit) {
        configListeners.add(listener)
    }

    fun unregisterConfigListener(listener: () -> Unit) {
        configListeners.remove(listener)
    }

    fun notifyListeners() {
        for (l in configListeners) {
            try {
                l()
            } catch (_: Exception) {
            }
        }
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun parseHexColor(hex: String, fallback: Int): Int {
        return try {
            val clean = if (hex.startsWith("#")) hex else "#$hex"
            Color.parseColor(clean)
        } catch (_: Exception) {
            fallback
        }
    }

    fun withAlpha(color: Int, alphaFraction: Float): Int {
        val a = (alphaFraction.coerceIn(0f, 1f) * 255f).toInt().coerceIn(0, 255)
        return Color.argb(a, Color.red(color), Color.green(color), Color.blue(color))
    }

    // --- Bubble Appearance ---

    fun getAppearance(context: Context): BubbleAppearance {
        val p = prefs(context)
        return BubbleAppearance(
            surfaceMode = p.getString("bubble_surface_mode", "glassmorphism") ?: "glassmorphism",
            opacity = p.getFloat("bubble_opacity", 0.92f).coerceIn(0.20f, 1.0f),
            accentPrimary = p.getString("bubble_accent_primary", "#8B7CFF") ?: "#8B7CFF",
            accentSecondary = p.getString("bubble_accent_secondary", "#5EEAD4") ?: "#5EEAD4",
            glowEnabled = p.getBoolean("bubble_glow_enabled", true),
            showTargetApp = p.getBoolean("bubble_show_target_app", true)
        )
    }

    fun saveAppearance(context: Context, appearance: BubbleAppearance) {
        prefs(context).edit()
            .putString("bubble_surface_mode", appearance.surfaceMode)
            .putFloat("bubble_opacity", appearance.opacity.coerceIn(0.20f, 1.0f))
            .putString("bubble_accent_primary", appearance.accentPrimary)
            .putString("bubble_accent_secondary", appearance.accentSecondary)
            .putBoolean("bubble_glow_enabled", appearance.glowEnabled)
            .putBoolean("bubble_show_target_app", appearance.showTargetApp)
            .apply()
        notifyListeners()
    }

    fun buildBubbleBackground(
        appearance: BubbleAppearance,
        cornerRadiusPx: Float,
        isRecording: Boolean = false
    ): GradientDrawable {
        val op = appearance.opacity.coerceIn(0.20f, 1.0f)
        val baseRgb = when (appearance.surfaceMode) {
            "deep_oled" -> 0x050608
            "dark_solid" -> 0x12151E
            "glassmorphism" -> 0x161A26
            "translucent" -> 0x1D2232
            "frosted_light" -> 0xF3F5FA
            else -> 0x141722
        }
        val modeFactor = when (appearance.surfaceMode) {
            "deep_oled" -> 0.98f
            "dark_solid" -> 0.96f
            "glassmorphism" -> 0.88f
            "translucent" -> 0.72f
            "frosted_light" -> 0.92f
            else -> 0.90f
        }
        val effectiveAlpha = (op * modeFactor).coerceIn(0.20f, 1.0f)
        val fillColor = withAlpha(0xFF000000.toInt() or baseRgb, effectiveAlpha)

        val accent = if (isRecording) appearance.secondaryColorInt else appearance.primaryColorInt
        val strokeAlpha = when {
            isRecording -> 0.92f
            appearance.glowEnabled -> 0.68f
            appearance.isLightSurface -> 0.30f
            else -> 0.28f
        }
        val strokeWidthPx = if (appearance.glowEnabled || isRecording) 3 else 2

        return GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = cornerRadiusPx
            if (appearance.glowEnabled) {
                val edgeTint = withAlpha(
                    accent,
                    (effectiveAlpha * if (appearance.isLightSurface) 0.16f else 0.22f).coerceIn(0.06f, 0.35f)
                )
                colors = intArrayOf(fillColor, fillColor, blendColors(fillColor, edgeTint, 0.26f))
                orientation = GradientDrawable.Orientation.TL_BR
            } else {
                setColor(fillColor)
            }
            setStroke(strokeWidthPx, withAlpha(accent, strokeAlpha))
        }
    }

    private fun blendColors(c1: Int, c2: Int, ratio: Float): Int {
        val r = ratio.coerceIn(0f, 1f)
        val inv = 1f - r
        return Color.argb(
            Color.alpha(c1),
            (Color.red(c1) * inv + Color.red(c2) * r).toInt().coerceIn(0, 255),
            (Color.green(c1) * inv + Color.green(c2) * r).toInt().coerceIn(0, 255),
            (Color.blue(c1) * inv + Color.blue(c2) * r).toInt().coerceIn(0, 255)
        )
    }

    // --- Bubble Saved Position ---

    fun getBubbleSavedPosition(context: Context): Pair<Boolean, Int> {
        val p = prefs(context)
        val snapRight = p.getBoolean("bubble_snap_right", true)
        val yPx = p.getInt("bubble_saved_y_px", -1)
        return snapRight to yPx
    }

    fun saveBubblePosition(context: Context, snapRight: Boolean, yPx: Int) {
        prefs(context).edit()
            .putBoolean("bubble_snap_right", snapRight)
            .putInt("bubble_saved_y_px", yPx)
            .apply()
    }

    // --- Routing & Strict Local Shield ---

    fun isStrictLocalOnly(context: Context): Boolean {
        val p = prefs(context)
        return p.getBoolean("strict_local_only", false) ||
            p.getString("routing_mode", "auto_hybrid") == "strict_local"
    }

    fun setStrictLocalOnly(context: Context, enabled: Boolean) {
        val p = prefs(context)
        val currentRoute = p.getString("routing_mode", "auto_hybrid") ?: "auto_hybrid"
        val nextRoute = when {
            enabled -> "strict_local"
            currentRoute == "strict_local" -> "auto_hybrid"
            else -> currentRoute
        }
        p.edit()
            .putBoolean("strict_local_only", enabled)
            .putString("routing_mode", nextRoute)
            .apply()
        notifyListeners()
    }

    fun getRoutingMode(context: Context): String {
        val p = prefs(context)
        if (p.getBoolean("strict_local_only", false)) return "strict_local"
        return p.getString("routing_mode", "auto_hybrid") ?: "auto_hybrid"
    }

    fun setRoutingMode(context: Context, mode: String) {
        val valid = when (mode) {
            "auto_hybrid", "standalone_cloud", "strict_local" -> mode
            else -> "auto_hybrid"
        }
        prefs(context).edit()
            .putString("routing_mode", valid)
            .putBoolean("strict_local_only", valid == "strict_local")
            .apply()
        notifyListeners()
    }

    // --- ContinuityMic Pairing ---

    fun getContinuityConfig(context: Context): ContinuityConfig {
        val p = prefs(context)
        var host = p.getString("continuity_host", "")?.trim().orEmpty()
        var port = p.getInt("continuity_port", 18766)
        // Format v2 : secret d'appairage signé. L'ancien jeton a circulé en clair :
        // il n'est plus lu (le PC l'a de toute façon remplacé).
        val token = p.getString("continuity_psk_v2", "")?.trim().orEmpty()

        // Migrate legacy prototype keys if present
        if (host.isEmpty()) {
            val legacyUrl = p.getString("paired_pc_url", "")?.trim().orEmpty()
            if (legacyUrl.isNotEmpty()) {
                try {
                    val u = Uri.parse(legacyUrl)
                    host = u.host.orEmpty()
                    if (u.port > 0) port = u.port
                } catch (_: Exception) {
                }
            }
        }

        return ContinuityConfig(
            host = host,
            port = port.coerceIn(1, 65535),
            token = token,
            pcName = p.getString("continuity_pc_name", "") ?: "",
            tailscaleUrl = p.getString("continuity_tailscale_url", "") ?: "",
            continuityAction = p.getString("continuity_action", "android_cursor") ?: "android_cursor",
            secure = isGatewayV3Paired(context)
        )
    }

    fun saveContinuityConfig(context: Context, cfg: ContinuityConfig) {
        val baseUrl = cfg.buildBaseUrl()
        prefs(context).edit()
            .putString("continuity_host", cfg.host.trim())
            .putInt("continuity_port", cfg.port.coerceIn(1, 65535))
            .putString("continuity_psk_v2", cfg.token.trim())
            .remove("continuity_token")
            .remove("paired_mobile_token")
            .putString("continuity_pc_name", cfg.pcName.trim())
            .putString("continuity_tailscale_url", cfg.tailscaleUrl.trim())
            .putString("continuity_action", cfg.continuityAction)
            .putString("paired_pc_url", baseUrl)
            // Le secret n'est plus recopié sous `paired_mobile_token` (seulement effacé).
            .apply()
        notifyListeners()
    }

    fun setContinuityAction(context: Context, action: String) {
        val valid = when (action) {
            "android_cursor", "inject_pc", "save_note" -> action
            else -> "android_cursor"
        }
        prefs(context).edit().putString("continuity_action", valid).apply()
        notifyListeners()
    }

    data class ParsedPairing(
        val host: String,
        val port: Int,
        val psk: String,
        val pcName: String,
        val tailscaleUrl: String
    )

    /**
     * Plain HTTP only towards the PC on the LAN or Tailscale. The
     * manifest cannot list a user's private IPs (network_security_config.xml has no address
     * ranges), so every gateway URL goes through this check; HTTPS stays allowed everywhere.
     */
    fun isCleartextAllowed(url: String): Boolean {
        val u = url.trim()
        if (u.startsWith("https://", ignoreCase = true)) return true
        if (!u.startsWith("http://", ignoreCase = true)) return false
        val authority = u.substring("http://".length).substringBefore('/').substringBefore('?').substringBefore('#')
        // `user@host` or a backslash could make the URL parser and this check disagree on the host.
        if (authority.contains('@') || authority.contains('\\')) return false
        return isPrivateOrTailscaleHost(authority)
    }

    fun isPrivateOrTailscaleHost(rawHost: String): Boolean {
        val host = rawHost.trim().lowercase(java.util.Locale.ROOT)
            .removePrefix("http://")
            .removePrefix("https://")
            .substringBefore(":")
            .substringBefore("/")
        if (host.isBlank()) return false
        if (host == "localhost" || host == "127.0.0.1" || host == "::1") return true
        if (host.endsWith(".local") || host.endsWith(".lan") || host.endsWith(".ts.net")) return true

        val parts = host.split(".")
        if (parts.size == 4) {
            val ints = parts.map { it.toIntOrNull() }
            if (ints.all { it != null && it in 0..255 }) {
                val a = ints[0]!!
                val b = ints[1]!!
                if (a == 10) return true
                if (a == 172 && b in 16..31) return true
                if (a == 192 && b == 168) return true
                if (a == 127) return true
                if (a == 169 && b == 254) return true
                // Tailscale 100.64.0.0/10
                if (a == 100 && b in 64..127) return true
                return false
            }
        }
        return false
    }

    /** Lien d'appairage lu : ancien format (v2, `psk` dans le lien, HTTP) ou v3 (TLS épinglé, inscription). */
    sealed class PairingLink {
        data class V2(val pairing: ParsedPairing) : PairingLink()

        /** v3 : aucun secret dans le lien ; [fingerprint] = SHA-256 du certificat du PC (hex minuscule). */
        data class V3(
            val host: String,
            val port: Int,
            val fingerprint: String,
            val pcName: String
        ) : PairingLink()
    }

    private val HOST_RE = Regex("^[A-Za-z0-9.-]{1,253}$")

    /**
     * kaonaspeech://pair?v=3&host=<IPv4 privée>&port=18768&fp=<64 hex>&pc=<nom>, ou
     * l'ancien lien v2 (`v=2` ou absent, avec `psk`). Un lien `v=3` invalide est refusé : il ne
     * retombe jamais sur le format v2.
     */
    fun parsePairingUri(rawInput: String): PairingLink? {
        val trimmed = rawInput.trim()
        if (trimmed.isEmpty()) return null
        val params = pairingQueryParams(trimmed)
        if (params == null) {
            // Requête illisible ici : seul l'ancien analyseur (plus tolérant) peut encore l'accepter,
            // et jamais si elle annonce la v3.
            if (Regex("[?&]v=3(&|#|$)").containsMatchIn(trimmed)) return null
            return parsePairingUriV2(trimmed)?.let { PairingLink.V2(it) }
        }
        return when (params["v"]?.trim().orEmpty()) {
            "3" -> parsePairingUriV3(params)
            "", "1", "2" -> parsePairingUriV2(trimmed)?.let { PairingLink.V2(it) }
            else -> null
        }
    }

    /**
     * Paramètres de `kaonaspeech://pair?...` sans android.net.Uri (testable sur la JVM).
     * Clé dupliquée : la première est gardée. Null si ce n'est pas un lien d'appairage lisible.
     */
    internal fun pairingQueryParams(raw: String): Map<String, String>? {
        if (!raw.startsWith("kaonaspeech://pair?", ignoreCase = true)) return null
        val query = raw.substringAfter('?').substringBefore('#')
        val out = LinkedHashMap<String, String>()
        return try {
            for (part in query.split('&')) {
                if (part.isEmpty()) continue
                val key = java.net.URLDecoder.decode(part.substringBefore('='), "UTF-8")
                val value = java.net.URLDecoder.decode(part.substringAfter('=', ""), "UTF-8")
                if (!out.containsKey(key)) out[key] = value
            }
            out
        } catch (_: Exception) {
            null
        }
    }

    private fun parsePairingUriV3(params: Map<String, String>): PairingLink.V3? {
        val host = params["host"]?.trim().orEmpty()
        if (!HOST_RE.matches(host) || !isPrivateOrTailscaleHost(host)) return null
        // Port toujours lu dans le lien (jamais de valeur codée en dur) : obligatoire en v3.
        val port = params["port"]?.trim()?.toIntOrNull() ?: return null
        if (port !in 1..65535) return null
        val fp = KaonaGatewayTls.normalizeFingerprint(params["fp"]) ?: return null
        val name = (params["pc"] ?: params["name"] ?: params["hostname"]).orEmpty()
            .filter { !it.isISOControl() }
            .trim()
            .take(64)
            .ifBlank { "Kaona PC" }
        return PairingLink.V3(host = host, port = port, fingerprint = fp, pcName = name)
    }

    /**
     * Parses kaonaspeech://pair?v=2&host=192.0.2.10&port=18766&psk=xxx&pc=MyPC
     * (also supports url=http://... parameter).
     *
     * Hardening:
     * - Secret MUST be provided in `psk` (never reusing current token)
     * - Host MUST be a private or Tailscale address
     */
    private fun parsePairingUriV2(rawInput: String): ParsedPairing? {
        val trimmed = rawInput.trim()
        if (trimmed.isEmpty()) return null
        return try {
            val uri = Uri.parse(trimmed)
            if (uri.scheme?.lowercase(java.util.Locale.ROOT) != "kaonaspeech") return null

            var host = uri.getQueryParameter("host")
                ?: uri.getQueryParameter("ip")
                ?: ""
            var port = uri.getQueryParameter("port")?.toIntOrNull() ?: 18766
            val fullUrl = uri.getQueryParameter("url") ?: uri.getQueryParameter("lan_url") ?: ""
            if (host.isBlank() && fullUrl.isNotBlank()) {
                val parsedUrl = Uri.parse(fullUrl)
                host = parsedUrl.host.orEmpty()
                if (parsedUrl.port > 0) port = parsedUrl.port
            }

            // Secret must be in `psk`. Never fallback to current token!
            val token = uri.getQueryParameter("psk")?.trim().orEmpty()
            if (token.isBlank()) return null

            // Host must be private / Tailscale
            // Uniquement des caractères de nom ou d'IPv4. Sinon `host=evil.com?.local`
            // passait le contrôle de suffixe et envoyait dictées et secret à un autre serveur.
            if (!host.matches(Regex("^[A-Za-z0-9.-]{1,253}$")) || !isPrivateOrTailscaleHost(host)) {
                return null
            }
            if (port !in 1..65535) return null

            val name = uri.getQueryParameter("name")
                ?: uri.getQueryParameter("pc")
                ?: uri.getQueryParameter("hostname")
                ?: "Kaona PC"
            // L'adresse Tailscale du lien n'était pas vérifiée. On ne la garde que
            // si c'est une URL http(s) simple vers un hôte privé ou Tailscale.
            val tailscale = uri.getQueryParameter("tailscale_url")?.trim().orEmpty().let { raw ->
                val t = Uri.parse(raw)
                val tHost = t.host.orEmpty()
                val ok = raw.isNotEmpty() &&
                    (t.scheme == "http" || t.scheme == "https") &&
                    t.userInfo == null && t.query == null && t.fragment == null &&
                    tHost.matches(Regex("^[A-Za-z0-9.-]{1,253}$")) &&
                    isPrivateOrTailscaleHost(tHost)
                if (ok) raw else ""
            }

            ParsedPairing(
                host = host,
                port = port,
                psk = token,
                pcName = name,
                tailscaleUrl = tailscale
            )
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Applique un lien à l'ancien format (HTTP clair, `psk`). Refusé (null) tant qu'un
     * appairage v3 existe, quel que soit le chemin (lien ouvert, lien collé) ; sinon un lien reçu
     * d'ailleurs rétrograderait en silence vers le HTTP clair. Pour revenir à l'ancien format,
     * l'utilisateur oublie d'abord le PC (« Oublier ce PC »).
     */
    fun applyPairing(context: Context, pairing: ParsedPairing): ContinuityConfig? {
        if (isGatewayV3Paired(context)) return null
        val current = getContinuityConfig(context)
        val updated = current.copy(
            host = pairing.host,
            port = pairing.port,
            token = pairing.psk,
            pcName = pairing.pcName,
            tailscaleUrl = pairing.tailscaleUrl
        )
        saveContinuityConfig(context, updated)
        return updated
    }

    /** Ancien format seulement : un lien v3 demande une inscription (code affiché sur le PC). */
    fun parseAndApplyPairingUri(context: Context, rawInput: String): ContinuityConfig? {
        val parsed = parsePairingUri(rawInput) as? PairingLink.V2 ?: return null
        return applyPairing(context, parsed.pairing)
    }

    // --- Appairage v3 de la passerelle ---
    // Identifiant de l'appareil et empreinte dans les préférences ; secret chiffré par une clé du
    // Keystore (KaonaSecretStore.GatewayKeystoreCipher), jamais en clair, jamais dans ContinuityConfig.

    data class GatewayV3(val deviceId: String, val secret: String, val fingerprint: String)

    private const val V3_DEVICE_KEY = "gateway_v3_device_id"
    private const val V3_FP_KEY = "gateway_v3_fingerprint"
    private const val V3_SECRET_SEALED_KEY = "gateway_v3_secret_v1"
    private val DEVICE_ID_RE = Regex("^[0-9a-f]{32}$")

    /** Vrai si un appairage v3 complet est enregistré (sans déchiffrer le secret). */
    fun isGatewayV3Paired(context: Context): Boolean {
        val p = prefs(context)
        return DEVICE_ID_RE.matches(p.getString(V3_DEVICE_KEY, "").orEmpty()) &&
            KaonaGatewayTls.normalizeFingerprint(p.getString(V3_FP_KEY, "")) != null &&
            secureKv(context).get(V3_SECRET_SEALED_KEY).orEmpty().isNotEmpty()
    }

    /** Empreinte du certificat du PC appairé en v3 (affichage), sans déchiffrer le secret. */
    fun storedGatewayV3Fingerprint(context: Context): String? =
        if (isGatewayV3Paired(context)) KaonaGatewayTls.normalizeFingerprint(prefs(context).getString(V3_FP_KEY, "")) else null

    /** Appairage v3 avec son secret déchiffré ; null s'il n'y en a pas (ou si la clé a disparu). */
    fun getGatewayV3(context: Context): GatewayV3? {
        if (!isGatewayV3Paired(context)) return null
        val p = prefs(context)
        val deviceId = p.getString(V3_DEVICE_KEY, "").orEmpty()
        val fp = KaonaGatewayTls.normalizeFingerprint(p.getString(V3_FP_KEY, "")) ?: return null
        val secret = try {
            KaonaSecretStore.GatewayKeystoreCipher.decrypt(secureKv(context).get(V3_SECRET_SEALED_KEY).orEmpty())
        } catch (_: Exception) {
            ""
        }
        if (secret.isEmpty()) {
            // Clé du Keystore perdue (données restaurées ailleurs, Keystore réinitialisé) : réappairer.
            clearGatewayV3(context)
            return null
        }
        return GatewayV3(deviceId, secret, fp)
    }

    /** Enregistre l'appairage v3 ; false si le Keystore refuse (rien n'est alors gardé en clair). */
    fun saveGatewayV3(context: Context, deviceId: String, secret: String, fingerprint: String): Boolean {
        val id = deviceId.trim().lowercase(java.util.Locale.ROOT)
        val fp = KaonaGatewayTls.normalizeFingerprint(fingerprint) ?: return false
        if (!DEVICE_ID_RE.matches(id) || secret.isEmpty()) return false
        val sealed = try {
            val s = KaonaSecretStore.GatewayKeystoreCipher.encrypt(secret)
            // Ne garder qu'une valeur relisible : un Keystore défaillant ne doit pas laisser un demi-appairage.
            if (KaonaSecretStore.GatewayKeystoreCipher.decrypt(s) == secret) s else null
        } catch (_: Exception) {
            null
        } ?: return false
        secureKv(context).put(V3_SECRET_SEALED_KEY, sealed)
        prefs(context).edit()
            .putString(V3_DEVICE_KEY, id)
            .putString(V3_FP_KEY, fp)
            .commit()
        notifyListeners()
        return true
    }

    /**
     * Oublie l'appairage v3 (appareil révoqué sur le PC, ancien format choisi, désappairage).
     * Avec [forgetAddresses], efface aussi les adresses de la passerelle : sans cela, la prochaine
     * dictée partirait en clair et sans signature vers http://<hôte>:<port TLS>.
     */
    fun clearGatewayV3(context: Context, forgetAddresses: Boolean = true) {
        val wasPaired = prefs(context).contains(V3_DEVICE_KEY) || secureKv(context).get(V3_SECRET_SEALED_KEY) != null
        secureKv(context).remove(V3_SECRET_SEALED_KEY)
        val edit = prefs(context).edit()
            .remove(V3_DEVICE_KEY)
            .remove(V3_FP_KEY)
        if (forgetAddresses && wasPaired) {
            edit.putString("continuity_host", "")
                .putInt("continuity_port", 18766)
                .putString("continuity_tailscale_url", "")
                .remove("paired_pc_url")
                .remove("continuity_psk_v2")
        }
        edit.commit()
        if (wasPaired) notifyListeners()
    }

    // --- API Keys & Models ---

    fun getApiKey(context: Context, provider: String): String {
        return prefs(context).getString("api_key_${provider.lowercase()}", "")?.trim().orEmpty()
    }

    fun setApiKey(context: Context, provider: String, value: String) {
        prefs(context).edit().putString("api_key_${provider.lowercase()}", value.trim()).apply()
        notifyListeners()
    }

    fun getGeminiModel(context: Context): String {
        return prefs(context).getString("gemini_model", "gemini-2.5-flash")
            ?.ifBlank { "gemini-2.5-flash" } ?: "gemini-2.5-flash"
    }

    fun setGeminiModel(context: Context, model: String) {
        prefs(context).edit().putString("gemini_model", model.trim().ifBlank { "gemini-2.5-flash" }).apply()
    }

    // --- Kaona ID Session ---

    // The token itself lives in KaonaSecretStore (Android Keystore), not in these prefs.
    private fun plainKv(context: Context) = KaonaSecretStore.prefsKv(context, PREFS_NAME)
    private fun secureKv(context: Context) = KaonaSecretStore.prefsKv(context, KaonaSecretStore.SECURE_PREFS)

    fun getKaonaIdToken(context: Context): String =
        KaonaSecretStore.readToken(plainKv(context), secureKv(context), KaonaSecretStore.KeystoreCipher)

    fun getKaonaIdEmail(context: Context): String =
        prefs(context).getString("kaona_id_email", "")?.trim().orEmpty()

    fun saveKaonaIdSession(context: Context, email: String, token: String) {
        prefs(context).edit()
            .putString("kaona_id_email", email.trim())
            .apply()
        KaonaSecretStore.saveToken(plainKv(context), secureKv(context), KaonaSecretStore.KeystoreCipher, token)
        notifyListeners()
    }

    fun clearKaonaIdSession(context: Context) {
        prefs(context).edit()
            .remove("kaona_id_sync_cursor")
            .apply()
        KaonaSecretStore.clearToken(plainKv(context), secureKv(context))
        notifyListeners()
    }

    fun getSyncCursor(context: Context): String =
        prefs(context).getString("kaona_id_sync_cursor", "") ?: ""

    fun setSyncCursor(context: Context, cursor: String) {
        prefs(context).edit()
            .putString("kaona_id_sync_cursor", cursor)
            .putLong("kaona_id_last_sync_ms", System.currentTimeMillis())
            .apply()
    }

    fun getLastSyncMs(context: Context): Long =
        prefs(context).getLong("kaona_id_last_sync_ms", 0L)

    // --- Custom Dictionary ---

    fun getDictionary(context: Context): LinkedHashMap<String, String> {
        val raw = prefs(context).getString("custom_dict_json", "{}") ?: "{}"
        val map = LinkedHashMap<String, String>()
        try {
            val obj = JSONObject(raw)
            val keys = mutableListOf<String>()
            val iter = obj.keys()
            while (iter.hasNext()) keys.add(iter.next())
            keys.sortBy { it.lowercase() }
            for (k in keys) {
                val v = obj.optString(k, "").trim()
                if (k.isNotBlank() && v.isNotBlank()) {
                    map[k] = v
                }
            }
        } catch (_: Exception) {
        }
        return map
    }

    fun putDictionaryEntry(context: Context, orig: String, corr: String) {
        val o = orig.trim()
        val c = corr.trim()
        if (o.isEmpty() || c.isEmpty()) return
        val map = getDictionary(context)
        map[o] = c
        saveDictionaryMap(context, map)
    }

    fun removeDictionaryEntry(context: Context, orig: String) {
        val map = getDictionary(context)
        map.remove(orig)
        saveDictionaryMap(context, map)
    }

    fun saveDictionaryMap(context: Context, map: Map<String, String>) {
        val obj = JSONObject()
        for ((k, v) in map) {
            if (k.isNotBlank() && v.isNotBlank()) obj.put(k.trim(), v.trim())
        }
        prefs(context).edit().putString("custom_dict_json", obj.toString()).apply()
        notifyListeners()
    }

    // --- Voice Snippets ---

    fun getSnippets(context: Context): List<SnippetItem> {
        val raw = prefs(context).getString("snippets_json", "[]") ?: "[]"
        val out = mutableListOf<SnippetItem>()
        try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val trig = o.optString("trigger", "").trim()
                val exp = o.optString("expansion", "").trim()
                if (trig.isNotEmpty() && exp.isNotEmpty()) {
                    out.add(
                        SnippetItem(
                            id = o.optString("id", UUID.randomUUID().toString()),
                            trigger = trig,
                            expansion = exp,
                            updatedAt = o.optLong("updated_at", System.currentTimeMillis())
                        )
                    )
                }
            }
        } catch (_: Exception) {
        }
        return out
    }

    fun addOrUpdateSnippet(context: Context, trigger: String, expansion: String) {
        val t = trigger.trim()
        val e = expansion.trim()
        if (t.isEmpty() || e.isEmpty()) return
        val list = getSnippets(context).toMutableList()
        val existingIdx = list.indexOfFirst { it.trigger.equals(t, ignoreCase = true) }
        val item = SnippetItem(
            id = if (existingIdx >= 0) list[existingIdx].id else UUID.randomUUID().toString(),
            trigger = t,
            expansion = e,
            updatedAt = System.currentTimeMillis()
        )
        if (existingIdx >= 0) list[existingIdx] = item else list.add(0, item)
        saveSnippets(context, list)
    }

    fun removeSnippet(context: Context, id: String) {
        saveSnippets(context, getSnippets(context).filterNot { it.id == id })
    }

    fun saveSnippets(context: Context, items: List<SnippetItem>) {
        val arr = JSONArray()
        for (it in items) {
            arr.put(
                JSONObject()
                    .put("id", it.id)
                    .put("trigger", it.trigger)
                    .put("expansion", it.expansion)
                    .put("updated_at", it.updatedAt)
            )
        }
        prefs(context).edit().putString("snippets_json", arr.toString()).apply()
        notifyListeners()
    }

    // --- Voice Notes ---

    fun getNotes(context: Context): List<VoiceNoteItem> {
        val raw = prefs(context).getString("voice_notes_json", "[]") ?: "[]"
        val out = mutableListOf<VoiceNoteItem>()
        try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val txt = o.optString("text", "").trim()
                if (txt.isNotEmpty()) {
                    out.add(
                        VoiceNoteItem(
                            id = o.optString("id", UUID.randomUUID().toString()),
                            text = txt,
                            source = o.optString("source", "android"),
                            createdAt = o.optLong("created_at", System.currentTimeMillis())
                        )
                    )
                }
            }
        } catch (_: Exception) {
        }
        return out
    }

    fun addNote(context: Context, text: String, source: String = "android"): VoiceNoteItem? {
        val clean = text.trim()
        if (clean.isEmpty()) return null
        val item = VoiceNoteItem(
            id = UUID.randomUUID().toString(),
            text = clean,
            source = source,
            createdAt = System.currentTimeMillis()
        )
        val list = getNotes(context).toMutableList()
        list.add(0, item)
        saveNotes(context, list.take(200))
        return item
    }

    fun removeNote(context: Context, id: String) {
        saveNotes(context, getNotes(context).filterNot { it.id == id })
    }

    fun saveNotes(context: Context, notes: List<VoiceNoteItem>) {
        val arr = JSONArray()
        for (n in notes) {
            arr.put(
                JSONObject()
                    .put("id", n.id)
                    .put("text", n.text)
                    .put("source", n.source)
                    .put("created_at", n.createdAt)
            )
        }
        prefs(context).edit().putString("voice_notes_json", arr.toString()).apply()
        notifyListeners()
    }

    // --- Dictation History ---

    fun getHistory(context: Context): List<DictationHistoryItem> {
        val raw = prefs(context).getString("dictation_history_json", "[]") ?: "[]"
        val out = mutableListOf<DictationHistoryItem>()
        try {
            val arr = JSONArray(raw)
            for (i in 0 until arr.length()) {
                val o = arr.optJSONObject(i) ?: continue
                val txt = o.optString("text", "").trim()
                if (txt.isNotEmpty()) {
                    out.add(
                        DictationHistoryItem(
                            id = o.optString("id", UUID.randomUUID().toString()),
                            text = txt,
                            targetApp = o.optString("target_app", "Android"),
                            routeUsed = o.optString("route_used", "local"),
                            latencyMs = o.optInt("latency_ms", 0),
                            createdAt = o.optLong("created_at", System.currentTimeMillis())
                        )
                    )
                }
            }
        } catch (_: Exception) {
        }
        return out
    }

    fun addHistory(
        context: Context,
        text: String,
        targetApp: String,
        routeUsed: String,
        latencyMs: Int
    ) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        val list = getHistory(context).toMutableList()
        list.add(
            0,
            DictationHistoryItem(
                id = UUID.randomUUID().toString(),
                text = clean,
                targetApp = targetApp.ifBlank { "Android" },
                routeUsed = routeUsed,
                latencyMs = latencyMs,
                createdAt = System.currentTimeMillis()
            )
        )
        saveHistory(context, list.take(150))
    }

    fun clearHistory(context: Context) {
        saveHistory(context, emptyList())
    }

    fun saveHistory(context: Context, items: List<DictationHistoryItem>) {
        val arr = JSONArray()
        for (h in items) {
            arr.put(
                JSONObject()
                    .put("id", h.id)
                    .put("text", h.text)
                    .put("target_app", h.targetApp)
                    .put("route_used", h.routeUsed)
                    .put("latency_ms", h.latencyMs)
                    .put("created_at", h.createdAt)
            )
        }
        prefs(context).edit().putString("dictation_history_json", arr.toString()).apply()
        notifyListeners()
    }

    // --- JSON Vault Backup Export / Import (.kaona-backup) ---

    fun exportVaultJson(context: Context): String {
        val app = getAppearance(context)
        val cont = getContinuityConfig(context)
        val dictObj = JSONObject()
        for ((k, v) in getDictionary(context)) dictObj.put(k, v)

        val snippetsArr = JSONArray()
        for (s in getSnippets(context)) {
            snippetsArr.put(
                JSONObject()
                    .put("id", s.id)
                    .put("trigger", s.trigger)
                    .put("expansion", s.expansion)
                    .put("updated_at", s.updatedAt)
            )
        }

        val notesArr = JSONArray()
        for (n in getNotes(context)) {
            notesArr.put(
                JSONObject()
                    .put("id", n.id)
                    .put("text", n.text)
                    .put("source", n.source)
                    .put("created_at", n.createdAt)
            )
        }

        val historyArr = JSONArray()
        for (h in getHistory(context)) {
            historyArr.put(
                JSONObject()
                    .put("id", h.id)
                    .put("text", h.text)
                    .put("target_app", h.targetApp)
                    .put("route_used", h.routeUsed)
                    .put("latency_ms", h.latencyMs)
                    .put("created_at", h.createdAt)
            )
        }

        val root = JSONObject()
            .put("schema", "kaona-speech-vault-v2")
            .put("version", "2.4.0")
            .put("platform", "android")
            .put("exported_at", System.currentTimeMillis())
            .put("locale", KaonaI18n.getRawLocalePref(context))
            .put("routing_mode", getRoutingMode(context))
            .put("strict_local_only", isStrictLocalOnly(context))
            .put(
                "appearance",
                JSONObject()
                    .put("surface_mode", app.surfaceMode)
                    .put("opacity", app.opacity.toDouble())
                    .put("accent_primary", app.accentPrimary)
                    .put("accent_secondary", app.accentSecondary)
                    .put("glow_enabled", app.glowEnabled)
                    .put("show_target_app", app.showTargetApp)
            )
            .put(
                "continuity",
                JSONObject()
                    .put("host", cont.host)
                    .put("port", cont.port)
                    .put("pc_name", cont.pcName)
                    .put("continuity_action", cont.continuityAction)
            )
            .put("dictionary", dictObj)
            .put("snippets", snippetsArr)
            .put("notes", notesArr)
            .put("history", historyArr)

        return root.toString(2)
    }

    fun importVaultJson(context: Context, jsonStr: String, merge: Boolean = true): Boolean {
        return try {
            val root = JSONObject(jsonStr)
            root.optString("locale", "").takeIf { it.isNotBlank() }?.let {
                KaonaI18n.setLocalePref(context, it)
            }
            root.optString("routing_mode", "").takeIf { it.isNotBlank() }?.let {
                setRoutingMode(context, it)
            }
            if (root.has("strict_local_only")) {
                setStrictLocalOnly(context, root.optBoolean("strict_local_only", false))
            }
            root.optJSONObject("appearance")?.let { a ->
                val cur = getAppearance(context)
                saveAppearance(
                    context,
                    BubbleAppearance(
                        surfaceMode = a.optString("surface_mode", cur.surfaceMode),
                        opacity = a.optDouble("opacity", cur.opacity.toDouble()).toFloat().coerceIn(0.20f, 1.0f),
                        accentPrimary = a.optString("accent_primary", cur.accentPrimary),
                        accentSecondary = a.optString("accent_secondary", cur.accentSecondary),
                        glowEnabled = a.optBoolean("glow_enabled", cur.glowEnabled),
                        showTargetApp = a.optBoolean("show_target_app", cur.showTargetApp)
                    )
                )
            }

            // Dictionary
            val dictMap = if (merge) getDictionary(context) else LinkedHashMap()
            root.optJSONObject("dictionary")?.let { d ->
                val iter = d.keys()
                while (iter.hasNext()) {
                    val k = iter.next()
                    val v = d.optString(k, "").trim()
                    if (k.isNotBlank() && v.isNotBlank()) dictMap[k] = v
                }
                saveDictionaryMap(context, dictMap)
            }

            // Snippets
            root.optJSONArray("snippets")?.let { arr ->
                val merged = if (merge) getSnippets(context).toMutableList() else mutableListOf()
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val trig = o.optString("trigger", "").trim()
                    val exp = o.optString("expansion", "").trim()
                    if (trig.isNotEmpty() && exp.isNotEmpty()) {
                        val idx = merged.indexOfFirst { it.trigger.equals(trig, ignoreCase = true) }
                        val item = SnippetItem(
                            id = o.optString("id", UUID.randomUUID().toString()),
                            trigger = trig,
                            expansion = exp,
                            updatedAt = o.optLong("updated_at", System.currentTimeMillis())
                        )
                        if (idx >= 0) merged[idx] = item else merged.add(item)
                    }
                }
                saveSnippets(context, merged)
            }

            // Notes
            root.optJSONArray("notes")?.let { arr ->
                val existingIds = if (merge) getNotes(context).map { it.id }.toHashSet() else hashSetOf()
                val merged = if (merge) getNotes(context).toMutableList() else mutableListOf()
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString("id", UUID.randomUUID().toString())
                    val txt = o.optString("text", "").trim()
                    if (txt.isNotEmpty() && !existingIds.contains(id)) {
                        merged.add(
                            VoiceNoteItem(
                                id = id,
                                text = txt,
                                source = o.optString("source", "backup"),
                                createdAt = o.optLong("created_at", System.currentTimeMillis())
                            )
                        )
                        existingIds.add(id)
                    }
                }
                merged.sortByDescending { it.createdAt }
                saveNotes(context, merged.take(200))
            }

            // History
            root.optJSONArray("history")?.let { arr ->
                val existingIds = if (merge) getHistory(context).map { it.id }.toHashSet() else hashSetOf()
                val merged = if (merge) getHistory(context).toMutableList() else mutableListOf()
                for (i in 0 until arr.length()) {
                    val o = arr.optJSONObject(i) ?: continue
                    val id = o.optString("id", UUID.randomUUID().toString())
                    val txt = o.optString("text", "").trim()
                    if (txt.isNotEmpty() && !existingIds.contains(id)) {
                        merged.add(
                            DictationHistoryItem(
                                id = id,
                                text = txt,
                                targetApp = o.optString("target_app", "Android"),
                                routeUsed = o.optString("route_used", "backup"),
                                latencyMs = o.optInt("latency_ms", 0),
                                createdAt = o.optLong("created_at", System.currentTimeMillis())
                            )
                        )
                        existingIds.add(id)
                    }
                }
                merged.sortByDescending { it.createdAt }
                saveHistory(context, merged.take(150))
            }

            notifyListeners()
            true
        } catch (_: Exception) {
            false
        }
    }
}
