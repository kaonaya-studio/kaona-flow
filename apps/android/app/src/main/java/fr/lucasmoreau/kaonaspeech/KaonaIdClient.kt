package fr.lucasmoreau.kaonaspeech

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Kaona ID Cloud Client ([KaonaServices.apiBase], set at build time) for Kaona Flow Android.
 * Handles passwordless Magic Link authentication, incremental vault sync
 * (dictionary, snippets, notes, history, and automatic ContinuityMic PC pairing),
 * and API key sync (Gemini, Groq, OpenAI).
 *
 * Strictly disabled whenever KaonaConfigStore.isStrictLocalOnly(context) is true, and when the
 * build has no account server (every call answers "not configured", nothing is sent).
 */
object KaonaIdClient {

    /** Account server of the build, or "" (then every call answers [NOT_CONFIGURED]). */
    val BASE_URL: String get() = KaonaServices.apiBase
    const val NOT_CONFIGURED = "Kaona ID is not configured in this build"
    private val executor = Executors.newCachedThreadPool()
    private val mainHandler = Handler(Looper.getMainLooper())

    data class ApiResult(
        val ok: Boolean,
        val message: String,
        val payload: JSONObject? = null
    )

    fun requestMagicLink(context: Context, email: String, onComplete: (ApiResult) -> Unit) {
        val appCtx = context.applicationContext
        if (KaonaConfigStore.isStrictLocalOnly(appCtx)) {
            mainHandler.post {
                onComplete(ApiResult(false, "Blocked by 100% Strict Local Mode"))
            }
            return
        }
        val cleanEmail = email.trim()
        if (!cleanEmail.contains("@")) {
            mainHandler.post { onComplete(ApiResult(false, "Invalid email address")) }
            return
        }
        executor.execute {
            val body = JSONObject().put("email", cleanEmail)
            val res = httpJson("POST", "$BASE_URL/v1/auth/magic-link", null, body)
            mainHandler.post { onComplete(res) }
        }
    }

    fun verifyMagicCode(
        context: Context,
        email: String,
        code: String,
        onComplete: (ApiResult) -> Unit
    ) {
        val appCtx = context.applicationContext
        if (KaonaConfigStore.isStrictLocalOnly(appCtx)) {
            mainHandler.post {
                onComplete(ApiResult(false, "Blocked by 100% Strict Local Mode"))
            }
            return
        }
        val cleanEmail = email.trim()
        val cleanCode = code.trim()
        if (cleanEmail.isEmpty() || cleanCode.isEmpty()) {
            mainHandler.post { onComplete(ApiResult(false, "Email and code required")) }
            return
        }
        executor.execute {
            val body = JSONObject()
                .put("email", cleanEmail)
                .put("code", cleanCode)
                .put("device", "Kaona Flow · Android")
            val res = httpJson("POST", "$BASE_URL/v1/auth/magic-link/verify", null, body)
            if (res.ok && res.payload != null) {
                val tok = res.payload.optString("token", "")
                    .ifBlank { res.payload.optString("access_token", "") }
                    .ifBlank { res.payload.optString("session_token", "") }
                if (tok.isNotBlank()) {
                    KaonaConfigStore.saveKaonaIdSession(appCtx, cleanEmail, tok)
                    // Immediately pull vault + keys + ContinuityMic pairing
                    val pullVault = pullAndPushVaultBlocking(appCtx, tok)
                    pullKeysBlocking(appCtx, tok)
                    mainHandler.post {
                        onComplete(
                            ApiResult(
                                true,
                                if (pullVault.ok) "Signed in & Vault synced" else "Signed in",
                                res.payload
                            )
                        )
                    }
                    return@execute
                }
            }
            mainHandler.post { onComplete(res) }
        }
    }

    fun syncAll(context: Context, onComplete: ((ApiResult) -> Unit)? = null) {
        val appCtx = context.applicationContext
        if (KaonaConfigStore.isStrictLocalOnly(appCtx)) {
            onComplete?.let { cb ->
                mainHandler.post { cb(ApiResult(false, "Strict Local Mode active — Cloud disabled")) }
            }
            return
        }
        val tok = KaonaConfigStore.getKaonaIdToken(appCtx)
        if (tok.isBlank()) {
            onComplete?.let { cb ->
                mainHandler.post { cb(ApiResult(false, "Not signed into Kaona ID")) }
            }
            return
        }
        executor.execute {
            // Les clés API ne partent jamais du téléphone (politique de confidentialité de Kaona Flow) :
            // on récupère seulement celles que l'ordinateur a choisi de synchroniser.
            pullKeysBlocking(appCtx, tok)
            val vaultRes = pullAndPushVaultBlocking(appCtx, tok)
            onComplete?.let { cb -> mainHandler.post { cb(vaultRes) } }
        }
    }

    fun pushSingleDictionaryEntryAsync(context: Context, orig: String, corr: String) {
        val appCtx = context.applicationContext
        if (KaonaConfigStore.isStrictLocalOnly(appCtx)) return
        val tok = KaonaConfigStore.getKaonaIdToken(appCtx)
        if (tok.isBlank()) return
        executor.execute {
            val item = JSONObject()
                .put("id", "dict:${orig.lowercase()}")
                .put("type", "dictionary")
                .put("kind", "dictionary")
                .put("updated_at", System.currentTimeMillis())
                .put(
                    "data",
                    JSONObject()
                        .put("word", orig)
                        .put("replacement", corr)
                        .put("category", "auto_learn")
                )
            val body = JSONObject().put("items", JSONArray().put(item))
            httpJson("PUT", "$BASE_URL/v1/me/speech", tok, body)
        }
    }

    private fun pullAndPushVaultBlocking(context: Context, token: String): ApiResult {
        if (KaonaConfigStore.isStrictLocalOnly(context)) {
            return ApiResult(false, "Strict Local Mode")
        }

        // 1. Push local items first so local edits are preserved
        val outgoing = buildOutgoingVaultItems(context)
        if (outgoing.length() > 0) {
            httpJson("PUT", "$BASE_URL/v1/me/speech", token, JSONObject().put("items", outgoing))
        }

        // 2. Pull incremental updates since cursor
        val cursor = KaonaConfigStore.getSyncCursor(context)
        val encodedCursor = Uri.encode(cursor)
        val url = if (cursor.isNotBlank()) {
            "$BASE_URL/v1/me/speech?since=$encodedCursor"
        } else {
            "$BASE_URL/v1/me/speech?since=0"
        }

        val res = httpJson("GET", url, token, null)
        if (!res.ok || res.payload == null) return res

        val root = res.payload
        applyRemoteVaultPayload(context, root)

        val nextCursor = root.optString("cursor", "")
            .ifBlank { root.optString("next_cursor", "") }
            .ifBlank { root.optLong("server_time", System.currentTimeMillis()).toString() }
        KaonaConfigStore.setSyncCursor(context, nextCursor)

        return ApiResult(true, "Vault synchronized", root)
    }

    private fun buildOutgoingVaultItems(context: Context): JSONArray {
        val items = JSONArray()
        val now = System.currentTimeMillis()

        for ((orig, corr) in KaonaConfigStore.getDictionary(context)) {
            items.put(
                JSONObject()
                    .put("id", "dict:${orig.lowercase()}")
                    .put("type", "dictionary")
                    .put("kind", "dictionary")
                    .put("updated_at", now)
                    .put("data", JSONObject().put("word", orig).put("replacement", corr))
            )
        }

        for (snip in KaonaConfigStore.getSnippets(context)) {
            items.put(
                JSONObject()
                    .put("id", "snippet:${snip.id}")
                    .put("type", "snippet")
                    .put("kind", "snippet")
                    .put("updated_at", snip.updatedAt)
                    .put(
                        "data",
                        JSONObject()
                            .put("id", snip.id)
                            .put("trigger", snip.trigger)
                            .put("expansion", snip.expansion)
                    )
            )
        }

        for (note in KaonaConfigStore.getNotes(context).take(60)) {
            items.put(
                JSONObject()
                    .put("id", "note:${note.id}")
                    .put("type", "note")
                    .put("kind", "note")
                    .put("updated_at", note.createdAt)
                    .put(
                        "data",
                        JSONObject()
                            .put("id", note.id)
                            .put("text", note.text)
                            .put("source", note.source)
                            .put("created_at", note.createdAt)
                    )
            )
        }

        for (hist in KaonaConfigStore.getHistory(context).take(40)) {
            items.put(
                JSONObject()
                    .put("id", "history:${hist.id}")
                    .put("type", "history")
                    .put("kind", "history")
                    .put("updated_at", hist.createdAt)
                    .put(
                        "data",
                        JSONObject()
                            .put("id", hist.id)
                            .put("text", hist.text)
                            .put("target_app", hist.targetApp)
                            .put("route_used", hist.routeUsed)
                            .put("latency_ms", hist.latencyMs)
                            .put("created_at", hist.createdAt)
                    )
            )
        }

        return items
    }

    private fun applyRemoteVaultPayload(context: Context, root: JSONObject) {
        // Auto-pair ContinuityMic if top-level pc_mobile_gateway_pairing is present
        root.optJSONObject("pc_mobile_gateway_pairing")?.let {
            applyGatewayPairingJson(context, it)
        }

        val dictMap = KaonaConfigStore.getDictionary(context)
        val snippets = KaonaConfigStore.getSnippets(context).toMutableList()
        val notes = KaonaConfigStore.getNotes(context).toMutableList()
        val noteIds = notes.map { it.id }.toHashSet()
        val history = KaonaConfigStore.getHistory(context).toMutableList()
        val histIds = history.map { it.id }.toHashSet()

        val items = root.optJSONArray("items") ?: JSONArray()
        for (i in 0 until items.length()) {
            val item = items.optJSONObject(i) ?: continue
            if (item.optBoolean("deleted", false)) continue

            val kind = item.optString("type", "")
                .ifBlank { item.optString("kind", "") }
                .ifBlank { item.optString("collection", "") }
                .lowercase()
            val itemId = item.optString("id", "")
            val data = item.optJSONObject("data")
                ?: item.optJSONObject("payload")
                ?: item.optJSONObject("value")
                ?: item

            if (kind == "pc_mobile_gateway_pairing" ||
                itemId.contains("pc_mobile_gateway_pairing") ||
                data.optString("key") == "pc_mobile_gateway_pairing"
            ) {
                val pairingObj = data.optJSONObject("value") ?: data
                applyGatewayPairingJson(context, pairingObj)
                continue
            }

            when (kind) {
                "dictionary" -> {
                    val w = data.optString("word", data.optString("source", "")).trim()
                    val r = data.optString("replacement", data.optString("target", "")).trim()
                    if (w.isNotBlank() && r.isNotBlank()) {
                        dictMap[w] = r
                    }
                }
                "snippet" -> {
                    val trig = data.optString("trigger", data.optString("shortcut", "")).trim()
                    val exp = data.optString("expansion", data.optString("content", "")).trim()
                    if (trig.isNotBlank() && exp.isNotBlank()) {
                        val sid = data.optString("id", itemId.removePrefix("snippet:"))
                            .ifBlank { UUID.randomUUID().toString() }
                        val idx = snippets.indexOfFirst {
                            it.id == sid || it.trigger.equals(trig, ignoreCase = true)
                        }
                        val snip = KaonaConfigStore.SnippetItem(
                            id = sid,
                            trigger = trig,
                            expansion = exp,
                            updatedAt = item.optLong("updated_at", System.currentTimeMillis())
                        )
                        if (idx >= 0) snippets[idx] = snip else snippets.add(snip)
                    }
                }
                "note" -> {
                    val nid = data.optString("id", itemId.removePrefix("note:"))
                        .ifBlank { UUID.randomUUID().toString() }
                    val txt = data.optString("text", data.optString("content", "")).trim()
                    if (txt.isNotBlank() && !noteIds.contains(nid)) {
                        notes.add(
                            KaonaConfigStore.VoiceNoteItem(
                                id = nid,
                                text = txt,
                                source = data.optString("source", "cloud"),
                                createdAt = data.optLong(
                                    "created_at",
                                    item.optLong("updated_at", System.currentTimeMillis())
                                )
                            )
                        )
                        noteIds.add(nid)
                    }
                }
                "history" -> {
                    val hid = data.optString("id", itemId.removePrefix("history:"))
                        .ifBlank { UUID.randomUUID().toString() }
                    val txt = data.optString("text", "").trim()
                    if (txt.isNotBlank() && !histIds.contains(hid)) {
                        history.add(
                            KaonaConfigStore.DictationHistoryItem(
                                id = hid,
                                text = txt,
                                targetApp = data.optString("target_app", "PC / Cloud"),
                                routeUsed = data.optString("route_used", "kaona-id"),
                                latencyMs = data.optInt("latency_ms", 0),
                                createdAt = data.optLong(
                                    "created_at",
                                    item.optLong("updated_at", System.currentTimeMillis())
                                )
                            )
                        )
                        histIds.add(hid)
                    }
                }
            }
        }

        KaonaConfigStore.saveDictionaryMap(context, dictMap)
        KaonaConfigStore.saveSnippets(context, snippets)
        notes.sortByDescending { it.createdAt }
        KaonaConfigStore.saveNotes(context, notes.take(200))
        history.sortByDescending { it.createdAt }
        KaonaConfigStore.saveHistory(context, history.take(150))
    }

    private fun applyGatewayPairingJson(context: Context, obj: JSONObject) {
        // Tant qu'un appairage v3 existe (TLS épinglé, secret par appareil), cet ancien
        // élément (format v2 : psk, lan_url et l’URL de repli) n'écrase rien, ni secret ni adresses.
        if (KaonaConfigStore.isGatewayV3Paired(context)) return
        val lanUrl = obj.optString("lan_url", "").trim()
        val tailscaleUrl = obj.optString("tailscale_url", "").trim()
        val tok = obj.optString("psk", "").trim() // format v2
        val hostname = obj.optString("hostname", obj.optString("pc_name", "")).trim()

        if (lanUrl.isEmpty() && tailscaleUrl.isEmpty()) return

        val cur = KaonaConfigStore.getContinuityConfig(context)
        var parsedHost = cur.host
        var parsedPort = cur.port

        val primaryUrl = lanUrl.ifBlank { tailscaleUrl }
        try {
            val u = Uri.parse(primaryUrl)
            if (!u.host.isNullOrBlank()) parsedHost = u.host!!
            if (u.port > 0) parsedPort = u.port
        } catch (_: Exception) {
        }

        KaonaConfigStore.saveContinuityConfig(
            context,
            cur.copy(
                host = parsedHost,
                port = parsedPort,
                token = tok.ifBlank { cur.token },
                pcName = hostname.ifBlank { cur.pcName.ifBlank { "Kaona Desktop" } },
                tailscaleUrl = tailscaleUrl.ifBlank { cur.tailscaleUrl }
            )
        )
    }

    private fun pullKeysBlocking(context: Context, token: String) {
        if (KaonaConfigStore.isStrictLocalOnly(context)) return
        val res = httpJson("GET", "$BASE_URL/v1/me/speech/keys", token, null)
        if (!res.ok || res.payload == null) return
        val keysObj = res.payload.optJSONObject("keys") ?: res.payload
        for (prov in listOf("gemini", "groq", "openai")) {
            val remoteVal = keysObj.optString(prov, "")
                .ifBlank { keysObj.optString("${prov}_api_key", "") }
                .trim()
            if (remoteVal.isNotBlank()) {
                KaonaConfigStore.setApiKey(context, prov, remoteVal)
            }
        }
    }

    @Suppress("unused")  // Plus appelée : les clés ne partent pas du téléphone (voir syncAll).
    private fun pushKeysBlocking(context: Context, token: String) {
        if (KaonaConfigStore.isStrictLocalOnly(context)) return
        val gemini = KaonaConfigStore.getApiKey(context, "gemini")
        val groq = KaonaConfigStore.getApiKey(context, "groq")
        val openai = KaonaConfigStore.getApiKey(context, "openai")
        if (gemini.isEmpty() && groq.isEmpty() && openai.isEmpty()) return

        val keysPayload = JSONObject().apply {
            if (gemini.isNotEmpty()) put("gemini", gemini)
            if (groq.isNotEmpty()) put("groq", groq)
            if (openai.isNotEmpty()) put("openai", openai)
        }
        val body = JSONObject()
            .put("keys", keysPayload)
            .apply {
                if (gemini.isNotEmpty()) put("gemini", gemini)
                if (groq.isNotEmpty()) put("groq", groq)
                if (openai.isNotEmpty()) put("openai", openai)
            }
        httpJson("PUT", "$BASE_URL/v1/me/speech/keys", token, body)
    }

    private fun httpJson(
        method: String,
        urlStr: String,
        bearerToken: String?,
        body: JSONObject?
    ): ApiResult {
        val base = BASE_URL
        if (base.isEmpty() || !urlStr.startsWith("$base/")) return ApiResult(false, NOT_CONFIGURED)
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(urlStr).openConnection() as HttpURLConnection).apply {
                requestMethod = method
                connectTimeout = 8000
                readTimeout = 15000
                setRequestProperty("Accept", "application/json")
                if (!bearerToken.isNullOrBlank()) {
                    setRequestProperty("Authorization", "Bearer $bearerToken")
                }
                if (body != null) {
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json; charset=utf-8")
                }
            }
            if (body != null) {
                conn.outputStream.use { os ->
                    os.write(body.toString().toByteArray(Charsets.UTF_8))
                }
            }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val text = stream?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
            val json = if (text.trim().startsWith("{")) JSONObject(text) else JSONObject()
            if (code in 200..299) {
                ApiResult(true, json.optString("message", "OK"), json)
            } else {
                val errMsg = json.optString("error", json.optString("message", "HTTP $code"))
                ApiResult(false, errMsg, json)
            }
        } catch (e: Exception) {
            ApiResult(false, e.message ?: "Network error")
        } finally {
            conn?.disconnect()
        }
    }
}
