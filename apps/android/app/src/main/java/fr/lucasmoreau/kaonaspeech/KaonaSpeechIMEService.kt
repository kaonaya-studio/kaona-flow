package fr.lucasmoreau.kaonaspeech

import android.content.Context
import android.content.Intent
import android.graphics.drawable.GradientDrawable
import android.inputmethodservice.InputMethodService
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.TypedValue
import android.view.Gravity
import android.view.HapticFeedbackConstants
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.ExtractedTextRequest
import android.view.inputmethod.InputMethodManager
import android.text.InputType
import android.widget.LinearLayout
import android.widget.TextView

/**
 * Kaona Flow Voice IME Keyboard for Android (v2.4.0).
 * Shares 100% of KaonaConfigStore, KaonaSpeechEngine, KaonaI18n (15 languages + RTL),
 * Bubble Studio Appearance, and 1-Tap Post-Dictation Auto-Learn with KaonaOverlayBubbleService.
 */
class KaonaSpeechIMEService : InputMethodService() {

    private val mainHandler = Handler(Looper.getMainLooper())

    private var rootView: LinearLayout? = null
    private lateinit var statusLabel: TextView
    private lateinit var waveformBars: WaveformBarsView
    private lateinit var dictateBtn: TextView
    private lateinit var cancelBtn: TextView
    private lateinit var spaceBtn: TextView
    private lateinit var backspaceBtn: TextView
    private lateinit var enterBtn: TextView
    private lateinit var switchImeBtn: TextView
    private lateinit var openAppBtn: TextView

    private lateinit var autoLearnRow: LinearLayout
    private lateinit var autoLearnLabel: TextView
    private lateinit var autoLearnAddBtn: TextView
    private lateinit var autoLearnDismissBtn: TextView

    private var preDictationLen: Int = 0
    private var lastDictatedText: String = ""
    private var lastDictatedTs: Long = 0L
    private var pendingCandidate: Pair<String, String>? = null

    private val evalAutoLearnRunnable = Runnable { evaluatePostDictationEdit() }

    private val configListener: () -> Unit = {
        mainHandler.post { applyThemeAndLabels() }
    }

    private val localeListener: (String) -> Unit = {
        mainHandler.post { applyThemeAndLabels() }
    }

    override fun onCreate() {
        super.onCreate()
        KaonaConfigStore.registerConfigListener(configListener)
        KaonaI18n.registerListener(localeListener)
    }

    override fun onDestroy() {
        mainHandler.removeCallbacksAndMessages(null)
        KaonaSpeechEngine.cancelRecording()
        KaonaConfigStore.unregisterConfigListener(configListener)
        KaonaI18n.unregisterListener(localeListener)
        super.onDestroy()
    }

    override fun onCreateInputView(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(18), dp(14), dp(18), dp(22))
            gravity = Gravity.CENTER_HORIZONTAL
        }
        rootView = root

        // Top utility bar: Kaona Flow brand + Open Settings + Switch Keyboard
        val topRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        statusLabel = TextView(this).apply {
            text = KaonaI18n.t(this@KaonaSpeechIMEService, "ready_tap")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        openAppBtn = TextView(this).apply {
            text = "⚙"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setPadding(dp(10), dp(4), dp(10), dp(4))
            setOnClickListener {
                val i = Intent(this@KaonaSpeechIMEService, MainActivity::class.java).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                }
                startActivity(i)
            }
        }
        switchImeBtn = TextView(this).apply {
            text = "⌨"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setPadding(dp(10), dp(4), dp(10), dp(4))
            setOnClickListener {
                val switched = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    switchToPreviousInputMethod()
                } else {
                    false
                }
                if (!switched) {
                    val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
                    imm?.showInputMethodPicker()
                }
            }
        }
        topRow.addView(statusLabel)
        topRow.addView(openAppBtn)
        topRow.addView(switchImeBtn)
        root.addView(
            topRow,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(10) }
        )

        // 1-Tap Auto-Learn Dictionary Banner
        autoLearnRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), dp(8), dp(10), dp(8))
            visibility = View.GONE
        }
        autoLearnLabel = TextView(this).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        }
        autoLearnAddBtn = TextView(this).apply {
            text = KaonaI18n.t(this@KaonaSpeechIMEService, "add_dict_short")
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            paint.isFakeBoldText = true
            setPadding(dp(12), dp(6), dp(12), dp(6))
            setOnClickListener { acceptAutoLearnCandidate() }
        }
        autoLearnDismissBtn = TextView(this).apply {
            text = "✕"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setPadding(dp(10), dp(6), dp(8), dp(6))
            setOnClickListener { dismissAutoLearnCandidate() }
        }
        autoLearnRow.addView(autoLearnLabel)
        autoLearnRow.addView(autoLearnAddBtn)
        autoLearnRow.addView(autoLearnDismissBtn)
        root.addView(
            autoLearnRow,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(10) }
        )

        // Live 16-bar Waveform Visualizer
        waveformBars = WaveformBarsView(this).apply {
            resetIdle()
        }
        root.addView(
            waveformBars,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(36)
            ).apply { bottomMargin = dp(12) }
        )

        // Primary Dictation Pill Row
        val actionRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        dictateBtn = TextView(this).apply {
            gravity = Gravity.CENTER
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            paint.isFakeBoldText = true
            setPadding(dp(26), dp(14), dp(26), dp(14))
            setOnClickListener { v ->
                try {
                    v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
                } catch (_: Exception) {
                }
                if (KaonaSpeechEngine.isRecording) {
                    finishImeDictation()
                } else {
                    startImeDictation()
                }
            }
        }
        cancelBtn = TextView(this).apply {
            text = "✕"
            gravity = Gravity.CENTER
            visibility = View.GONE
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 14f)
            setPadding(dp(16), dp(14), dp(16), dp(14))
            setOnClickListener {
                KaonaSpeechEngine.cancelRecording()
                waveformBars.resetIdle()
                cancelBtn.visibility = View.GONE
                applyThemeAndLabels()
            }
        }
        actionRow.addView(
            dictateBtn,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        )
        actionRow.addView(
            cancelBtn,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(8) }
        )
        root.addView(
            actionRow,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { bottomMargin = dp(14) }
        )

        // Bottom Key Row: Backspace / Space / Enter
        val keyRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }
        backspaceBtn = buildKeyPill("⌫") {
            currentInputConnection?.deleteSurroundingText(1, 0)
        }
        spaceBtn = buildKeyPill(KaonaI18n.t(this, "ime_space")) {
            currentInputConnection?.commitText(" ", 1)
        }
        enterBtn = buildKeyPill(KaonaI18n.t(this, "ime_enter")) {
            currentInputConnection?.commitText("\n", 1)
        }

        keyRow.addView(
            backspaceBtn,
            LinearLayout.LayoutParams(dp(64), dp(42)).apply { marginEnd = dp(8) }
        )
        keyRow.addView(
            spaceBtn,
            LinearLayout.LayoutParams(0, dp(42), 1f).apply { marginEnd = dp(8) }
        )
        keyRow.addView(
            enterBtn,
            LinearLayout.LayoutParams(dp(92), dp(42))
        )
        root.addView(
            keyRow,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )

        applyThemeAndLabels()
        return root
    }

    private fun buildKeyPill(label: String, onClick: () -> Unit): TextView {
        return TextView(this).apply {
            text = label
            gravity = Gravity.CENTER
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setOnClickListener { v ->
                try {
                    v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP)
                } catch (_: Exception) {
                }
                onClick()
            }
        }
    }

    private fun startImeDictation() {
        val targetPkg = currentInputEditorInfo?.packageName ?: "Android"
        statusLabel.text = KaonaI18n.t(this, "listening")
        dictateBtn.text = "■  ${KaonaI18n.t(this, "test_stop_btn").removePrefix("■  ")}"
        cancelBtn.visibility = View.VISIBLE

        val ok = KaonaSpeechEngine.startRecording(
            context = this,
            targetApp = targetPkg,
            onLevels = { bars -> waveformBars.updateLevels(bars) },
            onError = { err ->
                statusLabel.text = err
                cancelBtn.visibility = View.GONE
                waveformBars.resetIdle()
                applyThemeAndLabels()
            }
        )
        if (!ok) {
            cancelBtn.visibility = View.GONE
        }
    }

    private fun isPasswordField(info: EditorInfo?): Boolean {
        if (info == null) return false
        val variation = info.inputType and InputType.TYPE_MASK_VARIATION
        // La variation dépend de la classe : TYPE_NUMBER_VARIATION_PASSWORD (0x10) a la même valeur
        // que TYPE_TEXT_VARIATION_URI, donc un champ d'adresse web passait pour un mot de passe.
        return when (info.inputType and InputType.TYPE_MASK_CLASS) {
            InputType.TYPE_CLASS_TEXT ->
                variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
            InputType.TYPE_CLASS_NUMBER -> variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
            else -> false
        }
    }

    private fun finishImeDictation() {
        val editorInfo = currentInputEditorInfo
        val targetPkg = editorInfo?.packageName ?: "Android"
        val isPassword = isPasswordField(editorInfo)
        statusLabel.text = KaonaI18n.t(this, "transcribing")
        cancelBtn.visibility = View.GONE
        waveformBars.setProcessingState(true)

        KaonaSpeechEngine.stopAndTranscribe(
            context = this,
            targetApp = targetPkg,
            saveToHistory = !isPassword
        ) { outcome ->
            waveformBars.setProcessingState(false)
            waveformBars.resetIdle()
            applyThemeAndLabels()

            if (outcome.deliveredToPc) {
                statusLabel.text = KaonaI18n.t(this, "sent_to_pc")
                return@stopAndTranscribe
            }

            if (outcome.ok && outcome.text.isNotBlank()) {
                val ic = currentInputConnection
                val beforeLen = ic?.getExtractedText(ExtractedTextRequest(), 0)?.text?.length ?: 0
                preDictationLen = beforeLen
                lastDictatedText = outcome.text
                lastDictatedTs = System.currentTimeMillis()
                pendingCandidate = null
                autoLearnRow.visibility = View.GONE
                ic?.commitText("${outcome.text} ", 1)
                statusLabel.text = "${KaonaI18n.t(this, "injected_ok")} (${outcome.latencyMs} ms)"
            } else {
                statusLabel.text = outcome.errorMessage.ifBlank {
                    KaonaI18n.t(this, "no_speech")
                }
            }
        }
    }

    override fun onUpdateSelection(
        oldSelStart: Int,
        oldSelEnd: Int,
        newSelStart: Int,
        newSelEnd: Int,
        candidatesStart: Int,
        candidatesEnd: Int
    ) {
        super.onUpdateSelection(oldSelStart, oldSelEnd, newSelStart, newSelEnd, candidatesStart, candidatesEnd)
        if (lastDictatedText.isNotBlank() && System.currentTimeMillis() - lastDictatedTs <= 45_000L) {
            mainHandler.removeCallbacks(evalAutoLearnRunnable)
            mainHandler.postDelayed(evalAutoLearnRunnable, 900L)
        }
    }

    private fun evaluatePostDictationEdit() {
        if (lastDictatedText.isBlank() || System.currentTimeMillis() - lastDictatedTs > 45_000L) return
        val full = currentInputConnection?.getExtractedText(ExtractedTextRequest(), 0)?.text?.toString() ?: return
        val startIdx = preDictationLen.coerceIn(0, full.length)
        val region = full.substring(startIdx)

        val cand = KaonaSpeechEngine.detectAutoLearnCandidate(this, lastDictatedText, region) ?: return
        pendingCandidate = cand
        autoLearnLabel.text = "📖 ${cand.first} → ${cand.second}"
        autoLearnRow.visibility = View.VISIBLE
    }

    private fun acceptAutoLearnCandidate() {
        val (orig, corr) = pendingCandidate ?: return
        pendingCandidate = null
        autoLearnRow.visibility = View.GONE
        lastDictatedText = lastDictatedText.replace(orig, corr)
        KaonaSpeechEngine.acceptAutoLearnCandidate(this, orig, corr)
        statusLabel.text = "✓ $corr"
    }

    private fun dismissAutoLearnCandidate() {
        pendingCandidate?.let { KaonaSpeechEngine.dismissAutoLearnCandidate(it.first) }
        pendingCandidate = null
        autoLearnRow.visibility = View.GONE
    }

    private fun applyThemeAndLabels() {
        val root = rootView ?: return
        KaonaI18n.applyLayoutDirection(root, this)
        val app = KaonaConfigStore.getAppearance(this)

        root.setBackgroundColor(if (app.isLightSurface) 0xFFF1F5F9.toInt() else 0xFF0B0C10.toInt())
        statusLabel.setTextColor(app.textColorSecondary)
        openAppBtn.setTextColor(app.textColorSecondary)
        switchImeBtn.setTextColor(app.textColorSecondary)

        waveformBars.setAccentColors(app.primaryColorInt, app.secondaryColorInt)

        if (!KaonaSpeechEngine.isRecording) {
            dictateBtn.text = "◉  ${KaonaI18n.t(this, "notif_dictate")} · Kaona Flow"
            statusLabel.text = KaonaI18n.t(this, "ready_tap")
        }
        dictateBtn.setTextColor(0xFF0B0C10.toInt())
        dictateBtn.background = GradientDrawable().apply {
            cornerRadius = dp(24).toFloat()
            colors = intArrayOf(app.primaryColorInt, app.secondaryColorInt)
            orientation = GradientDrawable.Orientation.LEFT_RIGHT
        }

        cancelBtn.setTextColor(app.textColorPrimary)
        cancelBtn.background = GradientDrawable().apply {
            cornerRadius = dp(22).toFloat()
            setColor(KaonaConfigStore.withAlpha(app.textColorSecondary, 0.18f))
        }

        val keyBgColor = if (app.isLightSurface) 0xFFE2E8F0.toInt() else 0xFF181C26.toInt()
        for (btn in listOf(backspaceBtn, spaceBtn, enterBtn)) {
            btn.setTextColor(app.textColorPrimary)
            btn.background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(keyBgColor)
            }
        }
        spaceBtn.text = KaonaI18n.t(this, "ime_space")
        enterBtn.text = KaonaI18n.t(this, "ime_enter")

        autoLearnRow.background = KaonaConfigStore.buildBubbleBackground(app, dp(14).toFloat(), false)
        autoLearnLabel.setTextColor(app.textColorPrimary)
        autoLearnAddBtn.text = KaonaI18n.t(this, "add_dict_short")
        autoLearnAddBtn.setTextColor(0xFF0B0C10.toInt())
        autoLearnAddBtn.background = GradientDrawable().apply {
            cornerRadius = dp(10).toFloat()
            setColor(app.secondaryColorInt)
        }
        autoLearnDismissBtn.setTextColor(app.textColorSecondary)
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()
}
