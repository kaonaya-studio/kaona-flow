package fr.lucasmoreau.kaonaspeech

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLDecoder
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Kaona Clipboard on Android, v1 (relay only).
 *
 * Pairing: the desktop's Kaona Clipboard shows a QR code for the relay,
 * `<relay>/clip#key=<syncKey>` (relay: [KaonaServices.relayBase]). The phone's camera reads it; the link is then
 * shared to Kaona Flow (or pasted in Continuity & ID). The sync key is kept encrypted with an
 * AES-GCM key of the Android Keystore, never in clear in the preferences.
 *
 * Sending: what is shared to Kaona Flow goes to the relay `POST /api/kaona-clipboard/share` with
 * the `X-Kaona-Sync-Key` header, the same call as the desktop. The desktop imports it from the
 * relay (it polls every 9 s while its hub is on). Direct LAN sending from the phone is not done.
 *
 * Receiving: Continuity & ID lists the vault with `GET /api/kaona-clipboard/items` (same key, same
 * call as the desktop's import) and offers a Copy button per clip: the text, or the link of a file.
 * Nothing is fetched in 100% Local mode, nothing is written to disk.
 */
object KaonaClipboard {

    /** The relay's endpoints, or "" when the build has no relay (then nothing is sent or fetched). */
    val SHARE_ENDPOINT: String get() = KaonaServices.relayBase.let { if (it.isEmpty()) "" else "$it/api/kaona-clipboard/share" }
    val ITEMS_ENDPOINT: String get() = KaonaServices.relayBase.let { if (it.isEmpty()) "" else "$it/api/kaona-clipboard/items" }
    const val NOT_CONFIGURED = "service not configured"
    /** Largest file sent: the relay refuses (413) a file over its MAX_UPLOAD_MB, 20 MB by default,
     *  counted once decoded, as the desktop's RELAY_MAX_FILE_BYTES. A bigger one is refused here. */
    const val MAX_ITEM_BYTES = 20L * 1024 * 1024
    const val MAX_ITEMS = 10

    private const val PREFS = "kaona_clipboard"
    private const val PREF_KEY_ENC = "sync_key_enc"
    private const val KEYSTORE_ALIAS = "kaona_clipboard_sync_v1"

    /**
     * A whole link on the relay's host on its own (start or whitespace before, end or whitespace
     * after): one nested inside another URL (`…?u=https://<relay>/clip#key=`) must not pair the
     * phone. Null when the build has no relay: nothing pairs.
     */
    private fun pairingRe(): Regex? {
        val host = KaonaServices.relayHost.ifEmpty { return null }
        return Regex("""(?:^|\s)https://""" + Regex.escape(host) + """/clip/?(?:\?[^#\s]*)?#key=([A-Za-z0-9%_.~-]+)(?=\s|$)""")
    }
    private val KEY_RE = Regex("^[A-Za-z0-9_-]{12,128}$")

    // ---------------------------------------------------------------- pure helpers (unit tested)

    /** The sync key carried by a pairing link inside [text], or null. Only the relay's host. */
    fun parsePairingKey(text: String?): String? {
        val m = (pairingRe() ?: return null).find(text ?: return null) ?: return null
        val key = try {
            URLDecoder.decode(m.groupValues[1], "UTF-8").trim()
        } catch (_: Exception) {
            return null
        }
        return if (KEY_RE.matches(key)) key else null
    }

    fun kindForMime(mime: String?): String {
        val m = (mime ?: "").lowercase()
        return when {
            m.startsWith("image/") -> "image"
            m.startsWith("video/") -> "video"
            else -> "file"
        }
    }

    /** 128-bit slug, as the relay wants (it replaces anything shorter than 16 characters). */
    fun newSlug(random: SecureRandom = SecureRandom()): String {
        val b = ByteArray(16)
        random.nextBytes(b)
        return b.joinToString("") { "%02x".format(it) }
    }

    fun jsonString(s: String): String {
        val sb = StringBuilder(s.length + 2)
        sb.append('"')
        for (c in s) {
            when (c) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (c < ' ' || c == ' ' || c == ' ') {
                    sb.append("\\u%04x".format(c.code))
                } else {
                    sb.append(c)
                }
            }
        }
        sb.append('"')
        return sb.toString()
    }

    /** One item to send: text, or bytes of a shared file. */
    data class Item(
        val text: String? = null,
        val bytes: ByteArray? = null,
        val fileName: String? = null,
        val mimeType: String? = null,
    )

    /** JSON body of `POST /api/kaona-clipboard/share` for [item]. */
    fun buildPayload(item: Item, slug: String, nowMs: Long, base64: (ByteArray) -> String): String {
        val id = "kc_${java.lang.Long.toString(nowMs, 36)}_$slug"
        val fields = linkedMapOf<String, String>()
        fields["id"] = jsonString(id)
        fields["slug"] = jsonString(slug)
        if (item.bytes == null) {
            val text = (item.text ?: "").take(16000)
            fields["kind"] = jsonString("text")
            fields["title"] = jsonString(text.trim().lineSequence().firstOrNull().orEmpty().take(64).ifBlank { "Note Android" })
            fields["text"] = jsonString(text)
            fields["mimeType"] = jsonString("text/plain; charset=utf-8")
        } else {
            val name = sanitizeFileName(item.fileName, slug)
            fields["kind"] = jsonString(kindForMime(item.mimeType))
            fields["title"] = jsonString(name)
            fields["fileName"] = jsonString(name)
            fields["mimeType"] = jsonString(item.mimeType?.takeIf { it.isNotBlank() } ?: "application/octet-stream")
            fields["dataBase64"] = jsonString(base64(item.bytes))
        }
        fields["expiresIn"] = jsonString("7d")
        // A fixed label: the phone's model or owner name never leaves the phone.
        fields["deviceName"] = jsonString("Android")
        return fields.entries.joinToString(",", "{", "}") { "${jsonString(it.key)}:${it.value}" }
    }

    fun sanitizeFileName(raw: String?, slug: String): String {
        val base = (raw ?: "").substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("[\\u0000-\\u001f<>:\"|?*]"), "_").trim().take(120)
        return base.ifBlank { "android-$slug" }
    }

    // ---------------------------------------------------------------- key storage (Keystore)

    private fun keystoreKey(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(KEYSTORE_ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(
                KEYSTORE_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    fun saveSyncKey(context: Context, syncKey: String): Boolean {
        if (!KEY_RE.matches(syncKey)) return false
        return try {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, keystoreKey())
            val enc = cipher.doFinal(syncKey.toByteArray(Charsets.UTF_8))
            val blob = cipher.iv + enc
            prefs(context).edit()
                .putString(PREF_KEY_ENC, Base64.encodeToString(blob, Base64.NO_WRAP))
                .apply()
            true
        } catch (_: Exception) {
            false
        }
    }

    fun loadSyncKey(context: Context): String? {
        val stored = prefs(context).getString(PREF_KEY_ENC, null) ?: return null
        return try {
            val blob = Base64.decode(stored, Base64.NO_WRAP)
            if (blob.size <= 12) return null
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, keystoreKey(), GCMParameterSpec(128, blob, 0, 12))
            String(cipher.doFinal(blob, 12, blob.size - 12), Charsets.UTF_8).takeIf { KEY_RE.matches(it) }
        } catch (_: Exception) {
            null
        }
    }

    fun isPaired(context: Context): Boolean = loadSyncKey(context) != null

    fun clearSyncKey(context: Context) {
        prefs(context).edit().remove(PREF_KEY_ENC).apply()
        try {
            KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(KEYSTORE_ALIAS)
        } catch (_: Exception) {
        }
    }

    private fun prefs(context: Context) =
        context.applicationContext.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // ---------------------------------------------------------------- network (background thread)

    /** Sends [item]; returns null on success, otherwise a short error. Never call on the UI thread. */
    fun upload(syncKey: String, item: Item): String? {
        val endpoint = SHARE_ENDPOINT.ifEmpty { return NOT_CONFIGURED }
        val body = buildPayload(item, newSlug(), System.currentTimeMillis()) {
            Base64.encodeToString(it, Base64.NO_WRAP)
        }.toByteArray(Charsets.UTF_8)
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 10000
                readTimeout = 30000
                doOutput = true
                instanceFollowRedirects = false
                setFixedLengthStreamingMode(body.size)
                setRequestProperty("Content-Type", "application/json")
                setRequestProperty("X-Kaona-Sync-Key", syncKey)
            }
            conn.outputStream.use { it.write(body) }
            val code = conn.responseCode
            if (code in 200..299) null else "HTTP $code"
        } catch (e: Exception) {
            e.javaClass.simpleName
        } finally {
            conn?.disconnect()
        }
    }

    // ---------------------------------------------------------------- receiving (computer -> phone)

    /**
     * One element of the relay's vault, as `GET /api/kaona-clipboard/items` lists it (the desktop's
     * `syncCloudItems` reads the same fields). [text] is the relay's `textPreview` for a text clip;
     * [shareUrl] is kept only on the official hosts.
     */
    data class RemoteClip(
        val slug: String,
        val kind: String,
        val title: String,
        val text: String?,
        val fileName: String?,
        val deviceName: String,
        val shareUrl: String?,
    ) {
        /** What the Copy button puts in the clipboard: the text, or the link of a file. */
        val copyValue: String? get() = if (kind == "text") text?.takeIf { it.isNotEmpty() } else shareUrl
    }

    const val MAX_LISTED_CLIPS = 20
    private const val MAX_LIST_BYTES = 2 * 1024 * 1024
    /** A link on the relay's host, or null when the build has no relay (no link is kept). */
    private fun officialLinkRe(): Regex? {
        val host = KaonaServices.relayHost.ifEmpty { return null }
        return Regex("""^https://""" + Regex.escape(host) + """/[^\s]*$""")
    }
    private val SLUG_RE = Regex("^[A-Za-z0-9_-]{1,80}$")

    /** Removes control characters except line breaks and tabs, then cuts at [max] characters. */
    fun cleanText(raw: String?, max: Int): String? {
        if (raw == null) return null
        val sb = StringBuilder(minOf(raw.length, max))
        for (c in raw) {
            if (sb.length >= max) break
            if (c == '\n' || c == '\t' || c >= ' ') sb.append(c)
        }
        return sb.toString()
    }

    /**
     * The vault listed by the relay, newest first as it sends it, at most [limit] clips. Accepts
     * `{"items":[...]}` or a bare array; anything malformed is skipped, never thrown.
     */
    fun parseItems(json: String, limit: Int = MAX_LISTED_CLIPS): List<RemoteClip> {
        val arr = try {
            val trimmed = json.trim()
            if (trimmed.startsWith("[")) org.json.JSONArray(trimmed)
            else org.json.JSONObject(trimmed).optJSONArray("items") ?: return emptyList()
        } catch (_: Exception) {
            return emptyList()
        }
        val out = ArrayList<RemoteClip>()
        for (i in 0 until arr.length()) {
            if (out.size >= limit) break
            val o = arr.optJSONObject(i) ?: continue
            val slug = o.optString("slug", "")
            if (!SLUG_RE.matches(slug)) continue
            val kind = o.optString("kind", "").let { if (it in setOf("text", "image", "video", "file")) it else "file" }
            fun str(name: String): String? = if (o.has(name) && !o.isNull(name)) o.optString(name, "") else null
            val text = if (kind == "text") cleanText(str("textPreview") ?: str("text"), 16000) else null
            val fileName = cleanText(str("fileName"), 160)?.ifBlank { null }
            val title = cleanText(str("title"), 160)?.trim()?.ifBlank { null }
                ?: fileName
                ?: text?.trim()?.lineSequence()?.firstOrNull()?.take(64)
                ?: kind
            val share = str("shareUrl")?.trim()?.takeIf { link -> officialLinkRe()?.matches(link) == true }
            val clip = RemoteClip(
                slug = slug,
                kind = kind,
                title = title,
                text = text,
                fileName = fileName,
                deviceName = cleanText(str("deviceName"), 64)?.trim()?.ifBlank { null } ?: "Kaona",
                shareUrl = share,
            )
            if (clip.copyValue != null) out.add(clip)
        }
        return out
    }

    /** Result of [fetchItems]: the clips, or a short error. */
    data class Fetch(val clips: List<RemoteClip>, val error: String?)

    /**
     * Lists the vault, the desktop's call (`X-Kaona-Sync-Key`, no redirect followed, body capped).
     * Never call on the UI thread, nor in 100% Local mode (the caller checks it).
     */
    fun fetchItems(syncKey: String): Fetch {
        val endpoint = ITEMS_ENDPOINT.ifEmpty { return Fetch(emptyList(), NOT_CONFIGURED) }
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                requestMethod = "GET"
                connectTimeout = 10000
                readTimeout = 15000
                instanceFollowRedirects = false
                useCaches = false
                setRequestProperty("Accept", "application/json")
                setRequestProperty("X-Kaona-Sync-Key", syncKey)
            }
            val code = conn.responseCode
            if (code !in 200..299) return Fetch(emptyList(), "HTTP $code")
            val bytes = conn.inputStream.use { input ->
                val buf = java.io.ByteArrayOutputStream()
                val chunk = ByteArray(16 * 1024)
                while (true) {
                    val n = input.read(chunk)
                    if (n < 0) break
                    if (buf.size() + n > MAX_LIST_BYTES) return Fetch(emptyList(), "too large")
                    buf.write(chunk, 0, n)
                }
                buf.toByteArray()
            }
            Fetch(parseItems(String(bytes, Charsets.UTF_8)), null)
        } catch (e: Exception) {
            Fetch(emptyList(), e.javaClass.simpleName)
        } finally {
            conn?.disconnect()
        }
    }

    // ---------------------------------------------------------------- 15 languages

    fun t(context: Context, key: String): String {
        val lang = KaonaI18n.resolveLocale(context)
        return STRINGS[lang]?.get(key) ?: STRINGS.getValue("en")[key] ?: key
    }

    private val STRINGS: Map<String, Map<String, String>> = mapOf(
        "en" to mapOf(
            "title" to "Kaona Clipboard",
            "desc" to "Send what you share from this phone to your computers. On the computer, open Kaona Clipboard, turn on the hub and scan the relay QR code with your camera, then share the link to Kaona Flow (or paste it here).",
            "paired" to "✓ Paired with your computers",
            "not_paired" to "Not paired",
            "paste_hint" to "Pairing link (…/clip#key=…)",
            "pair_btn" to "Pair",
            "unpair_btn" to "Unpair",
            "pair_ok" to "Kaona Clipboard paired",
            "pair_invalid" to "This is not a Kaona Clipboard pairing link",
            "pair_confirm" to "Pair this phone with the computer that showed this link? What you share to Kaona Flow will then go to its Kaona Clipboard.",
            "send_confirm" to "Send %d item(s) to your computers through the Kaona relay? They expire after 7 days.",
            "send_btn" to "Send",
            "cancel" to "Cancel",
            "sending" to "Sending…",
            "sent" to "Sent to Kaona Clipboard (%d)",
            "failed" to "Sending failed: %s",
            "need_pair" to "Pair Kaona Clipboard first: Kaona Flow › Continuity & ID.",
            "strict" to "100% Local mode is on: Kaona Clipboard sends nothing.",
            "too_big" to "Too large (max 20 MB): %s",
            "nothing" to "Nothing to send.",
            "recv_title" to "From your computers",
            "recv_empty" to "Nothing received yet. What you send to the relay from Kaona Clipboard on a computer shows up here for 7 days.",
            "recv_loading" to "Loading…",
            "recv_refresh" to "Refresh",
            "recv_failed" to "Could not load the clips: %s",
            "recv_strict" to "100% Local mode is on: Kaona Clipboard loads nothing.",
            "copy_btn" to "Copy",
            "copy_link_btn" to "Copy link",
            "copied" to "Copied"
        ),
        "fr" to mapOf(
            "title" to "Kaona Clipboard",
            "desc" to "Envoie vers tes ordinateurs ce que tu partages depuis ce téléphone. Sur l'ordinateur, ouvre Kaona Clipboard, allume le hub et scanne le QR code du relais avec l'appareil photo, puis partage le lien vers Kaona Flow (ou colle-le ici).",
            "paired" to "✓ Appairé avec tes ordinateurs",
            "not_paired" to "Non appairé",
            "paste_hint" to "Lien d'appairage (…/clip#key=…)",
            "pair_btn" to "Appairer",
            "unpair_btn" to "Désappairer",
            "pair_ok" to "Kaona Clipboard appairé",
            "pair_invalid" to "Ce n'est pas un lien d'appairage Kaona Clipboard",
            "pair_confirm" to "Appairer ce téléphone avec l'ordinateur qui a affiché ce lien ? Ce que tu partages vers Kaona Flow ira ensuite dans son Kaona Clipboard.",
            "send_confirm" to "Envoyer %d élément(s) à tes ordinateurs par le relais Kaona ? Ils expirent au bout de 7 jours.",
            "send_btn" to "Envoyer",
            "cancel" to "Annuler",
            "sending" to "Envoi…",
            "sent" to "Envoyé dans Kaona Clipboard (%d)",
            "failed" to "Échec de l'envoi : %s",
            "need_pair" to "Appaire d'abord Kaona Clipboard : Kaona Flow › Continuité & ID.",
            "strict" to "Mode 100 % local actif : Kaona Clipboard n'envoie rien.",
            "too_big" to "Trop lourd (20 Mo max) : %s",
            "nothing" to "Rien à envoyer.",
            "recv_title" to "Depuis tes ordinateurs",
            "recv_empty" to "Rien reçu pour l'instant. Ce que tu envoies au relais depuis Kaona Clipboard sur un ordinateur apparaît ici pendant 7 jours.",
            "recv_loading" to "Chargement…",
            "recv_refresh" to "Actualiser",
            "recv_failed" to "Impossible de charger les éléments : %s",
            "recv_strict" to "Mode 100 % local actif : Kaona Clipboard ne charge rien.",
            "copy_btn" to "Copier",
            "copy_link_btn" to "Copier le lien",
            "copied" to "Copié"
        ),
        "es" to mapOf(
            "desc" to "Envía a tus ordenadores lo que compartes desde este teléfono. En el ordenador, abre Kaona Clipboard, activa el hub y escanea el código QR del relé con la cámara; luego comparte el enlace con Kaona Flow (o pégalo aquí).",
            "paired" to "✓ Vinculado con tus ordenadores", "not_paired" to "Sin vincular",
            "paste_hint" to "Enlace de vinculación (…/clip#key=…)",
            "pair_btn" to "Vincular", "unpair_btn" to "Desvincular", "pair_ok" to "Kaona Clipboard vinculado",
            "pair_invalid" to "No es un enlace de vinculación de Kaona Clipboard",
            "pair_confirm" to "¿Vincular este teléfono con el ordenador que mostró este enlace? Lo que compartas con Kaona Flow irá a su Kaona Clipboard.",
            "send_confirm" to "¿Enviar %d elemento(s) a tus ordenadores mediante el relé de Kaona? Caducan a los 7 días.",
            "send_btn" to "Enviar", "cancel" to "Cancelar", "sending" to "Enviando…",
            "sent" to "Enviado a Kaona Clipboard (%d)", "failed" to "Error al enviar: %s",
            "need_pair" to "Vincula primero Kaona Clipboard: Kaona Flow › Continuidad e ID.",
            "strict" to "Modo 100 % local activo: Kaona Clipboard no envía nada.",
            "too_big" to "Demasiado grande (máx. 20 MB): %s", "nothing" to "Nada que enviar.",
            "recv_title" to "Desde tus ordenadores",
            "recv_empty" to "Aún no has recibido nada. Lo que envíes al relé desde Kaona Clipboard en un ordenador aparece aquí durante 7 días.",
            "recv_loading" to "Cargando…",
            "recv_refresh" to "Actualizar",
            "recv_failed" to "No se pudieron cargar los elementos: %s",
            "recv_strict" to "Modo 100 % local activo: Kaona Clipboard no carga nada.",
            "copy_btn" to "Copiar",
            "copy_link_btn" to "Copiar enlace",
            "copied" to "Copiado"
        ),
        "de" to mapOf(
            "desc" to "Sende, was du von diesem Telefon teilst, an deine Computer. Öffne am Computer Kaona Clipboard, schalte den Hub ein und scanne den Relay-QR-Code mit der Kamera; teile den Link dann mit Kaona Flow (oder füge ihn hier ein).",
            "paired" to "✓ Mit deinen Computern gekoppelt", "not_paired" to "Nicht gekoppelt",
            "paste_hint" to "Kopplungslink (…/clip#key=…)",
            "pair_btn" to "Koppeln", "unpair_btn" to "Entkoppeln", "pair_ok" to "Kaona Clipboard gekoppelt",
            "pair_invalid" to "Das ist kein Kaona-Clipboard-Kopplungslink",
            "pair_confirm" to "Dieses Telefon mit dem Computer koppeln, der diesen Link angezeigt hat? Was du mit Kaona Flow teilst, landet dann in seinem Kaona Clipboard.",
            "send_confirm" to "%d Element(e) über das Kaona-Relay an deine Computer senden? Sie laufen nach 7 Tagen ab.",
            "send_btn" to "Senden", "cancel" to "Abbrechen", "sending" to "Wird gesendet…",
            "sent" to "An Kaona Clipboard gesendet (%d)", "failed" to "Senden fehlgeschlagen: %s",
            "need_pair" to "Kopple zuerst Kaona Clipboard: Kaona Flow › Kontinuität & ID.",
            "strict" to "100 %-Lokal-Modus aktiv: Kaona Clipboard sendet nichts.",
            "too_big" to "Zu groß (max. 20 MB): %s", "nothing" to "Nichts zu senden.",
            "recv_title" to "Von deinen Computern",
            "recv_empty" to "Noch nichts empfangen. Was du von Kaona Clipboard auf einem Computer an das Relay sendest, erscheint hier 7 Tage lang.",
            "recv_loading" to "Wird geladen…",
            "recv_refresh" to "Aktualisieren",
            "recv_failed" to "Elemente konnten nicht geladen werden: %s",
            "recv_strict" to "100 %-Lokal-Modus aktiv: Kaona Clipboard lädt nichts.",
            "copy_btn" to "Kopieren",
            "copy_link_btn" to "Link kopieren",
            "copied" to "Kopiert"
        ),
        "it" to mapOf(
            "desc" to "Invia ai tuoi computer ciò che condividi da questo telefono. Sul computer apri Kaona Clipboard, attiva l'hub e scansiona il codice QR del relay con la fotocamera, poi condividi il link con Kaona Flow (o incollalo qui).",
            "paired" to "✓ Associato ai tuoi computer", "not_paired" to "Non associato",
            "paste_hint" to "Link di associazione (…/clip#key=…)",
            "pair_btn" to "Associa", "unpair_btn" to "Dissocia", "pair_ok" to "Kaona Clipboard associato",
            "pair_invalid" to "Non è un link di associazione di Kaona Clipboard",
            "pair_confirm" to "Associare questo telefono al computer che ha mostrato questo link? Ciò che condividi con Kaona Flow andrà nel suo Kaona Clipboard.",
            "send_confirm" to "Inviare %d elemento/i ai tuoi computer tramite il relay Kaona? Scadono dopo 7 giorni.",
            "send_btn" to "Invia", "cancel" to "Annulla", "sending" to "Invio…",
            "sent" to "Inviato a Kaona Clipboard (%d)", "failed" to "Invio non riuscito: %s",
            "need_pair" to "Associa prima Kaona Clipboard: Kaona Flow › Continuità e ID.",
            "strict" to "Modalità 100% locale attiva: Kaona Clipboard non invia nulla.",
            "too_big" to "Troppo grande (max 20 MB): %s", "nothing" to "Niente da inviare.",
            "recv_title" to "Dai tuoi computer",
            "recv_empty" to "Non hai ancora ricevuto nulla. Ciò che invii al relay da Kaona Clipboard su un computer appare qui per 7 giorni.",
            "recv_loading" to "Caricamento…",
            "recv_refresh" to "Aggiorna",
            "recv_failed" to "Impossibile caricare gli elementi: %s",
            "recv_strict" to "Modalità 100% locale attiva: Kaona Clipboard non carica nulla.",
            "copy_btn" to "Copia",
            "copy_link_btn" to "Copia link",
            "copied" to "Copiato"
        ),
        "pt" to mapOf(
            "desc" to "Envia para os teus computadores o que partilhas a partir deste telemóvel. No computador, abre o Kaona Clipboard, liga o hub e lê o código QR do relé com a câmara; depois partilha a ligação com o Kaona Flow (ou cola-a aqui).",
            "paired" to "✓ Emparelhado com os teus computadores", "not_paired" to "Não emparelhado",
            "paste_hint" to "Ligação de emparelhamento (…/clip#key=…)",
            "pair_btn" to "Emparelhar", "unpair_btn" to "Desemparelhar", "pair_ok" to "Kaona Clipboard emparelhado",
            "pair_invalid" to "Não é uma ligação de emparelhamento do Kaona Clipboard",
            "pair_confirm" to "Emparelhar este telemóvel com o computador que mostrou esta ligação? O que partilhares com o Kaona Flow irá para o Kaona Clipboard dele.",
            "send_confirm" to "Enviar %d item(ns) para os teus computadores pelo relé Kaona? Expiram após 7 dias.",
            "send_btn" to "Enviar", "cancel" to "Cancelar", "sending" to "A enviar…",
            "sent" to "Enviado para o Kaona Clipboard (%d)", "failed" to "Falha no envio: %s",
            "need_pair" to "Emparelha primeiro o Kaona Clipboard: Kaona Flow › Continuidade e ID.",
            "strict" to "Modo 100% local ativo: o Kaona Clipboard não envia nada.",
            "too_big" to "Demasiado grande (máx. 20 MB): %s", "nothing" to "Nada para enviar.",
            "recv_title" to "Dos teus computadores",
            "recv_empty" to "Ainda não recebeste nada. O que envias para o relé a partir do Kaona Clipboard num computador aparece aqui durante 7 dias.",
            "recv_loading" to "A carregar…",
            "recv_refresh" to "Atualizar",
            "recv_failed" to "Não foi possível carregar os itens: %s",
            "recv_strict" to "Modo 100% local ativo: o Kaona Clipboard não carrega nada.",
            "copy_btn" to "Copiar",
            "copy_link_btn" to "Copiar ligação",
            "copied" to "Copiado"
        ),
        "nl" to mapOf(
            "desc" to "Stuur wat je vanaf deze telefoon deelt naar je computers. Open op de computer Kaona Clipboard, zet de hub aan en scan de relay-QR-code met je camera; deel de link daarna met Kaona Flow (of plak hem hier).",
            "paired" to "✓ Gekoppeld met je computers", "not_paired" to "Niet gekoppeld",
            "paste_hint" to "Koppelingslink (…/clip#key=…)",
            "pair_btn" to "Koppelen", "unpair_btn" to "Ontkoppelen", "pair_ok" to "Kaona Clipboard gekoppeld",
            "pair_invalid" to "Dit is geen Kaona Clipboard-koppelingslink",
            "pair_confirm" to "Deze telefoon koppelen met de computer die deze link toonde? Wat je met Kaona Flow deelt, gaat dan naar zijn Kaona Clipboard.",
            "send_confirm" to "%d item(s) via de Kaona-relay naar je computers sturen? Ze verlopen na 7 dagen.",
            "send_btn" to "Versturen", "cancel" to "Annuleren", "sending" to "Versturen…",
            "sent" to "Verstuurd naar Kaona Clipboard (%d)", "failed" to "Versturen mislukt: %s",
            "need_pair" to "Koppel eerst Kaona Clipboard: Kaona Flow › Continuïteit & ID.",
            "strict" to "100% lokaal-modus actief: Kaona Clipboard verstuurt niets.",
            "too_big" to "Te groot (max. 20 MB): %s", "nothing" to "Niets te versturen.",
            "recv_title" to "Van je computers",
            "recv_empty" to "Nog niets ontvangen. Wat je vanuit Kaona Clipboard op een computer naar de relay stuurt, verschijnt hier 7 dagen lang.",
            "recv_loading" to "Laden…",
            "recv_refresh" to "Vernieuwen",
            "recv_failed" to "Items konden niet worden geladen: %s",
            "recv_strict" to "100% lokaal-modus actief: Kaona Clipboard laadt niets.",
            "copy_btn" to "Kopiëren",
            "copy_link_btn" to "Link kopiëren",
            "copied" to "Gekopieerd"
        ),
        "pl" to mapOf(
            "desc" to "Wysyłaj na swoje komputery to, co udostępniasz z tego telefonu. Na komputerze otwórz Kaona Clipboard, włącz hub i zeskanuj aparatem kod QR przekaźnika, a potem udostępnij link do Kaona Flow (lub wklej go tutaj).",
            "paired" to "✓ Sparowano z twoimi komputerami", "not_paired" to "Nie sparowano",
            "paste_hint" to "Link parowania (…/clip#key=…)",
            "pair_btn" to "Sparuj", "unpair_btn" to "Rozłącz", "pair_ok" to "Kaona Clipboard sparowany",
            "pair_invalid" to "To nie jest link parowania Kaona Clipboard",
            "pair_confirm" to "Sparować ten telefon z komputerem, który pokazał ten link? To, co udostępnisz do Kaona Flow, trafi do jego Kaona Clipboard.",
            "send_confirm" to "Wysłać %d element(y) na twoje komputery przez przekaźnik Kaona? Wygasają po 7 dniach.",
            "send_btn" to "Wyślij", "cancel" to "Anuluj", "sending" to "Wysyłanie…",
            "sent" to "Wysłano do Kaona Clipboard (%d)", "failed" to "Wysyłanie nie powiodło się: %s",
            "need_pair" to "Najpierw sparuj Kaona Clipboard: Kaona Flow › Ciągłość i ID.",
            "strict" to "Tryb 100% lokalny włączony: Kaona Clipboard niczego nie wysyła.",
            "too_big" to "Za duży (maks. 20 MB): %s", "nothing" to "Nic do wysłania.",
            "recv_title" to "Z twoich komputerów",
            "recv_empty" to "Jeszcze nic nie odebrano. To, co wyślesz do przekaźnika z Kaona Clipboard na komputerze, pojawi się tutaj na 7 dni.",
            "recv_loading" to "Ładowanie…",
            "recv_refresh" to "Odśwież",
            "recv_failed" to "Nie udało się wczytać elementów: %s",
            "recv_strict" to "Tryb 100% lokalny włączony: Kaona Clipboard niczego nie wczytuje.",
            "copy_btn" to "Kopiuj",
            "copy_link_btn" to "Kopiuj link",
            "copied" to "Skopiowano"
        ),
        "tr" to mapOf(
            "desc" to "Bu telefondan paylaştıklarını bilgisayarlarına gönder. Bilgisayarda Kaona Clipboard'u aç, hub'ı aç ve röle QR kodunu kamerayla tara; ardından bağlantıyı Kaona Flow ile paylaş (ya da buraya yapıştır).",
            "paired" to "✓ Bilgisayarlarınla eşlendi", "not_paired" to "Eşlenmedi",
            "paste_hint" to "Eşleme bağlantısı (…/clip#key=…)",
            "pair_btn" to "Eşle", "unpair_btn" to "Eşlemeyi kaldır", "pair_ok" to "Kaona Clipboard eşlendi",
            "pair_invalid" to "Bu bir Kaona Clipboard eşleme bağlantısı değil",
            "pair_confirm" to "Bu telefon, bu bağlantıyı gösteren bilgisayarla eşlensin mi? Kaona Flow ile paylaştıkların onun Kaona Clipboard'una gider.",
            "send_confirm" to "%d öğe Kaona rölesi üzerinden bilgisayarlarına gönderilsin mi? 7 gün sonra silinirler.",
            "send_btn" to "Gönder", "cancel" to "İptal", "sending" to "Gönderiliyor…",
            "sent" to "Kaona Clipboard'a gönderildi (%d)", "failed" to "Gönderilemedi: %s",
            "need_pair" to "Önce Kaona Clipboard'u eşle: Kaona Flow › Süreklilik ve ID.",
            "strict" to "%100 yerel mod açık: Kaona Clipboard hiçbir şey göndermez.",
            "too_big" to "Çok büyük (en fazla 20 MB): %s", "nothing" to "Gönderilecek bir şey yok.",
            "recv_title" to "Bilgisayarlarından",
            "recv_empty" to "Henüz bir şey gelmedi. Bir bilgisayarda Kaona Clipboard'dan röleye gönderdiklerin 7 gün boyunca burada görünür.",
            "recv_loading" to "Yükleniyor…",
            "recv_refresh" to "Yenile",
            "recv_failed" to "Öğeler yüklenemedi: %s",
            "recv_strict" to "%100 yerel mod açık: Kaona Clipboard hiçbir şey yüklemez.",
            "copy_btn" to "Kopyala",
            "copy_link_btn" to "Bağlantıyı kopyala",
            "copied" to "Kopyalandı"
        ),
        "ru" to mapOf(
            "desc" to "Отправляйте на свои компьютеры то, чем делитесь с этого телефона. На компьютере откройте Kaona Clipboard, включите хаб и отсканируйте камерой QR-код ретранслятора, затем поделитесь ссылкой с Kaona Flow (или вставьте её здесь).",
            "paired" to "✓ Связано с вашими компьютерами", "not_paired" to "Не связано",
            "paste_hint" to "Ссылка для связывания (…/clip#key=…)",
            "pair_btn" to "Связать", "unpair_btn" to "Отвязать", "pair_ok" to "Kaona Clipboard связан",
            "pair_invalid" to "Это не ссылка для связывания Kaona Clipboard",
            "pair_confirm" to "Связать этот телефон с компьютером, показавшим эту ссылку? То, чем вы поделитесь с Kaona Flow, попадёт в его Kaona Clipboard.",
            "send_confirm" to "Отправить %d элемент(ов) на ваши компьютеры через ретранслятор Kaona? Они удаляются через 7 дней.",
            "send_btn" to "Отправить", "cancel" to "Отмена", "sending" to "Отправка…",
            "sent" to "Отправлено в Kaona Clipboard (%d)", "failed" to "Не удалось отправить: %s",
            "need_pair" to "Сначала свяжите Kaona Clipboard: Kaona Flow › Непрерывность и ID.",
            "strict" to "Режим «100% локально» включён: Kaona Clipboard ничего не отправляет.",
            "too_big" to "Слишком большой (макс. 20 МБ): %s", "nothing" to "Нечего отправлять.",
            "recv_title" to "С ваших компьютеров",
            "recv_empty" to "Пока ничего не получено. То, что вы отправляете на ретранслятор из Kaona Clipboard на компьютере, появляется здесь на 7 дней.",
            "recv_loading" to "Загрузка…",
            "recv_refresh" to "Обновить",
            "recv_failed" to "Не удалось загрузить элементы: %s",
            "recv_strict" to "Режим «100% локально» включён: Kaona Clipboard ничего не загружает.",
            "copy_btn" to "Копировать",
            "copy_link_btn" to "Копировать ссылку",
            "copied" to "Скопировано"
        ),
        "ar" to mapOf(
            "desc" to "أرسل إلى حواسيبك ما تشاركه من هذا الهاتف. على الحاسوب، افتح Kaona Clipboard وشغّل المحور وامسح رمز QR الخاص بالمرحّل بالكاميرا، ثم شارك الرابط مع Kaona Flow (أو الصقه هنا).",
            "paired" to "✓ مقترن بحواسيبك", "not_paired" to "غير مقترن",
            "paste_hint" to "رابط الاقتران (…/clip#key=…)",
            "pair_btn" to "اقتران", "unpair_btn" to "إلغاء الاقتران", "pair_ok" to "تم اقتران Kaona Clipboard",
            "pair_invalid" to "هذا ليس رابط اقتران Kaona Clipboard",
            "pair_confirm" to "هل تريد اقتران هذا الهاتف بالحاسوب الذي عرض هذا الرابط؟ ما تشاركه مع Kaona Flow سيذهب إلى Kaona Clipboard الخاص به.",
            "send_confirm" to "إرسال %d عنصر إلى حواسيبك عبر مرحّل Kaona؟ تنتهي صلاحيتها بعد 7 أيام.",
            "send_btn" to "إرسال", "cancel" to "إلغاء", "sending" to "جارٍ الإرسال…",
            "sent" to "أُرسل إلى Kaona Clipboard (%d)", "failed" to "فشل الإرسال: %s",
            "need_pair" to "اقرن Kaona Clipboard أولًا: Kaona Flow › الاستمرارية والمعرّف.",
            "strict" to "وضع 100٪ محلي مفعّل: لا يرسل Kaona Clipboard أي شيء.",
            "too_big" to "كبير جدًا (20 ميغابايت كحد أقصى): %s", "nothing" to "لا شيء للإرسال.",
            "recv_title" to "من حواسيبك",
            "recv_empty" to "لم يصل شيء بعد. ما ترسله إلى المرحّل من Kaona Clipboard على الحاسوب يظهر هنا لمدة 7 أيام.",
            "recv_loading" to "جارٍ التحميل…",
            "recv_refresh" to "تحديث",
            "recv_failed" to "تعذّر تحميل العناصر: %s",
            "recv_strict" to "وضع 100٪ محلي مفعّل: لا يحمّل Kaona Clipboard أي شيء.",
            "copy_btn" to "نسخ",
            "copy_link_btn" to "نسخ الرابط",
            "copied" to "تم النسخ"
        ),
        "sv" to mapOf(
            "desc" to "Skicka det du delar från den här telefonen till dina datorer. Öppna Kaona Clipboard på datorn, slå på hubben och skanna reläets QR-kod med kameran; dela sedan länken till Kaona Flow (eller klistra in den här).",
            "paired" to "✓ Kopplad till dina datorer", "not_paired" to "Inte kopplad",
            "paste_hint" to "Kopplingslänk (…/clip#key=…)",
            "pair_btn" to "Koppla", "unpair_btn" to "Koppla från", "pair_ok" to "Kaona Clipboard kopplad",
            "pair_invalid" to "Det här är ingen kopplingslänk för Kaona Clipboard",
            "pair_confirm" to "Koppla den här telefonen till datorn som visade länken? Det du delar till Kaona Flow hamnar då i dess Kaona Clipboard.",
            "send_confirm" to "Skicka %d objekt till dina datorer via Kaona-reläet? De upphör efter 7 dagar.",
            "send_btn" to "Skicka", "cancel" to "Avbryt", "sending" to "Skickar…",
            "sent" to "Skickat till Kaona Clipboard (%d)", "failed" to "Det gick inte att skicka: %s",
            "need_pair" to "Koppla Kaona Clipboard först: Kaona Flow › Kontinuitet & ID.",
            "strict" to "100 % lokalt läge är på: Kaona Clipboard skickar ingenting.",
            "too_big" to "För stor (max 20 MB): %s", "nothing" to "Inget att skicka.",
            "recv_title" to "Från dina datorer",
            "recv_empty" to "Inget mottaget än. Det du skickar till reläet från Kaona Clipboard på en dator visas här i 7 dagar.",
            "recv_loading" to "Läser in…",
            "recv_refresh" to "Uppdatera",
            "recv_failed" to "Det gick inte att läsa in objekten: %s",
            "recv_strict" to "100 % lokalt läge är på: Kaona Clipboard läser inte in något.",
            "copy_btn" to "Kopiera",
            "copy_link_btn" to "Kopiera länk",
            "copied" to "Kopierat"
        ),
        "ja" to mapOf(
            "desc" to "このスマートフォンから共有したものをパソコンに送ります。パソコンで Kaona Clipboard を開いてハブをオンにし、リレーの QR コードをカメラで読み取ってから、そのリンクを Kaona Flow に共有します（またはここに貼り付けます）。",
            "paired" to "✓ パソコンとペアリング済み", "not_paired" to "未ペアリング",
            "paste_hint" to "ペアリングリンク (…/clip#key=…)",
            "pair_btn" to "ペアリング", "unpair_btn" to "ペアリング解除", "pair_ok" to "Kaona Clipboard をペアリングしました",
            "pair_invalid" to "Kaona Clipboard のペアリングリンクではありません",
            "pair_confirm" to "このリンクを表示したパソコンとこのスマートフォンをペアリングしますか？Kaona Flow に共有したものはそのパソコンの Kaona Clipboard に届きます。",
            "send_confirm" to "%d 件を Kaona リレー経由でパソコンに送信しますか？7 日後に期限切れになります。",
            "send_btn" to "送信", "cancel" to "キャンセル", "sending" to "送信中…",
            "sent" to "Kaona Clipboard に送信しました (%d)", "failed" to "送信に失敗しました: %s",
            "need_pair" to "先に Kaona Clipboard をペアリングしてください: Kaona Flow › 連携と ID。",
            "strict" to "100% ローカルモードがオンです: Kaona Clipboard は何も送信しません。",
            "too_big" to "大きすぎます (最大 20 MB): %s", "nothing" to "送信するものがありません。",
            "recv_title" to "パソコンから",
            "recv_empty" to "まだ何も届いていません。パソコンの Kaona Clipboard からリレーに送ったものが、ここに 7 日間表示されます。",
            "recv_loading" to "読み込み中…",
            "recv_refresh" to "更新",
            "recv_failed" to "項目を読み込めませんでした: %s",
            "recv_strict" to "100% ローカルモードがオンです: Kaona Clipboard は何も読み込みません。",
            "copy_btn" to "コピー",
            "copy_link_btn" to "リンクをコピー",
            "copied" to "コピーしました"
        ),
        "ko" to mapOf(
            "desc" to "이 휴대폰에서 공유한 항목을 컴퓨터로 보냅니다. 컴퓨터에서 Kaona Clipboard를 열고 허브를 켠 뒤 카메라로 릴레이 QR 코드를 스캔하고, 그 링크를 Kaona Flow로 공유하세요(또는 여기에 붙여넣기).",
            "paired" to "✓ 컴퓨터와 페어링됨", "not_paired" to "페어링되지 않음",
            "paste_hint" to "페어링 링크 (…/clip#key=…)",
            "pair_btn" to "페어링", "unpair_btn" to "페어링 해제", "pair_ok" to "Kaona Clipboard 페어링됨",
            "pair_invalid" to "Kaona Clipboard 페어링 링크가 아닙니다",
            "pair_confirm" to "이 링크를 표시한 컴퓨터와 이 휴대폰을 페어링할까요? Kaona Flow로 공유한 항목은 그 컴퓨터의 Kaona Clipboard로 전송됩니다.",
            "send_confirm" to "Kaona 릴레이를 통해 %d개 항목을 컴퓨터로 보낼까요? 7일 후 만료됩니다.",
            "send_btn" to "보내기", "cancel" to "취소", "sending" to "보내는 중…",
            "sent" to "Kaona Clipboard로 보냄 (%d)", "failed" to "전송 실패: %s",
            "need_pair" to "먼저 Kaona Clipboard를 페어링하세요: Kaona Flow › 연속성 및 ID.",
            "strict" to "100% 로컬 모드 사용 중: Kaona Clipboard는 아무것도 보내지 않습니다.",
            "too_big" to "너무 큼 (최대 20MB): %s", "nothing" to "보낼 항목이 없습니다.",
            "recv_title" to "컴퓨터에서 받은 항목",
            "recv_empty" to "아직 받은 항목이 없습니다. 컴퓨터의 Kaona Clipboard에서 릴레이로 보낸 항목이 여기에 7일 동안 표시됩니다.",
            "recv_loading" to "불러오는 중…",
            "recv_refresh" to "새로고침",
            "recv_failed" to "항목을 불러오지 못했습니다: %s",
            "recv_strict" to "100% 로컬 모드 사용 중: Kaona Clipboard는 아무것도 불러오지 않습니다.",
            "copy_btn" to "복사",
            "copy_link_btn" to "링크 복사",
            "copied" to "복사됨"
        ),
        "zh" to mapOf(
            "desc" to "把你从这部手机分享的内容发送到你的电脑。在电脑上打开 Kaona Clipboard，开启中心，用相机扫描中继二维码，然后把链接分享给 Kaona Flow（或粘贴到这里）。",
            "paired" to "✓ 已与你的电脑配对", "not_paired" to "未配对",
            "paste_hint" to "配对链接 (…/clip#key=…)",
            "pair_btn" to "配对", "unpair_btn" to "取消配对", "pair_ok" to "Kaona Clipboard 已配对",
            "pair_invalid" to "这不是 Kaona Clipboard 配对链接",
            "pair_confirm" to "要将这部手机与显示此链接的电脑配对吗？之后你分享给 Kaona Flow 的内容会进入它的 Kaona Clipboard。",
            "send_confirm" to "通过 Kaona 中继将 %d 项发送到你的电脑？它们将在 7 天后过期。",
            "send_btn" to "发送", "cancel" to "取消", "sending" to "正在发送…",
            "sent" to "已发送到 Kaona Clipboard (%d)", "failed" to "发送失败：%s",
            "need_pair" to "请先配对 Kaona Clipboard：Kaona Flow › 连续性与 ID。",
            "strict" to "100% 本地模式已开启：Kaona Clipboard 不会发送任何内容。",
            "too_big" to "太大（最大 20 MB）：%s", "nothing" to "没有可发送的内容。",
            "recv_title" to "来自你的电脑",
            "recv_empty" to "还没有收到内容。你在电脑上通过 Kaona Clipboard 发送到中继的内容会在这里显示 7 天。",
            "recv_loading" to "正在加载…",
            "recv_refresh" to "刷新",
            "recv_failed" to "无法加载内容：%s",
            "recv_strict" to "100% 本地模式已开启：Kaona Clipboard 不会加载任何内容。",
            "copy_btn" to "复制",
            "copy_link_btn" to "复制链接",
            "copied" to "已复制"
        )
    )

    /** Keys every language must carry (the title is the product name, the same everywhere). */
    val STRING_KEYS: Set<String> get() = STRINGS.getValue("en").keys - "title"
    val LANGUAGES: Set<String> get() = STRINGS.keys
    fun hasString(lang: String, key: String): Boolean = STRINGS[lang]?.containsKey(key) == true
    /** One text in [lang], without a Context (for the tests). */
    fun string(lang: String, key: String): String? = STRINGS[lang]?.get(key)
}
