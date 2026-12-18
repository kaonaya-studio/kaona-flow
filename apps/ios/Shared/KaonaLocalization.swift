import Foundation

public enum KaonaUILanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case en = "en"
    case fr = "fr"
    case es = "es"
    case de = "de"
    case it = "it"
    case pt = "pt"
    case nl = "nl"
    case pl = "pl"
    case tr = "tr"
    case ru = "ru"
    case ar = "ar"
    case sv = "sv"
    case ja = "ja"
    case ko = "ko"
    case zh = "zh"

    public var id: String { rawValue }

    public var isRTL: Bool { self == .ar }

    public var nativeLabel: String {
        switch self {
        case .en: return "🇬🇧 English"
        case .fr: return "🇫🇷 Français"
        case .es: return "🇪🇸 Español"
        case .de: return "🇩🇪 Deutsch"
        case .it: return "🇮🇹 Italiano"
        case .pt: return "🇵🇹 Português"
        case .nl: return "🇳🇱 Nederlands"
        case .pl: return "🇵🇱 Polski"
        case .tr: return "🇹🇷 Türkçe"
        case .ru: return "🇷🇺 Русский"
        case .ar: return "🇸🇦 العربية"
        case .sv: return "🇸🇪 Svenska"
        case .ja: return "🇯🇵 日本語"
        case .ko: return "🇰🇷 한국어"
        case .zh: return "🇨🇳 简体中文"
        }
    }

    public var primarySpeechLocale: String {
        switch self {
        case .en: return "en-US"
        case .fr: return "fr-FR"
        case .es: return "es-ES"
        case .de: return "de-DE"
        case .it: return "it-IT"
        case .pt: return "pt-BR"
        case .nl: return "nl-NL"
        case .pl: return "pl-PL"
        case .tr: return "tr-TR"
        case .ru: return "ru-RU"
        case .ar: return "ar-SA"
        case .sv: return "sv-SE"
        case .ja: return "ja-JP"
        case .ko: return "ko-KR"
        case .zh: return "zh-CN"
        }
    }

    public var textCheckerLocale: String {
        switch self {
        case .en: return "en_US"
        case .fr: return "fr_FR"
        case .es: return "es_ES"
        case .de: return "de_DE"
        case .it: return "it_IT"
        case .pt: return "pt_BR"
        case .nl: return "nl_NL"
        case .pl: return "pl_PL"
        case .tr: return "tr_TR"
        case .ru: return "ru_RU"
        case .sv: return "sv_SE"
        case .ar, .ja, .ko, .zh: return "en_US"
        }
    }

    /// Automatically detects the user's iOS system language on installation, defaulting strictly to English (`.en`) if unsupported.
    public static func detectFromSystem() -> KaonaUILanguage {
        for pref in Locale.preferredLanguages {
            let lower = pref.lowercased()
            let prefix2 = String(lower.prefix(2))
            if let matched = KaonaUILanguage(rawValue: prefix2) {
                return matched
            }
        }
        return .en
    }
}

public enum KaonaPhysicalLayout: String, CaseIterable, Codable, Identifiable, Sendable {
    case auto = "auto"
    case azerty = "azerty"
    case qwerty = "qwerty"
    case qwertz = "qwertz"

    public var id: String { rawValue }

    public func resolved(for lang: KaonaUILanguage) -> KaonaPhysicalLayout {
        if self != .auto { return self }
        switch lang {
        case .fr: return .azerty
        case .de: return .qwertz
        default: return .qwerty
        }
    }
}

public enum KaonaL10n {
    /// Stored preference under `kaona:locale` / Keychain: `"auto"` (default — detects iOS language, fallback English) or a `KaonaUILanguage.rawValue`.
    public static var languagePreference: String {
        get {
            KaonaSharedConfig.getSharedKeychainString(forKey: "kaona:locale")
                ?? KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_ui_lang_pref")
                ?? KaonaSharedConfig.sharedDefaults.string(forKey: "kaona:locale")
                ?? KaonaSharedConfig.sharedDefaults.string(forKey: "kaona_ui_lang_pref")
                ?? "auto"
        }
        set {
            KaonaSharedConfig.sharedDefaults.set(newValue, forKey: "kaona:locale")
            KaonaSharedConfig.sharedDefaults.set(newValue, forKey: "kaona_ui_lang_pref")
            KaonaSharedConfig.setSharedKeychainString(newValue, forKey: "kaona:locale")
            KaonaSharedConfig.setSharedKeychainString(newValue, forKey: "kaona_ui_lang_pref")
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
            KaonaSharedConfig.reloadWidgetsIfAvailable()
        }
    }

    public static var layoutPreference: KaonaPhysicalLayout {
        get {
            let raw = KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_kb_layout_pref")
                ?? KaonaSharedConfig.sharedDefaults.string(forKey: "kaona_kb_layout_pref")
                ?? "auto"
            return KaonaPhysicalLayout(rawValue: raw) ?? .auto
        }
        set {
            KaonaSharedConfig.sharedDefaults.set(newValue.rawValue, forKey: "kaona_kb_layout_pref")
            KaonaSharedConfig.setSharedKeychainString(newValue.rawValue, forKey: "kaona_kb_layout_pref")
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        }
    }

    public static var current: KaonaUILanguage {
        let pref = languagePreference
        if pref == "auto" {
            return KaonaUILanguage.detectFromSystem()
        }
        return KaonaUILanguage(rawValue: pref) ?? .en
    }

    public static var currentLayout: KaonaPhysicalLayout {
        layoutPreference.resolved(for: current)
    }

    // MARK: - Keyboard Strings
    public static func spaceLabel(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "space"
        case .fr: return "espace"
        case .es: return "espacio"
        case .de: return "Leerzeichen"
        case .it: return "spazio"
        case .pt: return "espaço"
        case .nl: return "spatie"
        case .pl: return "spacja"
        case .tr: return "boşluk"
        case .ru: return "пробел"
        case .sv: return "mellanslag"
        case .ja: return "空白"
        case .ko: return "스페이스"
        case .zh: return "空格"
        case .ar: return "مسافة"
        }
    }

    /// iOS 18 Bilingual Spacebar Badge (`"FR  EN"`, `"ES  EN"`, `"DE  EN"`, etc.)
    public static func bilingualSpaceLabel(
        _ lang: KaonaUILanguage = current,
        layout: KaonaPhysicalLayout? = nil,
        enabled: Bool = true
    ) -> String {
        guard enabled else { return spaceLabel(lang) }
        let resolved = (layout ?? layoutPreference).resolved(for: lang)
        if lang == .fr || resolved == .azerty {
            return "FR  EN"
        }
        switch lang {
        case .en: return "EN  FR"
        case .fr: return "FR  EN"
        case .es: return "ES  EN"
        case .de: return "DE  EN"
        case .it: return "IT  EN"
        case .pt: return "PT  EN"
        case .nl: return "NL  EN"
        case .pl: return "PL  EN"
        case .tr: return "TR  EN"
        case .ru: return "RU  EN"
        case .sv: return "SV  EN"
        case .ja: return "JA  EN"
        case .ko: return "KO  EN"
        case .zh: return "ZH  EN"
        case .ar: return "AR  EN"
        }
    }

    public static func emojiSearchPlaceholder(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Search Emoji"
        case .fr: return "Rechercher un emoji"
        case .es: return "Buscar emoji"
        case .de: return "Emoji suchen"
        case .it: return "Cerca emoji"
        case .pt: return "Buscar emoji"
        case .nl: return "Zoek emoji"
        case .pl: return "Szukaj emoji"
        case .tr: return "Emoji Ara"
        case .ru: return "Поиск эмодзи"
        case .sv: return "Sök emoji"
        case .ja: return "絵文字を検索"
        case .ko: return "이모티콘 검색"
        case .zh: return "搜索表情符号"
        case .ar: return "البحث عن إيموجي"
        }
    }

    public static func emojiCategoryTitle(_ id: Int, _ lang: KaonaUILanguage = current) -> String {
        if lang == .fr {
            switch id {
            case 0: return "FRÉQUEMMENT UTILISÉS"
            case 1: return "SMILEYS ET PERSONNES"
            case 2: return "ANIMAUX ET NATURE"
            case 3: return "NOURRITURE ET BOISSONS"
            case 4: return "ACTIVITÉS"
            case 5: return "VOYAGES ET LIEUX"
            case 6: return "OBJETS"
            case 7: return "SYMBOLES"
            case 8: return "DRAPEAUX"
            default: return "EMOJI"
            }
        }
        switch id {
        case 0: return "FREQUENTLY USED"
        case 1: return "SMILEYS & PEOPLE"
        case 2: return "ANIMALS & NATURE"
        case 3: return "FOOD & DRINK"
        case 4: return "ACTIVITY"
        case 5: return "TRAVEL & PLACES"
        case 6: return "OBJECTS"
        case 7: return "SYMBOLS"
        case 8: return "FLAGS"
        default: return "EMOJI"
        }
    }

    public static func returnDefaultLabel(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "return"
        case .fr: return "retour"
        case .es: return "intro"
        case .de: return "Return"
        case .it: return "invio"
        case .pt: return "retorno"
        case .nl: return "return"
        case .pl: return "return"
        case .tr: return "geç"
        case .ru: return "ввод"
        case .sv: return "retur"
        case .ja: return "改行"
        case .ko: return "줄바꿈"
        case .zh: return "换行"
        case .ar: return "إدخال"
        }
    }

    public static func returnSearchLabel(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "search"
        case .fr: return "Rechercher"
        case .es: return "Buscar"
        case .de: return "Suchen"
        case .it: return "Cerca"
        case .pt: return "Buscar"
        case .nl: return "Zoek"
        case .pl: return "Szukaj"
        case .tr: return "Ara"
        case .ru: return "Найти"
        case .sv: return "Sök"
        case .ja: return "検索"
        case .ko: return "검색"
        case .zh: return "搜索"
        case .ar: return "بحث"
        }
    }

    public static func returnSendLabel(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Send"
        case .fr: return "Envoyer"
        case .es: return "Enviar"
        case .de: return "Senden"
        case .it: return "Invia"
        case .pt: return "Enviar"
        case .nl: return "Stuur"
        case .pl: return "Wyślij"
        case .tr: return "Gönder"
        case .ru: return "Отправить"
        case .sv: return "Skicka"
        case .ja: return "送信"
        case .ko: return "전송"
        case .zh: return "发送"
        case .ar: return "إرسال"
        }
    }

    public static func returnGoLabel(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Go"
        case .fr: return "Aller"
        case .es: return "Ir"
        case .de: return "Öffnen"
        case .it: return "Vai"
        case .pt: return "Ir"
        case .nl: return "Ga"
        case .pl: return "Idź"
        case .tr: return "Git"
        case .ru: return "Перейти"
        case .sv: return "Gå"
        case .ja: return "開く"
        case .ko: return "이동"
        case .zh: return "前往"
        case .ar: return "انتقال"
        }
    }

    public static func returnNextLabel(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Next"
        case .fr: return "Suivant"
        case .es: return "Siguiente"
        case .de: return "Weiter"
        case .it: return "Avanti"
        case .pt: return "Seguinte"
        case .nl: return "Volgende"
        case .pl: return "Dalej"
        case .tr: return "Sonraki"
        case .ru: return "Далее"
        case .sv: return "Nästa"
        case .ja: return "次へ"
        case .ko: return "다음"
        case .zh: return "下一项"
        case .ar: return "التالي"
        }
    }

    public static func dictateButton(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Dictate"
        case .fr: return "Dicter"
        case .es: return "Dictar"
        case .de: return "Diktieren"
        case .it: return "Detta"
        case .pt: return "Ditar"
        case .nl: return "Dicteer"
        case .pl: return "Dyktuj"
        case .tr: return "Dikte"
        case .ru: return "Диктовать"
        case .sv: return "Diktera"
        case .ja: return "音声入力"
        case .ko: return "받아쓰기"
        case .zh: return "语音输入"
        case .ar: return "إملاء"
        }
    }

    public static func finishButton(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Done"
        case .fr: return "Terminer"
        case .es: return "Listo"
        case .de: return "Fertig"
        case .it: return "Fine"
        case .pt: return "Concluir"
        case .nl: return "Klaar"
        case .pl: return "Gotowe"
        case .tr: return "Bitti"
        case .ru: return "Готово"
        case .sv: return "Klar"
        case .ja: return "完了"
        case .ko: return "완료"
        case .zh: return "完成"
        case .ar: return "تم"
        }
    }

    public static func cancelButton(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Cancel"
        case .fr: return "Annuler"
        case .es: return "Cancelar"
        case .de: return "Abbrechen"
        case .it: return "Annulla"
        case .pt: return "Cancelar"
        case .nl: return "Annuleer"
        case .pl: return "Anuluj"
        case .tr: return "İptal"
        case .ru: return "Отмена"
        case .sv: return "Avbryt"
        case .ja: return "キャンセル"
        case .ko: return "취소"
        case .zh: return "取消"
        case .ar: return "إلغاء"
        }
    }

    public static func speakNowPrompt(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Speak now…"
        case .fr: return "Parle maintenant…"
        case .es: return "Habla ahora…"
        case .de: return "Jetzt sprechen…"
        case .it: return "Parla ora…"
        case .pt: return "Fale agora…"
        case .nl: return "Spreek nu…"
        case .pl: return "Mów teraz…"
        case .tr: return "Şimdi konuşun…"
        case .ru: return "Говорите…"
        case .sv: return "Tala nu…"
        case .ja: return "お話しください…"
        case .ko: return "지금 말씀하세요…"
        case .zh: return "请开始说话…"
        case .ar: return "تحدث الآن…"
        }
    }

    /// Explicit, crystal-clear post-dictation label (replaces cryptic `"AI…"`!)
    public static func aiCleanupPrompt(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "AI cleanup…"
        case .fr: return "Nettoyage IA…"
        case .es: return "Limpieza IA…"
        case .de: return "KI-Feinschliff…"
        case .it: return "Pulizia IA…"
        case .pt: return "Limpeza IA…"
        case .nl: return "AI-opschoning…"
        case .pl: return "Korekta AI…"
        case .tr: return "YZ düzeltme…"
        case .ru: return "ИИ-обработка…"
        case .sv: return "AI-putsning…"
        case .ja: return "AI整形中…"
        case .ko: return "AI 다듬는 중…"
        case .zh: return "AI 润色中…"
        case .ar: return "تنسيق ذكي…"
        }
    }

    public static func insertRawButton(_ lang: KaonaUILanguage = current) -> String {
        switch lang {
        case .en: return "Insert raw"
        case .fr: return "Insérer brut"
        case .es: return "Insertar ya"
        case .de: return "Sofort"
        case .it: return "Inserisci"
        case .pt: return "Inserir já"
        case .nl: return "Direct"
        case .pl: return "Wstaw"
        case .tr: return "Hemen ekle"
        case .ru: return "Вставить"
        case .sv: return "Infoga nu"
        case .ja: return "即時挿入"
        case .ko: return "즉시 입력"
        case .zh: return "立即插入"
        case .ar: return "إدراج فوري"
        }
    }

    public static func transcribingPrompt(_ lang: KaonaUILanguage = current) -> String {
        aiCleanupPrompt(lang)
    }

    // MARK: - Main App Tabs & UI Strings
    public static func tr(_ key: String, _ lang: KaonaUILanguage = current) -> String {
        if let langDict = table[lang], let val = langDict[key] {
            return val
        }
        return table[.en]?[key] ?? key
    }

    private static let table: [KaonaUILanguage: [String: String]] = [
        .en: [
            "tab.dictate": "Dictate",
            "tab.translate": "Translate",
            "tab.conference": "Meeting",
            "tab.notes": "Notes",
            "tab.history": "History",
            "tab.settings": "Settings",
            "assistant.title": "“HEY KAONA” VOICE AGENT (IOS + PC)",
            "assistant.desc": "Say “Hey Kaona…” or tap below to create calendar events, iOS reminders, notes, translations, or run headless tasks on your PC.",
            "assistant.toggle_cmd": "Intercept “Hey Kaona / Dis Kaona” in dictation",
            "assistant.toggle_handsfree": "Hands-free “Hey Kaona” wake word in standby",
            "assistant.ask_btn": "Ask Kaona",
            "assistant.placeholder": "e.g. Add dentist tomorrow at 2:30pm, or run PC task…",
            "pill.listening": "Dynamic Island Active • Listening…",
            "pill.processing": "AI Cleanup & Formatting…",
            "pill.warm": "0 ms Instant Ready • Dynamic Island Active",
            "pill.silent_bridge": "Keyboard Bridge Ready • Orange Dot OFF",
            "pill.idle": "Mic Standby Asleep • Tap to Arm",
            "pill.sub.listening": "Switch to any app — tap Done to insert",
            "pill.sub.warm": "Background audio armed • Never pauses your music",
            "pill.sub.silent_bridge": "0 app switches from keyboard • Hardware mic powered OFF",
            "pill.sub.idle": "iOS requires background standby once for 0 ms keyboard mic",
            "pill.cut": "Sleep",
            "orb.badge": "🌍 15-Language Voice, AI Keyboard & Continuity",
            "orb.hint.idle": "Tap the Orb or “Dictate” to speak",
            "orb.hint.listening": "Listening live… Tap Done for instant cleanup",
            "orb.stop_cut": "Done & Insert",
            "orb.recover": "Recover last dictation",
            "ai.title": "INSTANT AI REWRITE ON LAST DICTATION",
            "ai.fix": "Fix grammar",
            "ai.concise": "Shorter",
            "ai.email": "Pro email",
            "ai.translate_en": "→ English",
            "ai.translate_fr": "→ Français",
            "ai.bullets": "Bullet list",
            "kb.ai.title": "Keyboard AI & Smart Reply",
            "kb.ai.rewrite_sec": "REWRITE CURRENT FIELD",
            "kb.ai.reply_sec": "1-TAP SMART REPLIES",
            "kb.ai.fix": "Fix spelling",
            "kb.ai.rephrase": "Rephrase",
            "kb.ai.pro": "Professional",
            "kb.ai.concise": "Concise",
            "kb.ai.warm": "Friendly",
            "kb.ai.tr_en": "Translate EN",
            "kb.ai.tr_fr": "Translate FR",
            "kb.ai.draft_label": "YOUR ACTIVE DRAFT",
            "kb.ai.context_label": "CONVERSATION MESSAGE DETECTED",
            "kb.ai.no_ctx_title": "No selected draft or captured message yet",
            "kb.ai.no_ctx_hint": "Select or type text in the box, copy the message above, or Screenshot → Copy (or Back Tap 2×) to read Discord, Messenger, Messages, or Mail.",
            "kb.ai.undo": "Undo",
            "kb.ai.applied": "Updated",
            "kb.ai.rep_yes": "👍 Sounds good, confirmed!",
            "kb.ai.rep_thanks": "🙏 Thank you so much!",
            "kb.ai.rep_schedule": "📅 When works best for you?",
            "kb.ai.rep_soon": "⏳ Got it, I’ll get back to you shortly.",
            "kb.ai.rep_decline": "🙅 Thanks, I’ll have to pass this time.",
            "kb.ai.empty_field": "Type or dictate a few words first to rewrite them.",
            "kb.ai.clip_sec": "SMART CLIPBOARD",
            "kb.ai.clip_reply": "💬 Reply",
            "kb.ai.clip_translate": "🌐 Translate",
            "kb.ai.clip_summary": "📝 Summarize",
            "kb.ai.clip_paste": "📋 Clean paste",
            "mic_gate.title": "MIC SENSITIVITY & NOISE GATE",
            "mic_gate.desc": "Automatically filters out background noise, clicks, and hum below your threshold so voice detection never misfires.",
            "mic_gate.toggle": "Input threshold (Noise Gate)",
            "mic_gate.threshold": "Gate threshold",
            "mic_gate.whisper": "Whisper Mode (+10 dB soft boost)",
            "mic_gate.whisper_sub": "Speak softly at night or in public with clean +10 dB gain",
            "mic_gate.bt_hfp": "Use Bluetooth headset mic (HFP call profile)",
            "mic_gate.bt_hfp_sub": "Leave OFF to keep stereo Hi-Fi Bluetooth audio (A2DP) on Twitch, YouTube & Music while dictating with the iPhone studio mic",
            "notes.digest_btn": "✨ AI Digest",
            "notes.digesting": "Structuring…",
            "tts.speak": "Listen",
            "tts.stop": "Stop",
            "continuity.title": "CONTINUITY WIRELESS MIC (IPHONE → PC / MAC)",
            "continuity.desc": "Use your iPhone 16 Pro Max as a studio wireless mic that types directly at your Windows or Mac cursor via Kaona Flow.",
            "continuity.toggle": "Stream dictations directly to PC / Mac",
            "continuity.vad": "Hands-free live auto-send on pause",
            "continuity.connected": "PC Connected",
            "continuity.offline": "Set PC LAN/Tailscale URL in Settings",
            "local_models.title": "ON-DEVICE NEURAL ENGINE MODELS (A18 PRO)",
            "local_models.desc": "Run 100% offline speech recognition on your iPhone’s A18 Pro Neural Engine with zero API key.",
            "local_models.download": "Download",
            "local_models.active": "Active",
            "local_models.use": "Select",
            "local_models.delete": "Remove",
            "sandbox.title": "KEYBOARD TEST SANDBOX",
            "sandbox.open": "Open keyboard ⌨️",
            "sandbox.close": "Hide keyboard",
            "sandbox.copy": "Copy",
            "sandbox.clear": "Clear",
            "notes.title": "VOICE NOTES & WHATSAPP SUMMARIES (KAONA ID)",
            "notes.empty": "No voice notes yet. Dictate here or share any WhatsApp / Telegram / Instagram voice message to Kaona Flow to transcribe & summarize it.",
            "notes.new_placeholder": "Write or dictate a quick note…",
            "notes.save": "Save note",
            "history.title": "DICTATION HISTORY",
            "history.empty": "No recent dictations yet.",
            "history.search": "Search dictations…",
            "history.clear": "Clear",
            "settings.lang_section": "LANGUAGE & KEYBOARD LAYOUT",
            "settings.ui_lang": "App & Keyboard Language",
            "settings.auto_detect": "✨ Automatic (System)",
            "settings.kb_layout": "Physical Keyboard Layout",
            "settings.kb_prefs": "KEYBOARD FEEL & AI OPTIONS",
            "settings.haptics": "Key haptic feedback (vibrations)",
            "settings.bilingual": "Bilingual FR + EN typing (“FR  EN” spacebar)",
            "settings.autocorrect": "Auto-Correction (typos & spelling)",
            "settings.autocap": "Auto-capitalization",
            "settings.doublespace": "Double-space for period (“. ”)",
            "settings.predictions": "3-slot QuickType prediction bar",
            "settings.trackpad": "Hold Spacebar for cursor trackpad",
            "settings.swipe_type": "Swipe-to-Type (QuickPath glide)",
            "settings.smart_reply": "✨ AI Smart Reply & Tone button in keyboard",
            "settings.standby_timeout": "Auto-sleep after dictation",
            "settings.standby_explain": "Eco-Standby keeps the mic pre-warmed for 1–10 min after a dictation (0 ms start), then powers down the hardware mic (orange Dynamic Island dot OFF, stereo Bluetooth A2DP preserved) while keeping a silent zero-drain IPC bridge so future keyboard dictations start with 0 app switches all day.",
            "settings.bg_mic_keep_warm": "Keep mic warm in background (0 ms start)",
            "settings.dynamic_island_standby": "Show standby indicator in Dynamic Island",
            "battery.card_title": "BATTERY & MICROPHONE SESSION MONITOR",
            "battery.deep_sleep": "Deep Sleep — 0.0% battery (hardware mic powered OFF)",
            "battery.silent_bridge": "Silent Bridge Ready — 0.0% battery (orange dot OFF, 0 app switches)",
            "battery.mic_warm": "Mic warm (0 ms ready)",
            "battery.cut_now": "Cut mic now",
            "battery.warm_today": "Warm mic today",
            "battery.est_drain": "Est. battery impact",
            "battery.ram_thermal": "RAM & SoC Thermal",
            "settings.kaona_id": "KAONA ID CLOUD SYNC",
            "settings.kaona_id.desc": "Sync your dictionary, snippets, voice notes, history, and API keys across iPhone, Mac, and Windows.",
            "settings.email_placeholder": "you@domain.com",
            "settings.send_code": "Send 6-digit code",
            "settings.verify_code": "Sign in",
            "settings.sync_now": "Sync now",
            "settings.logout": "Sign out",
            "settings.lexicon": "CUSTOM DICTIONARY & VOICE SNIPPETS",
            "settings.word_heard": "Heard / typed",
            "settings.word_repl": "Replacement",
            "settings.snip_trig": "Trigger",
            "settings.snip_exp": "Expanded text",
            "settings.cloud_keys": "API KEYS & PC CONTINUITY ENGINE",
            "settings.privacy_note": "🔒 Without cloud AI, your dictations stay on your iPhone or go to your own paired computer. With your own Groq or Gemini key and your consent, the audio or text of a dictation is sent to that provider. Your audio never passes through Kaona servers.",
            "consent.cloud_title": "Use cloud AI?",
            "consent.cloud_message": "With your own API key, Kaona Flow sends the audio of your dictations and the text to clean up, translate or summarize to Groq (Groq, Inc.) or Google Gemini (Google LLC), depending on the key you saved. They process it under their own privacy policies. Kaona does not receive it. You can turn this off at any time in Settings; dictation then stays on your iPhone or your computer.",
            "consent.cloud_allow": "Allow",
            "consent.cloud_deny": "Not now",
            "consent.cloud_toggle": "Send to Groq / Google Gemini",
            "consent.cloud_toggle_hint": "Audio and text of your dictations, only with your own key.",
            "account.delete": "Delete my account",
            "account.delete_title": "Delete your Kaona ID?",
            "account.delete_message": "This permanently deletes the Kaona ID %@ and everything it keeps: synced dictations, history, dictionary, notes, styles, meetings and API keys, and your data in every Kaona app (Flow, Player…). You will be signed out on all your devices. This cannot be undone. Dictations and API keys stored on this iPhone stay on it: remove the keys in Settings if you no longer want them here.",
            "account.delete_confirm": "Delete permanently",
            "account.delete_cancel": "Cancel",
            "account.delete_failed": "Could not delete the account:",
            "account.deleted": "Your Kaona ID has been deleted. You are signed out.",
            "account.session_ended": "Your session ended before the deletion could be confirmed. You are signed out on this iPhone. Sign in again to check: if your data is still there, delete the account again.",
            "settings.save": "Save",
            "share.title": "Kaona Voice Summary & Transcript",
            "share.analyzing": "Transcribing & summarizing voice message…",
            "share.summary": "KEY SUMMARY",
            "share.transcript": "FULL VERBATIM TRANSCRIPT",
            "share.reply": "SUGGESTED REPLY",
            "share.save_note": "Save to Kaona Notes",
            "share.saved": "Saved ✓",
            "share.copy_all": "Copy Summary",
            "share.copy_reply": "Copy Reply",
            "bug.button": "Report a Bug",
            "bug.title": "Report a Bug",
            "bug.subtitle": "Sent securely to the Kaona team so we can fix it fast.",
            "bug.category": "Category",
            "bug.cat.bug": "Bug",
            "bug.cat.crash": "Crash",
            "bug.cat.ui": "Keyboard / UI",
            "bug.cat.performance": "Latency / Speed",
            "bug.cat.other": "Other",
            "bug.message_placeholder": "Describe what happened (8–2000 characters)…",
            "bug.contact_placeholder": "Optional contact (email or Discord)…",
            "bug.send": "Send Report",
            "bug.sent": "Thank you! Report sent.",
            "autohop.title": "🎙️ Live dictation active in background!",
            "autohop.subtitle": "Tap ◀ in the top-left corner (or swipe the bottom bar) to return to your keyboard. Kaona Flow will now stay active in background with 0 app switches on future dictations.",
            "settings.autoreturn_shortcut": "Cold-Start Auto-Return to Previous App",
            "settings.autoreturn_explain": "On the very first dictation after an iPhone reboot, Kaona Flow automatically bounces back to your active app if tracked via Apple Shortcuts (“Remember Active App for Auto-Return”), your pinned return app below, or a “Kaona Return” Shortcut.",
            "settings.text_replacements": "Apple & Kaona text replacements (shortcuts)",
            "settings.apple_repl_badge": "Synced automatically from iOS Settings → General → Keyboard → Text Replacement",
            "settings.pogo_title": "POKÉMON GO KEYBOARD MODE (POGOSPHERE)",
            "settings.pogo_desc": "Automatically detects Pokémon GO search bars and Pogo filter syntax to suggest PogoSphere presets (!#&4*, Unsorted, Trash) and localized tags (shiny, shadow, 4*, age0, friends) with zero trailing spaces.",
            "settings.pogo_toggle": "Enable Pokémon GO smart suggestions & PogoSphere drawer",
            "settings.pogo_always_btn": "Show discreet Pokéball button in keyboard top bar",
            "settings.pogo_sync_btn": "Sync pogosphere.com",
            "settings.pogo_synced": "Synced ✓",
            "settings.pogo_shortcut_tip": "Optional 100% App Trigger: In Apple Shortcuts → Automation → App (“Pokémon GO” Is Opened / Is Closed), add the “Pokémon GO Keyboard Mode” action.",
            "err.no_voice": "No speech detected — speak clearly near the microphone",
            "err.mic_perm": "Allow Microphone in iOS Settings → Kaona Flow",
            "strict.blocked": "Strict no-network mode: this needs the internet, nothing was sent.",
            "strict.no_dictation": "Strict no-network mode: on-device dictation is not installed for this language.",
            "tab.memory": "Memory",
            "memory.title": "ASK KAONA MEMORY (PC + MAC + IPHONE)",
            "memory.desc": "Ask anything across everything you dictated on your PC, Mac, and iPhone — notes, meetings, and past dictations.",
            "memory.placeholder": "Ask your memory (e.g. What did I dictate on my PC today?)…",
            "memory.ask_btn": "Ask",
            "memory.empty_corpus": "Sign in to Kaona ID or dictate a note to start indexing your cross-device memory.",
            "memory.sources_label": "CITED SOURCES",
            "voice_edit.btn": "🪄 Speak to Edit",
            "voice_edit.listening": "🪄 Speak your edit instruction…",
            "style.section": "TONE & STYLE PROFILE",
            "settings.live_field_stream": "Real-time field dictation (words appear as you speak)",
            "settings.live_field_stream_sub": "Writes words directly into the selected field as you speak. Turn OFF to use Kaona AI Cleanup mode at the end of dictation.",
            "settings.eco_autoflush": "Home Wi-Fi Auto-Flush & 4G/5G Zero-Data Mode",
            "settings.eco_autoflush_sub": "Zero heavy audio uploads on mobile data — queues street notes & prompts locally and flushes automatically to your home PC engine in < 1s upon reaching home Wi-Fi.",
            "timemachine.title": "RETROACTIVE AUDIO TIME-MACHINE",
            "timemachine.capture_btn": "⏪ Catch Last -30s",
            "timemachine.walk_mode": "Walk / Conversation Time-Machine (Auto-Cutout)",
            "kb.rephrase_pill": "Rephrase",
            "kb.rephrase_loading": "Rephrasing…",
            "kb.rephrase_orig": "Original",
            "style.synced_badge": "Kaona ID Styles",
            "style.add_custom": "New Style",
            "style.name_placeholder": "Style name (e.g. Slack EN)",
            "style.prompt_placeholder": "Tone / formatting rules (e.g. casual, lowercase, no trailing period)…",
            "style.lang_lock": "Forced language",
            "style.lang_auto": "Automatic (spoken)",
            "history.recent_title": "RECENT DICTATIONS",
            "history.see_all": "See all",
            "history.verbatim_label": "🎙️ Original voice dictation (verbatim)",
            "history.copy_original": "Copy original",
            "history.copied": "Copied ✓",
            "history.delete_one": "Delete dictation"
        ],
        .fr: [
            "tab.dictate": "Dicter",
            "tab.translate": "Traduire",
            "tab.conference": "Réunion",
            "tab.notes": "Notes",
            "tab.history": "Historique",
            "tab.settings": "Paramètres",
            "assistant.title": "AGENT VOCAL « DIS KAONA » (IPHONE + PC)",
            "assistant.desc": "Dis « Dis Kaona… » (ou « Hey Kaona… ») pour ajouter un RDV calendrier, un rappel iOS, une note, traduire ou piloter ton PC même écran verrouillé.",
            "assistant.toggle_cmd": "Détecter « Dis Kaona / Hey Kaona » en dictant",
            "assistant.toggle_handsfree": "Écoute mains-libres continue « Dis Kaona » en veille",
            "assistant.ask_btn": "Parler à Kaona",
            "assistant.placeholder": "Ex : Ajoute RDV dentiste demain 14h30, ou action PC…",
            "pill.listening": "Dynamic Island Active • Écoute en cours…",
            "pill.processing": "Nettoyage IA & Ponctuation…",
            "pill.warm": "Prêt en 0 ms • Dynamic Island active",
            "pill.silent_bridge": "Pont clavier prêt • Point orange éteint",
            "pill.idle": "Veille micro coupée • Touche pour activer",
            "pill.sub.listening": "Change d’app librement — touche Terminer pour insérer",
            "pill.sub.warm": "Session arrière-plan armée • Ne coupe jamais ta musique",
            "pill.sub.silent_bridge": "0 bascule d’app au clavier • Micro matériel coupé (0,0 % batt.)",
            "pill.sub.idle": "iOS exige l’app ouverte en arrière-plan pour le micro clavier",
            "pill.cut": "Veille",
            "orb.badge": "🇫🇷 Clavier natif iOS, IA & Continuité PC",
            "orb.hint.idle": "Touche l’Orbe ou « Dicter » pour parler",
            "orb.hint.listening": "Écoute en direct… Touche Terminer (~0,2 s)",
            "orb.stop_cut": "Terminer & Insérer",
            "orb.recover": "Récupérer ma dernière dictée",
            "ai.title": "REFORMULATION IA INSTANTANÉE",
            "ai.fix": "Corriger",
            "ai.concise": "Plus concis",
            "ai.email": "E-mail pro",
            "ai.translate_en": "→ Anglais",
            "ai.translate_fr": "→ Français",
            "ai.bullets": "Liste à puces",
            "kb.ai.title": "IA Clavier & Smart Reply",
            "kb.ai.rewrite_sec": "RÉÉCRIRE TON BROUILLON",
            "kb.ai.reply_sec": "SUGGESTIONS & RÉPONSES PERTINENTES",
            "kb.ai.fix": "Corriger fautes",
            "kb.ai.rephrase": "Reformuler",
            "kb.ai.pro": "Ton pro",
            "kb.ai.concise": "Plus concis",
            "kb.ai.warm": "Chaleureux",
            "kb.ai.tr_en": "Traduire EN",
            "kb.ai.tr_fr": "Traduire FR",
            "kb.ai.draft_label": "TON BROUILLON EN COURS",
            "kb.ai.context_label": "MESSAGE DE LA CONVERSATION",
            "kb.ai.no_ctx_title": "Aucun texte sélectionné ni message capturé",
            "kb.ai.no_ctx_hint": "Sélectionne ou écris un texte dans le champ, copie le message reçu, ou fais Capture d’écran → Copier (ou Toucher le dos 2×) pour lire Discord, Messenger, Messages ou Mail.",
            "kb.ai.undo": "Annuler",
            "kb.ai.applied": "Mis à jour",
            "kb.ai.rep_yes": "👍 Ça marche pour moi, c’est noté !",
            "kb.ai.rep_thanks": "🙏 Merci beaucoup !",
            "kb.ai.rep_schedule": "📅 Quel créneau t’arrange le mieux ?",
            "kb.ai.rep_soon": "⏳ Bien reçu, je regarde ça et je te redis vite.",
            "kb.ai.rep_decline": "🙅 Merci pour la proposition, je passe mon tour cette fois.",
            "kb.ai.empty_field": "Écris ou dicte d’abord quelques mots dans le champ pour les réécrire.",
            "kb.ai.clip_sec": "PRESSE-PAPIERS INTELLIGENT",
            "kb.ai.clip_reply": "💬 Répondre",
            "kb.ai.clip_translate": "🌐 Traduire",
            "kb.ai.clip_summary": "📝 Résumer",
            "kb.ai.clip_paste": "📋 Coller propre",
            "mic_gate.title": "CALIBRAGE MICRO & SEUIL ANTI-BRUIT",
            "mic_gate.desc": "Filtre les petits bruits de fond (clavier, souffle, ventilateur) sous ton seuil dB pour éviter tout faux déclenchement ou coupure.",
            "mic_gate.toggle": "Seuil d’entrée actif (Noise Gate)",
            "mic_gate.threshold": "Seuil d’ouverture",
            "mic_gate.whisper": "Mode Chuchotement (+10 dB doux)",
            "mic_gate.whisper_sub": "Idéal la nuit ou au calme : amplifie une voix basse sans saturer",
            "mic_gate.bt_hfp": "Micro du casque Bluetooth (profil appel HFP)",
            "mic_gate.bt_hfp_sub": "Laisse DÉSACTIVÉ pour conserver le son stéréo Hi-Fi Bluetooth (A2DP) sur Twitch PiP, YouTube & Musique en dictant via le micro studio iPhone",
            "notes.digest_btn": "✨ Compte-rendu IA",
            "notes.digesting": "Structuration…",
            "tts.speak": "Écouter",
            "tts.stop": "Stop",
            "continuity.title": "MICRO SANS-FIL CONTINUITÉ (IPHONE → PC / MAC)",
            "continuity.desc": "Utilise le micro studio de ton iPhone 16 Pro Max pour dicter directement vers ton PC Windows ou ton Mac via Kaona Flow.",
            "continuity.toggle": "Envoyer mes dictées vers mon PC / Mac",
            "continuity.vad": "Mode mains-libres continu (envoi auto à chaque pause)",
            "continuity.connected": "PC connecté",
            "continuity.offline": "Renseigne l’adresse LAN/Tailscale du PC dans Paramètres",
            "local_models.title": "MODÈLES IA LOCAUX SUR PUCE A18 PRO",
            "local_models.desc": "Reconnaissance vocale 100 % locale sur le Neural Engine A18 Pro (WhisperKit CoreML & Moonshine), sans connexion ni clé API.",
            "local_models.download": "Télécharger",
            "local_models.active": "Actif",
            "local_models.use": "Choisir",
            "local_models.delete": "Supprimer",
            "sandbox.title": "ZONE DE TEST DU CLAVIER KAONA SPEECH",
            "sandbox.open": "Ouvrir le clavier ⌨️",
            "sandbox.close": "Fermer clavier",
            "sandbox.copy": "Copier",
            "sandbox.clear": "Effacer",
            "notes.title": "NOTES VOCALES & RÉSUMÉS WHATSAPP (KAONA ID)",
            "notes.empty": "Aucune note. Dicte ici ou partage un message vocal WhatsApp, Telegram, Instagram ou Mail vers « Kaona Flow » pour obtenir sa transcription complète et son résumé.",
            "notes.new_placeholder": "Écris ou dicte une note rapide…",
            "notes.save": "Enregistrer la note",
            "history.title": "HISTORIQUE DES DICTÉES",
            "history.empty": "Aucune dictée récente.",
            "history.search": "Rechercher une dictée…",
            "history.clear": "Vider",
            "settings.lang_section": "LANGUE & DISPOSITION DU CLAVIER",
            "settings.ui_lang": "Langue de l’application",
            "settings.auto_detect": "✨ Automatique (Système)",
            "settings.kb_layout": "Disposition du clavier",
            "settings.kb_prefs": "RESSENTI DU CLAVIER & OPTIONS IA",
            "settings.haptics": "Retour haptique (vibrations des touches)",
            "settings.bilingual": "Mode bilingue FR + EN (barre « FR  EN »)",
            "settings.autocorrect": "Correction automatique (fautes de frappe & orthographe)",
            "settings.autocap": "Majuscules automatiques",
            "settings.doublespace": "Point avec deux espaces (« . »)",
            "settings.predictions": "Barre prédictive QuickType (3 choix)",
            "settings.trackpad": "Appui long Espace = Trackpad curseur",
            "settings.swipe_type": "Frappe glissée (Swipe-to-Type)",
            "settings.smart_reply": "Bouton ✨ Smart Reply & Ton dans le clavier",
            "settings.standby_timeout": "Extinction auto après dictée",
            "settings.standby_explain": "L’Éco-Veille garde le micro préchauffé 1 à 10 min après une dictée (0 ms), puis coupe le micro matériel (point orange Dynamic Island éteint, stéréo Bluetooth A2DP intacte) tout en gardant un pont silencieux ultra-léger : tes dictées suivantes démarrent toute la journée depuis le clavier avec 0 bascule d’application.",
            "settings.bg_mic_keep_warm": "Maintenir le micro prêt en arrière-plan (0 ms)",
            "settings.dynamic_island_standby": "Afficher la veille dans Dynamic Island",
            "battery.card_title": "MONITEUR BATTERIE & SESSION MICRO",
            "battery.deep_sleep": "Veille profonde — 0,0 % batterie (micro matériel coupé)",
            "battery.silent_bridge": "Pont silencieux actif — 0,0 % batterie (point orange éteint, 0 bascule)",
            "battery.mic_warm": "Micro prêt (0 ms)",
            "battery.cut_now": "Couper maintenant",
            "battery.warm_today": "Micro actif aujourd’hui",
            "battery.est_drain": "Impact batterie estimé",
            "battery.ram_thermal": "RAM & Thermique SoC",
            "settings.kaona_id": "SYNCHRONISATION CLOUD KAONA ID",
            "settings.kaona_id.desc": "Synchronise ton dictionnaire, tes snippets, tes notes vocales, ton historique et tes clés API entre iPhone, Mac et PC.",
            "settings.email_placeholder": "ton@adresse.fr",
            "settings.send_code": "Recevoir un code",
            "settings.verify_code": "Se connecter",
            "settings.sync_now": "Synchroniser",
            "settings.logout": "Déconnexion",
            "settings.lexicon": "DICTIONNAIRE PERSONNEL & SNIPPETS",
            "settings.word_heard": "Mot entendu / tapé",
            "settings.word_repl": "Correction",
            "settings.snip_trig": "Déclencheur",
            "settings.snip_exp": "Texte inséré",
            "settings.cloud_keys": "CLÉS API & RELAIS PC CONTINUITÉ",
            "settings.privacy_note": "🔒 Sans IA en ligne, tes dictées restent sur ton iPhone ou vont à ton propre ordinateur appairé. Avec ta propre clé Groq ou Gemini et ton accord, l’audio ou le texte d’une dictée est envoyé à ce fournisseur. Ton audio ne passe jamais par les serveurs de Kaona.",
            "consent.cloud_title": "Utiliser l’IA en ligne ?",
            "consent.cloud_message": "Avec ta propre clé API, Kaona Flow envoie l’audio de tes dictées et le texte à nettoyer, traduire ou résumer à Groq (Groq, Inc.) ou Google Gemini (Google LLC), selon la clé enregistrée. Ils le traitent selon leur propre politique de confidentialité. Kaona ne le reçoit pas. Tu peux couper cet envoi à tout moment dans les Réglages ; la dictée reste alors sur ton iPhone ou ton ordinateur.",
            "consent.cloud_allow": "Autoriser",
            "consent.cloud_deny": "Pas maintenant",
            "consent.cloud_toggle": "Envoyer à Groq / Google Gemini",
            "consent.cloud_toggle_hint": "Audio et texte de tes dictées, seulement avec ta propre clé.",
            "account.delete": "Supprimer mon compte",
            "account.delete_title": "Supprimer ton Kaona ID ?",
            "account.delete_message": "Le Kaona ID %@ sera supprimé définitivement, avec tout ce qu'il garde : dictées synchronisées, historique, dictionnaire, notes, styles, réunions et clés d'API, ainsi que tes données dans toutes les applis Kaona (Flow, Player…). Tu seras déconnecté sur tous tes appareils. C'est irréversible. Les dictées et les clés d'API gardées sur cet iPhone y restent : efface les clés dans Réglages si tu ne veux plus les garder ici.",
            "account.delete_confirm": "Supprimer définitivement",
            "account.delete_cancel": "Annuler",
            "account.delete_failed": "Impossible de supprimer le compte :",
            "account.deleted": "Ton Kaona ID est supprimé. Tu es déconnecté.",
            "account.session_ended": "Ta session s'est terminée avant que la suppression soit confirmée. Tu es déconnecté sur cet iPhone. Reconnecte-toi pour vérifier : si tes données sont encore là, supprime le compte à nouveau.",
            "settings.save": "Sauvegarder",
            "share.title": "Résumé & Transcription Kaona Flow",
            "share.analyzing": "Transcription et résumé du message vocal en cours…",
            "share.summary": "RÉSUMÉ EN BREF",
            "share.transcript": "TRANSCRIPTION COMPLÈTE",
            "share.reply": "IDÉE DE RÉPONSE",
            "share.save_note": "Enregistrer dans Notes Kaona",
            "share.saved": "Enregistré ✓",
            "share.copy_all": "Copier le résumé",
            "share.copy_reply": "Copier la réponse",
            "bug.button": "Signaler un bug",
            "bug.title": "Signaler un bug",
            "bug.subtitle": "Transmis de façon sécurisée à l'équipe Kaona pour correction rapide.",
            "bug.category": "Catégorie",
            "bug.cat.bug": "Bug fonctionnel",
            "bug.cat.crash": "Crash / Blocage",
            "bug.cat.ui": "Clavier / Interface",
            "bug.cat.performance": "Lenteur / Latence",
            "bug.cat.other": "Autre",
            "bug.message_placeholder": "Décris le problème rencontré (8 à 2000 caractères)…",
            "bug.contact_placeholder": "Contact optionnel (e-mail ou pseudo Discord)…",
            "bug.send": "Envoyer le signalement",
            "bug.sent": "Merci ! Signalement envoyé.",
            "autohop.title": "🎙️ Dictée en cours & session arrière-plan armée !",
            "autohop.subtitle": "Touche ◀ en haut à gauche (ou balaye la barre du bas) pour revenir sur ton clavier. Kaona Flow restera désormais actif en arrière-plan : tes prochaines dictées démarreront en 0 ms sans quitter ton application.",
            "settings.autoreturn_shortcut": "Retour automatique vers l’app précédente (Cold Start)",
            "settings.autoreturn_explain": "Lors du tout 1er réveil micro après redémarrage de l’iPhone, Kaona Flow rebascule automatiquement vers ton app si elle est suivie par Raccourcis (« Mémoriser l’app ouverte »), épinglée ci-dessous, ou via le raccourci « Kaona Return ».",
            "settings.text_replacements": "Remplacements de texte Clavier Apple & Kaona",
            "settings.apple_repl_badge": "Synchronisés auto depuis Réglages iOS → Général → Clavier → Remplacement de texte",
            "settings.pogo_title": "MODE CLAVIER POKÉMON GO (POGOSPHERE)",
            "settings.pogo_desc": "Détecte automatiquement les barres de recherche Pokémon GO et la syntaxe de tri pour proposer en 1 clic les filtres PogoSphere (!#&4*, Non triés, Poubelle) et tous les mots-clés (chromatique, obscur, 4*, âge0, amis) sans espace parasite.",
            "settings.pogo_toggle": "Suggestions intelligentes Pokémon GO & tiroir PogoSphere",
            "settings.pogo_always_btn": "Afficher le bouton Pokéball discret en haut du clavier",
            "settings.pogo_sync_btn": "Sync pogosphere.com",
            "settings.pogo_synced": "Synchronisé ✓",
            "settings.pogo_shortcut_tip": "Astuce optionnelle (détection 100 % par app) : dans Raccourcis Apple → Automatisation → App (« Pokémon GO » Est ouverte / Est fermée), ajoute l’action « Mode Clavier Pokémon GO ».",
            "err.no_voice": "Aucune voix détectée — parle bien près du micro iPhone",
            "err.mic_perm": "Autorise le Microphone dans Réglages iOS → Kaona Flow",
            "strict.blocked": "Mode sans réseau strict : il faut Internet pour ça, rien n'a été envoyé.",
            "strict.no_dictation": "Mode sans réseau strict : la dictée sur l'iPhone n'est pas installée pour cette langue.",
            "tab.memory": "Mémoire",
            "memory.title": "DEMANDER À MA MÉMOIRE (PC + MAC + IPHONE)",
            "memory.desc": "Interroge en langage naturel tout ce que tu as dicté sur ton PC, ton Mac et ton iPhone : dictées, notes vocales et réunions.",
            "memory.placeholder": "Pose une question à ta mémoire (ex : Qu’ai-je dicté sur mon PC ?)…",
            "memory.ask_btn": "Interroger",
            "memory.empty_corpus": "Connecte ton Kaona ID ou dicte une note pour indexer ta mémoire multi-appareils.",
            "memory.sources_label": "SOURCES CITÉES",
            "voice_edit.btn": "🪄 Éditer à la voix",
            "voice_edit.listening": "🪄 Dis ta modification à voix haute…",
            "style.section": "PROFIL DE TON & STYLE",
            "settings.live_field_stream": "Dictée temps réel dans le champ (les mots s’écrivent pendant que tu parles)",
            "settings.live_field_stream_sub": "Écrit les mots en direct au fur et à mesure dans le champ sélectionné. Désactive pour repasser en mode Nettoyage IA Kaona Flow en fin de dictée.",
            "settings.eco_autoflush": "Auto-Flush Retour Maison & Éco-Data 4G/5G",
            "settings.eco_autoflush_sub": "Zéro export audio lourd sur les données mobiles — met en file tes mémos/prompts de rue et synchronise tout vers ton moteur PC local en < 1 s dès l’accroche du Wi-Fi maison.",
            "timemachine.title": "TIME-MACHINE AUDIO RÉTROACTIVE",
            "timemachine.capture_btn": "⏪ Rattraper -30 s",
            "timemachine.walk_mode": "Mode Balade / Discussion Time-Machine (coupe-circuit auto)",
            "kb.rephrase_pill": "Reformuler",
            "kb.rephrase_loading": "Reformulation…",
            "kb.rephrase_orig": "Original",
            "style.synced_badge": "Styles Kaona ID",
            "style.add_custom": "Nouveau style",
            "style.name_placeholder": "Nom du style (ex : Slack EN, Prompt court)",
            "style.prompt_placeholder": "Consigne de ton (ex : direct, tout en minuscules, sans point final)…",
            "style.lang_lock": "Langue forcée",
            "style.lang_auto": "Automatique (langue parlée)",
            "history.recent_title": "DERNIÈRES DICTÉES",
            "history.see_all": "Tout voir",
            "history.verbatim_label": "🎙️ Dictée originale (voix brute mot à mot)",
            "history.copy_original": "Copier l’original",
            "history.copied": "Copié ✓",
            "history.delete_one": "Supprimer cette dictée"
        ],
        .es: [
            "tab.dictate": "Dictar",
            "tab.translate": "Traducir",
            "tab.conference": "Reunión",
            "tab.notes": "Notas",
            "tab.history": "Historial",
            "tab.settings": "Ajustes",
            "pill.listening": "Dynamic Island • Escuchando…",
            "pill.processing": "Limpieza IA…",
            "pill.warm": "Listo en 0 ms desde el teclado Kaona",
            "pill.idle": "Micrófono en reposo",
            "orb.stop_cut": "Listo e Insertar",
            "settings.lang_section": "IDIOMA Y TECLADO",
            "settings.ui_lang": "Idioma de la aplicación",
            "settings.auto_detect": "✨ Automático (Sistema)",
            "settings.kb_layout": "Distribución del teclado",
            "settings.swipe_type": "Escritura deslizando (Swipe-to-Type)",
            "settings.smart_reply": "Botón ✨ Smart Reply en el teclado",
            "settings.save": "Guardar",
            "bug.button": "Reportar un error",
            "bug.title": "Reportar un error",
            "bug.send": "Enviar reporte",
            "autohop.title": "🎙️ ¡Dictado activo en segundo plano!",
            "autohop.subtitle": "Toca ◀ arriba a la izquierda (o desliza la barra inferior) para volver a tu teclado. Kaona Flow seguirá activo en segundo plano.",
            "kb.rephrase_pill": "Reformular",
            "kb.rephrase_loading": "Reformulando…",
            "kb.rephrase_orig": "Original",
            "style.synced_badge": "Estilos Kaona ID",
            "style.add_custom": "Nuevo estilo",
            "history.recent_title": "DICTADOS RECIENTES",
            "history.see_all": "Ver todo",
            "history.verbatim_label": "🎙️ Dictado original (voz literal)",
            "history.copy_original": "Copiar original",
            "history.copied": "Copiado ✓",
            "history.delete_one": "Eliminar dictado"
        ],
        .de: [
            "tab.dictate": "Diktat",
            "tab.translate": "Übersetzen",
            "tab.conference": "Meeting",
            "tab.notes": "Notizen",
            "tab.history": "Verlauf",
            "tab.settings": "Optionen",
            "pill.listening": "Dynamic Island • Hört zu…",
            "pill.processing": "KI-Feinschliff…",
            "pill.warm": "In 0 ms bereit über Kaona-Tastatur",
            "pill.idle": "Mikrofon im Ruhemodus",
            "orb.stop_cut": "Fertig & Einfügen",
            "settings.lang_section": "SPRACHE & TASTATURLAYOUT",
            "settings.ui_lang": "App-Sprache",
            "settings.auto_detect": "✨ Automatisch (System)",
            "settings.kb_layout": "Tastaturbelegung",
            "settings.swipe_type": "Wisch-Tippen (Swipe-to-Type)",
            "settings.smart_reply": "✨ KI-Smart-Reply in der Tastatur",
            "settings.save": "Speichern",
            "bug.button": "Fehler melden",
            "bug.title": "Fehler melden",
            "bug.send": "Senden",
            "autohop.title": "🎙️ Live-Diktat im Hintergrund aktiv!",
            "autohop.subtitle": "Tippe oben links auf ◀ (oder wische unten), um zur Tastatur zurückzukehren. Kaona Flow bleibt ab jetzt im Hintergrund bereit.",
            "kb.rephrase_pill": "Umformulieren",
            "kb.rephrase_loading": "Formuliere um…",
            "kb.rephrase_orig": "Original",
            "style.synced_badge": "Kaona-ID-Stile",
            "style.add_custom": "Neuer Stil",
            "history.recent_title": "LETZTE DIKTATE",
            "history.see_all": "Alle ansehen",
            "history.verbatim_label": "🎙️ Original-Sprachdiktat (Wort für Wort)",
            "history.copy_original": "Original kopieren",
            "history.copied": "Kopiert ✓",
            "history.delete_one": "Diktat löschen"
        ],
        .it: [
            "tab.dictate": "Detta",
            "tab.translate": "Traduci",
            "tab.conference": "Riunione",
            "tab.notes": "Note",
            "tab.history": "Cronologia",
            "tab.settings": "Impostazioni",
            "pill.listening": "Ascolto in corso…",
            "pill.processing": "Pulizia IA…",
            "orb.stop_cut": "Fine e Inserisci",
            "settings.ui_lang": "Lingua dell’app",
            "settings.auto_detect": "✨ Automatico (Sistema)",
            "settings.save": "Salva",
            "bug.button": "Segnala un bug",
            "bug.title": "Segnala un bug",
            "bug.send": "Invia",
            "autohop.title": "🎙️ Dettatura attiva in background!",
            "autohop.subtitle": "Tocca ◀ in alto a sinistra per tornare alla tastiera. Kaona Flow resterà attivo in background.",
            "kb.rephrase_pill": "Riformula",
            "kb.rephrase_loading": "Riformulazione…",
            "kb.rephrase_orig": "Originale",
            "style.synced_badge": "Stili Kaona ID",
            "style.add_custom": "Nuovo stile",
            "history.recent_title": "DETTATURE RECENTI",
            "history.see_all": "Vedi tutto",
            "history.verbatim_label": "🎙️ Dettatura vocale originale (parola per parola)",
            "history.copy_original": "Copia originale",
            "history.copied": "Copiato ✓",
            "history.delete_one": "Elimina dettatura"
        ],
        .pt: [
            "tab.dictate": "Ditar",
            "tab.translate": "Traduzir",
            "tab.conference": "Reunião",
            "tab.notes": "Notas",
            "tab.history": "Histórico",
            "tab.settings": "Ajustes",
            "pill.listening": "Ouvindo ao vivo…",
            "pill.processing": "Limpeza IA…",
            "orb.stop_cut": "Concluir e Inserir",
            "settings.ui_lang": "Idioma do aplicativo",
            "settings.auto_detect": "✨ Automático (Sistema)",
            "settings.save": "Salvar",
            "bug.button": "Relatar um bug",
            "bug.title": "Relatar um bug",
            "bug.send": "Enviar",
            "autohop.title": "🎙️ Ditado ativo em segundo plano!",
            "autohop.subtitle": "Toque em ◀ no canto superior esquerdo para voltar ao teclado. O Kaona Flow permanecerá ativo em segundo plano.",
            "kb.rephrase_pill": "Reformular",
            "kb.rephrase_loading": "Reformulando…",
            "kb.rephrase_orig": "Original",
            "style.synced_badge": "Estilos Kaona ID",
            "style.add_custom": "Novo estilo",
            "history.recent_title": "DITADOS RECENTES",
            "history.see_all": "Ver tudo",
            "history.verbatim_label": "🎙️ Ditado de voz original (literal)",
            "history.copy_original": "Copiar original",
            "history.copied": "Copiado ✓",
            "history.delete_one": "Excluir ditado"
        ],
        .nl: [
            "tab.dictate": "Dicteer",
            "tab.translate": "Vertalen",
            "tab.conference": "Vergadering",
            "tab.notes": "Notities",
            "tab.history": "Historie",
            "tab.settings": "Instellingen",
            "pill.listening": "Live aan het luisteren…",
            "pill.processing": "AI-opschoning…",
            "orb.stop_cut": "Klaar & Invoegen",
            "settings.ui_lang": "App-taal",
            "settings.auto_detect": "✨ Automatisch (Systeem)",
            "settings.save": "Opslaan",
            "bug.button": "Meld een bug",
            "bug.title": "Meld een bug",
            "bug.send": "Verzenden",
            "autohop.title": "🎙️ Dictaat actief op de achtergrond!",
            "autohop.subtitle": "Tik linksboven op ◀ om terug te keren naar je toetsenbord.",
            "kb.rephrase_pill": "Herschrijf",
            "kb.rephrase_loading": "Herschrijven…",
            "kb.rephrase_orig": "Origineel",
            "style.synced_badge": "Kaona ID-stijlen",
            "style.add_custom": "Nieuwe stijl",
            "history.recent_title": "RECENTE DICTATEN",
            "history.see_all": "Alles tonen",
            "history.verbatim_label": "🎙️ Originele spraakopname (woord voor woord)",
            "history.copy_original": "Kopieer origineel",
            "history.copied": "Gekopieerd ✓",
            "history.delete_one": "Dictaat verwijderen"
        ],
        .pl: [
            "tab.dictate": "Dyktuj",
            "tab.translate": "Tłumacz",
            "tab.conference": "Spotkanie",
            "tab.notes": "Notatki",
            "tab.history": "Historia",
            "tab.settings": "Ustawienia",
            "pill.listening": "Słucham na żywo…",
            "pill.processing": "Korekta AI…",
            "orb.stop_cut": "Gotowe i Wstaw",
            "settings.ui_lang": "Język aplikacji",
            "settings.auto_detect": "✨ Automatycznie (System)",
            "settings.save": "Zapisz",
            "bug.button": "Zgłoś błąd",
            "bug.title": "Zgłoś błąd",
            "bug.send": "Wyślij",
            "autohop.title": "🎙️ Dyktowanie aktywne w tle!",
            "autohop.subtitle": "Dotknij ◀ w lewym górnym rogu, aby wrócić do klawiatury.",
            "kb.rephrase_pill": "Przeformułuj",
            "kb.rephrase_loading": "Przeformułowuję…",
            "kb.rephrase_orig": "Oryginał",
            "style.synced_badge": "Style Kaona ID",
            "style.add_custom": "Nowy styl",
            "history.recent_title": "OSTATNIE DYKTOWANIA",
            "history.see_all": "Zobacz wszystko",
            "history.verbatim_label": "🎙️ Oryginalne dyktowanie (słowo w słowo)",
            "history.copy_original": "Kopiuj oryginał",
            "history.copied": "Skopiowano ✓",
            "history.delete_one": "Usuń dyktowanie"
        ],
        .tr: [
            "tab.dictate": "Dikte",
            "tab.translate": "Çeviri",
            "tab.conference": "Toplantı",
            "tab.notes": "Notlar",
            "tab.history": "Geçmiş",
            "tab.settings": "Ayarlar",
            "pill.listening": "Canlı dinleniyor…",
            "pill.processing": "YZ düzeltme…",
            "orb.stop_cut": "Bitir ve Ekle",
            "settings.ui_lang": "Uygulama dili",
            "settings.auto_detect": "✨ Otomatik (Sistem)",
            "settings.save": "Kaydet",
            "bug.button": "Hata bildir",
            "bug.title": "Hata bildir",
            "bug.send": "Gönder",
            "autohop.title": "🎙️ Arka planda dikte aktif!",
            "autohop.subtitle": "Klavyenize dönmek için sol üstteki ◀ düğmesine dokunun.",
            "kb.rephrase_pill": "Yeniden yaz",
            "kb.rephrase_loading": "Yeniden yazılıyor…",
            "kb.rephrase_orig": "Orijinal",
            "style.synced_badge": "Kaona ID Stilleri",
            "style.add_custom": "Yeni stil",
            "history.recent_title": "SON DİKTELER",
            "history.see_all": "Tümünü gör",
            "history.verbatim_label": "🎙️ Orijinal sesli dikte (kelimesi kelimesine)",
            "history.copy_original": "Orijinali kopyala",
            "history.copied": "Kopyalandı ✓",
            "history.delete_one": "Dikteyi sil"
        ],
        .ru: [
            "tab.dictate": "Диктовка",
            "tab.translate": "Перевод",
            "tab.conference": "Встреча",
            "tab.notes": "Заметки",
            "tab.history": "История",
            "tab.settings": "Настройки",
            "pill.listening": "Слушаю…",
            "pill.processing": "ИИ-обработка…",
            "orb.stop_cut": "Готово и вставить",
            "settings.ui_lang": "Язык приложения",
            "settings.auto_detect": "✨ Автоматически (Система)",
            "settings.save": "Сохранить",
            "bug.button": "Сообщить об ошибке",
            "bug.title": "Сообщить об ошибке",
            "bug.send": "Отправить",
            "autohop.title": "🎙️ Диктовка активна в фоновом режиме!",
            "autohop.subtitle": "Нажмите ◀ в левом верхнем углу, чтобы вернуться к клавиатуре.",
            "kb.rephrase_pill": "Перефразировать",
            "kb.rephrase_loading": "Перефразирую…",
            "kb.rephrase_orig": "Оригинал",
            "style.synced_badge": "Стили Kaona ID",
            "style.add_custom": "Новый стиль",
            "history.recent_title": "ПОСЛЕДНИЕ ДИКТОВКИ",
            "history.see_all": "Все",
            "history.verbatim_label": "🎙️ Исходная диктовка (дословно)",
            "history.copy_original": "Копировать оригинал",
            "history.copied": "Скопировано ✓",
            "history.delete_one": "Удалить диктовку"
        ],
        .sv: [
            "tab.dictate": "Diktera",
            "tab.translate": "Översätt",
            "tab.conference": "Möte",
            "tab.notes": "Anteckningar",
            "tab.history": "Historik",
            "tab.settings": "Inställningar",
            "pill.listening": "Dynamic Island • Lyssnar…",
            "pill.processing": "AI-putsning…",
            "pill.warm": "Redo på 0 ms från Kaona-tangentbordet",
            "pill.idle": "Mikrofon i viloläge",
            "orb.stop_cut": "Klar & Infoga",
            "settings.lang_section": "SPRÅK & TANGENTBORD",
            "settings.ui_lang": "Appspråk",
            "settings.auto_detect": "✨ Automatiskt (System)",
            "settings.kb_layout": "Tangentbordslayout",
            "settings.save": "Spara",
            "bug.button": "Rapportera ett fel",
            "bug.title": "Rapportera ett fel",
            "bug.send": "Skicka",
            "autohop.title": "🎙️ Diktering aktiv i bakgrunden!",
            "autohop.subtitle": "Tryck på ◀ uppe till vänster för att återgå till tangentbordet.",
            "kb.rephrase_pill": "Omformulera",
            "kb.rephrase_loading": "Omformulerar…",
            "kb.rephrase_orig": "Original",
            "style.synced_badge": "Kaona ID-stilar",
            "style.add_custom": "Ny stil",
            "history.recent_title": "SENASTE DIKTERINGAR",
            "history.see_all": "Visa alla",
            "history.verbatim_label": "🎙️ Ursprunglig röstdiktering (ordagrant)",
            "history.copy_original": "Kopiera original",
            "history.copied": "Kopierat ✓",
            "history.delete_one": "Radera diktering"
        ],
        .ja: [
            "tab.dictate": "音声入力",
            "tab.translate": "翻訳",
            "tab.conference": "会議",
            "tab.notes": "メモ",
            "tab.history": "履歴",
            "tab.settings": "設定",
            "pill.listening": "聞き取り中…",
            "pill.processing": "AI整形中…",
            "orb.stop_cut": "完了して挿入",
            "settings.ui_lang": "アプリの表示言語",
            "settings.auto_detect": "✨ 自動検出（システム言語）",
            "settings.save": "保存",
            "bug.button": "バグを報告",
            "bug.title": "バグを報告",
            "bug.send": "送信",
            "autohop.title": "🎙️ バックグラウンド音声入力を開始しました！",
            "autohop.subtitle": "左上の ◀（または画面下部のスワイプ）で元のアプリのキーボードに戻れます。",
            "kb.rephrase_pill": "言い換え",
            "kb.rephrase_loading": "言い換え中…",
            "kb.rephrase_orig": "元の文",
            "style.synced_badge": "Kaona ID スタイル",
            "style.add_custom": "新規スタイル",
            "history.recent_title": "最近の音声入力履歴",
            "history.see_all": "すべて表示",
            "history.verbatim_label": "🎙️ 元の音声文字起こし（そのまま）",
            "history.copy_original": "原文をコピー",
            "history.copied": "コピー完了 ✓",
            "history.delete_one": "この履歴を削除"
        ],
        .ko: [
            "tab.dictate": "받아쓰기",
            "tab.translate": "번역",
            "tab.conference": "회의",
            "tab.notes": "노트",
            "tab.history": "기록",
            "tab.settings": "설정",
            "pill.listening": "듣는 중…",
            "pill.processing": "AI 다듬는 중…",
            "orb.stop_cut": "완료 및 입력",
            "settings.ui_lang": "앱 언어",
            "settings.auto_detect": "✨ 자동 감지 (시스템)",
            "settings.save": "저장",
            "bug.button": "버그 신고",
            "bug.title": "버그 신고",
            "bug.send": "보내기",
            "autohop.title": "🎙️ 백그라운드 받아쓰기가 시작되었습니다!",
            "autohop.subtitle": "왼쪽 상단의 ◀ 버튼을 눌러 원래 앱의 키보드로 돌아가세요.",
            "kb.rephrase_pill": "다듬기",
            "kb.rephrase_loading": "다듬는 중…",
            "kb.rephrase_orig": "원문",
            "style.synced_badge": "Kaona ID 스타일",
            "style.add_custom": "새 스타일",
            "history.recent_title": "최근 받아쓰기 기록",
            "history.see_all": "전체 보기",
            "history.verbatim_label": "🎙️ 원본 음성 받아쓰기 (그대로)",
            "history.copy_original": "원본 복사",
            "history.copied": "복사됨 ✓",
            "history.delete_one": "받아쓰기 삭제"
        ],
        .zh: [
            "tab.dictate": "语音输入",
            "tab.translate": "翻译",
            "tab.conference": "会议",
            "tab.notes": "笔记",
            "tab.history": "历史",
            "tab.settings": "设置",
            "pill.listening": "正在实时聆听…",
            "pill.processing": "AI 润色中…",
            "orb.stop_cut": "完成并插入",
            "settings.ui_lang": "应用界面语言",
            "settings.auto_detect": "✨ 自动检测（跟随系统）",
            "settings.save": "保存",
            "bug.button": "报告问题",
            "bug.title": "报告问题",
            "bug.send": "发送",
            "autohop.title": "🎙️ 后台实时听写已启动！",
            "autohop.subtitle": "轻点左上角 ◀（或右滑底部横条）即可返回原应用键盘，后续听写将 0 毫秒直接启动。",
            "kb.rephrase_pill": "润色改写",
            "kb.rephrase_loading": "改写中…",
            "kb.rephrase_orig": "原文",
            "style.synced_badge": "Kaona ID 风格",
            "style.add_custom": "新建风格",
            "history.recent_title": "最近语音听写",
            "history.see_all": "查看全部",
            "history.verbatim_label": "🎙️ 原始语音逐字记录",
            "history.copy_original": "复制原文",
            "history.copied": "已复制 ✓",
            "history.delete_one": "删除此条听写"
        ],
        .ar: [
            "tab.dictate": "إملاء",
            "tab.translate": "ترجمة",
            "tab.conference": "اجتماع",
            "tab.notes": "ملاحظات",
            "tab.history": "السجل",
            "tab.settings": "الإعدادات",
            "pill.listening": "جارٍ الاستماع…",
            "pill.processing": "تنسيق ذكي…",
            "orb.stop_cut": "تم والإدراج",
            "settings.ui_lang": "لغة التطبيق",
            "settings.auto_detect": "✨ تلقائي (لغة النظام)",
            "settings.save": "حفظ",
            "bug.button": "الإبلاغ عن مشكلة",
            "bug.title": "الإبلاغ عن مشكلة",
            "bug.send": "إرسال",
            "autohop.title": "🎙️ الإملاء نشط في الخلفية!",
            "autohop.subtitle": "اضغط على ◀ أعلى الزاوية للعودة إلى لوحة المفاتيح.",
            "kb.rephrase_pill": "إعادة صياغة",
            "kb.rephrase_loading": "جارٍ الصياغة…",
            "kb.rephrase_orig": "الأصلي",
            "style.synced_badge": "أنماط Kaona ID",
            "style.add_custom": "نمط جديد",
            "history.recent_title": "أحدث عمليات الإملاء",
            "history.see_all": "عرض الكل",
            "history.verbatim_label": "🎙️ النص الصوتي الأصلي (حرفياً)",
            "history.copy_original": "نسخ الأصلي",
            "history.copied": "تم النسخ ✓",
            "history.delete_one": "حذف هذا الإملاء"
        ]
    ]
}
