package fr.lucasmoreau.kaonaspeech

import android.Manifest
import android.app.Activity
import android.app.AlertDialog
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.InputType
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.widget.AdapterView
import android.widget.ArrayAdapter
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.SeekBar
import android.widget.Spinner
import android.widget.Switch
import android.widget.TextView
import android.widget.Toast
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Kaona Flow Companion Studio UI for Android (v2.4.0).
 * Multi-tab Dark Kaona Studio interface (#0B0C10 / #141720):
 *  - Tab 0: Bubble & Dictation (Permissions checklist, Floating Bubble toggle, Live Sandbox, Routing)
 *  - Tab 1: History & Voice Notes
 *  - Tab 2: Custom Dictionary & Voice Snippets
 *  - Tab 3: ContinuityMic Pairing & Kaona ID Cloud Sync
 *  - Tab 4: Bubble Appearance Studio, 15-Language Selector, Strict Local Shield, API Keys & Vault Backup
 */
class MainActivity : Activity() {

    companion object {
        private const val REQ_PERMISSIONS = 501
        private const val REQ_EXPORT_VAULT = 502
        private const val REQ_IMPORT_VAULT = 503
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private var activeTabIndex: Int = 0
    private var pendingImportMergeMode: Boolean = true
    private var pendingBubbleStartAfterMicPerm: Boolean = false

    private lateinit var outerRoot: LinearLayout
    private lateinit var tabContentHolder: FrameLayout

    private val localeListener: (String) -> Unit = {
        mainHandler.post { rebuildFullScreen() }
    }

    private val configListener: () -> Unit = {
        mainHandler.post { refreshHeaderBadgesOnly() }
    }

    private var headerLocalShieldBadge: TextView? = null

    // Kaona Clipboard, receiving: last list from the relay (memory only), loading flag, and the
    // list view of the Continuity & ID tab currently on screen.
    private var clipReceived: KaonaClipboard.Fetch? = null
    private var clipReceiveLoading: Boolean = false
    private var clipReceiveList: LinearLayout? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        savedInstanceState?.let {
            activeTabIndex = it.getInt("active_tab", 0).coerceIn(0, 4)
        }
        rebuildFullScreen()
        KaonaI18n.registerListener(localeListener)
        KaonaConfigStore.registerConfigListener(configListener)
        handleIncomingPairingIntent(intent)
    }

    override fun onNewIntent(intent: Intent?) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleIncomingPairingIntent(intent)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putInt("active_tab", activeTabIndex)
        super.onSaveInstanceState(outState)
    }

    override fun onResume() {
        super.onResume()
        // Live refresh of onboarding permission statuses & Floating Bubble running state
        if (activeTabIndex == 0) {
            renderActiveTab()
        }
        refreshHeaderBadgesOnly()
    }

    override fun onDestroy() {
        KaonaI18n.unregisterListener(localeListener)
        KaonaConfigStore.unregisterConfigListener(configListener)
        mainHandler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    private fun handleIncomingPairingIntent(incoming: Intent?) {
        val dataStr = incoming?.dataString ?: return
        if (dataStr.startsWith("kaonaspeech://", ignoreCase = true)) {
            val link = KaonaConfigStore.parsePairingUri(dataStr)
            if (link is KaonaConfigStore.PairingLink.V3) {
                // Lien v3 (sans secret) -> confirmation, code du PC, inscription épinglée.
                showV3PairingDialog(link)
                return
            }
            val pairing = (link as? KaonaConfigStore.PairingLink.V2)?.pairing
            if (pairing != null && KaonaConfigStore.isGatewayV3Paired(this)) {
                // Pas de retour silencieux au HTTP clair tant qu'un appairage v3 existe.
                showLegacyPairingBlocked()
                return
            }
            if (pairing != null) {
                // Hardening: display explicit confirmation dialog before applying pairing
                android.app.AlertDialog.Builder(this)
                    .setTitle(KaonaI18n.t(this, "pair_confirm_title"))
                    .setMessage(
                        KaonaI18n.t(this, "pair_confirm_msg")
                            .replace("{pc}", pairing.pcName)
                            .replace("{endpoint}", "${pairing.host}:${pairing.port}")
                    )
                    .setPositiveButton(KaonaI18n.t(this, "pair_confirm_ok")) { _, _ ->
                        val applied = KaonaConfigStore.applyPairing(this, pairing)
                        if (applied == null) {
                            showLegacyPairingBlocked()
                            return@setPositiveButton
                        }
                        activeTabIndex = 3
                        renderActiveTab()
                        Toast.makeText(
                            this,
                            "✓ Paired with ${applied.pcName.ifBlank { applied.host }}",
                            Toast.LENGTH_LONG
                        ).show()
                        KaonaSpeechEngine.pingPcGateway(this) { _, msg ->
                            Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
                        }
                    }
                    .setNegativeButton(android.R.string.cancel, null)
                    .show()
            } else {
                Toast.makeText(
                    this,
                    KaonaI18n.t(this, "pair_invalid_or_untrusted"),
                    Toast.LENGTH_LONG
                ).show()
            }
        }
    }

    private fun showLegacyPairingBlocked() {
        android.app.AlertDialog.Builder(this)
            .setTitle(KaonaI18n.t(this, "pair_confirm_title"))
            .setMessage(KaonaI18n.t(this, "pair_v2_blocked"))
            .setPositiveButton(android.R.string.ok, null)
            .show()
    }

    /**
     * Appairage v3 : nom du PC, adresse, un groupe de l'empreinte et le
     * code à 8 chiffres affichés sur le PC, puis inscription hors du fil principal sur une connexion
     * épinglée sur l'empreinte du lien. En cas d'erreur, le texte du PC s'affiche et le dialogue
     * reste ouvert pour réessayer (jamais de nouvel essai automatique : le PC limite les essais).
     *
     * L'app n'a pas de lecteur de QR Code intégré, donc tout lien v3 arrive de
     * l'extérieur (appareil photo, autre app, page web, collage) et peut être forgé. Le dialogue
     * n'affiche pas l'empreinte du lien ; il demande l'un de ses 4 groupes, tiré au hasard et lu
     * sur l'écran du PC, et le compare au lien avant tout envoi.
     */
    private fun showV3PairingDialog(link: KaonaConfigStore.PairingLink.V3) {
        val fpGroup = KaonaGatewayTls.randomFingerprintGroup()
        val groupLabel = (fpGroup + 1).toString()
        val message = KaonaI18n.t(this, "pair_v3_msg")
            .replace("{pc}", link.pcName)
            .replace("{endpoint}", "${link.host}:${link.port}")
            .replace("{group}", groupLabel)
        val fpInput = EditText(this).apply {
            hint = KaonaI18n.t(this@MainActivity, "pair_v3_fp_hint").replace("{group}", groupLabel)
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_CHARACTERS or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            setSingleLine(true)
        }
        val codeInput = EditText(this).apply {
            hint = KaonaI18n.t(this@MainActivity, "pair_v3_code_hint")
            // Chiffres et espaces acceptés ; seuls les chiffres sont envoyés.
            inputType = InputType.TYPE_CLASS_PHONE
            setSingleLine(true)
        }
        val statusView = TextView(this).apply {
            setTextColor(0xFFFB7185.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setPadding(0, dp(8), 0, 0)
        }
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(22), dp(8), dp(22), 0)
            addView(fpInput)
            addView(codeInput)
            addView(statusView)
        }
        val dialog = AlertDialog.Builder(this)
            .setTitle(KaonaI18n.t(this, "pair_v3_title"))
            .setMessage(message)
            .setView(box)
            .setPositiveButton(KaonaI18n.t(this, "pair_confirm_ok"), null)
            .setNegativeButton(android.R.string.cancel, null)
            .create()
        dialog.setOnShowListener {
            val okButton = dialog.getButton(AlertDialog.BUTTON_POSITIVE)
            okButton.setOnClickListener {
                if (!KaonaGatewayTls.fingerprintGroupMatches(link.fingerprint, fpGroup, fpInput.text?.toString())) {
                    // Rien n'est envoyé : le lien ne correspond pas à l'écran du PC.
                    statusView.setTextColor(0xFFFB7185.toInt())
                    statusView.text = KaonaI18n.t(this, "pair_v3_fp_mismatch")
                    return@setOnClickListener
                }
                val code = KaonaGatewayEnrollment.normalizeCode(codeInput.text?.toString())
                if (code == null) {
                    statusView.text = KaonaI18n.t(this, "pair_v3_code_invalid")
                    return@setOnClickListener
                }
                okButton.isEnabled = false
                statusView.setTextColor(0xFF94A3B8.toInt())
                statusView.text = KaonaI18n.t(this, "pair_v3_progress")
                val deviceName = "${Build.MANUFACTURER.orEmpty()} ${Build.MODEL.orEmpty()}".trim().ifBlank { "Android" }
                val appCtx = applicationContext
                Thread {
                    val res = KaonaGatewayEnrollment.enrollBlocking(link, code, deviceName)
                    val stored = res is KaonaGatewayEnrollment.Result.Success &&
                        KaonaGatewayEnrollment.apply(appCtx, link, res)
                    mainHandler.post {
                        if (isFinishing || isDestroyed) return@post
                        okButton.isEnabled = true
                        if (stored) {
                            dialog.dismiss()
                            activeTabIndex = 3
                            renderActiveTab()
                            val pc = (res as KaonaGatewayEnrollment.Result.Success).pcName
                            Toast.makeText(
                                this,
                                KaonaI18n.t(this, "pair_v3_ok").replace("{pc}", pc),
                                Toast.LENGTH_LONG
                            ).show()
                            KaonaSpeechEngine.pingPcGateway(this) { _, msg ->
                                Toast.makeText(this, msg, Toast.LENGTH_SHORT).show()
                            }
                        } else {
                            statusView.setTextColor(0xFFFB7185.toInt())
                            statusView.text = v3PairingErrorText(res)
                        }
                    }
                }.start()
            }
        }
        dialog.show()
    }

    private fun v3PairingErrorText(res: KaonaGatewayEnrollment.Result): String = when (res) {
        is KaonaGatewayEnrollment.Result.Success -> KaonaI18n.t(this, "pair_v3_err_storage")
        is KaonaGatewayEnrollment.Result.Failure -> res.detail ?: when (res.reason) {
            "tls_mismatch" -> KaonaI18n.t(this, "pair_v3_err_tls")
            "fingerprint_mismatch" -> KaonaI18n.t(this, "pair_v3_err_fp")
            "network" -> KaonaI18n.t(this, "pair_v3_err_network")
            "bad_code_format" -> KaonaI18n.t(this, "pair_v3_code_invalid")
            else -> KaonaI18n.t(this, "pair_v3_err_generic").replace("{reason}", res.reason)
        }
    }

    // --- Root Screen Construction ---

    private fun rebuildFullScreen() {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setBackgroundColor(0xFF0B0C10.toInt())
        }
        KaonaI18n.applyLayoutDirection(root, this)
        applySystemBarInsets(root)
        outerRoot = root

        // 1. Top Studio Header Bar (with discreet Bug Report button RIGHT NEXT TO Settings button)
        root.addView(
            buildTopHeaderBar(),
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )

        // 2. Horizontal Pill Tab Navigation Bar (5 Tabs)
        root.addView(
            buildTabStrip(),
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            )
        )

        // Subtle divider
        root.addView(
            View(this).apply { setBackgroundColor(0xFF1C202E.toInt()) },
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 1)
        )

        // 3. Active Tab Container
        tabContentHolder = FrameLayout(this)
        root.addView(
            tabContentHolder,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1f
            )
        )

        setContentView(root)
        renderActiveTab()
    }

    private fun applySystemBarInsets(target: View) {
        target.setOnApplyWindowInsetsListener { v, insets ->
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bars = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.ime())
                v.setPadding(bars.left, bars.top, bars.right, bars.bottom)
            } else {
                @Suppress("DEPRECATION")
                v.setPadding(
                    insets.systemWindowInsetLeft,
                    insets.systemWindowInsetTop,
                    insets.systemWindowInsetRight,
                    insets.systemWindowInsetBottom
                )
            }
            insets
        }
    }

    private fun buildTopHeaderBar(): View {
        val app = KaonaConfigStore.getAppearance(this)
        val bar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(16), dp(12), dp(14), dp(10))
        }

        val orb = KaonaOverlayBubbleService.SoftKaonaOrbView(this).apply {
            setColors(app.primaryColorInt, app.secondaryColorInt, app.glowEnabled)
        }
        bar.addView(
            orb,
            LinearLayout.LayoutParams(dp(34), dp(34)).apply { marginEnd = dp(10) }
        )

        val titleCol = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        val titleRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        val brandTitle = TextView(this).apply {
            text = "Kaona Flow"
            setTextColor(0xFFF8FAFC.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 16.5f)
            paint.isFakeBoldText = true
        }
        titleRow.addView(brandTitle)

        val strictBadge = TextView(this).apply {
            text = KaonaI18n.t(this@MainActivity, "strict_local_badge")
            setTextColor(0xFF34D399.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
            paint.isFakeBoldText = true
            setPadding(dp(7), dp(2), dp(7), dp(2))
            visibility = if (KaonaConfigStore.isStrictLocalOnly(this@MainActivity)) View.VISIBLE else View.GONE
            background = GradientDrawable().apply {
                cornerRadius = dp(10).toFloat()
                setColor(0x2634D399)
                setStroke(1, 0x6634D399)
            }
        }
        headerLocalShieldBadge = strictBadge
        titleRow.addView(
            strictBadge,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginStart = dp(8) }
        )

        val subtitle = TextView(this).apply {
            text = KaonaI18n.t(this@MainActivity, "app_subtitle")
            setTextColor(0xFF8E99B0.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        titleCol.addView(titleRow)
        titleCol.addView(subtitle)

        bar.addView(
            titleCol,
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginEnd = dp(8)
            }
        )

        // Discreet "Report a Bug" / "Signaler un bug" button placed RIGHT NEXT TO the Settings button
        val bugBtn = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xFF141720.toInt())
                setStroke(1, 0xFF262C3F.toInt())
            }
            contentDescription = KaonaI18n.t(this@MainActivity, "report_bug")
            setOnClickListener { BugReportDialog.show(this@MainActivity) }
        }
        val bugIcon = ImageView(this).apply {
            setImageResource(R.drawable.ic_bug_subtle)
        }
        val bugText = TextView(this).apply {
            text = KaonaI18n.t(this@MainActivity, "report_bug")
            setTextColor(0xFFCBD5E1.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            maxLines = 1
        }
        bugBtn.addView(bugIcon, LinearLayout.LayoutParams(dp(14), dp(14)).apply { marginEnd = dp(5) })
        bugBtn.addView(bugText)
        bar.addView(
            bugBtn,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginEnd = dp(6) }
        )

        // Settings button right next to Report a Bug
        val settingsBtn = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(if (activeTabIndex == 4) 0x338B7CFF else 0xFF141720.toInt())
                setStroke(1, if (activeTabIndex == 4) 0xFF8B7CFF.toInt() else 0xFF262C3F.toInt())
            }
            contentDescription = KaonaI18n.t(this@MainActivity, "settings_short")
            setOnClickListener {
                activeTabIndex = 4
                rebuildFullScreen()
            }
        }
        val settingsIcon = ImageView(this).apply {
            setImageResource(R.drawable.ic_settings_subtle)
        }
        settingsBtn.addView(settingsIcon, LinearLayout.LayoutParams(dp(15), dp(15)))
        bar.addView(settingsBtn)

        return bar
    }

    private fun refreshHeaderBadgesOnly() {
        headerLocalShieldBadge?.visibility =
            if (KaonaConfigStore.isStrictLocalOnly(this)) View.VISIBLE else View.GONE
    }

    private fun buildTabStrip(): View {
        val tabKeys = listOf(
            "tab_bubble",
            "tab_history",
            "tab_dict",
            "tab_sync",
            "tab_studio"
        )
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(14), dp(4), dp(14), dp(10))
        }
        val app = KaonaConfigStore.getAppearance(this)

        for ((idx, key) in tabKeys.withIndex()) {
            val selected = idx == activeTabIndex
            val pill = TextView(this).apply {
                text = KaonaI18n.t(this@MainActivity, key)
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
                paint.isFakeBoldText = selected
                setTextColor(if (selected) 0xFF0B0C10.toInt() else 0xFF94A3B8.toInt())
                setPadding(dp(14), dp(8), dp(14), dp(8))
                background = GradientDrawable().apply {
                    cornerRadius = dp(18).toFloat()
                    if (selected) {
                        setColor(app.secondaryColorInt)
                    } else {
                        setColor(0xFF141720.toInt())
                        setStroke(1, 0xFF222838.toInt())
                    }
                }
                setOnClickListener {
                    if (activeTabIndex != idx) {
                        activeTabIndex = idx
                        rebuildFullScreen()
                    }
                }
            }
            row.addView(
                pill,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { marginEnd = dp(8) }
            )
        }

        return HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            addView(row)
        }
    }

    private fun renderActiveTab() {
        tabContentHolder.removeAllViews()
        val contentView = when (activeTabIndex) {
            0 -> buildTab1BubbleAndDictate()
            1 -> buildTab2HistoryAndNotes()
            2 -> buildTab3DictionaryAndSnippets()
            3 -> buildTab4ContinuityAndKaonaId()
            else -> buildTab5BubbleStudioAndSettings()
        }
        val scroll = ScrollView(this).apply {
            isFillViewport = true
            addView(contentView)
        }
        tabContentHolder.addView(scroll)
    }

    // =========================================================================
    // TAB 1 — BULLE & DICTÉE (Onboarding, Floating Bubble Toggle, Sandbox, Routing)
    // =========================================================================

    private fun buildTab1BubbleAndDictate(): View {
        val col = createPageColumn()
        val app = KaonaConfigStore.getAppearance(this)

        // 1. Primary Floating Bubble Launch Card
        val bubbleCard = createCard()
        val bubbleLive = KaonaOverlayBubbleService.isRunning
        bubbleCard.addView(sectionTitle(KaonaI18n.t(this, "bubble_card_title")))
        bubbleCard.addView(sectionCaption(KaonaI18n.t(this, "bubble_card_desc")))

        val statusBadge = TextView(this).apply {
            text = if (bubbleLive) {
                "●  ${KaonaI18n.t(this@MainActivity, "bubble_running")}"
            } else {
                "○  ${KaonaI18n.t(this@MainActivity, "bubble_stopped")}"
            }
            setTextColor(if (bubbleLive) 0xFF34D399.toInt() else 0xFF94A3B8.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            paint.isFakeBoldText = true
            setPadding(0, dp(8), 0, dp(12))
        }
        bubbleCard.addView(statusBadge)

        val toggleBubbleBtn = TextView(this).apply {
            text = if (bubbleLive) {
                KaonaI18n.t(this@MainActivity, "bubble_stop")
            } else {
                KaonaI18n.t(this@MainActivity, "bubble_start")
            }
            gravity = Gravity.CENTER
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
            paint.isFakeBoldText = true
            setPadding(dp(20), dp(14), dp(20), dp(14))
            setTextColor(if (bubbleLive) 0xFFF8FAFC.toInt() else 0xFF0B0C10.toInt())
            background = GradientDrawable().apply {
                cornerRadius = dp(22).toFloat()
                if (bubbleLive) {
                    setColor(0xFF272E42.toInt())
                    setStroke(1, 0xFFFB7185.toInt())
                } else {
                    colors = intArrayOf(app.primaryColorInt, app.secondaryColorInt)
                    orientation = GradientDrawable.Orientation.LEFT_RIGHT
                }
            }
            setOnClickListener {
                if (KaonaOverlayBubbleService.isRunning) {
                    KaonaOverlayBubbleService.stop(this@MainActivity)
                    mainHandler.postDelayed({ renderActiveTab() }, 180L)
                } else {
                    startFloatingBubbleWithChecks()
                }
            }
        }
        bubbleCard.addView(toggleBubbleBtn)
        col.addView(bubbleCard, cardLayoutParams())

        // 2. Onboarding / System Permissions Checklist Card
        val permCard = createCard()
        permCard.addView(sectionTitle(KaonaI18n.t(this, "onboarding_title")))

        val micGranted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        val overlayGranted = Settings.canDrawOverlays(this)
        val a11yGranted = KaonaAccessibilityInjectorService.isEnabled(this)
        val imeGranted = isKaonaImeEnabled()

        permCard.addView(
            buildPermissionRow(
                label = KaonaI18n.t(this, "perm_mic"),
                granted = micGranted,
                onAction = { requestAudioAndNotifPermissions(startBubbleOnSuccess = false) }
            )
        )
        permCard.addView(
            buildPermissionRow(
                label = KaonaI18n.t(this, "perm_overlay"),
                granted = overlayGranted,
                onAction = { openOverlayPermissionSettings() }
            )
        )
        permCard.addView(
            buildPermissionRow(
                label = KaonaI18n.t(this, "perm_a11y"),
                granted = a11yGranted,
                onAction = { showAccessibilityDisclosure() }
            )
        )
        permCard.addView(
            buildPermissionRow(
                label = KaonaI18n.t(this, "perm_ime"),
                granted = imeGranted,
                optional = true,
                onAction = {
                    startActivity(Intent(Settings.ACTION_INPUT_METHOD_SETTINGS))
                }
            )
        )
        col.addView(permCard, cardLayoutParams())

        // 3. Live Dictation Sandbox Card
        val sandboxCard = createCard()
        sandboxCard.addView(sectionTitle(KaonaI18n.t(this, "test_dictation_title")))

        val sandboxInput = createStyledEditText(
            hint = KaonaI18n.t(this, "test_dictation_hint"),
            multiLine = true
        )
        sandboxCard.addView(
            sandboxInput,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8); bottomMargin = dp(10) }
        )

        val sandboxWave = WaveformBarsView(this).apply {
            setAccentColors(app.primaryColorInt, app.secondaryColorInt)
            resetIdle()
            visibility = View.GONE
        }
        sandboxCard.addView(
            sandboxWave,
            LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(32)).apply {
                bottomMargin = dp(10)
            }
        )

        val sandboxStatus = TextView(this).apply {
            setTextColor(0xFF94A3B8.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            visibility = View.GONE
            setPadding(0, 0, 0, dp(8))
        }
        sandboxCard.addView(sandboxStatus)

        val testBtn = createPrimaryActionButton(KaonaI18n.t(this, "test_dictate_btn")) {}
        testBtn.setOnClickListener {
            if (!micGranted) {
                requestAudioAndNotifPermissions(startBubbleOnSuccess = false)
                return@setOnClickListener
            }
            if (!KaonaSpeechEngine.isRecording) {
                sandboxWave.visibility = View.VISIBLE
                sandboxStatus.visibility = View.VISIBLE
                sandboxStatus.text = KaonaI18n.t(this, "listening")
                testBtn.text = KaonaI18n.t(this, "test_stop_btn")
                KaonaSpeechEngine.startRecording(
                    context = this,
                    targetApp = "Kaona Sandbox",
                    onLevels = { bars -> sandboxWave.updateLevels(bars) },
                    onError = { err ->
                        sandboxStatus.text = err
                        sandboxWave.visibility = View.GONE
                        testBtn.text = KaonaI18n.t(this, "test_dictate_btn")
                    }
                )
            } else {
                sandboxStatus.text = KaonaI18n.t(this, "transcribing")
                sandboxWave.setProcessingState(true)
                testBtn.text = KaonaI18n.t(this, "test_dictate_btn")
                KaonaSpeechEngine.stopAndTranscribe(
                    context = this,
                    targetApp = "Kaona Sandbox",
                    saveToHistory = true
                ) { outcome ->
                    sandboxWave.setProcessingState(false)
                    sandboxWave.visibility = View.GONE
                    if (outcome.ok && outcome.text.isNotBlank()) {
                        val cur = sandboxInput.text?.toString().orEmpty()
                        val sep = if (cur.isBlank() || cur.endsWith(" ") || cur.endsWith("\n")) "" else " "
                        val updated = cur + sep + outcome.text + " "
                        sandboxInput.setText(updated)
                        sandboxInput.setSelection(updated.length)
                        sandboxStatus.text = "${KaonaI18n.t(this, "injected_ok")} · ${outcome.routeUsed} (${outcome.latencyMs} ms)"
                    } else if (outcome.deliveredToPc) {
                        sandboxStatus.text = KaonaI18n.t(this, "sent_to_pc")
                    } else {
                        sandboxStatus.text = outcome.errorMessage.ifBlank { KaonaI18n.t(this, "no_speech") }
                    }
                }
            }
        }
        sandboxCard.addView(testBtn)
        col.addView(sandboxCard, cardLayoutParams())

        // 4. Quick Routing Engine Selector Card
        val routeCard = createCard()
        routeCard.addView(sectionTitle(KaonaI18n.t(this, "routing_title")))

        val currentRoute = KaonaConfigStore.getRoutingMode(this)
        val routes = listOf(
            "auto_hybrid" to KaonaI18n.t(this, "route_auto_hybrid"),
            "standalone_cloud" to KaonaI18n.t(this, "route_standalone_cloud"),
            "strict_local" to KaonaI18n.t(this, "route_strict_local")
        )
        for ((modeId, modeLabel) in routes) {
            val active = currentRoute == modeId
            val rowBtn = TextView(this).apply {
                text = if (active) "◉  $modeLabel" else "○  $modeLabel"
                setTextColor(if (active) 0xFFF8FAFC.toInt() else 0xFF94A3B8.toInt())
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
                paint.isFakeBoldText = active
                setPadding(dp(14), dp(11), dp(14), dp(11))
                background = GradientDrawable().apply {
                    cornerRadius = dp(14).toFloat()
                    setColor(if (active) 0xFF1E2436.toInt() else 0xFF0E1017.toInt())
                    setStroke(1, if (active) app.primaryColorInt else 0xFF23293A.toInt())
                }
                setOnClickListener {
                    KaonaConfigStore.setRoutingMode(this@MainActivity, modeId)
                    renderActiveTab()
                }
            }
            routeCard.addView(
                rowBtn,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { topMargin = dp(8) }
            )
        }
        col.addView(routeCard, cardLayoutParams())

        return col
    }

    private fun buildPermissionRow(
        label: String,
        granted: Boolean,
        optional: Boolean = false,
        onAction: () -> Unit
    ): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(8), 0, dp(8))
        }
        val dot = TextView(this).apply {
            text = if (granted) "✓" else if (optional) "◦" else "!"
            gravity = Gravity.CENTER
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            paint.isFakeBoldText = true
            setTextColor(if (granted) 0xFF0B0C10.toInt() else 0xFFF8FAFC.toInt())
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(
                    when {
                        granted -> 0xFF34D399.toInt()
                        optional -> 0xFF334155.toInt()
                        else -> 0xFFF59E0B.toInt()
                    }
                )
            }
        }
        row.addView(dot, LinearLayout.LayoutParams(dp(22), dp(22)).apply { marginEnd = dp(10) })

        val tv = TextView(this).apply {
            text = label
            setTextColor(0xFFE2E8F0.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
        }
        row.addView(tv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginEnd = dp(8)
        })

        val actionPill = TextView(this).apply {
            text = if (granted) {
                KaonaI18n.t(this@MainActivity, "perm_granted")
            } else {
                KaonaI18n.t(this@MainActivity, "perm_grant")
            }
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            paint.isFakeBoldText = true
            setPadding(dp(12), dp(6), dp(12), dp(6))
            setTextColor(if (granted) 0xFF34D399.toInt() else 0xFF0B0C10.toInt())
            background = GradientDrawable().apply {
                cornerRadius = dp(12).toFloat()
                if (granted) {
                    setColor(0x1F34D399)
                    setStroke(1, 0x5534D399)
                } else {
                    setColor(0xFF5EEAD4.toInt())
                }
            }
            setOnClickListener { onAction() }
        }
        row.addView(actionPill)
        return row
    }

    private fun startFloatingBubbleWithChecks() {
        if (!Settings.canDrawOverlays(this)) {
            openOverlayPermissionSettings()
            return
        }
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            requestAudioAndNotifPermissions(startBubbleOnSuccess = true)
            return
        }
        KaonaOverlayBubbleService.start(this)
        mainHandler.postDelayed({ renderActiveTab() }, 220L)
    }

    /**
     * Google Play (Accessibility API) : information visible et consentement
     * explicite avant d'envoyer l'utilisateur dans les réglages d'accessibilité.
     */
    private fun showAccessibilityDisclosure() {
        AlertDialog.Builder(this)
            .setTitle(KaonaI18n.t(this, "a11y_disclosure_title"))
            .setMessage(KaonaI18n.t(this, "a11y_disclosure_body"))
            .setPositiveButton(KaonaI18n.t(this, "a11y_disclosure_agree")) { _, _ ->
                startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
            }
            .setNegativeButton(KaonaI18n.t(this, "a11y_disclosure_cancel"), null)
            .setCancelable(true)
            .show()
    }

    private fun openOverlayPermissionSettings() {
        try {
            val i = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:$packageName")
            )
            startActivity(i)
        } catch (_: Exception) {
            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION))
        }
    }

    private fun requestAudioAndNotifPermissions(startBubbleOnSuccess: Boolean) {
        pendingBubbleStartAfterMicPerm = startBubbleOnSuccess
        val perms = mutableListOf(Manifest.permission.RECORD_AUDIO)
        if (Build.VERSION.SDK_INT >= 33) {
            perms.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        requestPermissions(perms.toTypedArray(), REQ_PERMISSIONS)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_PERMISSIONS) {
            val micOk = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
            if (micOk && pendingBubbleStartAfterMicPerm && Settings.canDrawOverlays(this)) {
                pendingBubbleStartAfterMicPerm = false
                KaonaOverlayBubbleService.start(this)
            }
            renderActiveTab()
        }
    }

    private fun isKaonaImeEnabled(): Boolean {
        return try {
            val expected = ComponentName(this, KaonaSpeechIMEService::class.java)
            val raw = Settings.Secure.getString(contentResolver, Settings.Secure.ENABLED_INPUT_METHODS).orEmpty()
            raw.split(':').any { entry ->
                val cn = ComponentName.unflattenFromString(entry.substringBefore(';'))
                cn == expected
            }
        } catch (_: Exception) {
            false
        }
    }

    // =========================================================================
    // TAB 2 — HISTORIQUE & NOTES VOCALES
    // =========================================================================

    private fun buildTab2HistoryAndNotes(): View {
        val col = createPageColumn()
        val fmt = SimpleDateFormat("dd/MM HH:mm", Locale.getDefault())

        // 1. Voice Notes Vault Card
        val notesCard = createCard()
        notesCard.addView(sectionTitle(KaonaI18n.t(this, "notes_title")))

        val noteInput = createStyledEditText(KaonaI18n.t(this, "notes_hint"), multiLine = true)
        notesCard.addView(
            noteInput,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8); bottomMargin = dp(10) }
        )

        val noteBtnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        val voiceNoteBtn = createPrimaryActionButton(KaonaI18n.t(this, "notes_record_btn")) {}
        voiceNoteBtn.setOnClickListener {
            if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                requestAudioAndNotifPermissions(false)
                return@setOnClickListener
            }
            if (!KaonaSpeechEngine.isRecording) {
                voiceNoteBtn.text = KaonaI18n.t(this, "test_stop_btn")
                KaonaSpeechEngine.startRecording(
                    context = this,
                    targetApp = "Voice Notes",
                    onLevels = {},
                    onError = { err ->
                        Toast.makeText(this, err, Toast.LENGTH_SHORT).show()
                        voiceNoteBtn.text = KaonaI18n.t(this, "notes_record_btn")
                    }
                )
            } else {
                voiceNoteBtn.text = KaonaI18n.t(this, "transcribing")
                KaonaSpeechEngine.stopAndTranscribe(
                    context = this,
                    targetApp = "Voice Notes",
                    saveToHistory = false
                ) { outcome ->
                    if (outcome.ok && outcome.text.isNotBlank()) {
                        KaonaConfigStore.addNote(this, outcome.text, "voice")
                        KaonaIdClient.syncAll(this)
                    } else if (!outcome.ok && outcome.errorMessage.isNotBlank()) {
                        Toast.makeText(this, outcome.errorMessage, Toast.LENGTH_SHORT).show()
                    }
                    renderActiveTab()
                }
            }
        }
        val saveManualNoteBtn = createSecondaryButton(KaonaI18n.t(this, "notes_add_manual")) {
            val txt = noteInput.text?.toString()?.trim().orEmpty()
            if (txt.isNotEmpty()) {
                KaonaConfigStore.addNote(this, txt, "manual")
                KaonaIdClient.syncAll(this)
                renderActiveTab()
            }
        }

        noteBtnRow.addView(voiceNoteBtn, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginEnd = dp(8)
        })
        noteBtnRow.addView(saveManualNoteBtn)
        notesCard.addView(noteBtnRow)

        val notes = KaonaConfigStore.getNotes(this)
        if (notes.isEmpty()) {
            notesCard.addView(emptyHintLabel(KaonaI18n.t(this, "notes_empty")))
        } else {
            for (n in notes.take(30)) {
                notesCard.addView(
                    buildCopyShareDeleteItem(
                        primaryText = n.text,
                        metaText = "${fmt.format(Date(n.createdAt))} · ${n.source}",
                        onDelete = {
                            KaonaConfigStore.removeNote(this, n.id)
                            renderActiveTab()
                        }
                    )
                )
            }
        }
        col.addView(notesCard, cardLayoutParams())

        // 2. Recent Dictations History Card
        val histCard = createCard()
        val histHeader = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        histHeader.addView(
            sectionTitle(KaonaI18n.t(this, "history_title")),
            LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f)
        )
        val history = KaonaConfigStore.getHistory(this)
        if (history.isNotEmpty()) {
            val clearBtn = TextView(this).apply {
                text = "✕"
                setTextColor(0xFF94A3B8.toInt())
                setPadding(dp(10), dp(4), dp(6), dp(4))
                setOnClickListener {
                    KaonaConfigStore.clearHistory(this@MainActivity)
                    renderActiveTab()
                }
            }
            histHeader.addView(clearBtn)
        }
        histCard.addView(histHeader)

        if (history.isEmpty()) {
            histCard.addView(emptyHintLabel(KaonaI18n.t(this, "history_empty")))
        } else {
            for (h in history.take(40)) {
                histCard.addView(
                    buildCopyShareDeleteItem(
                        primaryText = h.text,
                        metaText = "${h.targetApp} · ${h.routeUsed} · ${h.latencyMs} ms · ${fmt.format(Date(h.createdAt))}",
                        onDelete = null
                    )
                )
            }
        }
        col.addView(histCard, cardLayoutParams())

        return col
    }

    private fun buildCopyShareDeleteItem(
        primaryText: String,
        metaText: String,
        onDelete: (() -> Unit)?
    ): View {
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(12), dp(10), dp(12), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xFF0E1018.toInt())
                setStroke(1, 0xFF212738.toInt())
            }
            setOnClickListener {
                copyTextWithToast(primaryText)
            }
        }
        val body = TextView(this).apply {
            text = primaryText
            setTextColor(0xFFF1F5F9.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
        }
        box.addView(body)

        val bottom = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(6), 0, 0)
        }
        val meta = TextView(this).apply {
            text = metaText
            setTextColor(0xFF64748B.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
        }
        bottom.addView(meta, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))

        val shareBtn = TextView(this).apply {
            text = "↗"
            setTextColor(0xFF94A3B8.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            setPadding(dp(8), dp(2), dp(8), dp(2))
            setOnClickListener {
                val sendIntent = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_TEXT, primaryText)
                }
                startActivity(Intent.createChooser(sendIntent, "Kaona Flow"))
            }
        }
        bottom.addView(shareBtn)

        if (onDelete != null) {
            val delBtn = TextView(this).apply {
                text = "✕"
                setTextColor(0xFFFB7185.toInt())
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
                setPadding(dp(8), dp(2), dp(4), dp(2))
                setOnClickListener { onDelete() }
            }
            bottom.addView(delBtn)
        }
        box.addView(bottom)

        return FrameLayout(this).apply {
            addView(box)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8) }
        }
    }

    // =========================================================================
    // TAB 3 — DICTIONNAIRE PERSONNEL & SNIPPETS VOCAUX
    // =========================================================================

    private fun buildTab3DictionaryAndSnippets(): View {
        val col = createPageColumn()

        // 1. Custom Dictionary Card
        val dictCard = createCard()
        dictCard.addView(sectionTitle(KaonaI18n.t(this, "dict_title")))
        dictCard.addView(
            sectionCaption("Built-in: Uppwind Studio · Kaona Flow · Claude Code · Antigravity")
        )

        val origInput = createStyledEditText(KaonaI18n.t(this, "dict_orig_hint"))
        val corrInput = createStyledEditText(KaonaI18n.t(this, "dict_corr_hint"))
        dictCard.addView(origInput, fieldLayoutParams())
        dictCard.addView(corrInput, fieldLayoutParams())
        dictCard.addView(
            createPrimaryActionButton(KaonaI18n.t(this, "dict_add_btn")) {
                val o = origInput.text?.toString()?.trim().orEmpty()
                val c = corrInput.text?.toString()?.trim().orEmpty()
                if (o.isNotEmpty() && c.isNotEmpty()) {
                    KaonaSpeechEngine.acceptAutoLearnCandidate(this, o, c)
                    renderActiveTab()
                }
            },
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8) }
        )

        for ((orig, corr) in KaonaConfigStore.getDictionary(this)) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(12), dp(9), dp(10), dp(9))
                background = GradientDrawable().apply {
                    cornerRadius = dp(12).toFloat()
                    setColor(0xFF0E1018.toInt())
                    setStroke(1, 0xFF212738.toInt())
                }
            }
            val label = TextView(this).apply {
                text = "$orig  →  $corr"
                setTextColor(0xFFE2E8F0.toInt())
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            }
            val del = TextView(this).apply {
                text = "✕"
                setTextColor(0xFFFB7185.toInt())
                setPadding(dp(10), dp(4), dp(6), dp(4))
                setOnClickListener {
                    KaonaConfigStore.removeDictionaryEntry(this@MainActivity, orig)
                    renderActiveTab()
                }
            }
            row.addView(label, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            row.addView(del)
            dictCard.addView(row, fieldLayoutParams())
        }
        col.addView(dictCard, cardLayoutParams())

        // 2. Voice Snippets Card
        val snipCard = createCard()
        snipCard.addView(sectionTitle(KaonaI18n.t(this, "snippets_title")))

        val trigInput = createStyledEditText(KaonaI18n.t(this, "snip_trigger_hint"))
        val expInput = createStyledEditText(KaonaI18n.t(this, "snip_expand_hint"), multiLine = true)
        snipCard.addView(trigInput, fieldLayoutParams())
        snipCard.addView(expInput, fieldLayoutParams())
        snipCard.addView(
            createPrimaryActionButton(KaonaI18n.t(this, "snip_add_btn")) {
                val t = trigInput.text?.toString()?.trim().orEmpty()
                val e = expInput.text?.toString()?.trim().orEmpty()
                if (t.isNotEmpty() && e.isNotEmpty()) {
                    KaonaConfigStore.addOrUpdateSnippet(this, t, e)
                    KaonaIdClient.syncAll(this)
                    renderActiveTab()
                }
            },
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { topMargin = dp(8) }
        )

        for (snip in KaonaConfigStore.getSnippets(this)) {
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
                gravity = Gravity.CENTER_VERTICAL
                setPadding(dp(12), dp(9), dp(10), dp(9))
                background = GradientDrawable().apply {
                    cornerRadius = dp(12).toFloat()
                    setColor(0xFF0E1018.toInt())
                    setStroke(1, 0xFF212738.toInt())
                }
            }
            val txt = TextView(this).apply {
                text = "🎙 \"${snip.trigger}\"  →  ${snip.expansion}"
                setTextColor(0xFFE2E8F0.toInt())
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            }
            val del = TextView(this).apply {
                text = "✕"
                setTextColor(0xFFFB7185.toInt())
                setPadding(dp(10), dp(4), dp(6), dp(4))
                setOnClickListener {
                    KaonaConfigStore.removeSnippet(this@MainActivity, snip.id)
                    renderActiveTab()
                }
            }
            row.addView(txt, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            row.addView(del)
            snipCard.addView(row, fieldLayoutParams())
        }
        col.addView(snipCard, cardLayoutParams())

        return col
    }

    // =========================================================================
    // TAB 4 — CONTINUITYMIC PAIRING & KAONA ID CLOUD SYNC
    // =========================================================================

    private fun buildTab4ContinuityAndKaonaId(): View {
        val col = createPageColumn()
        val app = KaonaConfigStore.getAppearance(this)

        // 1. Kaona ID Cloud Sync Card
        val idCard = createCard()
        idCard.addView(sectionTitle(KaonaI18n.t(this, "kaona_id_title")))
        idCard.addView(sectionCaption(KaonaI18n.t(this, "kaona_id_desc")))

        val signedToken = KaonaConfigStore.getKaonaIdToken(this)
        val savedEmail = KaonaConfigStore.getKaonaIdEmail(this)
        val syncStatusLabel = TextView(this).apply {
            setTextColor(0xFF5EEAD4.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(0, dp(8), 0, dp(4))
        }

        if (signedToken.isNotBlank()) {
            val lastMs = KaonaConfigStore.getLastSyncMs(this)
            val syncInfo = if (lastMs > 0L) {
                val fmt = SimpleDateFormat("dd/MM HH:mm:ss", Locale.getDefault())
                "✓ $savedEmail · Sync ${fmt.format(Date(lastMs))}"
            } else {
                "✓ $savedEmail"
            }
            syncStatusLabel.text = syncInfo
            idCard.addView(syncStatusLabel)

            idCard.addView(
                createPrimaryActionButton(KaonaI18n.t(this, "sync_now_btn")) {
                    syncStatusLabel.text = "↻ Synchronizing…"
                    KaonaIdClient.syncAll(this) { res ->
                        Toast.makeText(this, res.message, Toast.LENGTH_SHORT).show()
                        renderActiveTab()
                    }
                },
                fieldLayoutParams()
            )
            idCard.addView(
                createSecondaryButton(KaonaI18n.t(this, "sign_out_btn")) {
                    KaonaConfigStore.clearKaonaIdSession(this)
                    renderActiveTab()
                },
                fieldLayoutParams()
            )
        } else {
            val emailInput = createStyledEditText(KaonaI18n.t(this, "email_hint")).apply {
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS
                if (savedEmail.isNotBlank()) setText(savedEmail)
            }
            val codeInput = createStyledEditText(KaonaI18n.t(this, "code_hint")).apply {
                inputType = InputType.TYPE_CLASS_NUMBER
            }
            idCard.addView(emailInput, fieldLayoutParams())
            idCard.addView(
                createSecondaryButton(KaonaI18n.t(this, "send_code_btn")) {
                    val em = emailInput.text?.toString()?.trim().orEmpty()
                    syncStatusLabel.text = "…"
                    KaonaIdClient.requestMagicLink(this, em) { res ->
                        syncStatusLabel.text = if (res.ok) "✓ Code sent to $em" else "✕ ${res.message}"
                    }
                },
                fieldLayoutParams()
            )
            idCard.addView(codeInput, fieldLayoutParams())
            idCard.addView(
                createPrimaryActionButton(KaonaI18n.t(this, "verify_code_btn")) {
                    val em = emailInput.text?.toString()?.trim().orEmpty()
                    val cd = codeInput.text?.toString()?.trim().orEmpty()
                    syncStatusLabel.text = "…"
                    KaonaIdClient.verifyMagicCode(this, em, cd) { res ->
                        Toast.makeText(this, res.message, Toast.LENGTH_SHORT).show()
                        renderActiveTab()
                    }
                },
                fieldLayoutParams()
            )
            idCard.addView(syncStatusLabel)
        }
        col.addView(idCard, cardLayoutParams())

        // 2. PC ContinuityMic Gateway Pairing Card
        val pcCard = createCard()
        val cont = KaonaConfigStore.getContinuityConfig(this)
        pcCard.addView(
            sectionTitle(
                if (cont.pcName.isNotBlank()) {
                    "${KaonaI18n.t(this, "continuity_title")} · ${cont.pcName}"
                } else {
                    KaonaI18n.t(this, "continuity_title")
                }
            )
        )

        val pairUriInput = createStyledEditText(KaonaI18n.t(this, "pair_uri_hint"))
        pcCard.addView(pairUriInput, fieldLayoutParams())
        pcCard.addView(
            createSecondaryButton(KaonaI18n.t(this, "pair_apply_btn")) {
                val raw = pairUriInput.text?.toString().orEmpty()
                when (val link = KaonaConfigStore.parsePairingUri(raw)) {
                    // Lien v3 : même confirmation et inscription que par le QR Code.
                    is KaonaConfigStore.PairingLink.V3 -> showV3PairingDialog(link)
                    is KaonaConfigStore.PairingLink.V2 -> {
                        val parsed = KaonaConfigStore.applyPairing(this, link.pairing)
                        if (parsed == null) {
                            // Appairage v3 en place, l'ancien format est refusé.
                            showLegacyPairingBlocked()
                        } else {
                            Toast.makeText(this, "✓ Paired (${parsed.host}:${parsed.port})", Toast.LENGTH_SHORT).show()
                            renderActiveTab()
                        }
                    }
                    null -> Toast.makeText(this, "Invalid kaonaspeech://pair URI", Toast.LENGTH_SHORT).show()
                }
            },
            fieldLayoutParams()
        )

        val pingResultView = TextView(this).apply {
            setTextColor(0xFF5EEAD4.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(0, dp(6), 0, dp(4))
        }
        val v3Fingerprint = if (cont.secure) KaonaConfigStore.storedGatewayV3Fingerprint(this) else null
        if (v3Fingerprint != null) {
            // Appairage v3 : adresses et secret viennent de l'inscription ; pas de champs modifiables
            // (une saisie manuelle mélangerait l'ancien format et le nouveau).
            pcCard.addView(TextView(this).apply {
                text = KaonaI18n.t(this@MainActivity, "pair_v3_status")
                    .replace("{pc}", cont.pcName.ifBlank { cont.host })
                    .replace("{endpoint}", "${cont.host}:${cont.port}")
                    .replace("{fp}", KaonaGatewayTls.shortFingerprint(v3Fingerprint))
                setTextColor(0xFF5EEAD4.toInt())
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
                setPadding(0, dp(8), 0, dp(4))
            })
            pcCard.addView(
                createPrimaryActionButton(KaonaI18n.t(this, "ping_btn")) {
                    pingResultView.text = "…"
                    KaonaSpeechEngine.pingPcGateway(this) { ok, msg ->
                        pingResultView.setTextColor(if (ok) 0xFF34D399.toInt() else 0xFFFB7185.toInt())
                        pingResultView.text = msg
                    }
                },
                fieldLayoutParams()
            )
            pcCard.addView(
                createSecondaryButton(KaonaI18n.t(this, "pair_v3_unpair")) {
                    KaonaConfigStore.clearGatewayV3(this)
                    renderActiveTab()
                },
                fieldLayoutParams()
            )
        } else {
            val hostInput = createStyledEditText(KaonaI18n.t(this, "pc_host_hint")).apply {
                setText(cont.host)
            }
            val portInput = createStyledEditText(KaonaI18n.t(this, "pc_port_hint")).apply {
                inputType = InputType.TYPE_CLASS_NUMBER
                setText(cont.port.toString())
            }
            val tokenInput = createStyledEditText(KaonaI18n.t(this, "pc_token_hint")).apply {
                setText(cont.token)
            }
            pcCard.addView(hostInput, fieldLayoutParams())
            pcCard.addView(portInput, fieldLayoutParams())
            pcCard.addView(tokenInput, fieldLayoutParams())

            pcCard.addView(
                createPrimaryActionButton(KaonaI18n.t(this, "save_ping_btn")) {
                    val updated = cont.copy(
                        host = hostInput.text?.toString()?.trim().orEmpty(),
                        port = portInput.text?.toString()?.toIntOrNull() ?: 18766,
                        token = tokenInput.text?.toString()?.trim().orEmpty()
                    )
                    KaonaConfigStore.saveContinuityConfig(this, updated)
                    pingResultView.text = "Pinging…"
                    KaonaSpeechEngine.pingPcGateway(this) { ok, msg ->
                        pingResultView.setTextColor(if (ok) 0xFF34D399.toInt() else 0xFFFB7185.toInt())
                        pingResultView.text = msg
                    }
                },
                fieldLayoutParams()
            )
        }
        pcCard.addView(pingResultView)

        // Continuity Action Mode selector
        val actionTitle = TextView(this).apply {
            text = KaonaI18n.t(this@MainActivity, "continuity_action_label")
            setTextColor(0xFFCBD5E1.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            paint.isFakeBoldText = true
            setPadding(0, dp(12), 0, dp(4))
        }
        pcCard.addView(actionTitle)

        val actions = listOf(
            "android_cursor" to KaonaI18n.t(this, "action_android_cursor"),
            "inject_pc" to KaonaI18n.t(this, "action_inject_pc"),
            "save_note" to KaonaI18n.t(this, "action_save_note")
        )
        for ((actId, actLabel) in actions) {
            val selected = cont.continuityAction == actId
            val btn = TextView(this).apply {
                text = if (selected) "◉  $actLabel" else "○  $actLabel"
                setTextColor(if (selected) 0xFFF8FAFC.toInt() else 0xFF94A3B8.toInt())
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
                paint.isFakeBoldText = selected
                setPadding(dp(12), dp(10), dp(12), dp(10))
                background = GradientDrawable().apply {
                    cornerRadius = dp(12).toFloat()
                    setColor(if (selected) 0xFF1E2436.toInt() else 0xFF0E1017.toInt())
                    setStroke(1, if (selected) app.secondaryColorInt else 0xFF23293A.toInt())
                }
                setOnClickListener {
                    KaonaConfigStore.setContinuityAction(this@MainActivity, actId)
                    renderActiveTab()
                }
            }
            pcCard.addView(btn, fieldLayoutParams())
        }

        col.addView(pcCard, cardLayoutParams())

        // 3. Kaona Clipboard pairing (v1: relay, see KaonaClipboard.kt)
        val clipCard = createCard()
        clipCard.addView(sectionTitle(KaonaClipboard.t(this, "title")))
        clipCard.addView(sectionCaption(KaonaClipboard.t(this, "desc")))
        val clipPaired = KaonaClipboard.isPaired(this)
        clipCard.addView(TextView(this).apply {
            text = KaonaClipboard.t(this@MainActivity, if (clipPaired) "paired" else "not_paired")
            setTextColor(if (clipPaired) 0xFF5EEAD4.toInt() else 0xFF94A3B8.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(0, dp(8), 0, dp(4))
        })
        if (clipPaired) {
            // Receiving (computer -> phone): the relay's vault, with a Copy button per clip.
            clipCard.addView(subLabel(KaonaClipboard.t(this, "recv_title")))
            val receivedList = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
            clipReceiveList = receivedList
            clipCard.addView(receivedList, fieldLayoutParams())
            clipCard.addView(
                createSecondaryButton(KaonaClipboard.t(this, "recv_refresh")) { loadReceivedClips() },
                fieldLayoutParams()
            )
            renderReceivedClips()
            if (clipReceived == null) loadReceivedClips()
            clipCard.addView(
                createSecondaryButton(KaonaClipboard.t(this, "unpair_btn")) {
                    KaonaClipboard.clearSyncKey(this)
                    clipReceived = null
                    clipReceiveList = null
                    renderActiveTab()
                },
                fieldLayoutParams()
            )
        } else {
            val clipLinkInput = createStyledEditText(KaonaClipboard.t(this, "paste_hint")).apply {
                inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI
            }
            clipCard.addView(clipLinkInput, fieldLayoutParams())
            clipCard.addView(
                createPrimaryActionButton(KaonaClipboard.t(this, "pair_btn")) {
                    val key = KaonaClipboard.parsePairingKey(clipLinkInput.text?.toString())
                    if (key == null) {
                        Toast.makeText(this, KaonaClipboard.t(this, "pair_invalid"), Toast.LENGTH_SHORT).show()
                    } else {
                        // « coller le lien » demande toujours confirmation, avec
                        // l'empreinte de la clé (et de l'ancienne s'il y en a une).
                        AlertDialog.Builder(this)
                            .setTitle(KaonaClipboard.t(this, "title"))
                            .setMessage(KaonaClipboardPairingPrompt.message(this, key))
                            .setPositiveButton(KaonaClipboard.t(this, "pair_btn")) { _, _ ->
                                val ok = KaonaClipboard.saveSyncKey(this, key)
                                Toast.makeText(
                                    this,
                                    KaonaClipboard.t(this, if (ok) "pair_ok" else "pair_invalid"),
                                    Toast.LENGTH_SHORT
                                ).show()
                                if (ok) renderActiveTab()
                            }
                            .setNegativeButton(KaonaClipboard.t(this, "cancel"), null)
                            .setCancelable(true)
                            .show()
                    }
                },
                fieldLayoutParams()
            )
        }
        col.addView(clipCard, cardLayoutParams())
        return col
    }

    // =========================================================================
    // TAB 5 — STUDIO BULLE & PARAMÈTRES (Appearance, 15 Languages, Keys, Shield, Backup)
    // =========================================================================

    private fun buildTab5BubbleStudioAndSettings(): View {
        val col = createPageColumn()
        var currentApp = KaonaConfigStore.getAppearance(this)

        // 1. Bubble Appearance Studio Card
        val studioCard = createCard()
        studioCard.addView(sectionTitle(KaonaI18n.t(this, "studio_title")))

        // Live Preview Pill
        val previewFrame = FrameLayout(this).apply {
            setPadding(dp(16), dp(16), dp(16), dp(16))
            background = GradientDrawable().apply {
                cornerRadius = dp(18).toFloat()
                setColor(0xFF08090D.toInt())
                setStroke(1, 0xFF1F2536.toInt())
            }
        }
        val previewPill = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(14), dp(10), dp(14), dp(10))
        }
        val previewOrb = KaonaOverlayBubbleService.SoftKaonaOrbView(this)
        val previewTargetBadge = TextView(this).apply {
            text = "WhatsApp"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setPadding(dp(8), dp(2), dp(8), dp(2))
        }
        val previewWave = WaveformBarsView(this).apply {
            resetIdle()
        }
        previewPill.addView(previewOrb, LinearLayout.LayoutParams(dp(28), dp(28)).apply { marginEnd = dp(8) })
        previewPill.addView(previewTargetBadge, LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.WRAP_CONTENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { marginEnd = dp(10) })
        previewPill.addView(previewWave, LinearLayout.LayoutParams(0, dp(24), 1f))
        previewFrame.addView(previewPill)
        studioCard.addView(previewFrame, fieldLayoutParams())

        fun refreshLivePreview() {
            previewPill.background = KaonaConfigStore.buildBubbleBackground(currentApp, dp(24).toFloat(), true)
            previewOrb.setColors(currentApp.primaryColorInt, currentApp.secondaryColorInt, currentApp.glowEnabled)
            previewWave.setAccentColors(currentApp.primaryColorInt, currentApp.secondaryColorInt)
            previewTargetBadge.visibility = if (currentApp.showTargetApp) View.VISIBLE else View.GONE
            previewTargetBadge.setTextColor(currentApp.textColorPrimary)
            previewTargetBadge.background = GradientDrawable().apply {
                cornerRadius = dp(9).toFloat()
                setColor(KaonaConfigStore.withAlpha(currentApp.primaryColorInt, 0.24f))
            }
        }
        refreshLivePreview()

        // 5 Surface Modes
        studioCard.addView(subLabel(KaonaI18n.t(this, "surface_mode_label")))
        val surfaceRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for ((modeKey, modeTitle) in KaonaConfigStore.SURFACE_MODES) {
            val active = currentApp.surfaceMode == modeKey
            val pill = TextView(this).apply {
                text = modeTitle
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                paint.isFakeBoldText = active
                setTextColor(if (active) 0xFF0B0C10.toInt() else 0xFFCBD5E1.toInt())
                setPadding(dp(12), dp(7), dp(12), dp(7))
                background = GradientDrawable().apply {
                    cornerRadius = dp(14).toFloat()
                    setColor(if (active) currentApp.secondaryColorInt else 0xFF1A1F2E.toInt())
                }
                setOnClickListener {
                    currentApp = currentApp.copy(surfaceMode = modeKey)
                    KaonaConfigStore.saveAppearance(this@MainActivity, currentApp)
                    renderActiveTab()
                }
            }
            surfaceRow.addView(pill, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT
            ).apply { marginEnd = dp(8) })
        }
        studioCard.addView(
            HorizontalScrollView(this).apply {
                isHorizontalScrollBarEnabled = false
                addView(surfaceRow)
            },
            fieldLayoutParams()
        )

        // Opacity SeekBar (20% - 100%)
        val opPctInitial = (currentApp.opacity * 100).toInt()
        val opLabel = subLabel("${KaonaI18n.t(this, "opacity_label")}: $opPctInitial%")
        studioCard.addView(opLabel)
        val opacitySeek = SeekBar(this).apply {
            max = 80 // maps 0..80 -> 20%..100%
            progress = (opPctInitial - 20).coerceIn(0, 80)
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(sb: SeekBar?, progress: Int, fromUser: Boolean) {
                    val pct = (progress + 20).coerceIn(20, 100)
                    opLabel.text = "${KaonaI18n.t(this@MainActivity, "opacity_label")}: $pct%"
                    currentApp = currentApp.copy(opacity = pct / 100f)
                    KaonaConfigStore.saveAppearance(this@MainActivity, currentApp)
                    refreshLivePreview()
                }

                override fun onStartTrackingTouch(sb: SeekBar?) {}
                override fun onStopTrackingTouch(sb: SeekBar?) {}
            })
        }
        studioCard.addView(opacitySeek, fieldLayoutParams())

        // 6 Colored Accent Pill Buttons (Violet, Mint, Gold, Coral, Sky, Rose)
        studioCard.addView(subLabel(KaonaI18n.t(this, "accent_label")))
        val accentRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }
        for (preset in KaonaConfigStore.ACCENT_PRESETS) {
            val pColor = KaonaConfigStore.parseHexColor(preset.primaryHex, Color.MAGENTA)
            val sColor = KaonaConfigStore.parseHexColor(preset.secondaryHex, Color.CYAN)
            val isSelected = currentApp.accentPrimary.equals(preset.primaryHex, ignoreCase = true)

            val colorPill = TextView(this).apply {
                text = if (isSelected) "✓ ${preset.label}" else preset.label
                setTextColor(0xFF0B0C10.toInt())
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
                paint.isFakeBoldText = true
                setPadding(dp(14), dp(8), dp(14), dp(8))
                background = GradientDrawable().apply {
                    cornerRadius = dp(16).toFloat()
                    colors = intArrayOf(pColor, sColor)
                    orientation = GradientDrawable.Orientation.LEFT_RIGHT
                    if (isSelected) {
                        setStroke(dp(2), 0xFFFFFFFF.toInt())
                    }
                }
                setOnClickListener {
                    currentApp = currentApp.copy(
                        accentPrimary = preset.primaryHex,
                        accentSecondary = preset.secondaryHex
                    )
                    KaonaConfigStore.saveAppearance(this@MainActivity, currentApp)
                    rebuildFullScreen()
                }
            }
            accentRow.addView(
                colorPill,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT
                ).apply { marginEnd = dp(8) }
            )
        }
        studioCard.addView(
            HorizontalScrollView(this).apply {
                isHorizontalScrollBarEnabled = false
                addView(accentRow)
            },
            fieldLayoutParams()
        )

        // Glow Switch & Show Target App Switch
        studioCard.addView(
            buildSwitchRow(
                label = KaonaI18n.t(this, "glow_label"),
                checked = currentApp.glowEnabled
            ) { enabled ->
                currentApp = currentApp.copy(glowEnabled = enabled)
                KaonaConfigStore.saveAppearance(this, currentApp)
                refreshLivePreview()
            }
        )
        studioCard.addView(
            buildSwitchRow(
                label = KaonaI18n.t(this, "target_app_label"),
                checked = currentApp.showTargetApp
            ) { enabled ->
                currentApp = currentApp.copy(showTargetApp = enabled)
                KaonaConfigStore.saveAppearance(this, currentApp)
                refreshLivePreview()
            }
        )
        col.addView(studioCard, cardLayoutParams())

        // 2. 15-Language Selector Card (kaona:locale)
        val langCard = createCard()
        langCard.addView(sectionTitle(KaonaI18n.t(this, "lang_title")))

        val langCodes = mutableListOf("auto")
        val langLabels = mutableListOf(KaonaI18n.t(this, "lang_auto"))
        for (opt in KaonaI18n.SUPPORTED_LANGUAGES) {
            langCodes.add(opt.code)
            langLabels.add("${opt.nativeName} (${opt.code.uppercase(Locale.ROOT)})")
        }

        val currentPref = KaonaI18n.getRawLocalePref(this)
        val initialIdx = langCodes.indexOf(currentPref).coerceAtLeast(0)

        val spinner = Spinner(this).apply {
            adapter = ArrayAdapter(
                this@MainActivity,
                android.R.layout.simple_spinner_dropdown_item,
                langLabels
            )
            setSelection(initialIdx, false)
            background = GradientDrawable().apply {
                cornerRadius = dp(12).toFloat()
                setColor(0xFF1E2436.toInt())
                setStroke(1, 0xFF334155.toInt())
            }
            setPadding(dp(10), dp(6), dp(10), dp(6))
            onItemSelectedListener = object : AdapterView.OnItemSelectedListener {
                override fun onItemSelected(parent: AdapterView<*>?, view: View?, pos: Int, id: Long) {
                    (view as? TextView)?.setTextColor(0xFFF8FAFC.toInt())
                    val chosen = langCodes.getOrElse(pos) { "auto" }
                    if (chosen != KaonaI18n.getRawLocalePref(this@MainActivity)) {
                        KaonaI18n.setLocalePref(this@MainActivity, chosen)
                    }
                }

                override fun onNothingSelected(parent: AdapterView<*>?) {}
            }
        }
        langCard.addView(spinner, fieldLayoutParams())
        col.addView(langCard, cardLayoutParams())

        // 3. 100% Strict Local Mode Shield Card
        val shieldCard = createCard()
        shieldCard.addView(sectionTitle(KaonaI18n.t(this, "strict_shield_title")))
        shieldCard.addView(sectionCaption(KaonaI18n.t(this, "strict_shield_desc")))
        shieldCard.addView(
            buildSwitchRow(
                label = KaonaI18n.t(this, "strict_local_badge"),
                checked = KaonaConfigStore.isStrictLocalOnly(this)
            ) { enabled ->
                KaonaConfigStore.setStrictLocalOnly(this, enabled)
                rebuildFullScreen()
            }
        )
        col.addView(shieldCard, cardLayoutParams())

        // 4. Autonomous Mobile AI API Keys Card
        val keysCard = createCard()
        keysCard.addView(sectionTitle(KaonaI18n.t(this, "keys_title")))

        val geminiInput = createStyledEditText("Gemini API Key (AIza...)", secret = true).apply {
            setText(KaonaConfigStore.getApiKey(this@MainActivity, "gemini"))
        }
        val geminiModelInput = createStyledEditText("Gemini Model (gemini-2.5-flash)").apply {
            setText(KaonaConfigStore.getGeminiModel(this@MainActivity))
        }
        val groqInput = createStyledEditText("Groq API Key (gsk_...)", secret = true).apply {
            setText(KaonaConfigStore.getApiKey(this@MainActivity, "groq"))
        }
        val openaiInput = createStyledEditText("OpenAI API Key (sk-...)", secret = true).apply {
            setText(KaonaConfigStore.getApiKey(this@MainActivity, "openai"))
        }

        keysCard.addView(geminiInput, fieldLayoutParams())
        keysCard.addView(geminiModelInput, fieldLayoutParams())
        keysCard.addView(groqInput, fieldLayoutParams())
        keysCard.addView(openaiInput, fieldLayoutParams())
        keysCard.addView(
            createPrimaryActionButton("✓ Save AI Keys") {
                KaonaConfigStore.setApiKey(this, "gemini", geminiInput.text?.toString().orEmpty())
                KaonaConfigStore.setGeminiModel(this, geminiModelInput.text?.toString().orEmpty())
                KaonaConfigStore.setApiKey(this, "groq", groqInput.text?.toString().orEmpty())
                KaonaConfigStore.setApiKey(this, "openai", openaiInput.text?.toString().orEmpty())
                KaonaIdClient.syncAll(this)
                Toast.makeText(this, "✓ Keys saved", Toast.LENGTH_SHORT).show()
            },
            fieldLayoutParams()
        )
        col.addView(keysCard, cardLayoutParams())

        // 5. Vault Backup Export / Import (.kaona-backup)
        val backupCard = createCard()
        backupCard.addView(sectionTitle(KaonaI18n.t(this, "backup_title")))
        val backupBtnRow = LinearLayout(this).apply { orientation = LinearLayout.HORIZONTAL }

        val exportBtn = createSecondaryButton(KaonaI18n.t(this, "export_vault_btn")) {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/json"
                putExtra(Intent.EXTRA_TITLE, "kaona-speech-vault.kaona-backup")
            }
            try {
                startActivityForResult(intent, REQ_EXPORT_VAULT)
            } catch (_: Exception) {
                copyTextWithToast(KaonaConfigStore.exportVaultJson(this))
            }
        }

        val importBtn = createSecondaryButton(KaonaI18n.t(this, "import_vault_btn")) {
            AlertDialog.Builder(this)
                .setTitle(KaonaI18n.t(this, "import_vault_btn"))
                .setItems(arrayOf("Merge with current vault", "Replace current vault")) { _, which ->
                    pendingImportMergeMode = (which == 0)
                    val openIntent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "*/*"
                    }
                    try {
                        startActivityForResult(openIntent, REQ_IMPORT_VAULT)
                    } catch (_: Exception) {
                        Toast.makeText(this, "File picker unavailable", Toast.LENGTH_SHORT).show()
                    }
                }
                .show()
        }

        backupBtnRow.addView(exportBtn, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginEnd = dp(8)
        })
        backupBtnRow.addView(importBtn, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
        backupCard.addView(backupBtnRow, fieldLayoutParams())
        col.addView(backupCard, cardLayoutParams())

        return col
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (resultCode != RESULT_OK || data?.data == null) return
        val uri = data.data ?: return

        when (requestCode) {
            REQ_EXPORT_VAULT -> {
                try {
                    val json = KaonaConfigStore.exportVaultJson(this)
                    contentResolver.openOutputStream(uri)?.use { os ->
                        os.write(json.toByteArray(Charsets.UTF_8))
                    }
                    Toast.makeText(this, "✓ Vault exported (.kaona-backup)", Toast.LENGTH_SHORT).show()
                } catch (e: Exception) {
                    Toast.makeText(this, "Export error: ${e.message}", Toast.LENGTH_SHORT).show()
                }
            }
            REQ_IMPORT_VAULT -> {
                try {
                    val raw = contentResolver.openInputStream(uri)?.bufferedReader(Charsets.UTF_8)?.readText().orEmpty()
                    val ok = KaonaConfigStore.importVaultJson(this, raw, merge = pendingImportMergeMode)
                    Toast.makeText(
                        this,
                        if (ok) "✓ Vault imported" else "✕ Invalid .kaona-backup file",
                        Toast.LENGTH_SHORT
                    ).show()
                    if (ok) rebuildFullScreen()
                } catch (e: Exception) {
                    Toast.makeText(this, "Import error: ${e.message}", Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    // --- Reusable Dark Kaona Studio UI Builders ---

    private fun createPageColumn(): LinearLayout {
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(14), dp(14), dp(28))
        }
    }

    private fun createCard(): LinearLayout {
        return LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(16), dp(16), dp(16), dp(16))
            background = GradientDrawable().apply {
                cornerRadius = dp(20).toFloat()
                setColor(0xFF141720.toInt())
                setStroke(1, 0xFF232838.toInt())
            }
        }
    }

    private fun cardLayoutParams(): LinearLayout.LayoutParams {
        return LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { bottomMargin = dp(14) }
    }

    private fun fieldLayoutParams(): LinearLayout.LayoutParams {
        return LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT
        ).apply { topMargin = dp(8) }
    }

    private fun sectionTitle(textStr: String): TextView {
        return TextView(this).apply {
            text = textStr
            setTextColor(0xFFF8FAFC.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 15.5f)
            paint.isFakeBoldText = true
        }
    }

    private fun sectionCaption(textStr: String): TextView {
        return TextView(this).apply {
            text = textStr
            setTextColor(0xFF8E99B0.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            setPadding(0, dp(4), 0, dp(4))
        }
    }

    private fun subLabel(textStr: String): TextView {
        return TextView(this).apply {
            text = textStr
            setTextColor(0xFFCBD5E1.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            paint.isFakeBoldText = true
            setPadding(0, dp(10), 0, dp(2))
        }
    }

    private fun emptyHintLabel(textStr: String): TextView {
        return TextView(this).apply {
            text = textStr
            setTextColor(0xFF64748B.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            setPadding(0, dp(12), 0, dp(4))
        }
    }

    private fun createStyledEditText(
        hint: String,
        multiLine: Boolean = false,
        secret: Boolean = false
    ): EditText {
        return EditText(this).apply {
            this.hint = hint
            setHintTextColor(0xFF64748B.toInt())
            setTextColor(0xFFF8FAFC.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            setPadding(dp(14), dp(11), dp(14), dp(11))
            inputType = when {
                secret -> InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_PASSWORD
                multiLine -> InputType.TYPE_CLASS_TEXT or
                    InputType.TYPE_TEXT_FLAG_MULTI_LINE or
                    InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
                else -> InputType.TYPE_CLASS_TEXT
            }
            if (multiLine) {
                minLines = 2
                maxLines = 5
                gravity = Gravity.TOP or Gravity.START
            } else {
                setSingleLine(true)
            }
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xFF0B0C10.toInt())
                setStroke(1, 0xFF262D40.toInt())
            }
        }
    }

    private fun createPrimaryActionButton(label: String, onClick: () -> Unit): TextView {
        val app = KaonaConfigStore.getAppearance(this)
        return TextView(this).apply {
            text = label
            gravity = Gravity.CENTER
            setTextColor(0xFF0B0C10.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
            paint.isFakeBoldText = true
            setPadding(dp(16), dp(12), dp(16), dp(12))
            background = GradientDrawable().apply {
                cornerRadius = dp(16).toFloat()
                setColor(app.secondaryColorInt)
            }
            setOnClickListener { onClick() }
        }
    }

    private fun createSecondaryButton(label: String, onClick: () -> Unit): TextView {
        return TextView(this).apply {
            text = label
            gravity = Gravity.CENTER
            setTextColor(0xFFE2E8F0.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            paint.isFakeBoldText = true
            setPadding(dp(14), dp(11), dp(14), dp(11))
            background = GradientDrawable().apply {
                cornerRadius = dp(16).toFloat()
                setColor(0xFF1C2233.toInt())
                setStroke(1, 0xFF2E364D.toInt())
            }
            setOnClickListener { onClick() }
        }
    }

    private fun buildSwitchRow(
        label: String,
        checked: Boolean,
        onToggle: (Boolean) -> Unit
    ): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(10), 0, dp(6))
        }
        val tv = TextView(this).apply {
            text = label
            setTextColor(0xFFE2E8F0.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13.5f)
        }
        val sw = Switch(this).apply {
            isChecked = checked
            setOnCheckedChangeListener { _, isChecked -> onToggle(isChecked) }
        }
        row.addView(tv, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginEnd = dp(8)
        })
        row.addView(sw)
        return row
    }

    /** Lists the relay's vault on a background thread; nothing in 100% Local mode. */
    private fun loadReceivedClips() {
        if (clipReceiveLoading) return
        if (KaonaConfigStore.isStrictLocalOnly(this)) {
            renderReceivedClips()
            return
        }
        val key = KaonaClipboard.loadSyncKey(this) ?: return
        clipReceiveLoading = true
        renderReceivedClips()
        Thread {
            val result = KaonaClipboard.fetchItems(key)
            mainHandler.post {
                clipReceiveLoading = false
                clipReceived = result
                if (!isFinishing && !isDestroyed) renderReceivedClips()
            }
        }.start()
    }

    private fun renderReceivedClips() {
        val list = clipReceiveList ?: return
        list.removeAllViews()
        val result = clipReceived
        when {
            KaonaConfigStore.isStrictLocalOnly(this) ->
                list.addView(emptyHintLabel(KaonaClipboard.t(this, "recv_strict")))
            clipReceiveLoading ->
                list.addView(emptyHintLabel(KaonaClipboard.t(this, "recv_loading")))
            result == null -> Unit
            result.error != null ->
                list.addView(emptyHintLabel(KaonaClipboard.t(this, "recv_failed").format(result.error)))
            result.clips.isEmpty() ->
                list.addView(emptyHintLabel(KaonaClipboard.t(this, "recv_empty")))
            else -> for (clip in result.clips) list.addView(buildReceivedClipRow(clip), fieldLayoutParams())
        }
    }

    private fun buildReceivedClipRow(clip: KaonaClipboard.RemoteClip): View {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(10), dp(10), dp(10))
            background = GradientDrawable().apply {
                cornerRadius = dp(14).toFloat()
                setColor(0xFF0E1017.toInt())
                setStroke(1, 0xFF23293A.toInt())
            }
        }
        val texts = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        texts.addView(TextView(this).apply {
            text = "${clip.deviceName} · ${clip.title}"
            setTextColor(0xFF8E99B0.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            maxLines = 1
            ellipsize = android.text.TextUtils.TruncateAt.END
        })
        texts.addView(TextView(this).apply {
            text = if (clip.kind == "text") clip.text.orEmpty() else (clip.fileName ?: clip.title)
            setTextColor(0xFFE2E8F0.toInt())
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            maxLines = 3
            ellipsize = android.text.TextUtils.TruncateAt.END
        })
        row.addView(texts, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
            marginEnd = dp(10)
        })
        val label = KaonaClipboard.t(this, if (clip.kind == "text") "copy_btn" else "copy_link_btn")
        row.addView(createSecondaryButton(label) {
            val value = clip.copyValue ?: return@createSecondaryButton
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            cm?.setPrimaryClip(ClipData.newPlainText("Kaona Clipboard", value))
            Toast.makeText(this, KaonaClipboard.t(this, "copied"), Toast.LENGTH_SHORT).show()
        })
        return row
    }

    private fun copyTextWithToast(text: String) {
        val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
        cm?.setPrimaryClip(ClipData.newPlainText("Kaona Flow", text))
        Toast.makeText(this, KaonaI18n.t(this, "copied_toast"), Toast.LENGTH_SHORT).show()
    }

    private fun dp(v: Int): Int = (v * resources.displayMetrics.density).toInt()
}
