package fr.lucasmoreau.kaonaspeech

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.widget.Toast

/**
 * Receives `ACTION_SEND` / `ACTION_SEND_MULTIPLE` from the share sheet (Kaona Clipboard v1).
 * - A shared pairing link (`https://os.lucasmoreau.fr/clip#key=…`) pairs the phone, after a
 *   confirmation.
 * - Anything else (text, images, videos, files) is sent to the relay after a confirmation, then
 *   the desktop imports it.
 * Nothing is sent in 100 % Local mode, nor before pairing.
 */
class KaonaClipboardShareActivity : Activity() {

    private val main = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val intent = intent
        if (intent == null || (intent.action != Intent.ACTION_SEND && intent.action != Intent.ACTION_SEND_MULTIPLE)) {
            finish()
            return
        }
        val text = intent.getStringExtra(Intent.EXTRA_TEXT)
        val pairingKey = KaonaClipboard.parsePairingKey(text)
        if (pairingKey != null) {
            confirmPairing(pairingKey)
            return
        }
        if (KaonaConfigStore.isStrictLocalOnly(this)) {
            toastAndFinish(KaonaClipboard.t(this, "strict"))
            return
        }
        val syncKey = KaonaClipboard.loadSyncKey(this)
        if (syncKey == null) {
            toastAndFinish(KaonaClipboard.t(this, "need_pair"))
            return
        }
        val uris = sharedUris(intent).take(KaonaClipboard.MAX_ITEMS)
        val count = if (uris.isNotEmpty()) uris.size else if (!text.isNullOrBlank()) 1 else 0
        if (count == 0) {
            toastAndFinish(KaonaClipboard.t(this, "nothing"))
            return
        }
        dialog()
            .setTitle(KaonaClipboard.t(this, "title"))
            .setMessage(KaonaClipboard.t(this, "send_confirm").format(count))
            .setPositiveButton(KaonaClipboard.t(this, "send_btn")) { _, _ -> send(syncKey, text, uris) }
            .setNegativeButton(KaonaClipboard.t(this, "cancel")) { _, _ -> finish() }
            .setOnCancelListener { finish() }
            .show()
    }

    private fun confirmPairing(key: String) {
        dialog()
            .setTitle(KaonaClipboard.t(this, "title"))
            .setMessage(KaonaClipboardPairingPrompt.message(this, key))
            .setPositiveButton(KaonaClipboard.t(this, "pair_btn")) { _, _ ->
                val ok = KaonaClipboard.saveSyncKey(this, key)
                toastAndFinish(KaonaClipboard.t(this, if (ok) "pair_ok" else "pair_invalid"))
            }
            .setNegativeButton(KaonaClipboard.t(this, "cancel")) { _, _ -> finish() }
            .setOnCancelListener { finish() }
            .show()
    }

    private fun send(syncKey: String, text: String?, uris: List<Uri>) {
        Toast.makeText(this, KaonaClipboard.t(this, "sending"), Toast.LENGTH_SHORT).show()
        val appContext = applicationContext
        Thread {
            var sent = 0
            val errors = mutableListOf<String>()
            if (uris.isEmpty()) {
                val err = KaonaClipboard.upload(syncKey, KaonaClipboard.Item(text = text))
                if (err == null) sent++ else errors += err
            } else {
                for (uri in uris) {
                    val item = readItem(uri)
                    when {
                        item == null -> errors += "?"
                        item.bytes == null -> errors += KaonaClipboard.t(appContext, "too_big").format(item.fileName ?: "")
                        else -> {
                            val err = KaonaClipboard.upload(syncKey, item)
                            if (err == null) sent++ else errors += err
                        }
                    }
                }
            }
            main.post {
                val msg = if (errors.isEmpty()) {
                    KaonaClipboard.t(appContext, "sent").format(sent)
                } else {
                    KaonaClipboard.t(appContext, "failed").format(errors.distinct().joinToString(", ").take(160))
                }
                toastAndFinish(msg)
            }
        }.start()
    }

    /** Reads one shared file. `bytes` is null when it is over the size limit. */
    private fun readItem(uri: Uri): KaonaClipboard.Item? {
        if (uri.scheme != "content") return null // file:// would let another app read our files
        return try {
            var name: String? = null
            var size = -1L
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
                if (c.moveToFirst()) {
                    val ni = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    val si = c.getColumnIndex(OpenableColumns.SIZE)
                    if (ni >= 0 && !c.isNull(ni)) name = c.getString(ni)
                    if (si >= 0 && !c.isNull(si)) size = c.getLong(si)
                }
            }
            val mime = contentResolver.getType(uri)
            if (size > KaonaClipboard.MAX_ITEM_BYTES) {
                return KaonaClipboard.Item(fileName = name, mimeType = mime)
            }
            val bytes = contentResolver.openInputStream(uri)?.use { input ->
                val out = java.io.ByteArrayOutputStream()
                val buf = ByteArray(64 * 1024)
                var total = 0L
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    total += n
                    if (total > KaonaClipboard.MAX_ITEM_BYTES) return KaonaClipboard.Item(fileName = name, mimeType = mime)
                    out.write(buf, 0, n)
                }
                out.toByteArray()
            } ?: return null
            KaonaClipboard.Item(bytes = bytes, fileName = name, mimeType = mime)
        } catch (_: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun sharedUris(intent: Intent): List<Uri> {
        val list = mutableListOf<Uri>()
        if (intent.action == Intent.ACTION_SEND_MULTIPLE) {
            val extra = if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            }
            extra?.let { list.addAll(it) }
        } else {
            val one = if (Build.VERSION.SDK_INT >= 33) {
                intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            } else {
                intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
            }
            one?.let { list.add(it) }
        }
        return list
    }

    private fun dialog() = AlertDialog.Builder(this, android.R.style.Theme_DeviceDefault_Dialog_Alert)

    private fun toastAndFinish(msg: String) {
        Toast.makeText(applicationContext, msg, Toast.LENGTH_LONG).show()
        finish()
    }
}
