package fr.lucasmoreau.kaonaspeech

import android.app.Activity
import android.app.AlertDialog
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.InputType
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.widget.EditText
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

/**
 * Kaona Suite Secure Bug Report Modal -> Centralized Relay (`<relay>/api/kaona-os/bug-report`, relay of the build).
 * Without a relay in the build, sending fails at once and nothing leaves the phone.
 * Never embeds any raw webhook URL in client code.
 */
object BugReportDialog {

    private val RELAY_ENDPOINT: String
        get() = KaonaServices.relayBase.let { if (it.isEmpty()) "" else "$it/api/kaona-os/bug-report" }
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun show(activity: Activity) {
        val density = activity.resources.displayMetrics.density
        fun dp(v: Int): Int = (v * density).toInt()

        var selectedCategory = "bug"
        val categories = listOf(
            "bug" to KaonaI18n.t(activity, "bug_cat_bug"),
            "crash" to KaonaI18n.t(activity, "bug_cat_crash"),
            "ui" to KaonaI18n.t(activity, "bug_cat_ui"),
            "performance" to KaonaI18n.t(activity, "bug_cat_perf"),
            "other" to KaonaI18n.t(activity, "bug_cat_other")
        )

        val root = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(20), dp(20), dp(16))
            background = GradientDrawable().apply {
                cornerRadius = dp(20).toFloat()
                setColor(0xFF141720.toInt())
                setStroke(1, 0xFF282E40.toInt())
            }
        }
        KaonaI18n.applyLayoutDirection(root, activity)

        val titleView = TextView(activity).apply {
            text = KaonaI18n.t(activity, "bug_modal_title")
            setTextColor(0xFFF8FAFC.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 17f)
            paint.isFakeBoldText = true
        }
        root.addView(titleView)

        val subtitleView = TextView(activity).apply {
            text = KaonaI18n.t(activity, "bug_modal_subtitle")
            setTextColor(0xFF94A3B8.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setPadding(0, dp(4), 0, dp(14))
        }
        root.addView(subtitleView)

        val catLabel = TextView(activity).apply {
            text = KaonaI18n.t(activity, "bug_category_label")
            setTextColor(0xFFCBD5E1.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            paint.isFakeBoldText = true
            setPadding(0, 0, 0, dp(8))
        }
        root.addView(catLabel)

        val chipRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
        }
        val chipViews = mutableMapOf<String, TextView>()

        fun refreshCategoryChips() {
            for ((catId, tv) in chipViews) {
                val active = catId == selectedCategory
                tv.setTextColor(if (active) 0xFF0B0C10.toInt() else 0xFFCBD5E1.toInt())
                tv.background = GradientDrawable().apply {
                    cornerRadius = dp(14).toFloat()
                    setColor(if (active) 0xFF5EEAD4.toInt() else 0xFF1E2332.toInt())
                    setStroke(1, if (active) 0xFF5EEAD4.toInt() else 0xFF2E3548.toInt())
                }
            }
        }

        for ((catId, catName) in categories) {
            val chip = TextView(activity).apply {
                text = catName
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                paint.isFakeBoldText = true
                setPadding(dp(12), dp(7), dp(12), dp(7))
                setOnClickListener {
                    selectedCategory = catId
                    refreshCategoryChips()
                }
            }
            chipViews[catId] = chip
            chipRow.addView(
                chip,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { marginEnd = dp(8) }
            )
        }
        refreshCategoryChips()

        val chipScroller = HorizontalScrollView(activity).apply {
            isHorizontalScrollBarEnabled = false
            addView(chipRow)
        }
        root.addView(
            chipScroller,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(14) }
        )

        val messageInput = EditText(activity).apply {
            hint = KaonaI18n.t(activity, "bug_msg_hint")
            setHintTextColor(0xFF64748B.toInt())
            setTextColor(0xFFF8FAFC.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            minLines = 4
            maxLines = 7
            gravity = Gravity.TOP or Gravity.START
            inputType = InputType.TYPE_CLASS_TEXT or
                InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            setPadding(dp(14), dp(12), dp(14), dp(12))
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xFF0B0C10.toInt())
                setStroke(1, 0xFF2A3144.toInt())
            }
        }
        root.addView(
            messageInput,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(12) }
        )

        val contactInput = EditText(activity).apply {
            hint = KaonaI18n.t(activity, "bug_contact_hint")
            setHintTextColor(0xFF64748B.toInt())
            setTextColor(0xFFF8FAFC.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setSingleLine(true)
            val savedEmail = KaonaConfigStore.getKaonaIdEmail(activity)
            if (savedEmail.isNotBlank()) setText(savedEmail)
            setPadding(dp(14), dp(10), dp(14), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xFF0B0C10.toInt())
                setStroke(1, 0xFF2A3144.toInt())
            }
        }
        root.addView(
            contactInput,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(10) }
        )

        val feedbackView = TextView(activity).apply {
            visibility = View.GONE
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setPadding(0, dp(2), 0, dp(8))
        }
        root.addView(feedbackView)

        val btnRow = LinearLayout(activity).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.END or Gravity.CENTER_VERTICAL
            setPadding(0, dp(4), 0, 0)
        }

        val cancelBtn = TextView(activity).apply {
            text = KaonaI18n.t(activity, "bug_cancel_btn")
            setTextColor(0xFF94A3B8.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setPadding(dp(16), dp(10), dp(16), dp(10))
        }

        val sendBtn = TextView(activity).apply {
            text = KaonaI18n.t(activity, "bug_send_btn")
            setTextColor(0xFF0B0C10.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            paint.isFakeBoldText = true
            setPadding(dp(20), dp(10), dp(20), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(16).toFloat()
                setColor(0xFF8B7CFF.toInt())
            }
        }

        btnRow.addView(cancelBtn, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { marginEnd = dp(8) })
        btnRow.addView(sendBtn)
        root.addView(btnRow)

        val scrollWrapper = ScrollView(activity).apply {
            addView(root)
        }

        val dialog = AlertDialog.Builder(activity)
            .setView(scrollWrapper)
            .create()

        dialog.window?.setBackgroundDrawableResource(android.R.color.transparent)

        cancelBtn.setOnClickListener { dialog.dismiss() }

        sendBtn.setOnClickListener {
            val msg = messageInput.text?.toString()?.trim().orEmpty()
            if (msg.length < 8 || msg.length > 2000) {
                feedbackView.text = KaonaI18n.t(activity, "bug_err_short")
                feedbackView.setTextColor(0xFFFB7185.toInt())
                feedbackView.visibility = View.VISIBLE
                return@setOnClickListener
            }

            val contact = contactInput.text?.toString()?.trim().orEmpty().take(160)
            val resolvedLocale = KaonaI18n.resolveLocale(activity)

            val diagnostics = JSONObject()
                .put("sdk_int", Build.VERSION.SDK_INT)
                .put("release", Build.VERSION.RELEASE ?: "")
                .put("device", "${Build.MANUFACTURER} ${Build.MODEL}".trim())
                .put("routing_mode", KaonaConfigStore.getRoutingMode(activity))
                .put("strict_local", KaonaConfigStore.isStrictLocalOnly(activity))
                .put("overlay_granted", Settings.canDrawOverlays(activity))
                .put("accessibility_active", KaonaAccessibilityInjectorService.isEnabled(activity))
                .put("bubble_running", KaonaOverlayBubbleService.isRunning)

            val payload = JSONObject()
                .put("app", "kaona-flow")
                .put("version", runCatching { activity.packageManager.getPackageInfo(activity.packageName, 0).versionName }.getOrNull() ?: "unknown")
                .put("platform", "android")
                .put("locale", resolvedLocale)
                .put("category", selectedCategory)
                .put("message", msg)
                .put("contact", contact)
                .put("diagnostics", diagnostics)

            sendBtn.isEnabled = false
            sendBtn.alpha = 0.55f
            feedbackView.visibility = View.GONE

            executor.execute {
                var conn: HttpURLConnection? = null
                val endpoint = RELAY_ENDPOINT
                val ok = endpoint.isNotEmpty() && try {
                    conn = (URL(endpoint).openConnection() as HttpURLConnection).apply {
                        requestMethod = "POST"
                        connectTimeout = 8000
                        readTimeout = 12000
                        doOutput = true
                        setRequestProperty("Content-Type", "application/json; charset=utf-8")
                        setRequestProperty("Accept", "application/json")
                    }
                    conn.outputStream.use { os ->
                        os.write(payload.toString().toByteArray(Charsets.UTF_8))
                    }
                    conn.responseCode in 200..299
                } catch (_: Exception) {
                    false
                } finally {
                    conn?.disconnect()
                }

                mainHandler.post {
                    if (ok) {
                        feedbackView.text = KaonaI18n.t(activity, "bug_sent_ok")
                        feedbackView.setTextColor(0xFF34D399.toInt())
                        feedbackView.visibility = View.VISIBLE
                        mainHandler.postDelayed({
                            if (dialog.isShowing) dialog.dismiss()
                        }, 1100L)
                    } else {
                        sendBtn.isEnabled = true
                        sendBtn.alpha = 1.0f
                        feedbackView.text = KaonaI18n.t(activity, "bug_err_net")
                        feedbackView.setTextColor(0xFFFB7185.toInt())
                        feedbackView.visibility = View.VISIBLE
                    }
                }
            }
        }

        dialog.show()
    }
}
