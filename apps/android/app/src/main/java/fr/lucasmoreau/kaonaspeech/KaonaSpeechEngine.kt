package fr.lucasmoreau.kaonaspeech

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.net.HttpURLConnection
import java.net.InetSocketAddress
import java.net.Socket
import java.net.URL
import java.util.Locale
import java.util.UUID
import java.util.concurrent.Executors
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Core Kaona Flow Audio Capture, Spectrum Analyzer, Deterministic Rules,
 * Post-Dictation Auto-Learn Diff Detector & Triple Transcription Router:
 *  1. PC ContinuityMic Gateway (LAN / Tailscale Whisper GPU)
 *  2. Autonomous Mobile Cloud AI (Gemini 2.5 Flash / Groq Whisper / OpenAI Whisper)
 *  3. 100% Strict Local Mode (LAN/Tailscale PC GPU or Android offline SpeechRecognizer)
 */
object KaonaSpeechEngine {

    private const val SAMPLE_RATE = 16000
    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newCachedThreadPool()

    @Volatile
    private var activeRecording: Boolean = false
    private var audioRecord: AudioRecord? = null
    private val pcmStream = ByteArrayOutputStream()

    // Used when Strict Local falls back to Android on-device offline SpeechRecognizer
    @Volatile
    private var usingOfflineSpeechRecognizer: Boolean = false
    private var speechRecognizer: SpeechRecognizer? = null
    private var offlinePartialText: String = ""
    private var offlineFinalCallback: ((TranscriptionOutcome) -> Unit)? = null
    private var offlineStartMs: Long = 0L
    private var offlineTargetApp: String = "Android"

    private val dismissedAutoLearnOriginals = HashSet<String>()

    data class TranscriptionOutcome(
        val ok: Boolean,
        val text: String,
        val routeUsed: String,
        val latencyMs: Int,
        val deliveredToPc: Boolean = false,
        val errorMessage: String = ""
    )

    val isRecording: Boolean
        get() = activeRecording

    /**
     * Checks whether a host belongs strictly to RFC1918 LAN, loopback, mDNS (.local),
     * or Tailscale (100.64.0.0/10 / .ts.net) — safe for 100% Strict Local Mode.
     */
    fun isPrivateLanOrTailscaleHost(hostOrUrl: String): Boolean {
        val raw = hostOrUrl.trim().lowercase(Locale.ROOT)
        if (raw.isEmpty()) return false
        val host = try {
            if (raw.startsWith("http://") || raw.startsWith("https://")) {
                Uri.parse(raw).host?.lowercase(Locale.ROOT).orEmpty()
            } else {
                raw.substringBefore(':').substringBefore('/')
            }
        } catch (_: Exception) {
            raw
        }
        if (host.isEmpty()) return false
        if (host == "localhost" || host == "127.0.0.1" || host.endsWith(".local") || host.endsWith(".ts.net")) {
            return true
        }
        val parts = host.split('.')
        if (parts.size == 4 && parts.all { it.toIntOrNull() in 0..255 }) {
            val a = parts[0].toInt()
            val b = parts[1].toInt()
            if (a == 10) return true
            if (a == 192 && b == 168) return true
            if (a == 172 && b in 16..31) return true
            // Seule la plage 100.64.0.0/10 (CGNAT, Tailscale) est privée ; le reste de
            // 100.0.0.0/8 est routé sur Internet.
            if (a == 100 && b in 64..127) return true
        }
        return false
    }

    /**
     * Starts 16 kHz mono PCM voice capture (or Android offline SpeechRecognizer if Strict Local
     * is active without a reachable LAN/Tailscale PC gateway).
     */
    fun startRecording(
        context: Context,
        targetApp: String,
        onLevels: (FloatArray) -> Unit,
        onError: (String) -> Unit
    ): Boolean {
        if (activeRecording) return true
        val appCtx = context.applicationContext
        val strictLocal = KaonaConfigStore.isStrictLocalOnly(appCtx)
        val cont = KaonaConfigStore.getContinuityConfig(appCtx)

        // If Strict Local is ON and no LAN/Tailscale PC is configured, use Android Offline SpeechRecognizer directly
        val hasLocalPcCandidate = cont.hasGateway && (
            isPrivateLanOrTailscaleHost(cont.host) || isPrivateLanOrTailscaleHost(cont.tailscaleUrl)
            )
        if (strictLocal && !hasLocalPcCandidate) {
            return startAndroidOfflineRecognizer(appCtx, targetApp, onLevels, onError)
        }

        // If Strict Local is ON and PC is configured, verify fast TCP reachability (450 ms);
        // if PC is asleep/away, gracefully fall back to Android Offline SpeechRecognizer!
        if (strictLocal && hasLocalPcCandidate) {
            // Start AudioRecord immediately so zero initial syllables are clipped,
            // and if PC turns out unreachable at stop-time we notify cleanly — OR if SpeechRecognizer is available,
            // check fast socket in background right now.
            worker.execute {
                val reachable = quickTcpCheck(cont)
                if (!reachable && activeRecording && !usingOfflineSpeechRecognizer) {
                    mainHandler.post {
                        if (activeRecording) {
                            stopRawAudioRecordQuietly()
                            startAndroidOfflineRecognizer(appCtx, targetApp, onLevels, onError)
                        }
                    }
                }
            }
        }

        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuf <= 0) {
            onError("Audio hardware unavailable")
            return false
        }

        return try {
            val rec = AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                max(minBuf * 2, 8192)
            )
            if (rec.state != AudioRecord.STATE_INITIALIZED) {
                rec.release()
                onError("Microphone initialization failed")
                return false
            }

            synchronized(pcmStream) {
                pcmStream.reset()
            }
            usingOfflineSpeechRecognizer = false
            rec.startRecording()
            audioRecord = rec
            activeRecording = true

            worker.execute {
                val shortBuf = ShortArray(512) // ~32 ms @ 16 kHz -> ~31 fps spectrum
                val byteChunk = ByteArray(1024)
                while (activeRecording && !usingOfflineSpeechRecognizer) {
                    val readShorts = try {
                        rec.read(shortBuf, 0, shortBuf.size)
                    } catch (_: Exception) {
                        -1
                    }
                    if (readShorts > 0) {
                        var bi = 0
                        for (i in 0 until readShorts) {
                            val s = shortBuf[i].toInt()
                            byteChunk[bi++] = (s and 0xFF).toByte()
                            byteChunk[bi++] = ((s shr 8) and 0xFF).toByte()
                        }
                        synchronized(pcmStream) {
                            pcmStream.write(byteChunk, 0, bi)
                        }
                        val bars = compute16BandLevels(shortBuf, readShorts)
                        mainHandler.post { onLevels(bars) }
                    }
                }
            }
            true
        } catch (se: SecurityException) {
            onError(KaonaI18n.t(appCtx, "perm_mic"))
            false
        } catch (e: Exception) {
            onError(e.message ?: "Microphone error")
            false
        }
    }

    private fun startAndroidOfflineRecognizer(
        appCtx: Context,
        targetApp: String,
        onLevels: (FloatArray) -> Unit,
        onError: (String) -> Unit
    ): Boolean {
        if (!SpeechRecognizer.isRecognitionAvailable(appCtx)) {
            onError("Offline SpeechRecognizer unavailable on device")
            return false
        }
        activeRecording = true
        usingOfflineSpeechRecognizer = true
        offlinePartialText = ""
        offlineTargetApp = targetApp
        offlineStartMs = System.currentTimeMillis()

        mainHandler.post {
            try {
                speechRecognizer?.destroy()
                val sr = SpeechRecognizer.createSpeechRecognizer(appCtx)
                speechRecognizer = sr
                sr.setRecognitionListener(object : RecognitionListener {
                    override fun onReadyForSpeech(params: Bundle?) {}
                    override fun onBeginningOfSpeech() {}
                    override fun onRmsChanged(rmsdB: Float) {
                        val norm = ((rmsdB + 2f) / 12f).coerceIn(0.08f, 1.0f)
                        val bars = FloatArray(16) { idx ->
                            val centerWeight = 1f - abs(idx - 7.5f) / 8.5f
                            val jitter = 0.78f + 0.28f * sin(System.currentTimeMillis() * 0.015 + idx * 0.7).toFloat()
                            (norm * (0.45f + 0.55f * centerWeight) * jitter).coerceIn(0.08f, 1.0f)
                        }
                        onLevels(bars)
                    }

                    override fun onBufferReceived(buffer: ByteArray?) {}
                    override fun onEndOfSpeech() {}
                    override fun onError(error: Int) {
                        val cb = offlineFinalCallback
                        offlineFinalCallback = null
                        activeRecording = false
                        usingOfflineSpeechRecognizer = false
                        val fallback = applyLocalKaonaRules(appCtx, offlinePartialText)
                        val elapsed = (System.currentTimeMillis() - offlineStartMs).toInt()
                        try {
                            sr.destroy()
                        } catch (_: Exception) {
                        }
                        speechRecognizer = null
                        if (cb != null) {
                            if (fallback.isNotBlank()) {
                                KaonaConfigStore.addHistory(appCtx, fallback, offlineTargetApp, "android-offline", elapsed)
                                cb(TranscriptionOutcome(true, fallback, "android-offline", elapsed))
                            } else {
                                cb(TranscriptionOutcome(false, "", "android-offline", elapsed, errorMessage = KaonaI18n.t(appCtx, "no_speech")))
                            }
                        }
                    }

                    override fun onResults(results: Bundle?) {
                        val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                        val raw = matches?.firstOrNull()?.trim().orEmpty().ifBlank { offlinePartialText }
                        val finalTxt = applyLocalKaonaRules(appCtx, raw)
                        val elapsed = (System.currentTimeMillis() - offlineStartMs).toInt()
                        val cb = offlineFinalCallback
                        offlineFinalCallback = null
                        activeRecording = false
                        usingOfflineSpeechRecognizer = false
                        try {
                            sr.destroy()
                        } catch (_: Exception) {
                        }
                        speechRecognizer = null
                        if (finalTxt.isNotBlank()) {
                            KaonaConfigStore.addHistory(appCtx, finalTxt, offlineTargetApp, "android-offline", elapsed)
                        }
                        cb?.invoke(
                            TranscriptionOutcome(
                                ok = finalTxt.isNotBlank(),
                                text = finalTxt,
                                routeUsed = "android-offline",
                                latencyMs = elapsed,
                                errorMessage = if (finalTxt.isBlank()) KaonaI18n.t(appCtx, "no_speech") else ""
                            )
                        )
                    }

                    override fun onPartialResults(partialResults: Bundle?) {
                        val p = partialResults?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            ?.firstOrNull()?.trim().orEmpty()
                        if (p.isNotBlank()) offlinePartialText = p
                    }

                    override fun onEvent(eventType: Int, params: Bundle?) {}
                })

                val langCode = KaonaI18n.resolveLocale(appCtx)
                val bcp47 = localeToBcp47(langCode)
                val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE, bcp47)
                    putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                    putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                }
                sr.startListening(intent)
            } catch (e: Exception) {
                activeRecording = false
                usingOfflineSpeechRecognizer = false
                onError(e.message ?: "Offline recognizer failed")
            }
        }
        return true
    }

    fun cancelRecording() {
        activeRecording = false
        offlineFinalCallback = null
        stopRawAudioRecordQuietly()
        if (usingOfflineSpeechRecognizer) {
            usingOfflineSpeechRecognizer = false
            mainHandler.post {
                try {
                    speechRecognizer?.cancel()
                    speechRecognizer?.destroy()
                } catch (_: Exception) {
                }
                speechRecognizer = null
            }
        }
        synchronized(pcmStream) {
            pcmStream.reset()
        }
    }

    private fun stopRawAudioRecordQuietly() {
        val rec = audioRecord
        audioRecord = null
        if (rec != null) {
            try {
                rec.stop()
            } catch (_: Exception) {
            }
            try {
                rec.release()
            } catch (_: Exception) {
            }
        }
    }

    /**
     * Stops active recording and routes audio through the configured Kaona Flow pipeline.
     */
    fun stopAndTranscribe(
        context: Context,
        targetApp: String,
        saveToHistory: Boolean = true,
        onComplete: (TranscriptionOutcome) -> Unit
    ) {
        val appCtx = context.applicationContext
        if (!activeRecording) {
            mainHandler.post {
                onComplete(TranscriptionOutcome(false, "", "none", 0, errorMessage = "Not recording"))
            }
            return
        }

        if (usingOfflineSpeechRecognizer) {
            offlineFinalCallback = onComplete
            mainHandler.post {
                try {
                    speechRecognizer?.stopListening()
                } catch (_: Exception) {
                    onComplete(TranscriptionOutcome(false, "", "android-offline", 0, errorMessage = "Recognizer error"))
                }
                // Safety timeout in case OEM recognizer doesn't fire onResults promptly
                mainHandler.postDelayed({
                    val pendingCb = offlineFinalCallback
                    if (pendingCb != null) {
                        offlineFinalCallback = null
                        activeRecording = false
                        usingOfflineSpeechRecognizer = false
                        val txt = applyLocalKaonaRules(appCtx, offlinePartialText)
                        val elapsed = (System.currentTimeMillis() - offlineStartMs).toInt()
                        try {
                            speechRecognizer?.destroy()
                        } catch (_: Exception) {
                        }
                        speechRecognizer = null
                        if (txt.isNotBlank() && saveToHistory) {
                            KaonaConfigStore.addHistory(appCtx, txt, targetApp, "android-offline", elapsed)
                        }
                        pendingCb(
                            TranscriptionOutcome(
                                ok = txt.isNotBlank(),
                                text = txt,
                                routeUsed = "android-offline",
                                latencyMs = elapsed,
                                errorMessage = if (txt.isBlank()) KaonaI18n.t(appCtx, "no_speech") else ""
                            )
                        )
                    }
                }, 3500L)
            }
            return
        }

        activeRecording = false
        stopRawAudioRecordQuietly()

        val pcmBytes: ByteArray
        synchronized(pcmStream) {
            pcmBytes = pcmStream.toByteArray()
            pcmStream.reset()
        }

        // Minimum ~0.15s of 16kHz 16-bit audio = 4800 bytes
        if (pcmBytes.size < 4000) {
            mainHandler.post {
                onComplete(
                    TranscriptionOutcome(
                        ok = false,
                        text = "",
                        routeUsed = "short",
                        latencyMs = 0,
                        errorMessage = KaonaI18n.t(appCtx, "no_speech")
                    )
                )
            }
            return
        }

        worker.execute {
            val t0 = System.currentTimeMillis()
            val wavBytes = buildWavHeader(pcmBytes, SAMPLE_RATE)
            val outcome = routeAndTranscribeBlocking(appCtx, wavBytes, targetApp, t0)
            if (outcome.ok && outcome.text.isNotBlank() && saveToHistory) {
                KaonaConfigStore.addHistory(
                    appCtx,
                    outcome.text,
                    targetApp,
                    outcome.routeUsed,
                    outcome.latencyMs
                )
            }
            mainHandler.post { onComplete(outcome) }
        }
    }

    private fun routeAndTranscribeBlocking(
        context: Context,
        wavBytes: ByteArray,
        targetApp: String,
        t0: Long
    ): TranscriptionOutcome {
        val strictLocal = KaonaConfigStore.isStrictLocalOnly(context)
        val routingMode = KaonaConfigStore.getRoutingMode(context)
        val cont = KaonaConfigStore.getContinuityConfig(context)
        val lang = KaonaI18n.resolveLocale(context)

        // 1. Strict Local Mode: ONLY private LAN / Tailscale ContinuityMic PC allowed here (zero cloud)
        if (strictLocal || routingMode == "strict_local") {
            val candidateUrls = buildPcCandidateUrls(cont, strictLocalOnly = true)
            for (baseUrl in candidateUrls) {
                val pcRes = transcribeViaPcGateway(context, baseUrl, cont, wavBytes, targetApp, lang, connectTimeoutMs = 2500)
                if (pcRes != null) return pcRes
            }
            return TranscriptionOutcome(
                ok = false,
                text = "",
                routeUsed = "strict_local",
                latencyMs = (System.currentTimeMillis() - t0).toInt(),
                errorMessage = "Strict Local: PC LAN unreachable"
            )
        }

        // 2. Hybrid Auto Mode: try PC ContinuityMic Gateway first (1500 ms fast connect timeout), then Cloud AI
        if (routingMode == "auto_hybrid" && cont.hasGateway) {
            val candidateUrls = buildPcCandidateUrls(cont, strictLocalOnly = false)
            for (baseUrl in candidateUrls) {
                val pcRes = transcribeViaPcGateway(context, baseUrl, cont, wavBytes, targetApp, lang, connectTimeoutMs = 1500)
                if (pcRes != null && (pcRes.ok || pcRes.deliveredToPc)) {
                    return pcRes
                }
                // Pairing revoked on the PC (and forgotten here): no other address to try.
                if (pcRes?.routeUsed == "pc:unpaired") break
            }
        }

        // 3. Standalone Autonomous Mobile Cloud AI (Gemini -> Groq Whisper -> OpenAI Whisper)
        return transcribeViaAutonomousCloudAi(context, wavBytes, lang, t0)
    }

    private fun buildPcCandidateUrls(
        cont: KaonaConfigStore.ContinuityConfig,
        strictLocalOnly: Boolean
    ): List<String> {
        val urls = mutableListOf<String>()
        val primary = cont.buildBaseUrl()
        if (primary.isNotBlank()) {
            if (!strictLocalOnly || isPrivateLanOrTailscaleHost(primary)) {
                urls.add(primary)
            }
        }
        val ts = cont.tailscaleUrl.trim().removeSuffix("/")
        if (ts.isNotBlank() && !urls.contains(ts)) {
            if (!strictLocalOnly || isPrivateLanOrTailscaleHost(ts)) {
                urls.add(ts)
            }
        }
        // Cleartext only to a private / Tailscale PC (see network_security_config.xml).
        // With a v3 pairing, https:// only (pinned), never a fallback to plain HTTP.
        return urls.filter {
            KaonaConfigStore.isCleartextAllowed(it) && (!cont.secure || it.startsWith("https://", ignoreCase = true))
        }
    }

    // --- Gateway requests: v3 (pinned TLS, KAONA-HMAC-V2, signed replies) or v1 (psk) ---

    /** Credentials for one request to the gateway. [v3] null = old v1 pairing (psk). */
    private class GatewayAuth(val v3: KaonaConfigStore.GatewayV3?, val psk: String) {
        val secret: String get() = v3?.secret ?: psk
        val deviceId: String? get() = v3?.deviceId
    }

    /** Null when the config announces v3 but its secret cannot be read (pairing then forgotten). */
    private fun gatewayAuth(context: Context, cont: KaonaConfigStore.ContinuityConfig): GatewayAuth? {
        if (!cont.secure) return GatewayAuth(null, cont.token)
        val v3 = KaonaConfigStore.getGatewayV3(context) ?: return null
        return GatewayAuth(v3, "")
    }

    /** Opens [url]; in v3 the connection is pinned on the PC's certificate (throws if not https). */
    private fun openGatewayConnection(url: String, auth: GatewayAuth): HttpURLConnection {
        val conn = URL(url).openConnection() as HttpURLConnection
        val v3 = auth.v3 ?: return conn
        try {
            KaonaGatewayTls.pin(conn, v3.fingerprint)
        } catch (e: Exception) {
            conn.disconnect()
            throw e
        }
        return conn
    }

    /**
     * [body]: raw 2xx body, only once its signature is verified; null otherwise.
     * [unpaired]: the PC no longer knows this phone (v3 pairing forgotten here).
     */
    private class GatewayReply(val status: Int, val body: ByteArray?, val unpaired: Boolean, val detail: String)

    private val UNPAIRED_REASONS = setOf("unknown_device", "pairing_upgrade_required")

    /** Reads the reply and checks its signature BEFORE anything uses its content. */
    private fun readGatewayReply(
        context: Context,
        conn: HttpURLConnection,
        nonce: String?,
        auth: GatewayAuth
    ): GatewayReply {
        val status = conn.responseCode
        if (status in 200..299) {
            val raw = conn.inputStream.use { it.readBytes() }
            if (!KaonaGatewaySigner.verifyResponse(conn, raw, nonce, auth.secret, auth.deviceId)) {
                return GatewayReply(status, null, false, "")
            }
            return GatewayReply(status, raw, false, "")
        }
        // Errors (401, 413, 429...) are not signed: read only for their reason.
        val err = try {
            conn.errorStream?.use { it.readBytes() }
        } catch (_: Exception) {
            null
        }
        val json = try {
            if (err != null) JSONObject(String(err, Charsets.UTF_8)) else null
        } catch (_: Exception) {
            null
        }
        val reason = json?.optString("reason", "").orEmpty()
        val detail = json?.optString("detail", "").orEmpty().take(300)
        val unpaired = auth.v3 != null && status == 401 && reason in UNPAIRED_REASONS
        if (unpaired) {
            // Device revoked on the PC, or old pairing: forget the v3 pairing and its addresses.
            KaonaConfigStore.clearGatewayV3(context)
            // Shown in every routing mode (auto_hybrid falls back to the cloud silently otherwise).
            val appCtx = context.applicationContext
            val text = detail.ifBlank { KaonaI18n.t(appCtx, "pair_v3_repair") }
            mainHandler.post { android.widget.Toast.makeText(appCtx, text, android.widget.Toast.LENGTH_LONG).show() }
        }
        return GatewayReply(status, null, unpaired, detail)
    }

    private fun quickTcpCheck(cont: KaonaConfigStore.ContinuityConfig): Boolean {
        val urls = buildPcCandidateUrls(cont, strictLocalOnly = true)
        for (u in urls) {
            try {
                val parsed = Uri.parse(u)
                val h = parsed.host ?: continue
                val p = if (parsed.port > 0) parsed.port else cont.port
                Socket().use { sock ->
                    sock.connect(InetSocketAddress(h, p), 450)
                    return true
                }
            } catch (_: Exception) {
            }
        }
        return false
    }

    fun pingPcGateway(context: Context, onResult: (Boolean, String) -> Unit) {
        val appCtx = context.applicationContext
        val cont = KaonaConfigStore.getContinuityConfig(appCtx)
        val strictLocal = KaonaConfigStore.isStrictLocalOnly(appCtx)
        val urls = buildPcCandidateUrls(cont, strictLocal)
        if (urls.isEmpty()) {
            mainHandler.post { onResult(false, "No PC IP/Host configured") }
            return
        }
        worker.execute {
            // v3: GET /api/health over the pinned session, so the ping also proves
            // this is the paired PC. v1: bare TCP connect, as before.
            val v3 = if (cont.secure) KaonaConfigStore.getGatewayV3(appCtx) else null
            for (base in urls) {
                val start = System.currentTimeMillis()
                try {
                    if (v3 != null) {
                        val c = URL("$base/api/health").openConnection() as HttpURLConnection
                        try {
                            KaonaGatewayTls.pin(c, v3.fingerprint)
                            c.connectTimeout = 1800
                            c.readTimeout = 3000
                            if (c.responseCode != 200) throw java.io.IOException("health HTTP ${c.responseCode}")
                        } finally {
                            c.disconnect()
                        }
                    } else {
                        val parsed = Uri.parse(base)
                        val h = parsed.host.orEmpty()
                        val p = if (parsed.port > 0) parsed.port else cont.port
                        Socket().use { s ->
                            s.connect(InetSocketAddress(h, p), 1800)
                        }
                    }
                    val ms = System.currentTimeMillis() - start
                    mainHandler.post {
                        onResult(true, "✓ Reachable at $base (${ms} ms)")
                    }
                    return@execute
                } catch (_: Exception) {
                }
            }
            mainHandler.post {
                onResult(false, "✕ Unreachable (${urls.first()})")
            }
        }
    }

    private fun transcribeViaPcGateway(
        context: Context,
        baseUrl: String,
        cont: KaonaConfigStore.ContinuityConfig,
        wavBytes: ByteArray,
        targetApp: String,
        lang: String,
        connectTimeoutMs: Int
    ): TranscriptionOutcome? {
        val t0 = System.currentTimeMillis()
        val b64 = Base64.encodeToString(wavBytes, Base64.NO_WRAP)
        val action = cont.continuityAction

        val routePath = if (action == "inject_pc" || action == "save_note") {
            "/api/mobile/continuity"
        } else {
            "/api/mobile/transcribe"
        }
        val endpoint = "$baseUrl$routePath"

        val payload = if (action == "inject_pc" || action == "save_note") {
            JSONObject()
                .put("audio_base64", b64)
                .put("audio_wav_base64", b64)
                .put("filename", "android.wav")
                .put("action", action)
                .put("language", lang)
        } else {
            JSONObject()
                .put("audio_wav_base64", b64)
                .put("audio_base64", b64)
                .put("app_name", targetApp)
                .put("device_name", "Kaona Flow · Android")
                .put("language", lang)
        }

        val bodyBytes = payload.toString().toByteArray(Charsets.UTF_8)
        val auth = gatewayAuth(context, cont) ?: return null
        var conn: HttpURLConnection? = null
        return try {
            var nonce: String? = null
            conn = openGatewayConnection(endpoint, auth).apply {
                requestMethod = "POST"
                connectTimeout = connectTimeoutMs
                readTimeout = 28000
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
                nonce = KaonaGatewaySigner.sign(this, auth.secret, routePath, bodyBytes, auth.deviceId)
            }
            conn.outputStream.use { it.write(bodyBytes) }
            // Raw body, signature verified before any text is used.
            val reply = readGatewayReply(context, conn, nonce, auth)
            val raw = reply.body
            if (raw == null) {
                if (reply.unpaired) {
                    return TranscriptionOutcome(
                        ok = false,
                        text = "",
                        routeUsed = "pc:unpaired",
                        latencyMs = (System.currentTimeMillis() - t0).toInt(),
                        errorMessage = reply.detail.ifBlank { KaonaI18n.t(context, "pair_v3_repair") }
                    )
                }
                return null
            }
            val respStr = String(raw, Charsets.UTF_8)
            val json = JSONObject(respStr)
            val rawText = json.optString("polished_text", "")
                .ifBlank { json.optString("final_text", "") }
                .ifBlank { json.optString("raw_text", "") }
                .ifBlank { json.optString("text", "") }
            val cleaned = applyLocalKaonaRules(context, rawText)
            val latency = json.optInt("total_latency_ms", (System.currentTimeMillis() - t0).toInt())

            if (action == "inject_pc" || action == "save_note") {
                TranscriptionOutcome(
                    ok = true,
                    text = cleaned,
                    routeUsed = "pc:$action",
                    latencyMs = latency,
                    deliveredToPc = true
                )
            } else {
                TranscriptionOutcome(
                    ok = cleaned.isNotBlank(),
                    text = cleaned,
                    routeUsed = "pc:continuity",
                    latencyMs = latency,
                    errorMessage = if (cleaned.isBlank()) KaonaI18n.t(context, "no_speech") else ""
                )
            }
        } catch (_: Exception) {
            null
        } finally {
            conn?.disconnect()
        }
    }

    private fun transcribeViaAutonomousCloudAi(
        context: Context,
        wavBytes: ByteArray,
        lang: String,
        t0: Long
    ): TranscriptionOutcome {
        // Hard guard: never invoke any external cloud host when Strict Local is enabled
        if (KaonaConfigStore.isStrictLocalOnly(context)) {
            return TranscriptionOutcome(
                ok = false,
                text = "",
                routeUsed = "strict_local",
                latencyMs = 0,
                errorMessage = "Blocked by 100% Strict Local Shield"
            )
        }

        val geminiKey = KaonaConfigStore.getApiKey(context, "gemini")
        val groqKey = KaonaConfigStore.getApiKey(context, "groq")
        val openaiKey = KaonaConfigStore.getApiKey(context, "openai")

        val dictHints = buildVocabularyHintString(context)

        if (geminiKey.isNotBlank()) {
            val res = transcribeWithGemini(context, geminiKey, wavBytes, lang, dictHints, t0)
            if (res.ok || (groqKey.isBlank() && openaiKey.isBlank())) return res
        }
        if (groqKey.isNotBlank()) {
            val res = transcribeWithMultipartWhisper(
                context = context,
                endpoint = "https://api.groq.com/openai/v1/audio/transcriptions",
                apiKey = groqKey,
                model = "whisper-large-v3-turbo",
                routeLabel = "cloud:groq",
                wavBytes = wavBytes,
                lang = lang,
                dictHints = dictHints,
                t0 = t0
            )
            if (res.ok || openaiKey.isBlank()) return res
        }
        if (openaiKey.isNotBlank()) {
            return transcribeWithMultipartWhisper(
                context = context,
                endpoint = "https://api.openai.com/v1/audio/transcriptions",  // /openai/ est le préfixe de Groq, pas d'OpenAI
                apiKey = openaiKey,
                model = "whisper-1",
                routeLabel = "cloud:openai",
                wavBytes = wavBytes,
                lang = lang,
                dictHints = dictHints,
                t0 = t0
            )
        }

        return TranscriptionOutcome(
            ok = false,
            text = "",
            routeUsed = "unconfigured",
            latencyMs = (System.currentTimeMillis() - t0).toInt(),
            errorMessage = "Configure PC Gateway or Gemini/Groq/OpenAI key in Settings"
        )
    }

    private fun buildVocabularyHintString(context: Context): String {
        val terms = LinkedHashSet<String>()
        terms.addAll(
            listOf(
                "Kaona Flow",
                "Kaona Files",
                "Kaona Lens",
                "Kaona Studio",
                "Kaona Frame",
                "Kaona Player",
                "Kaona Capture",
                "Kaona Wheel",
                "Kaona Clipboard",
                "Uppwind",
                "Uppwind Studio",
                "Claude Code",
                "Antigravity"
            )
        )
        for ((_, corr) in KaonaConfigStore.getDictionary(context)) {
            if (corr.isNotBlank()) terms.add(corr)
        }
        return terms.take(40).joinToString(", ")
    }

    private fun transcribeWithGemini(
        context: Context,
        apiKey: String,
        wavBytes: ByteArray,
        lang: String,
        dictHints: String,
        t0: Long
    ): TranscriptionOutcome {
        val model = KaonaConfigStore.getGeminiModel(context)
        // La clé passe dans l'en-tête x-goog-api-key, jamais dans l'URL.
        val url = "https://generativelanguage.googleapis.com/v1beta/models/${Uri.encode(model)}:generateContent"
        val b64 = Base64.encodeToString(wavBytes, Base64.NO_WRAP)

        val prompt = buildString {
            append("Transcribe the spoken audio faithfully with clean punctuation and capitalization. ")
            append("Output ONLY the final transcribed text, with zero commentary, quotes, or markdown. ")
            append("If the audio contains only silence or background noise with no speech, output an empty string. ")
            append("Preferred interface language hint: $lang (keep whichever language is actually spoken). ")
            append("Preferred spelling for proper nouns and domains: $dictHints.")
        }

        val parts = JSONArray()
            .put(
                JSONObject().put(
                    "inline_data",
                    JSONObject()
                        .put("mime_type", "audio/wav")
                        .put("data", b64)
                )
            )
            .put(JSONObject().put("text", prompt))

        val body = JSONObject()
            .put("contents", JSONArray().put(JSONObject().put("parts", parts)))
            .put(
                "generationConfig",
                JSONObject()
                    .put("temperature", 0.1)
                    .put("maxOutputTokens", 1024)
            )

        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(url).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 8000
                readTimeout = 28000
                doOutput = true
                setRequestProperty("Content-Type", "application/json; charset=utf-8")
                setRequestProperty("x-goog-api-key", apiKey)
            }
            conn.outputStream.use { it.write(body.toString().toByteArray(Charsets.UTF_8)) }
            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val respText = stream?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
            if (code !in 200..299) {
                return TranscriptionOutcome(
                    ok = false,
                    text = "",
                    routeUsed = "cloud:gemini",
                    latencyMs = (System.currentTimeMillis() - t0).toInt(),
                    errorMessage = "Gemini HTTP $code"
                )
            }
            val json = JSONObject(respText)
            val rawOut = json.optJSONArray("candidates")
                ?.optJSONObject(0)
                ?.optJSONObject("content")
                ?.optJSONArray("parts")
                ?.optJSONObject(0)
                ?.optString("text", "")
                .orEmpty()
                .trim()

            val cleaned = applyLocalKaonaRules(context, rawOut)
            val elapsed = (System.currentTimeMillis() - t0).toInt()
            TranscriptionOutcome(
                ok = cleaned.isNotBlank(),
                text = cleaned,
                routeUsed = "cloud:gemini",
                latencyMs = elapsed,
                errorMessage = if (cleaned.isBlank()) KaonaI18n.t(context, "no_speech") else ""
            )
        } catch (e: Exception) {
            TranscriptionOutcome(
                ok = false,
                text = "",
                routeUsed = "cloud:gemini",
                latencyMs = (System.currentTimeMillis() - t0).toInt(),
                errorMessage = e.message ?: "Gemini network error"
            )
        } finally {
            conn?.disconnect()
        }
    }

    private fun transcribeWithMultipartWhisper(
        context: Context,
        endpoint: String,
        apiKey: String,
        model: String,
        routeLabel: String,
        wavBytes: ByteArray,
        lang: String,
        dictHints: String,
        t0: Long
    ): TranscriptionOutcome {
        val boundary = "----KaonaBoundary${UUID.randomUUID().toString().replace("-", "")}"
        val crlf = "\r\n"
        var conn: HttpURLConnection? = null
        return try {
            conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                requestMethod = "POST"
                connectTimeout = 8000
                readTimeout = 28000
                doOutput = true
                setRequestProperty("Authorization", "Bearer $apiKey")
                setRequestProperty("Content-Type", "multipart/form-data; boundary=$boundary")
            }

            DataOutputStream(conn.outputStream).use { dos ->
                fun writeField(name: String, value: String) {
                    dos.writeBytes("--$boundary$crlf")
                    dos.writeBytes("Content-Disposition: form-data; name=\"$name\"$crlf$crlf")
                    dos.write(value.toByteArray(Charsets.UTF_8))
                    dos.writeBytes(crlf)
                }

                writeField("model", model)
                writeField("response_format", "json")
                if (dictHints.isNotBlank()) {
                    writeField("prompt", dictHints)
                }
                if (lang.length == 2) {
                    writeField("language", lang)
                }

                dos.writeBytes("--$boundary$crlf")
                dos.writeBytes("Content-Disposition: form-data; name=\"file\"; filename=\"android.wav\"$crlf")
                dos.writeBytes("Content-Type: audio/wav$crlf$crlf")
                dos.write(wavBytes)
                dos.writeBytes(crlf)
                dos.writeBytes("--$boundary--$crlf")
                dos.flush()
            }

            val code = conn.responseCode
            val stream = if (code in 200..299) conn.inputStream else conn.errorStream
            val respText = stream?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
            if (code !in 200..299) {
                return TranscriptionOutcome(
                    ok = false,
                    text = "",
                    routeUsed = routeLabel,
                    latencyMs = (System.currentTimeMillis() - t0).toInt(),
                    errorMessage = "$routeLabel HTTP $code"
                )
            }
            val json = JSONObject(respText)
            val rawOut = json.optString("text", "").trim()
            val cleaned = applyLocalKaonaRules(context, rawOut)
            val elapsed = (System.currentTimeMillis() - t0).toInt()
            TranscriptionOutcome(
                ok = cleaned.isNotBlank(),
                text = cleaned,
                routeUsed = routeLabel,
                latencyMs = elapsed,
                errorMessage = if (cleaned.isBlank()) KaonaI18n.t(context, "no_speech") else ""
            )
        } catch (e: Exception) {
            TranscriptionOutcome(
                ok = false,
                text = "",
                routeUsed = routeLabel,
                latencyMs = (System.currentTimeMillis() - t0).toInt(),
                errorMessage = e.message ?: "Whisper network error"
            )
        } finally {
            conn?.disconnect()
        }
    }

    // --- Deterministic Kaona Rules, Domains, Proper Nouns & Snippets ---

    fun applyLocalKaonaRules(context: Context, rawText: String): String {
        var out = rawText.trim()
        if (out.isEmpty()) return ""

        // 0. Voice Snippet trigger expansion
        val snippets = KaonaConfigStore.getSnippets(context)
        if (snippets.isNotEmpty()) {
            val bare = out.trim { it.isWhitespace() || it in ".,!?;:\"'«»" }
            for (snip in snippets) {
                if (bare.equals(snip.trigger.trim(), ignoreCase = true)) {
                    return snip.expansion
                }
            }
            for (snip in snippets.sortedByDescending { it.trigger.length }) {
                val esc = Regex.escape(snip.trigger.trim())
                val inlineTrigger = Regex("""(?i)\b(?:insérer|insert|snippet)\s+$esc\b""")
                if (inlineTrigger.containsMatchIn(out)) {
                    out = inlineTrigger.replace(out, Regex.escapeReplacement(snip.expansion))
                }
            }
        }

        // 2. URL/dot-safe proper noun corrections
        val rules = listOf(
            Regex("""(?i)(?<![/\._\-\w])(?:Upwind|Up\s+Wind|Eupwind|Opwind|Appwind)\s+Studio(?![.\-_\w])""") to "Uppwind Studio",
            Regex("""(?i)(?<![/\._\-\w])(?:Upwind|Up\s+Wind|Eupwind|Opwind|Appwind)\s+Link(?![.\-_\w])""") to "Uppwind Link",
            Regex("""(?i)(?<![/\._\-\w])(?:Upwind|Up\s+Wind|Eupwind|Opwind|Appwind)\s+OS(?![.\-_\w])""") to "Uppwind OS",
            Regex("""(?i)(?<![/\._\-\w])(?:Upwind|Up\s+Wind|Eupwind|Opwind|Appwind)(?![.\-_\w])""") to "Uppwind",
            // Suite Kaona (fiches 02 et 05) : chaque nom garde le sien. « Kaona Files » (ex-PDF) ne
            // doit jamais devenir « Kaona Lens » (l'app photo iOS), ni l'inverse.
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+(?:Flow|Flot|Flo)\b""") to "Kaona Flow",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+(?:Speech|Speach|Spitch)\b""") to "Kaona Speech",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+(?:Files|File|Fils|Phile|Philes|PDF)\b""") to "Kaona Files",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+(?:Lens|Lense|Lenz)\b""") to "Kaona Lens",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+Studio\b""") to "Kaona Studio",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+Frame\b""") to "Kaona Frame",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+Player\b""") to "Kaona Player",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+Capture\b""") to "Kaona Capture",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+Wheel\b""") to "Kaona Wheel",
            Regex("""(?i)\b(?:Kona|Carina|Kahona|Kaona)\s+Clipboard\b""") to "Kaona Clipboard",
            Regex("""(?i)\b(?:Cloud\s+Code|Claude\s+Code)\b""") to "Claude Code",
            Regex("""(?i)\b(?:anti-gravité|anti-gravity|anti\s+gravity)\b""") to "Antigravity"
        )
        for ((rx, repl) in rules) {
            out = rx.replace(out, repl)
        }

        // 3. Apply user custom dictionary entries (sorted longest-first)
        val dict = KaonaConfigStore.getDictionary(context)
        val sortedKeys = dict.keys.sortedByDescending { it.length }
        for (k in sortedKeys) {
            val repl = dict[k]?.ifBlank { k } ?: continue
            val esc = Regex.escape(k)
            val pat = if (k.contains(".")) {
                Regex("""(?i)(?<![/\_\-\w])$esc(?![_\-\w])""")
            } else {
                Regex("""(?i)(?<![/\._\-\w])$esc(?![.\-_\w])""")
            }
            out = pat.replace(out, Regex.escapeReplacement(repl))
        }

        return out
    }

    // --- Post-Dictation Auto-Learn Diff Detector ---

    fun detectAutoLearnCandidate(
        context: Context,
        originalDictatedText: String,
        editedRegionText: String
    ): Pair<String, String>? {
        val origToks = originalDictatedText.split(Regex("""\s+"""))
            .map { cleanToken(it) }
            .filter { it.isNotEmpty() }
        val currToks = editedRegionText.split(Regex("""\s+"""))
            .map { cleanToken(it) }
            .filter { it.isNotEmpty() }

        if (origToks.isEmpty() || currToks.isEmpty() || origToks == currToks) return null

        var p = 0
        while (p < origToks.size && p < currToks.size && origToks[p] == currToks[p]) p++
        var s = 0
        while (
            s < origToks.size - p &&
            s < currToks.size - p &&
            origToks[origToks.size - 1 - s] == currToks[currToks.size - 1 - s]
        ) {
            s++
        }

        val origMid = origToks.subList(p, origToks.size - s)
        val currMid = currToks.subList(p, currToks.size - s)
        if (origMid.isEmpty() || currMid.isEmpty() || currMid.size > 2) return null

        val corr = currMid.joinToString(" ")
        val maxOrig = if (corr.contains('.') && currMid.size == 1) 4 else 2
        if (origMid.size > maxOrig) return null

        val orig = origMid.joinToString(" ")
        if (orig.length !in 3..64 || corr.length !in 3..64 || orig == corr) return null
        if (dismissedAutoLearnOriginals.contains(orig.lowercase(Locale.ROOT))) return null
        if (orig.lowercase(Locale.ROOT).startsWith(corr.lowercase(Locale.ROOT)) && corr.length < orig.length) {
            return null
        }

        if (orig.contains('.') || corr.contains('.')) {
            val parts = corr.split('.')
            val tld = parts.lastOrNull().orEmpty()
            if (parts.size < 2 || tld.length !in 2..10 || !tld.all { it.isLetter() }) return null
        }
        if (isOrdinaryFrenchInflection(orig, corr)) return null
        if (levenshteinRatio(orig.replace(" point ", ".").replace(" dot ", "."), corr) < 0.48) return null

        val dict = KaonaConfigStore.getDictionary(context)
        if (dict[orig] == corr) return null

        return orig to corr
    }

    fun dismissAutoLearnCandidate(orig: String) {
        dismissedAutoLearnOriginals.add(orig.lowercase(Locale.ROOT))
    }

    fun acceptAutoLearnCandidate(context: Context, orig: String, corr: String) {
        val appCtx = context.applicationContext
        KaonaConfigStore.putDictionaryEntry(appCtx, orig, corr)

        // Sync to paired PC ContinuityMic Gateway if configured
        val cont = KaonaConfigStore.getContinuityConfig(appCtx)
        val strictLocal = KaonaConfigStore.isStrictLocalOnly(appCtx)
        val urls = buildPcCandidateUrls(cont, strictLocal)
        if (urls.isNotEmpty()) {
            worker.execute {
                // Keystore read off the main thread.
                val auth = gatewayAuth(appCtx, cont) ?: return@execute
                val body = JSONObject()
                    .put("word", orig)
                    .put("replacement", corr)
                    .put("category", "auto_learn")
                val bodyBytes = body.toString().toByteArray(Charsets.UTF_8)
                for (base in urls) {
                    var conn: HttpURLConnection? = null
                    try {
                        var nonce: String? = null
                        conn = openGatewayConnection("$base/api/mobile/dictionary", auth).apply {
                            requestMethod = "POST"
                            connectTimeout = 3000
                            readTimeout = 5000
                            doOutput = true
                            setRequestProperty("Content-Type", "application/json; charset=utf-8")
                            // Signée à chaque tentative : un nonce n'est jamais réutilisé.
                            nonce = KaonaGatewaySigner.sign(this, auth.secret, "/api/mobile/dictionary", bodyBytes, auth.deviceId)
                        }
                        conn.outputStream.use { it.write(bodyBytes) }
                        // Success only once the reply's signature is verified.
                        val reply = readGatewayReply(appCtx, conn, nonce, auth)
                        if (reply.body != null || reply.unpaired) break
                    } catch (_: Exception) {
                    } finally {
                        conn?.disconnect()
                    }
                }
            }
        }

        // Push to Kaona ID Cloud Vault (automatically skipped if strictLocalOnly)
        KaonaIdClient.pushSingleDictionaryEntryAsync(appCtx, orig, corr)
    }

    private fun cleanToken(raw: String): String {
        var t = raw.trim { it.isWhitespace() || it in ".,!?;:()[]{}\"'«»" }
        val low = t.lowercase(Locale.ROOT)
        if (low.startsWith("https://")) t = t.substring(8)
        else if (low.startsWith("http://")) t = t.substring(7)
        val slash = t.indexOf('/')
        if (slash > 0 && t.substring(0, slash).contains('.')) {
            t = t.substring(0, slash)
        }
        return t.trim { it in ".,!?;:" }
    }

    private fun levenshteinRatio(a: String, b: String): Double {
        val s1 = a.lowercase(Locale.ROOT)
        val s2 = b.lowercase(Locale.ROOT)
        if (s1 == s2) return 1.0
        if (s1.isEmpty() || s2.isEmpty()) return 0.0
        var prev = IntArray(s2.length + 1) { it }
        var curr = IntArray(s2.length + 1)
        for (i in 1..s1.length) {
            curr[0] = i
            for (j in 1..s2.length) {
                val cost = if (s1[i - 1] == s2[j - 1]) 0 else 1
                curr[j] = min(min(prev[j] + 1, curr[j - 1] + 1), prev[j - 1] + cost)
            }
            val tmp = prev
            prev = curr
            curr = tmp
        }
        return max(0.0, 1.0 - prev[s2.length].toDouble() / max(s1.length, s2.length).toDouble())
    }

    private fun isOrdinaryFrenchInflection(orig: String, corr: String): Boolean {
        if (orig.contains('.') || corr.contains('.')) return false
        if (orig.any { it.isUpperCase() } || corr.any { it.isUpperCase() }) return false
        val a = orig.lowercase(Locale.ROOT)
        val b = corr.lowercase(Locale.ROOT)
        for (suf in listOf("s", "x", "e", "es", "nt")) {
            if (a + suf == b || b + suf == a) return true
        }
        for ((sa, sb) in listOf("é" to "er", "é" to "ée", "é" to "és", "é" to "ées", "er" to "ez")) {
            if (a.endsWith(sa) && a.dropLast(sa.length) + sb == b) return true
            if (b.endsWith(sa) && b.dropLast(sa.length) + sb == a) return true
        }
        return false
    }

    // --- 16-Bar Real-Time Voice Spectrum & RIFF WAV Encoder ---

    private val bandFreqsHz = floatArrayOf(
        110f, 165f, 235f, 320f, 430f, 570f, 750f, 980f,
        1280f, 1650f, 2100f, 2650f, 3300f, 4100f, 5100f, 6400f
    )

    private fun compute16BandLevels(samples: ShortArray, count: Int): FloatArray {
        val out = FloatArray(16)
        if (count <= 0) return out
        val n = min(count, 256)
        var sumSq = 0.0
        for (i in 0 until count) {
            val v = samples[i] / 32768.0
            sumSq += v * v
        }
        val rms = sqrt(sumSq / count).toFloat()

        // Goertzel-style 16-band energy across vocal frequencies (110 Hz .. 6400 Hz)
        for (b in 0 until 16) {
            val omega = (2.0 * Math.PI * bandFreqsHz[b] / SAMPLE_RATE)
            val coeff = (2.0 * cos(omega)).toFloat()
            var s1 = 0f
            var s2 = 0f
            for (i in 0 until n) {
                val x = samples[i] / 32768f
                val s0 = x + coeff * s1 - s2
                s2 = s1
                s1 = s0
            }
            val power = max(0f, s1 * s1 + s2 * s2 - coeff * s1 * s2)
            val mag = sqrt(power) / (n * 0.16f)
            val mixed = mag * 0.72f + rms * 1.45f
            out[b] = (0.08f + mixed * 1.35f).coerceIn(0.08f, 1.0f)
        }
        return out
    }

    fun buildWavHeader(pcmData: ByteArray, sampleRate: Int): ByteArray {
        val out = ByteArrayOutputStream(44 + pcmData.size)
        val dos = DataOutputStream(out)
        val byteRate = sampleRate * 2
        dos.writeBytes("RIFF")
        dos.writeInt(Integer.reverseBytes(36 + pcmData.size))
        dos.writeBytes("WAVEfmt ")
        dos.writeInt(Integer.reverseBytes(16))
        dos.writeShort(java.lang.Short.reverseBytes(1.toShort()).toInt())
        dos.writeShort(java.lang.Short.reverseBytes(1.toShort()).toInt())
        dos.writeInt(Integer.reverseBytes(sampleRate))
        dos.writeInt(Integer.reverseBytes(byteRate))
        dos.writeShort(java.lang.Short.reverseBytes(2.toShort()).toInt())
        dos.writeShort(java.lang.Short.reverseBytes(16.toShort()).toInt())
        dos.writeBytes("data")
        dos.writeInt(Integer.reverseBytes(pcmData.size))
        dos.write(pcmData)
        return out.toByteArray()
    }

    private fun localeToBcp47(code: String): String = when (code) {
        "fr" -> "fr-FR"
        "es" -> "es-ES"
        "de" -> "de-DE"
        "it" -> "it-IT"
        "pt" -> "pt-PT"
        "nl" -> "nl-NL"
        "pl" -> "pl-PL"
        "tr" -> "tr-TR"
        "ru" -> "ru-RU"
        "ar" -> "ar-SA"
        "sv" -> "sv-SE"
        "ja" -> "ja-JP"
        "ko" -> "ko-KR"
        "zh" -> "zh-CN"
        else -> "en-US"
    }
}
