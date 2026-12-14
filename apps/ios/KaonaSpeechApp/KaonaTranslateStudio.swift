import AVFoundation
import Combine
import CoreImage
import CoreMotion
import NaturalLanguage
import PhotosUI
import Speech
import SwiftUI
import UIKit
import Vision

// MARK: - Models & State Types

public struct KaonaTranslateTurn: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var speakerIsPartner: Bool
    public var sourceLang: KaonaUILanguage
    public var targetLang: KaonaUILanguage
    public var sourceText: String
    public var translatedText: String
    public var timeLabel: String
    public var timestampMs: Int64

    public init(
        id: String = UUID().uuidString,
        speakerIsPartner: Bool,
        sourceLang: KaonaUILanguage,
        targetLang: KaonaUILanguage,
        sourceText: String,
        translatedText: String,
        timeLabel: String? = nil,
        timestampMs: Int64? = nil
    ) {
        let now = Date()
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        self.id = id
        self.speakerIsPartner = speakerIsPartner
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.timeLabel = timeLabel ?? df.string(from: now)
        self.timestampMs = timestampMs ?? Int64(now.timeIntervalSince1970 * 1000.0)
    }
}

public enum KaonaTranslateVoiceSide: String, Equatable, Sendable {
    case me
    case partner
    case lensReply
}

public enum KaonaFullscreenMotionState: String, Equatable, Sendable {
    case none
    case upsideDown180
    case landscapeCW90
    case landscapeCCW90
}

public enum KaonaManualFullscreenOrientation: String, Equatable, Sendable {
    case upright
    case upsideDown180
    case landscapeCW90
}

struct KaonaLensRawOCRLine: Sendable, Equatable {
    let text: String
    /// Vision normalized bounding box (bottom-left origin in [0, 1] x [0, 1]).
    let visionBoundingBox: CGRect
    let confidence: Float
}

public struct KaonaLensOverlayBox: Identifiable, Equatable, Sendable {
    public let id: String
    public let originalText: String
    public var translatedText: String
    /// Normalized rect with TOP-LEFT origin in [0, 1] x [0, 1] relative to the oriented image/frame.
    public let topLeftNormalizedRect: CGRect
}

// MARK: - 15-Language Localization Helper for Translate Studio

enum KaonaTranslateL10n {
    static func tr(_ key: String, _ lang: KaonaUILanguage) -> String {
        if let dict = strings[lang], let val = dict[key] {
            return val
        }
        return strings[.en]?[key] ?? key
    }

    static func languageDisplayName(_ lang: KaonaUILanguage) -> String {
        switch lang {
        case .en: return "English"
        case .fr: return "Français"
        case .es: return "Español"
        case .de: return "Deutsch"
        case .it: return "Italiano"
        case .pt: return "Português"
        case .nl: return "Nederlands"
        case .pl: return "Polski"
        case .tr: return "Türkçe"
        case .ru: return "Русский"
        case .ar: return "العربية"
        case .sv: return "Svenska"
        case .ja: return "日本語"
        case .ko: return "한국어"
        case .zh: return "简体中文"
        }
    }

    static func languageFlag(_ lang: KaonaUILanguage) -> String {
        let parts = lang.nativeLabel.split(separator: " ", maxSplits: 1)
        return parts.first.map(String.init) ?? "🌐"
    }

    private static let strings: [KaonaUILanguage: [String: String]] = [
        .fr: [
            "nav.title": "Interprète & Lens",
            "mode.face": "🗣️ Face-à-Face",
            "mode.lens": "📸 Caméra Lens",
            "face.fullscreen": "Plein écran",
            "face.normal_view": "✕ Vue normale",
            "face.flip_180": "↻ 180°",
            "face.landscape": "⇄ Paysage",
            "face.upright": "↑ Portrait",
            "face.clear": "Effacer",
            "face.history": "Historique",
            "face.history_empty": "Aucun échange récent dans cette session.",
            "face.my_hint": "Touche le micro pour parler dans ta langue…",
            "face.partner_hint": "Touche le micro pour parler…",
            "face.shown_partner": "Affiché en face :",
            "face.listening": "Écoute en direct…",
            "face.translating": "Traduction IA…",
            "face.auto_speak_on": "Voix auto activée",
            "face.auto_speak_off": "Voix auto coupée",
            "face.type_prompt": "Écrire un texte à traduire…",
            "face.translate_btn": "Traduire",
            "lens.auto_detect": "Auto-détecter",
            "lens.freeze": "❄️ Figer",
            "lens.live": "▶ Direct",
            "lens.import_short": "Photo",
            "lens.paste_short": "Coller",
            "lens.listen": "🔊 Écouter",
            "lens.copy": "📋 Copier",
            "lens.copied": "✓ Copié",
            "lens.dictate_reply": "🎙️ Dicter une réponse",
            "lens.stop_reply": "⏹ Terminer la réponse",
            "lens.scanning": "Pointe la caméra vers un menu, panneau ou texte…",
            "lens.detected_label": "TEXTE DÉTECTÉ",
            "lens.translated_label": "TRADUCTION",
            "lens.reply_label": "RÉPONSE TRADUITE (COPIÉE)",
            "lens.cam_unavailable_title": "Caméra indisponible ou non autorisée",
            "lens.cam_unavailable_sub": "Importe n’importe quelle photo, menu ou capture d’écran pour traduire instantanément tous les textes en réalité augmentée.",
            "lens.import_hero": "🖼️ Importer une photo ou capture d’écran",
            "lens.paste_hero": "📋 Traduire une image du presse-papiers",
            "lens.open_settings": "Autoriser la caméra dans Réglages iOS",
            "lens.no_clipboard_img": "Aucune image trouvée dans le presse-papiers.",
            "status.offline_fallback": "Mode hors-ligne (lexique embarqué)"
        ],
        .en: [
            "nav.title": "Translate & Lens",
            "mode.face": "🗣️ Face-to-Face",
            "mode.lens": "📸 Camera Lens",
            "face.fullscreen": "Fullscreen",
            "face.normal_view": "✕ Normal view",
            "face.flip_180": "↻ 180°",
            "face.landscape": "⇄ Landscape",
            "face.upright": "↑ Portrait",
            "face.clear": "Clear",
            "face.history": "History",
            "face.history_empty": "No recent conversation turns yet.",
            "face.my_hint": "Tap the mic to speak in your language…",
            "face.partner_hint": "Tap the mic to speak…",
            "face.shown_partner": "Shown across:",
            "face.listening": "Listening live…",
            "face.translating": "Translating…",
            "face.auto_speak_on": "Auto-speak ON",
            "face.auto_speak_off": "Auto-speak OFF",
            "face.type_prompt": "Type text to translate…",
            "face.translate_btn": "Translate",
            "lens.auto_detect": "Auto-detect",
            "lens.freeze": "❄️ Freeze",
            "lens.live": "▶ Live",
            "lens.import_short": "Photo",
            "lens.paste_short": "Paste",
            "lens.listen": "🔊 Listen",
            "lens.copy": "📋 Copy",
            "lens.copied": "✓ Copied",
            "lens.dictate_reply": "🎙️ Dictate reply",
            "lens.stop_reply": "⏹ Finish reply",
            "lens.scanning": "Point camera at any sign, menu, or document…",
            "lens.detected_label": "DETECTED TEXT",
            "lens.translated_label": "TRANSLATION",
            "lens.reply_label": "TRANSLATED REPLY (COPIED)",
            "lens.cam_unavailable_title": "Camera Unavailable or Permission Denied",
            "lens.cam_unavailable_sub": "Import any photo, menu, or screenshot to overlay instant AR translations on every line.",
            "lens.import_hero": "🖼️ Import Photo or Screenshot",
            "lens.paste_hero": "📋 Translate Image from Clipboard",
            "lens.open_settings": "Allow Camera in iOS Settings",
            "lens.no_clipboard_img": "No image currently in clipboard.",
            "status.offline_fallback": "Offline phrasebook fallback"
        ],
        .es: [
            "nav.title": "Traductor y Lens",
            "mode.face": "🗣️ Cara a Cara",
            "mode.lens": "📸 Cámara Lens",
            "face.fullscreen": "Pantalla completa",
            "face.normal_view": "✕ Vista normal",
            "face.landscape": "⇄ Horizontal",
            "face.my_hint": "Toca el micrófono para hablar…",
            "face.partner_hint": "Toca el micrófono para hablar…",
            "lens.auto_detect": "Auto-detectar",
            "lens.freeze": "❄️ Congelar",
            "lens.live": "▶ En vivo",
            "lens.listen": "🔊 Escuchar",
            "lens.copy": "📋 Copiar",
            "lens.dictate_reply": "🎙️ Dictar respuesta",
            "lens.import_hero": "🖼️ Importar foto o captura",
            "lens.paste_hero": "📋 Traducir imagen del portapapeles"
        ],
        .de: [
            "nav.title": "Übersetzer & Lens",
            "mode.face": "🗣️ Gespräch",
            "mode.lens": "📸 Kamera-Lens",
            "face.fullscreen": "Vollbild",
            "face.normal_view": "✕ Normale Ansicht",
            "face.landscape": "⇄ Querformat",
            "face.my_hint": "Tippe auf das Mikrofon zum Sprechen…",
            "face.partner_hint": "Tippe auf das Mikrofon zum Sprechen…",
            "lens.auto_detect": "Automatisch",
            "lens.freeze": "❄️ Einfrieren",
            "lens.live": "▶ Live",
            "lens.listen": "🔊 Anhören",
            "lens.copy": "📋 Kopieren",
            "lens.dictate_reply": "🎙️ Antwort diktieren",
            "lens.import_hero": "🖼️ Foto oder Screenshot importieren",
            "lens.paste_hero": "📋 Bild aus Zwischenablage übersetzen"
        ],
        .it: [
            "nav.title": "Traduttore & Lens",
            "mode.face": "🗣️ Faccia a Faccia",
            "mode.lens": "📸 Fotocamera Lens",
            "face.fullscreen": "Schermo intero",
            "face.normal_view": "✕ Vista normale",
            "face.landscape": "⇄ Orizzontale",
            "face.my_hint": "Tocca il microfono per parlare…",
            "face.partner_hint": "Tocca il microfono per parlare…",
            "lens.freeze": "❄️ Blocca",
            "lens.live": "▶ Live",
            "lens.listen": "🔊 Ascolta",
            "lens.copy": "📋 Copia",
            "lens.dictate_reply": "🎙️ Detta risposta",
            "lens.import_hero": "🖼️ Importa foto o screenshot",
            "lens.paste_hero": "📋 Traduci immagine dagli appunti"
        ],
        .pt: [
            "nav.title": "Tradutor & Lens",
            "mode.face": "🗣️ Cara a Cara",
            "mode.lens": "📸 Câmera Lens",
            "face.fullscreen": "Tela cheia",
            "face.normal_view": "✕ Visão normal",
            "face.landscape": "⇄ Paisagem",
            "face.my_hint": "Toque no microfone para falar…",
            "face.partner_hint": "Toque no microfone para falar…",
            "lens.freeze": "❄️ Congelar",
            "lens.live": "▶ Ao vivo",
            "lens.listen": "🔊 Ouvir",
            "lens.copy": "📋 Copiar",
            "lens.dictate_reply": "🎙️ Ditar resposta",
            "lens.import_hero": "🖼️ Importar foto ou captura",
            "lens.paste_hero": "📋 Traduzir imagem copiada"
        ],
        .nl: [
            "nav.title": "Vertaler & Lens",
            "mode.face": "🗣️ Gesprek",
            "mode.lens": "📸 Camera Lens",
            "face.fullscreen": "Volledig scherm",
            "face.normal_view": "✕ Normale weergave",
            "face.my_hint": "Tik op de microfoon om te spreken…",
            "face.partner_hint": "Tik op de microfoon om te spreken…",
            "lens.freeze": "❄️ Bevries",
            "lens.live": "▶ Live",
            "lens.listen": "🔊 Luister",
            "lens.copy": "📋 Kopieer",
            "lens.dictate_reply": "🎙️ Antwoord dicteren"
        ],
        .pl: [
            "nav.title": "Tłumacz i Lens",
            "mode.face": "🗣️ Rozmowa",
            "mode.lens": "📸 Kamera Lens",
            "face.fullscreen": "Pełny ekran",
            "face.normal_view": "✕ Widok normalny",
            "face.my_hint": "Dotknij mikrofonu, aby mówić…",
            "face.partner_hint": "Dotknij mikrofonu, aby mówić…",
            "lens.freeze": "❄️ Zatrzymaj",
            "lens.live": "▶ Na żywo",
            "lens.listen": "🔊 Słuchaj",
            "lens.copy": "📋 Kopiuj",
            "lens.dictate_reply": "🎙️ Podyktuj odpowiedź"
        ],
        .tr: [
            "nav.title": "Çeviri ve Lens",
            "mode.face": "🗣️ Yüz Yüze",
            "mode.lens": "📸 Kamera Lens",
            "face.fullscreen": "Tam ekran",
            "face.normal_view": "✕ Normal görünüm",
            "face.my_hint": "Konuşmak için mikrofona dokunun…",
            "face.partner_hint": "Konuşmak için mikrofona dokunun…",
            "lens.freeze": "❄️ Dondur",
            "lens.live": "▶ Canlı",
            "lens.listen": "🔊 Dinle",
            "lens.copy": "📋 Kopyala",
            "lens.dictate_reply": "🎙️ Yanıt dikte et"
        ],
        .ru: [
            "nav.title": "Перевод и Lens",
            "mode.face": "🗣️ Диалог",
            "mode.lens": "📸 Камера Lens",
            "face.fullscreen": "Полный экран",
            "face.normal_view": "✕ Обычный вид",
            "face.my_hint": "Нажмите на микрофон, чтобы говорить…",
            "face.partner_hint": "Нажмите на микрофон, чтобы говорить…",
            "lens.freeze": "❄️ Стоп-кадр",
            "lens.live": "▶ Эфир",
            "lens.listen": "🔊 Слушать",
            "lens.copy": "📋 Копировать",
            "lens.dictate_reply": "🎙️ Надиктовать ответ"
        ],
        .ar: [
            "nav.title": "المترجم والعدسة",
            "mode.face": "🗣️ وجهاً لوجه",
            "mode.lens": "📸 عدسة الكاميرا",
            "face.fullscreen": "ملء الشاشة",
            "face.normal_view": "✕ العرض العادي",
            "face.my_hint": "اضغط على الميكروفون للتحدث…",
            "face.partner_hint": "اضغط على الميكروفون للتحدث…",
            "lens.freeze": "❄️ تجميد",
            "lens.live": "▶ مباشر",
            "lens.listen": "🔊 استماع",
            "lens.copy": "📋 نسخ",
            "lens.dictate_reply": "🎙️ إملاء رد"
        ],
        .sv: [
            "nav.title": "Översätt & Lens",
            "mode.face": "🗣️ Samtal",
            "mode.lens": "📸 Kamera Lens",
            "face.fullscreen": "Helskärm",
            "face.normal_view": "✕ Normal vy",
            "face.my_hint": "Tryck på mikrofonen för att tala…",
            "face.partner_hint": "Tryck på mikrofonen för att tala…",
            "lens.freeze": "❄️ Frys",
            "lens.live": "▶ Live",
            "lens.listen": "🔊 Lyssna",
            "lens.copy": "📋 Kopiera",
            "lens.dictate_reply": "🎙️ Diktera svar"
        ],
        .ja: [
            "nav.title": "通訳 & レンズ",
            "mode.face": "🗣️ 対面通訳",
            "mode.lens": "📸 カメラレンズ",
            "face.fullscreen": "全画面表示",
            "face.normal_view": "✕ 通常表示に戻る",
            "face.landscape": "⇄ 横向き",
            "face.my_hint": "マイクをタップして話す…",
            "face.partner_hint": "マイクをタップして話してください…",
            "lens.freeze": "❄️ 静止",
            "lens.live": "▶ ライブ",
            "lens.listen": "🔊 読み上げ",
            "lens.copy": "📋 コピー",
            "lens.dictate_reply": "🎙️ 返答を音声入力"
        ],
        .ko: [
            "nav.title": "통역 & 렌즈",
            "mode.face": "🗣️ 대면 통역",
            "mode.lens": "📸 카메라 렌즈",
            "face.fullscreen": "전체 화면",
            "face.normal_view": "✕ 기본 화면",
            "face.landscape": "⇄ 가로 모드",
            "face.my_hint": "마이크를 눌러 말씀하세요…",
            "face.partner_hint": "마이크를 눌러 말씀하세요…",
            "lens.freeze": "❄️ 화면 고정",
            "lens.live": "▶ 라이브",
            "lens.listen": "🔊 듣기",
            "lens.copy": "📋 복사",
            "lens.dictate_reply": "🎙️ 답장 음성 입력"
        ],
        .zh: [
            "nav.title": "对话翻译与镜头",
            "mode.face": "🗣️ 面对面翻译",
            "mode.lens": "📸 相机翻译",
            "face.fullscreen": "全屏显示",
            "face.normal_view": "✕ 返回常规视图",
            "face.landscape": "⇄ 横屏",
            "face.my_hint": "轻点麦克风开始说话…",
            "face.partner_hint": "轻点麦克风开始说话…",
            "lens.freeze": "❄️ 定格",
            "lens.live": "▶ 实时",
            "lens.listen": "🔊 朗读",
            "lens.copy": "📋 复制",
            "lens.dictate_reply": "🎙️ 语音回复"
        ]
    ]
}

// MARK: - Lightweight Built-In Offline Travel & Sign Phrasebook (Zero-Error Offline Fallback)

enum KaonaOfflinePhrasebook {
    private struct Concept {
        let aliases: [String]
        let translations: [KaonaUILanguage: String]
    }

    private static let concepts: [Concept] = [
        Concept(
            aliases: ["bonjour", "salut", "bonsoir", "hello", "hi", "good morning", "good evening", "hola", "buenos dias", "guten tag", "hallo", "ciao", "buongiorno", "ola", "bom dia", "czesc", "merhaba", "привет", "здравствуйте", "مرحبا", "hej", "こんにちは", "안녕하세요", "你好"],
            translations: [.fr: "Bonjour", .en: "Hello", .es: "Hola", .de: "Guten Tag", .it: "Ciao", .pt: "Olá", .nl: "Hallo", .pl: "Cześć", .tr: "Merhaba", .ru: "Здравствуйте", .ar: "مرحباً", .sv: "Hej", .ja: "こんにちは", .ko: "안녕하세요", .zh: "你好"]
        ),
        Concept(
            aliases: ["merci beaucoup", "thank you very much", "thanks a lot", "muchas gracias", "vielen dank", "grazie mille", "muito obrigado"],
            translations: [.fr: "Merci beaucoup !", .en: "Thank you very much!", .es: "¡Muchas gracias!", .de: "Vielen Dank!", .it: "Grazie mille!", .pt: "Muito obrigado!", .nl: "Hartelijk dank!", .pl: "Bardzo dziękuję!", .tr: "Çok teşekkür ederim!", .ru: "Большое спасибо!", .ar: "شكراً جزيلاً!", .sv: "Tack så mycket!", .ja: "どうもありがとうございます！", .ko: "대단히 감사합니다!", .zh: "非常感谢！"]
        ),
        Concept(
            aliases: ["merci", "thank you", "thanks", "gracias", "danke", "grazie", "obrigado", "obrigada", "bedankt", "dziekuje", "tesekkurler", "спасибо", "شكرا", "tack", "ありがとう", "ありがとうございます", "감사합니다", "谢谢"],
            translations: [.fr: "Merci", .en: "Thank you", .es: "Gracias", .de: "Danke", .it: "Grazie", .pt: "Obrigado", .nl: "Bedankt", .pl: "Dziękuję", .tr: "Teşekkürler", .ru: "Спасибо", .ar: "شكراً", .sv: "Tack", .ja: "ありがとうございます", .ko: "감사합니다", .zh: "谢谢"]
        ),
        Concept(
            aliases: ["s il vous plait", "svp", "s il te plait", "please", "por favor", "bitte", "per favore", "alstublieft", "prosze", "lutfen", "пожалуйста", "من فضلك", "snalla", "お願いします", "제발", "부탁합니다", "请"],
            translations: [.fr: "S’il vous plaît", .en: "Please", .es: "Por favor", .de: "Bitte", .it: "Per favore", .pt: "Por favor", .nl: "Alstublieft", .pl: "Proszę", .tr: "Lütfen", .ru: "Пожалуйста", .ar: "من فضلك", .sv: "Snälla", .ja: "お願いします", .ko: "부탁합니다", .zh: "请"]
        ),
        Concept(
            aliases: ["excusez moi", "pardon", "desole", "excuse me", "sorry", "disculpe", "perdon", "entschuldigung", "mi scusi", "scusa", "com licenca", "desculpe", "przepraszam", "pardon", "извините", "عفوا", "ursakta", "すみません", "실례합니다", "죄송합니다", "不好意思", "对不起"],
            translations: [.fr: "Excusez-moi", .en: "Excuse me", .es: "Disculpe", .de: "Entschuldigung", .it: "Mi scusi", .pt: "Com licença", .nl: "Pardon", .pl: "Przepraszam", .tr: "Affedersiniz", .ru: "Извините", .ar: "عفواً", .sv: "Ursäkta", .ja: "すみません", .ko: "실례합니다", .zh: "不好意思"]
        ),
        Concept(
            aliases: ["au revoir", "a bientot", "bonne journee", "goodbye", "bye", "have a nice day", "adios", "hasta luego", "auf wiedersehen", "tschuss", "arrivederci", "adeus", "tot ziens", "do widzenia", "gule gule", "до свидания", "مع السلامة", "hej da", "さようなら", "안녕히 계세요", "再见"],
            translations: [.fr: "Au revoir !", .en: "Goodbye!", .es: "¡Adiós!", .de: "Auf Wiedersehen!", .it: "Arrivederci!", .pt: "Até logo!", .nl: "Tot ziens!", .pl: "Do widzenia!", .tr: "Hoşça kalın!", .ru: "До свидания!", .ar: "مع السلامة!", .sv: "Hej då!", .ja: "さようなら！", .ko: "안녕히 계세요!", .zh: "再见！"]
        ),
        Concept(
            aliases: ["oui", "d accord", "yes", "okay", "ok", "si", "ja", "sim", "tak", "evet", "да", "نعم", "はい", "네", "예", "是的", "好"],
            translations: [.fr: "Oui", .en: "Yes", .es: "Sí", .de: "Ja", .it: "Sì", .pt: "Sim", .nl: "Ja", .pl: "Tak", .tr: "Evet", .ru: "Да", .ar: "نعم", .sv: "Ja", .ja: "はい", .ko: "네", .zh: "是的"]
        ),
        Concept(
            aliases: ["non", "non merci", "no", "no thank you", "no thanks", "nein", "nao", "nee", "nie", "hayir", "нет", "لا", "nej", "いいえ", "아니요", "不"],
            translations: [.fr: "Non, merci", .en: "No, thank you", .es: "No, gracias", .de: "Nein, danke", .it: "No, grazie", .pt: "Não, obrigado", .nl: "Nee, bedankt", .pl: "Nie, dziękuję", .tr: "Hayır, teşekkürler", .ru: "Нет, спасибо", .ar: "لا، شكراً", .sv: "Nej, tack", .ja: "いいえ、結構です", .ko: "아니요, 괜찮습니다", .zh: "不用了，谢谢"]
        ),
        Concept(
            aliases: ["combien ca coute", "c est combien", "quel est le prix", "combien", "how much is this", "how much does it cost", "how much", "cuanto cuesta", "was kostet das", "wie viel kostet das", "quanto costa", "quanto custa", "ile to kosztuje", "bu ne kadar", "сколько это стоит", "بكم هذا", "vad kostar det", "いくらですか", "얼마예요", "얼마입니까", "多少钱"],
            translations: [.fr: "Combien ça coûte ?", .en: "How much does this cost?", .es: "¿Cuánto cuesta esto?", .de: "Wie viel kostet das?", .it: "Quanto costa?", .pt: "Quanto custa isto?", .nl: "Hoeveel kost dit?", .pl: "Ile to kosztuje?", .tr: "Bu ne kadar?", .ru: "Сколько это стоит?", .ar: "بكم هذا؟", .sv: "Vad kostar det här?", .ja: "これはいくらですか？", .ko: "이거 얼마인가요?", .zh: "这个多少钱？"]
        ),
        Concept(
            aliases: ["ou sont les toilettes", "les toilettes", "toilettes", "where is the bathroom", "where are the toilets", "restroom", "donde esta el bano", "wo ist die toilette", "dov e il bagno", "onde fica o banheiro", "gdzie jest toaleta", "tuvalet nerede", "где туалет", "أين الحمام", "var ar toaletten", "トイレはどこですか", "화장실이 어디예요", "洗手间在哪里"],
            translations: [.fr: "Où sont les toilettes ?", .en: "Where is the restroom?", .es: "¿Dónde está el baño?", .de: "Wo ist die Toilette?", .it: "Dov’è il bagno?", .pt: "Onde fica o banheiro?", .nl: "Waar is het toilet?", .pl: "Gdzie jest toaleta?", .tr: "Tuvalet nerede?", .ru: "Где находится туалет?", .ar: "أين دورة المياه؟", .sv: "Var ligger toaletten?", .ja: "お手洗いはどこですか？", .ko: "화장실이 어디에 있나요?", .zh: "请问洗手间在哪里？"]
        ),
        Concept(
            aliases: ["l addition s il vous plait", "l addition", "la note", "the check please", "the bill please", "check please", "la cuenta por favor", "die rechnung bitte", "il conto per favore", "a conta por favor", "rachunek prosze", "hesap lutfen", "счет пожалуйста", "الحساب من فضلك", "notan tack", "お会計をお願いします", "계산서 부탁합니다", "买单"],
            translations: [.fr: "L’addition, s’il vous plaît.", .en: "Could we have the bill, please?", .es: "La cuenta, por favor.", .de: "Die Rechnung, bitte.", .it: "Il conto, per favore.", .pt: "A conta, por favor.", .nl: "De rekening, alstublieft.", .pl: "Poproszę rachunek.", .tr: "Hesap lütfen.", .ru: "Счёт, пожалуйста.", .ar: "الحساب من فضلك.", .sv: "Notan, tack.", .ja: "お会計をお願いします。", .ko: "계산서 부탁드립니다.", .zh: "请买单。"]
        ),
        Concept(
            aliases: ["de l eau s il vous plait", "de l eau", "une carafe d eau", "water please", "some water", "agua por favor", "wasser bitte", "acqua per favore", "wode prosze", "su lutfen", "воды пожалуйста", "ماء من فضلك", "vatten tack", "お水をください", "물 좀 주세요", "请给我一杯水"],
            translations: [.fr: "De l’eau, s’il vous plaît.", .en: "Water, please.", .es: "Agua, por favor.", .de: "Wasser, bitte.", .it: "Acqua, per favore.", .pt: "Água, por favor.", .nl: "Water, alstublieft.", .pl: "Poproszę wodę.", .tr: "Su lütfen.", .ru: "Воды, пожалуйста.", .ar: "ماء من فضلك.", .sv: "Vatten, tack.", .ja: "お水をください。", .ko: "물 좀 주세요.", .zh: "请给我水。"]
        ),
        Concept(
            aliases: ["le menu s il vous plait", "la carte", "menu", "the menu please", "el menu por favor", "la carta", "die speisekarte bitte", "il menu per favore", "cardapio", "menyu"],
            translations: [.fr: "La carte / le menu, s’il vous plaît.", .en: "The menu, please.", .es: "La carta, por favor.", .de: "Die Speisekarte, bitte.", .it: "Il menù, per favore.", .pt: "O cardápio, por favor.", .nl: "De menukaart, alstublieft.", .pl: "Poproszę menu.", .tr: "Menü lütfen.", .ru: "Меню, пожалуйста.", .ar: "قائمة الطعام من فضلك.", .sv: "Menyn, tack.", .ja: "メニューをお願いします。", .ko: "메뉴판 좀 주세요.", .zh: "请给我看下菜单。"]
        ),
        Concept(
            aliases: ["je ne comprends pas", "i don t understand", "i do not understand", "no entiendo", "ich verstehe nicht", "non capisco", "nao entendo", "nie rozumiem", "anlamiyorum", "я не понимаю", "لا أفهم", "jag forstar inte", "わかりません", "이해하지 못했습니다", "我听不懂"],
            translations: [.fr: "Je ne comprends pas.", .en: "I don’t understand.", .es: "No entiendo.", .de: "Ich verstehe nicht.", .it: "Non capisco.", .pt: "Não entendo.", .nl: "Ik begrijp het niet.", .pl: "Nie rozumiem.", .tr: "Anlamıyorum.", .ru: "Я не понимаю.", .ar: "أنا لا أفهم.", .sv: "Jag förstår inte.", .ja: "わかりません。", .ko: "잘 이해하지 못했어요.", .zh: "我听不懂。"]
        ),
        Concept(
            aliases: ["pouvez vous m aider", "aidez moi", "aide", "can you help me", "help me", "help", "puede ayudarme", "ayuda", "konnen sie mir helfen", "hilfe", "puo aiutarmi", "aiuto", "pode me ajudar", "yardim edin", "помогите мне", "هل يمكنك مساعدتي", "kan du hjalpa mig", "助けていただけますか", "도와주시겠어요", "能帮帮我吗"],
            translations: [.fr: "Pouvez-vous m’aider ?", .en: "Can you help me?", .es: "¿Puede ayudarme?", .de: "Können Sie mir helfen?", .it: "Può aiutarmi?", .pt: "Pode me ajudar?", .nl: "Kunt u mij helpen?", .pl: "Czy może mi Pan/Pani pomóc?", .tr: "Bana yardım edebilir misiniz?", .ru: "Не могли бы вы мне помочь?", .ar: "هل يمكنك مساعدتي؟", .sv: "Kan du hjälpa mig?", .ja: "手伝っていただけますか？", .ko: "도와주시겠어요?", .zh: "请问您能帮帮我吗？"]
        ),
        Concept(
            aliases: ["ou est la gare", "ou est le metro", "aeroport", "where is the station", "where is the subway", "where is the airport", "donde esta la estacion", "wo ist der bahnhof", "dov e la stazione"],
            translations: [.fr: "Où se trouve la gare / station ?", .en: "Where is the station?", .es: "¿Dónde está la estación?", .de: "Wo ist der Bahnhof?", .it: "Dov’è la stazione?", .pt: "Onde fica a estação?", .nl: "Waar is het station?", .pl: "Gdzie jest stacja?", .tr: "İstasyon nerede?", .ru: "Где находится вокзал?", .ar: "أين المحطة؟", .sv: "Var ligger stationen?", .ja: "駅はどこですか？", .ko: "역이 어디에 있나요?", .zh: "请问车站在哪里？"]
        ),
        Concept(
            aliases: ["entree", "entrance", "entrada", "eingang", "entrata", "giris", "вход", "مدخل", "入口", "입구"],
            translations: [.fr: "Entrée", .en: "Entrance", .es: "Entrada", .de: "Eingang", .it: "Entrata", .pt: "Entrada", .nl: "Ingang", .pl: "Wejście", .tr: "Giriş", .ru: "Вход", .ar: "مدخل", .sv: "Ingång", .ja: "入口", .ko: "입구", .zh: "入口"]
        ),
        Concept(
            aliases: ["sortie", "sortie de secours", "exit", "way out", "salida", "ausgang", "uscita", "saida", "wyjscie", "cikis", "выход", "مخرج", "utgang", "出口", "출구"],
            translations: [.fr: "Sortie", .en: "Exit", .es: "Salida", .de: "Ausgang", .it: "Uscita", .pt: "Saída", .nl: "Uitgang", .pl: "Wyjście", .tr: "Çıkış", .ru: "Выход", .ar: "مخرج", .sv: "Utgång", .ja: "出口", .ko: "출구", .zh: "出口"]
        ),
        Concept(
            aliases: ["ouvert", "open", "abierto", "geoffnet", "offen", "aperto", "aberto", "otwarte", "acik", "открыто", "مفتوح", "oppet", "営業中", "영업 중", "营业中"],
            translations: [.fr: "Ouvert", .en: "Open", .es: "Abierto", .de: "Geöffnet", .it: "Aperto", .pt: "Aberto", .nl: "Open", .pl: "Otwarte", .tr: "Açık", .ru: "Открыто", .ar: "مفتوح", .sv: "Öppet", .ja: "営業中", .ko: "영업 중", .zh: "营业中"]
        ),
        Concept(
            aliases: ["ferme", "closed", "cerrado", "geschlossen", "chiuso", "fechado", "gesloten", "zamkniete", "kapali", "закрыто", "مغلق", "stangt", "準備中", "閉店", "영업 종료", "已打烊"],
            translations: [.fr: "Fermé", .en: "Closed", .es: "Cerrado", .de: "Geschlossen", .it: "Chiuso", .pt: "Fechado", .nl: "Gesloten", .pl: "Zamknięte", .tr: "Kapalı", .ru: "Закрыто", .ar: "مغلق", .sv: "Stängt", .ja: "閉店", .ko: "영업 종료", .zh: "休息中"]
        ),
        Concept(
            aliases: ["allo", "oui bonjour", "allo bonjour", "allo oui bonjour", "hello speaking", "hola diga", "hallo am apparat", "pronto"],
            translations: [.fr: "Allô, bonjour !", .en: "Hello, speaking!", .es: "¡Aló, buenos días!", .de: "Hallo, guten Tag!", .it: "Pronto, buongiorno!", .pt: "Alô, bom dia!", .nl: "Hallo, goedendag!", .pl: "Halo, dzień dobry!", .tr: "Alo, merhaba!", .ru: "Алло, здравствуйте!", .ar: "ألو، مرحباً!", .sv: "Hallå, god dag!", .ja: "もしもし、こんにちは！", .ko: "여보세요, 안녕하세요!", .zh: "喂，您好！"]
        )
    ]

    private static func normalize(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: .current)
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let cleaned = folded.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }
        return String(cleaned)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    static func translateFallback(_ text: String, to target: KaonaUILanguage) -> String {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return "" }

        let normWhole = normalize(raw)
        for c in concepts {
            if c.aliases.contains(normWhole), let out = c.translations[target] {
                return out
            }
        }

        // Clause-by-clause lookup for compound greetings/questions ("Bonjour, combien ça coûte ?")
        let parts = raw
            .components(separatedBy: CharacterSet(charactersIn: ",.;!?•\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if parts.count > 1 {
            var matchedAny = false
            var translatedParts: [String] = []
            for p in parts {
                let np = normalize(p)
                if let hit = concepts.first(where: { $0.aliases.contains(np) })?.translations[target] {
                    translatedParts.append(hit)
                    matchedAny = true
                } else {
                    translatedParts.append(p)
                }
            }
            if matchedAny {
                return translatedParts.joined(separator: ", ")
            }
        }

        // Only match near-exact short phrases so long multi-clause sentences are never collapsed to a single greeting word
        for c in concepts {
            for alias in c.aliases where alias.count >= 5 && normWhole.contains(alias) && normWhole.count <= alias.count + 6 {
                if let out = c.translations[target] {
                    return out
                }
            }
        }

        return raw
    }
}

// MARK: - Lock-Protected Real-Time Audio Tap Bridge & TTS Delegate

private final class TranslateAudioTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var _isCapturing: Bool = false
    private var _request: SFSpeechAudioBufferRecognitionRequest?
    private var _lastMeterTs: TimeInterval = 0

    func setCapturing(_ active: Bool, request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        _isCapturing = active
        _request = request
        lock.unlock()
    }

    func snapshot() -> (isCapturing: Bool, request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        let cap = _isCapturing
        let req = _request
        lock.unlock()
        return (cap, req)
    }

    func shouldUpdateMeter(now: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if (now - _lastMeterTs) >= 0.085 {
            _lastMeterTs = now
            return true
        }
        return false
    }
}

private final class TranslateSpeechSynthDelegate: NSObject, AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            KaonaTranslateManager.shared.handleSpeechSynthesisEnded()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            KaonaTranslateManager.shared.handleSpeechSynthesisEnded()
        }
    }
}

// MARK: - Live Camera Preview & Background Vision OCR Engine (Sub-Mode 1: Lens)

private final class KaonaCameraPreviewUIView: UIView {
    override class var layerClass: AnyClass {
        AVCaptureVideoPreviewLayer.self
    }

    var videoPreviewLayer: AVCaptureVideoPreviewLayer {
        // Guaranteed by `layerClass` above
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        videoPreviewLayer.frame = bounds
        if let conn = videoPreviewLayer.connection {
            if conn.isVideoRotationAngleSupported(90) {
                conn.videoRotationAngle = 90
            }
        }
    }
}

struct KaonaLensCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> UIView {
        let view = KaonaCameraPreviewUIView()
        view.backgroundColor = .black
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        view.videoPreviewLayer.session = session
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard let previewView = uiView as? KaonaCameraPreviewUIView else { return }
        if previewView.videoPreviewLayer.session !== session {
            previewView.videoPreviewLayer.session = session
        }
    }
}

final class KaonaLensCameraController: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "fr.lucasmoreau.kaonaspeech.lens.session", qos: .userInitiated)
    private let ocrQueue = DispatchQueue(label: "fr.lucasmoreau.kaonaspeech.lens.ocr", qos: .userInitiated)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let stateLock = NSLock()

    private var isConfigured = false
    private var isPausedForFreeze = false
    private var isRunningLiveOCR = false
    private var lastLiveOCRTs: TimeInterval = 0
    private var lastSnapshotTs: TimeInterval = 0
    private var latestFrameCGImage: CGImage?

    var onLiveOCRResult: (@Sendable ([KaonaLensRawOCRLine], CGSize) -> Void)?
    var onCameraStatusUpdate: (@Sendable (Bool, Bool, Bool) -> Void)? // (authorized, hardwareAvailable, torchOn)

    func checkPermissionsAndStart() {
        #if targetEnvironment(simulator)
        onCameraStatusUpdate?(false, false, false)
        return
        #else
        let hasHardware = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) != nil
        guard hasHardware else {
            onCameraStatusUpdate?(false, false, false)
            return
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            onCameraStatusUpdate?(true, true, currentTorchActive())
            startSessionOnQueue()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self = self else { return }
                self.onCameraStatusUpdate?(granted, true, false)
                if granted {
                    self.startSessionOnQueue()
                }
            }
        case .denied, .restricted:
            onCameraStatusUpdate?(false, true, false)
        @unknown default:
            onCameraStatusUpdate?(false, true, false)
        }
        #endif
    }

    private func startSessionOnQueue() {
        stateLock.lock()
        isPausedForFreeze = false
        stateLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            if !self.isConfigured {
                self.configureSessionLocked()
            }
            if self.isConfigured && !self.session.isRunning {
                self.session.startRunning()
            }
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.setTorchInternal(false)
            if self.session.isRunning {
                self.session.stopRunning()
            }
        }
    }

    func setFrozen(_ frozen: Bool) {
        stateLock.lock()
        isPausedForFreeze = frozen
        stateLock.unlock()
    }

    func captureCurrentFrameImage() -> UIImage? {
        stateLock.lock()
        let cg = latestFrameCGImage
        stateLock.unlock()
        guard let cg = cg else { return nil }
        return UIImage(cgImage: cg, scale: 1.0, orientation: .up)
    }

    func toggleTorch() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let next = !self.currentTorchActive()
            self.setTorchInternal(next)
            self.onCameraStatusUpdate?(true, true, self.currentTorchActive())
        }
    }

    private func currentTorchActive() -> Bool {
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              dev.hasTorch else { return false }
        return dev.torchMode == .on
    }

    private func setTorchInternal(_ enabled: Bool) {
        guard let dev = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              dev.hasTorch, dev.isTorchAvailable else { return }
        do {
            try dev.lockForConfiguration()
            if enabled {
                try dev.setTorchModeOn(level: 0.75)
            } else {
                dev.torchMode = .off
            }
            dev.unlockForConfiguration()
        } catch {
            // Non-fatal if torch busy
        }
    }

    private func configureSessionLocked() {
        session.beginConfiguration()
        session.sessionPreset = .hd1920x1080

        guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input) else {
            session.commitConfiguration()
            onCameraStatusUpdate?(true, false, false)
            return
        }
        session.addInput(input)

        if camera.isFocusModeSupported(.continuousAutoFocus) {
            try? camera.lockForConfiguration()
            camera.focusMode = .continuousAutoFocus
            camera.unlockForConfiguration()
        }

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
        ]
        output.setSampleBufferDelegate(self, queue: ocrQueue)

        if session.canAddOutput(output) {
            session.addOutput(output)
            if let conn = output.connection(with: .video), conn.isVideoRotationAngleSupported(90) {
                conn.videoRotationAngle = 90
            }
        }

        session.commitConfiguration()
        isConfigured = true
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let now = CACurrentMediaTime()
        stateLock.lock()
        let frozen = isPausedForFreeze
        let shouldSnapshot = !frozen && (now - lastSnapshotTs >= 0.42)
        let shouldRunOCR = !frozen && !isRunningLiveOCR && (now - lastLiveOCRTs >= 0.98)
        if shouldSnapshot { lastSnapshotTs = now }
        if shouldRunOCR {
            isRunningLiveOCR = true
            lastLiveOCRTs = now
        }
        stateLock.unlock()

        let rawW = CVPixelBufferGetWidth(pixelBuffer)
        let rawH = CVPixelBufferGetHeight(pixelBuffer)
        let needsRightOrientation = rawW > rawH
        let orientedSize = needsRightOrientation
            ? CGSize(width: CGFloat(rawH), height: CGFloat(rawW))
            : CGSize(width: CGFloat(rawW), height: CGFloat(rawH))

        if shouldSnapshot {
            var ciImg = CIImage(cvPixelBuffer: pixelBuffer)
            if needsRightOrientation {
                ciImg = ciImg.oriented(.right)
            }
            if let cg = ciContext.createCGImage(ciImg, from: ciImg.extent) {
                stateLock.lock()
                latestFrameCGImage = cg
                stateLock.unlock()
            }
        }

        guard shouldRunOCR else { return }
        defer {
            stateLock.lock()
            isRunningLiveOCR = false
            stateLock.unlock()
        }

        let orientation: CGImagePropertyOrientation = needsRightOrientation ? .right : .up
        let lines = Self.performVisionOCR(onPixelBuffer: pixelBuffer, orientation: orientation)
        onLiveOCRResult?(lines, orientedSize)
    }

    static func recognizeStaticImage(_ rawImage: UIImage, completion: @escaping @Sendable (UIImage, [KaonaLensRawOCRLine]) -> Void) {
        let normalized = normalizeImageForVision(rawImage, maxDimension: 2048)
        guard let cgImage = normalized.cgImage else {
            completion(normalized, [])
            return
        }
        let imgSize = CGSize(width: CGFloat(cgImage.width), height: CGFloat(cgImage.height))
        DispatchQueue.global(qos: .userInitiated).async {
            let lines = performVisionOCR(onCGImage: cgImage, orientation: .up)
            let rebuilt = UIImage(cgImage: cgImage, scale: 1.0, orientation: .up)
            let _ = imgSize
            completion(rebuilt, lines)
        }
    }

    private static func normalizeImageForVision(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let origW = max(1.0, image.size.width)
        let origH = max(1.0, image.size.height)
        let longest = max(origW, origH)
        let scaleFactor = longest > maxDimension ? (maxDimension / longest) : 1.0
        let targetSize = CGSize(width: round(origW * scaleFactor), height: round(origH * scaleFactor))

        if image.imageOrientation == .up && scaleFactor == 1.0 && image.cgImage != nil {
            return image
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    private static func performVisionOCR(
        onPixelBuffer pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation
    ) -> [KaonaLensRawOCRLine] {
        let req = makeTextRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: orientation, options: [:])
        try? handler.perform([req])
        return extractLines(from: req.results ?? [])
    }

    private static func performVisionOCR(
        onCGImage cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) -> [KaonaLensRawOCRLine] {
        let req = makeTextRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try? handler.perform([req])
        return extractLines(from: req.results ?? [])
    }

    private static func makeTextRequest() -> VNRecognizeTextRequest {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        return request
    }

    private static func extractLines(from observations: [VNRecognizedTextObservation]) -> [KaonaLensRawOCRLine] {
        var out: [KaonaLensRawOCRLine] = []
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2 || trimmed.unicodeScalars.contains(where: { $0.value >= 0x3040 }) else { continue }
            guard top.confidence >= 0.30 else { continue }
            out.append(
                KaonaLensRawOCRLine(
                    text: trimmed,
                    visionBoundingBox: obs.boundingBox,
                    confidence: top.confidence
                )
            )
            if out.count >= 20 { break }
        }
        return out
    }
}

// MARK: - KaonaTranslateManager (Public Singleton Coordinator)

@MainActor
public final class KaonaTranslateManager: ObservableObject {
    public static let shared = KaonaTranslateManager()

    // Required Public Entry Points
    @Published public var subMode: Int = 0 {
        didSet {
            if subMode != oldValue {
                handleSubModeChanged()
            }
        }
    }

    @Published public var myLang: KaonaUILanguage {
        didSet {
            KaonaSharedConfig.sharedDefaults.set(myLang.rawValue, forKey: "kaona_translate_my_lang")
            if !lensTargetOverriddenManually {
                lensTargetLang = myLang
            }
            guard !isSwappingLanguages else { return }
            if myLang == partnerLang {
                isSwappingLanguages = true
                partnerLang = (oldValue != myLang) ? oldValue : ((myLang == .en) ? .fr : .en)
                isSwappingLanguages = false
            }
            if myLang != oldValue {
                handleLanguageSelectionChanged(changedMyLang: true)
            }
        }
    }

    @Published public var partnerLang: KaonaUILanguage {
        didSet {
            KaonaSharedConfig.sharedDefaults.set(partnerLang.rawValue, forKey: "kaona_translate_partner_lang")
            guard !isSwappingLanguages else { return }
            if partnerLang == myLang {
                isSwappingLanguages = true
                myLang = (oldValue != partnerLang) ? oldValue : ((partnerLang == .en) ? .fr : .en)
                isSwappingLanguages = false
            }
            if partnerLang != oldValue {
                handleLanguageSelectionChanged(changedMyLang: false)
            }
        }
    }

    @Published public var myText: String = ""
    @Published public var partnerText: String = ""
    @Published public var manualFullscreen: Bool = false

    // Face-to-Face & Audio State
    @Published public var autoSpeakEnabled: Bool {
        didSet {
            KaonaSharedConfig.sharedDefaults.set(autoSpeakEnabled, forKey: "kaona_translate_autospeak")
        }
    }
    @Published public var activeVoiceSide: KaonaTranslateVoiceSide? = nil
    @Published public var isTranslating: Bool = false
    @Published public var liveAudioLevel: Double = 0.08
    @Published public var speakingTag: String? = nil
    @Published public var conversationTurns: [KaonaTranslateTurn] = []
    @Published public var statusBanner: String = ""

    // CoreMotion Orientation & Fullscreen State
    @Published public var motionFullscreenState: KaonaFullscreenMotionState = .none
    @Published public var manualOrientation: KaonaManualFullscreenOrientation = .upright
    @Published public var suppressAutoFullscreenUntilUpright: Bool = false

    // Camera Lens AR State
    @Published public var lensTargetLang: KaonaUILanguage {
        didSet {
            refreshLensTranslationsForNewTarget()
        }
    }
    @Published public var detectedLensSourceLang: KaonaUILanguage? = nil
    @Published public var lensBoxes: [KaonaLensOverlayBox] = []
    @Published public var lensFrameSize: CGSize = CGSize(width: 1080, height: 1920)
    @Published public var isLensFrozen: Bool = false
    @Published public var lensFrozenImage: UIImage? = nil
    @Published public var lensImportedImage: UIImage? = nil
    @Published public var lensFullDetectedText: String = ""
    @Published public var lensFullTranslatedText: String = ""
    @Published public var lensReplyOriginal: String = ""
    @Published public var lensReplyTranslated: String = ""
    @Published public var isCameraAuthorized: Bool = false
    @Published public var isCameraHardwareAvailable: Bool = true
    @Published public var isTorchActive: Bool = false

    let cameraController = KaonaLensCameraController()

    private let motionManager = CMMotionManager()
    private var isTabVisible: Bool = false
    private var lensTargetOverriddenManually: Bool = false
    private var emptyLiveOCRFramesCount: Int = 0
    private var latestRawLensLines: [KaonaLensRawOCRLine] = []
    private var lensTranslationGeneration: Int = 0
    private var isSwappingLanguages: Bool = false
    private var lastSpokenSide: KaonaTranslateVoiceSide = .me
    private var retranslateGeneration: UInt64 = 0
    private var translateAccumulatedPrefix: String = ""
    private var translatePeakSegment: String = ""
    private var translateTaskGeneration: UInt64 = 0

    // In-memory 0 ms Translation Cache (`"<src>|<dst>|<normalizedText>"` -> translated)
    private var translationCache: [String: String] = [:]

    // Dedicated Voice Capture & TTS Engine
    private let tapBridge = TranslateAudioTapBridge()
    private var audioEngine: AVAudioEngine?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var speechTask: SFSpeechRecognitionTask?
    private var recordedSamples16k: [Int16] = []
    private var livePartialBuffer: String = ""
    private var streamFlushContinuation: CheckedContinuation<String, Never>?
    private let speechSynthesizer = AVSpeechSynthesizer()
    private let speechSynthDelegate = TranslateSpeechSynthDelegate()

    private init() {
        let baseUI = (KaonaL10n.current == .fr) ? KaonaUILanguage.fr : KaonaL10n.current
        let savedMy = KaonaSharedConfig.sharedDefaults.string(forKey: "kaona_translate_my_lang")
            .flatMap(KaonaUILanguage.init(rawValue:)) ?? baseUI
        let defaultPartner: KaonaUILanguage = (savedMy != .en) ? .en : .fr
        let savedPartner = KaonaSharedConfig.sharedDefaults.string(forKey: "kaona_translate_partner_lang")
            .flatMap(KaonaUILanguage.init(rawValue:)) ?? defaultPartner
        let resolvedPartner = (savedPartner == savedMy) ? defaultPartner : savedPartner
        let resolvedAutoSpeak: Bool = (KaonaSharedConfig.sharedDefaults.object(forKey: "kaona_translate_autospeak") == nil)
            ? true
            : KaonaSharedConfig.sharedDefaults.bool(forKey: "kaona_translate_autospeak")

        self._myLang = Published(wrappedValue: savedMy)
        self._partnerLang = Published(wrappedValue: resolvedPartner)
        self._autoSpeakEnabled = Published(wrappedValue: resolvedAutoSpeak)
        self._lensTargetLang = Published(wrappedValue: savedMy)

        if let turnsData = KaonaSharedConfig.sharedDefaults.data(forKey: "kaona_translate_turns_v1"),
           let decoded = try? JSONDecoder().decode([KaonaTranslateTurn].self, from: turnsData) {
            self._conversationTurns = Published(wrappedValue: decoded)
        }

        speechSynthesizer.delegate = speechSynthDelegate
        wireCameraCallbacks()
    }

    // MARK: - Public Quick Translation Presentation Hook

    public func presentQuickTranslation(
        original: String,
        translated: String,
        sourceLang: KaonaUILanguage,
        targetLang: KaonaUILanguage,
        speakAloud: Bool = true
    ) {
        stopActiveVoiceCaptureAndRestoreDaemon()
        stopSpeaking()

        subMode = 0
        myLang = sourceLang
        partnerLang = targetLang
        let cleanOrig = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTrans = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        myText = cleanOrig
        partnerText = cleanTrans
        suppressAutoFullscreenUntilUpright = false

        if !cleanOrig.isEmpty && cleanTrans.isEmpty {
            Task { @MainActor in
                self.isTranslating = true
                let out = await self.translateText(cleanOrig, from: sourceLang, to: targetLang)
                self.isTranslating = false
                self.partnerText = out
                self.recordTurn(speakerIsPartner: false, sourceLang: sourceLang, targetLang: targetLang, source: cleanOrig, translated: out)
                if speakAloud && !out.isEmpty {
                    self.speak(out, language: targetLang, tag: "partner")
                }
            }
        } else {
            if !cleanOrig.isEmpty && !cleanTrans.isEmpty {
                recordTurn(speakerIsPartner: false, sourceLang: sourceLang, targetLang: targetLang, source: cleanOrig, translated: cleanTrans)
            }
            if speakAloud && !cleanTrans.isEmpty {
                speak(cleanTrans, language: targetLang, tag: "partner")
            }
        }
    }

    // MARK: - View Visibility, Motion Lifecycle & Sub-Mode Management

    func onTabAppear() {
        isTabVisible = true
        syncHardwarePipelinesForVisibility()
    }

    func onTabDisappear() {
        isTabVisible = false
        stopMotionMonitoring()
        cameraController.stopSession()
        isTorchActive = false
        stopActiveVoiceCaptureAndRestoreDaemon()
        stopSpeaking()
    }

    private func handleSubModeChanged() {
        stopActiveVoiceCaptureAndRestoreDaemon()
        stopSpeaking()
        if subMode != 0 {
            manualFullscreen = false
            motionFullscreenState = .none
        }
        syncHardwarePipelinesForVisibility()
    }

    private func syncHardwarePipelinesForVisibility() {
        guard isTabVisible else { return }
        if subMode == 0 {
            cameraController.stopSession()
            isTorchActive = false
            startMotionMonitoringIfNeeded()
        } else {
            stopMotionMonitoring()
            if lensImportedImage == nil && !isLensFrozen {
                cameraController.checkPermissionsAndStart()
            }
        }
    }

    // MARK: - CoreMotion Dual-Orientation & Portrait-Lock-Bypassing Fullscreen

    var isAnyFullscreenActive: Bool {
        if manualFullscreen { return true }
        if subMode == 0 && !partnerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !suppressAutoFullscreenUntilUpright {
            return motionFullscreenState != .none
        }
        return false
    }

    private func startMotionMonitoringIfNeeded() {
        guard motionManager.isDeviceMotionAvailable, !motionManager.isDeviceMotionActive else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 15.0
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
            guard let gx = motion?.gravity.x, let gy = motion?.gravity.y else { return }
            Task { @MainActor [weak self] in
                self?.processDeviceGravity(gx: gx, gy: gy)
            }
        }
    }

    private func stopMotionMonitoring() {
        if motionManager.isDeviceMotionActive {
            motionManager.stopDeviceMotionUpdates()
        }
    }

    private func processDeviceGravity(gx: Double, gy: Double) {
        guard isTabVisible, subMode == 0 else { return }

        // Auto-reset `suppressAutoFullscreenUntilUpright` once phone returns upright
        if suppressAutoFullscreenUntilUpright {
            if gy < 0.08 && abs(gx) < 0.38 {
                suppressAutoFullscreenUntilUpright = false
            } else {
                if motionFullscreenState != .none {
                    motionFullscreenState = .none
                }
                return
            }
        }

        let hasContent = !partnerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || manualFullscreen
        guard hasContent else {
            if motionFullscreenState != .none {
                motionFullscreenState = .none
            }
            return
        }

        switch motionFullscreenState {
        case .none:
            if gx > 0.65 {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                    motionFullscreenState = .landscapeCCW90
                }
            } else if gx < -0.65 {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                    motionFullscreenState = .landscapeCW90
                }
            } else if gy > 0.32 {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                    motionFullscreenState = .upsideDown180
                }
            }

        case .upsideDown180:
            if gx > 0.65 {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                    motionFullscreenState = .landscapeCCW90
                }
            } else if gx < -0.65 {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.84)) {
                    motionFullscreenState = .landscapeCW90
                }
            } else if gy < 0.10 {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    motionFullscreenState = .none
                }
            }

        case .landscapeCCW90, .landscapeCW90:
            if abs(gx) < 0.42 {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    motionFullscreenState = (gy > 0.32) ? .upsideDown180 : .none
                }
            } else if gx > 0.65 && motionFullscreenState != .landscapeCCW90 {
                motionFullscreenState = .landscapeCCW90
            } else if gx < -0.65 && motionFullscreenState != .landscapeCW90 {
                motionFullscreenState = .landscapeCW90
            }
        }
    }

    func enterManualFullscreen(orientation: KaonaManualFullscreenOrientation = .upright) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        suppressAutoFullscreenUntilUpright = false
        manualOrientation = orientation
        withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
            manualFullscreen = true
        }
    }

    func exitFullscreenToNormalView() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.26, dampingFraction: 0.88)) {
            manualFullscreen = false
            motionFullscreenState = .none
            suppressAutoFullscreenUntilUpright = true
        }
    }

    // MARK: - Language Swap, Clear & Turn History

    func swapLanguages() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        stopActiveVoiceCaptureAndRestoreDaemon()
        stopSpeaking()
        isSwappingLanguages = true
        let oldMy = myLang
        myLang = partnerLang
        partnerLang = oldMy
        isSwappingLanguages = false

        let oldMyText = myText
        myText = partnerText
        partnerText = oldMyText
        lastSpokenSide = (lastSpokenSide == .partner) ? .me : .partner
    }

    private func handleLanguageSelectionChanged(changedMyLang: Bool) {
        stopSpeaking()
        if let activeSide = activeVoiceSide {
            launchAudioEngineForSide(activeSide)
            return
        }

        let cleanMy = myText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanPartner = partnerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMy.isEmpty || !cleanPartner.isEmpty else { return }

        // Determine the original utterance to re-translate so changing `partnerLang` or `myLang`
        // immediately updates the translated card on screen!
        var translateFromMe = (lastSpokenSide != .partner)
        if cleanMy.isEmpty && !cleanPartner.isEmpty {
            if let det = Self.detectDominantKaonaLanguage(for: cleanPartner), det == myLang && myLang != partnerLang {
                myText = cleanPartner
                translateFromMe = true
                lastSpokenSide = .me
            } else {
                translateFromMe = false
            }
        } else if !cleanMy.isEmpty && cleanPartner.isEmpty {
            translateFromMe = true
        } else if !changedMyLang && !cleanMy.isEmpty {
            // User explicitly changed the partner target language: always re-translate `myText` into the new `partnerLang`
            // unless the last turn genuinely came from the partner in another language.
            if lastSpokenSide == .partner,
               let detP = Self.detectDominantKaonaLanguage(for: cleanPartner),
               detP == myLang && myLang != partnerLang {
                myText = cleanPartner
                translateFromMe = true
                lastSpokenSide = .me
            }
        }

        let sourceUtterance = (translateFromMe ? myText : partnerText).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceUtterance.isEmpty else { return }
        let detectedSrc = Self.detectDominantKaonaLanguage(for: sourceUtterance)
        let targetLang = translateFromMe ? partnerLang : myLang
        let sourceLang = detectedSrc ?? (translateFromMe ? myLang : partnerLang)

        retranslateGeneration &+= 1
        let gen = retranslateGeneration

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.isTranslating = true
            let updated = await self.translateText(
                sourceUtterance,
                from: (sourceLang == targetLang) ? nil : sourceLang,
                to: targetLang
            )
            guard self.retranslateGeneration == gen else { return }
            self.isTranslating = false
            guard !updated.isEmpty else { return }
            if translateFromMe {
                self.partnerText = updated
                if self.autoSpeakEnabled {
                    self.speak(updated, language: targetLang, tag: "partner")
                }
            } else {
                self.myText = updated
                if self.autoSpeakEnabled {
                    self.speak(updated, language: targetLang, tag: "me")
                }
            }
        }
    }

    func clearConversationScreen() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        stopActiveVoiceCaptureAndRestoreDaemon()
        stopSpeaking()
        myText = ""
        partnerText = ""
        manualFullscreen = false
        motionFullscreenState = .none
    }

    func clearSavedTurnHistory() {
        conversationTurns.removeAll()
        KaonaSharedConfig.sharedDefaults.removeObject(forKey: "kaona_translate_turns_v1")
    }

    private func recordTurn(
        speakerIsPartner: Bool,
        sourceLang: KaonaUILanguage,
        targetLang: KaonaUILanguage,
        source: String,
        translated: String
    ) {
        let turn = KaonaTranslateTurn(
            speakerIsPartner: speakerIsPartner,
            sourceLang: sourceLang,
            targetLang: targetLang,
            sourceText: source,
            translatedText: translated
        )
        conversationTurns.insert(turn, at: 0)
        if conversationTurns.count > 60 {
            conversationTurns = Array(conversationTurns.prefix(60))
        }
        if let encoded = try? JSONEncoder().encode(conversationTurns) {
            KaonaSharedConfig.sharedDefaults.set(encoded, forKey: "kaona_translate_turns_v1")
        }
    }

    // MARK: - Voice Capture Engine (Daemon-Coordinated + Whisper v3 Turbo Refinement)

    func toggleVoiceCapture(for side: KaonaTranslateVoiceSide) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if let current = activeVoiceSide {
            if current == side {
                finishVoiceCaptureAndTranslate()
            } else {
                stopActiveVoiceCaptureAndRestoreDaemon()
                startVoiceCapture(for: side)
            }
        } else {
            startVoiceCapture(for: side)
        }
    }

    func translateTypedInput(_ text: String, fromPartner: Bool = false) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        lastSpokenSide = fromPartner ? .partner : .me
        let src = fromPartner ? partnerLang : myLang
        let dst = fromPartner ? myLang : partnerLang
        if fromPartner {
            partnerText = clean
        } else {
            myText = clean
        }
        suppressAutoFullscreenUntilUpright = false

        Task { @MainActor in
            self.isTranslating = true
            let out = await self.translateText(clean, from: src, to: dst)
            self.isTranslating = false
            if fromPartner {
                self.myText = out
            } else {
                self.partnerText = out
            }
            self.recordTurn(speakerIsPartner: fromPartner, sourceLang: src, targetLang: dst, source: clean, translated: out)
            if self.autoSpeakEnabled && !out.isEmpty {
                self.speak(out, language: dst, tag: fromPartner ? "me" : "partner")
            }
        }
    }

    private func startVoiceCapture(for side: KaonaTranslateVoiceSide) {
        stopSpeaking()
        FlowAudioDaemon.shared.stopSpeaking()
        FlowAudioDaemon.shared.cutMicrophoneStandby()

        AVAudioApplication.requestRecordPermission { [weak self] micGranted in
            SFSpeechRecognizer.requestAuthorization { _ in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    guard micGranted else {
                        self.statusBanner = KaonaL10n.tr("err.mic_perm", FlowAudioDaemon.shared.uiLanguage)
                        _ = FlowAudioDaemon.shared.ensureAudioEngineWarm()
                        return
                    }
                    self.launchAudioEngineForSide(side)
                }
            }
        }
    }

    private func launchAudioEngineForSide(_ side: KaonaTranslateVoiceSide) {
        tearDownLocalAudioEngineOnly()

        let captureLang: KaonaUILanguage = (side == .partner) ? partnerLang : myLang
        do {
            try KaonaSharedConfig.configureHiFiPlayAndRecordSession(mode: .default)
        } catch {
            statusBanner = KaonaL10n.tr("err.mic_perm", FlowAudioDaemon.shared.uiLanguage)
            _ = FlowAudioDaemon.shared.ensureAudioEngineWarm()
            return
        }

        recordedSamples16k.removeAll(keepingCapacity: true)
        livePartialBuffer = ""
        translateAccumulatedPrefix = ""
        translatePeakSegment = ""
        translateTaskGeneration &+= 1
        let taskGen = translateTaskGeneration
        statusBanner = ""
        activeVoiceSide = side

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: captureLang.primarySpeechLocale))
            ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        self.speechRequest = req

        // Offline / strict mode: the audio must never leave the phone.
        var blockedByOfflinePolicy = false
        if !KaonaOfflinePolicy.shared.allowsNetwork {
            if recognizer?.supportsOnDeviceRecognition == true {
                req.requiresOnDeviceRecognition = true
            } else {
                blockedByOfflinePolicy = true
                statusBanner = KaonaOfflineL10n.tr("banner.no_dictation", FlowAudioDaemon.shared.uiLanguage)
            }
        }

        if !blockedByOfflinePolicy, let recognizer = recognizer, recognizer.isAvailable {
            self.speechTask = recognizer.recognitionTask(with: req) { [weak self] result, error in
                let partial = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let isFinal = result?.isFinal ?? false
                let hasErr = (error != nil)
                Task { @MainActor [weak self] in
                    guard let self = self, self.translateTaskGeneration == taskGen else { return }
                    var effectiveSeg = partial
                    if !partial.isEmpty {
                        if self.translatePeakSegment.count >= 12 && partial.count * 2 < self.translatePeakSegment.count {
                            let prevLower = self.translatePeakSegment.lowercased()
                            let curLower = partial.lowercased()
                            if !prevLower.hasPrefix(String(curLower.prefix(min(4, curLower.count)))) {
                                self.translateAccumulatedPrefix = self.translateAccumulatedPrefix.isEmpty
                                    ? self.translatePeakSegment
                                    : "\(self.translateAccumulatedPrefix) \(self.translatePeakSegment)"
                                self.translatePeakSegment = partial
                                effectiveSeg = partial
                            } else {
                                effectiveSeg = self.translatePeakSegment
                            }
                        } else {
                            self.translatePeakSegment = partial
                            effectiveSeg = partial
                        }
                    } else {
                        effectiveSeg = self.translatePeakSegment
                    }

                    let combined: String
                    if self.translateAccumulatedPrefix.isEmpty {
                        combined = effectiveSeg
                    } else if effectiveSeg.isEmpty {
                        combined = self.translateAccumulatedPrefix
                    } else {
                        combined = "\(self.translateAccumulatedPrefix) \(effectiveSeg)"
                    }

                    if !combined.isEmpty {
                        self.livePartialBuffer = combined
                        switch side {
                        case .me:
                            self.myText = combined
                        case .partner:
                            self.partnerText = combined
                        case .lensReply:
                            self.lensReplyOriginal = combined
                        }
                    }
                    if (isFinal || hasErr), let cont = self.streamFlushContinuation {
                        self.streamFlushContinuation = nil
                        cont.resume(returning: !combined.isEmpty ? combined : self.livePartialBuffer)
                    }
                }
            }
        }

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let bridge = self.tapBridge
        bridge.setCapturing(true, request: req)

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            let snap = bridge.snapshot()
            guard snap.isCapturing, let channelPtrs = buffer.floatChannelData else { return }
            let channelData = channelPtrs[0]
            let frameLength = Int(buffer.frameLength)
            guard frameLength > 0 else { return }

            snap.request?.append(buffer)

            var sumSq: Float = 0.0
            for i in 0..<frameLength {
                let s = channelData[i]
                sumSq += s * s
            }
            let rms = sqrt(sumSq / Float(frameLength))
            let hwRate = buffer.format.sampleRate > 0 ? buffer.format.sampleRate : 48000.0
            let step = max(1.0, hwRate / 16000.0)

            var chunk16k: [Int16] = []
            chunk16k.reserveCapacity(Int(Double(frameLength) / step) + 2)
            var idx = 0.0
            while Int(idx) < frameLength {
                let clamped = max(-1.0, min(1.0, channelData[Int(idx)]))
                chunk16k.append(Int16(clamped * 32767.0))
                idx += step
            }

            let emitMeter = bridge.shouldUpdateMeter(now: CACurrentMediaTime())
            let normLevel = min(1.0, max(0.08, Double(rms) * 8.5))

            Task { @MainActor [weak self] in
                guard let self = self, self.activeVoiceSide != nil else { return }
                self.recordedSamples16k.append(contentsOf: chunk16k)
                if emitMeter {
                    self.liveAudioLevel = normLevel
                }
            }
        }

        do {
            engine.prepare()
            try engine.start()
            self.audioEngine = engine
        } catch {
            inputNode.removeTap(onBus: 0)
            tearDownLocalAudioEngineOnly()
            activeVoiceSide = nil
            _ = FlowAudioDaemon.shared.ensureAudioEngineWarm()
        }
    }

    private func finishVoiceCaptureAndTranslate() {
        guard let side = activeVoiceSide else { return }
        let capturedSamples = recordedSamples16k
        let initialHint = livePartialBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

        tapBridge.setCapturing(false, request: nil)
        activeVoiceSide = nil
        liveAudioLevel = 0.08

        Task { @MainActor in
            let flushedHint = await self.flushLiveSpeechTaskFast(initialHint: initialHint)
            self.tearDownLocalAudioEngineOnly()
            // Restore warm standby engine for Kaona Flow Keyboard immediately!
            _ = FlowAudioDaemon.shared.ensureAudioEngineWarm()

            if capturedSamples.count < 3200 && flushedHint.isEmpty {
                return
            }

            self.isTranslating = true
            let trimmed = KaonaSharedConfig.trimLeadingAndTrailingSilence(capturedSamples, sampleRate: 16000)
            let wavData = Self.encodeMono16kWav(samples: trimmed)

            var finalTranscript = flushedHint
            let groqKey = KaonaOfflinePolicy.shared.allowsNetwork
                ? KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            if !groqKey.isEmpty && wavData.count > 2048 {
                // Allow Whisper v3 Turbo to auto-detect spoken language in Face-to-Face mode so even if the user taps
                // the upside-down mic and speaks their own language, Whisper transcribes it accurately!
                let whisperLangHint: KaonaUILanguage? = (side == .lensReply) ? self.myLang : nil
                if let whisperOut = await Self.callGroqWhisperTurbo(apiKey: groqKey, wavData: wavData, lang: whisperLangHint) {
                    let cleaned = KaonaSharedConfig.stripSubtitleHallucinations(whisperOut)
                    if !cleaned.isEmpty {
                        finalTranscript = cleaned
                    }
                }
            }

            finalTranscript = finalTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !finalTranscript.isEmpty else {
                self.isTranslating = false
                return
            }

            // Smart Face-to-Face Auto-Routing: if the user tapped the upside-down partner mic (`.partner`)
            // while speaking `myLang` (or vice-versa), route the utterance to the matching side so the
            // upside-down 180° card ALWAYS displays the translated `partnerLang` text!
            var effectiveSide = side
            if side != .lensReply && self.myLang != self.partnerLang && finalTranscript.count >= 6,
               let detectedLang = Self.detectDominantKaonaLanguage(for: finalTranscript) {
                if side == .partner && detectedLang == self.myLang {
                    effectiveSide = .me
                } else if side == .me && detectedLang == self.partnerLang {
                    effectiveSide = .partner
                }
            }

            let effectiveSrc: KaonaUILanguage
            let effectiveDst: KaonaUILanguage
            switch effectiveSide {
            case .me:
                effectiveSrc = self.myLang
                effectiveDst = self.partnerLang
                self.lastSpokenSide = .me
                self.myText = finalTranscript
                self.suppressAutoFullscreenUntilUpright = false
            case .partner:
                effectiveSrc = self.partnerLang
                effectiveDst = self.myLang
                self.lastSpokenSide = .partner
                self.partnerText = finalTranscript
            case .lensReply:
                effectiveSrc = self.myLang
                effectiveDst = self.detectedLensSourceLang ?? self.partnerLang
                self.lensReplyOriginal = finalTranscript
            }

            let translated = await self.translateText(finalTranscript, from: effectiveSrc, to: effectiveDst)
            self.isTranslating = false

            switch effectiveSide {
            case .me:
                self.partnerText = translated
                self.recordTurn(speakerIsPartner: false, sourceLang: effectiveSrc, targetLang: effectiveDst, source: finalTranscript, translated: translated)
                if self.autoSpeakEnabled && !translated.isEmpty {
                    self.speak(translated, language: effectiveDst, tag: "partner")
                }
            case .partner:
                self.myText = translated
                self.recordTurn(speakerIsPartner: true, sourceLang: effectiveSrc, targetLang: effectiveDst, source: finalTranscript, translated: translated)
                if self.autoSpeakEnabled && !translated.isEmpty {
                    self.speak(translated, language: effectiveDst, tag: "me")
                }
            case .lensReply:
                self.lensReplyTranslated = translated
                UIPasteboard.general.string = translated
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                if self.autoSpeakEnabled && !translated.isEmpty {
                    self.speak(translated, language: effectiveDst, tag: "lensReply")
                }
            }
        }
    }

    private func flushLiveSpeechTaskFast(initialHint: String) async -> String {
        guard speechRequest != nil, speechTask != nil else { return initialHint }
        speechRequest?.endAudio()
        let flushed = await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            self.streamFlushContinuation = continuation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
                guard let self = self, let cont = self.streamFlushContinuation else { return }
                self.streamFlushContinuation = nil
                cont.resume(returning: self.livePartialBuffer)
            }
        }
        let trimmed = flushed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count >= initialHint.count ? trimmed : initialHint
    }

    private func tearDownLocalAudioEngineOnly() {
        tapBridge.setCapturing(false, request: nil)
        if let pending = streamFlushContinuation {
            streamFlushContinuation = nil
            pending.resume(returning: livePartialBuffer)
        }
        speechRequest?.endAudio()
        speechRequest = nil
        speechTask?.cancel()
        speechTask = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        audioEngine = nil
        liveAudioLevel = 0.08
    }

    private func stopActiveVoiceCaptureAndRestoreDaemon() {
        let wasCapturing = (activeVoiceSide != nil) || (audioEngine != nil)
        activeVoiceSide = nil
        tearDownLocalAudioEngineOnly()
        if wasCapturing {
            _ = FlowAudioDaemon.shared.ensureAudioEngineWarm()
        }
    }

    // MARK: - Enhanced / Premium AVSpeechSynthesisVoice TTS Playback

    func speak(_ text: String, language: KaonaUILanguage, tag: String) {
        if speakingTag == tag && speechSynthesizer.isSpeaking {
            stopSpeaking()
            return
        }
        stopSpeaking()
        FlowAudioDaemon.shared.stopSpeaking()

        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }

        if !FlowAudioDaemon.shared.isStandbyMicWarm && audioEngine == nil {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers, .mixWithOthers])
            try? session.setActive(true)
        }

        let targetLocale = language.primarySpeechLocale.lowercased()
        let langPrefix = language.rawValue.lowercased()
        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix(langPrefix)
        }
        let bestVoice = voices.max { a, b in
            let scoreA = a.quality.rawValue * 10 + (a.language.lowercased() == targetLocale ? 2 : 0)
            let scoreB = b.quality.rawValue * 10 + (b.language.lowercased() == targetLocale ? 2 : 0)
            return scoreA < scoreB
        } ?? AVSpeechSynthesisVoice(language: language.primarySpeechLocale)

        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = bestVoice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.0
        utterance.pitchMultiplier = 1.0
        speakingTag = tag
        speechSynthesizer.speak(utterance)
    }

    func stopSpeaking() {
        if speechSynthesizer.isSpeaking || speechSynthesizer.isPaused {
            speechSynthesizer.stopSpeaking(at: .immediate)
        }
        speakingTag = nil
    }

    fileprivate func handleSpeechSynthesisEnded() {
        speakingTag = nil
    }

    // MARK: - Camera Lens AR Coordination & 0 ms Cache Pipeline

    func setLensTargetLanguageManually(_ lang: KaonaUILanguage) {
        lensTargetOverriddenManually = true
        lensTargetLang = lang
    }

    func toggleLensFreeze() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if lensImportedImage != nil {
            // Return from static photo/screenshot back to Live AR Camera
            lensImportedImage = nil
            lensFrozenImage = nil
            isLensFrozen = false
            cameraController.setFrozen(false)
            lensBoxes = []
            lensFullDetectedText = ""
            lensFullTranslatedText = ""
            cameraController.checkPermissionsAndStart()
            return
        }

        if isLensFrozen {
            isLensFrozen = false
            lensFrozenImage = nil
            cameraController.setFrozen(false)
        } else {
            isLensFrozen = true
            cameraController.setFrozen(true)
            if let snap = cameraController.captureCurrentFrameImage() {
                lensFrozenImage = snap
                processStaticImageForLens(snap, isImported: false)
            }
        }
    }

    func importPhotoForLens(_ image: UIImage) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        isLensFrozen = false
        lensFrozenImage = nil
        cameraController.setFrozen(true)
        processStaticImageForLens(image, isImported: true)
    }

    func pasteClipboardImageForLens() -> Bool {
        guard let img = UIPasteboard.general.image else {
            statusBanner = KaonaTranslateL10n.tr("lens.no_clipboard_img", FlowAudioDaemon.shared.uiLanguage)
            return false
        }
        statusBanner = ""
        importPhotoForLens(img)
        return true
    }

    private func wireCameraCallbacks() {
        cameraController.onCameraStatusUpdate = { [weak self] authorized, hardwareAvail, torch in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.isCameraAuthorized = authorized
                self.isCameraHardwareAvailable = hardwareAvail
                self.isTorchActive = torch
            }
        }

        cameraController.onLiveOCRResult = { [weak self] rawLines, frameSize in
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.subMode == 1,
                      !self.isLensFrozen,
                      self.lensImportedImage == nil else { return }
                self.ingestLensRawOCRLines(rawLines, frameSize: frameSize, isStaticCapture: false)
            }
        }
    }

    private func processStaticImageForLens(_ rawImage: UIImage, isImported: Bool) {
        isTranslating = true
        KaonaLensCameraController.recognizeStaticImage(rawImage) { [weak self] normalizedImage, lines in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                let size = CGSize(
                    width: max(1, normalizedImage.size.width),
                    height: max(1, normalizedImage.size.height)
                )
                if isImported {
                    self.lensImportedImage = normalizedImage
                } else {
                    self.lensFrozenImage = normalizedImage
                }
                self.ingestLensRawOCRLines(lines, frameSize: size, isStaticCapture: true)
            }
        }
    }

    private func ingestLensRawOCRLines(
        _ rawLines: [KaonaLensRawOCRLine],
        frameSize: CGSize,
        isStaticCapture: Bool
    ) {
        if frameSize.width > 0 && frameSize.height > 0 {
            lensFrameSize = frameSize
        }

        if rawLines.isEmpty {
            if isStaticCapture {
                latestRawLensLines = []
                lensBoxes = []
                lensFullDetectedText = ""
                lensFullTranslatedText = ""
                isTranslating = false
            } else {
                emptyLiveOCRFramesCount += 1
                if emptyLiveOCRFramesCount >= 2 {
                    latestRawLensLines = []
                    lensBoxes = []
                    lensFullDetectedText = ""
                    lensFullTranslatedText = ""
                }
            }
            return
        }

        emptyLiveOCRFramesCount = 0
        latestRawLensLines = rawLines

        let joinedSource = rawLines.map(\.text).joined(separator: "\n")
        lensFullDetectedText = joinedSource
        detectedLensSourceLang = Self.detectDominantKaonaLanguage(for: joinedSource)

        applyLensLinesAndTranslateUncached(rawLines)
    }

    private func refreshLensTranslationsForNewTarget() {
        guard !latestRawLensLines.isEmpty else { return }
        applyLensLinesAndTranslateUncached(latestRawLensLines)
    }

    private func applyLensLinesAndTranslateUncached(_ rawLines: [KaonaLensRawOCRLine]) {
        let target = lensTargetLang
        lensTranslationGeneration += 1
        let gen = lensTranslationGeneration

        var immediateBoxes: [KaonaLensOverlayBox] = []
        var missingIndices: [Int] = []
        var missingTexts: [String] = []

        for (idx, item) in rawLines.enumerated() {
            let bbox = item.visionBoundingBox
            // Convert Vision normalized coordinates (bottom-left origin) -> SwiftUI top-left normalized coordinates
            let topLeft = CGRect(
                x: bbox.origin.x,
                y: max(0.0, 1.0 - bbox.origin.y - bbox.height),
                width: bbox.width,
                height: bbox.height
            )
            let key = cacheKey(text: item.text, from: nil, to: target)
            if let cached = translationCache[key] {
                immediateBoxes.append(
                    KaonaLensOverlayBox(
                        id: "\(idx)-\(item.text.hashValue)",
                        originalText: item.text,
                        translatedText: cached,
                        topLeftNormalizedRect: topLeft
                    )
                )
            } else {
                immediateBoxes.append(
                    KaonaLensOverlayBox(
                        id: "\(idx)-\(item.text.hashValue)",
                        originalText: item.text,
                        translatedText: item.text,
                        topLeftNormalizedRect: topLeft
                    )
                )
                missingIndices.append(idx)
                missingTexts.append(item.text)
            }
        }

        // Instant 0 ms update for all cached boxes!
        lensBoxes = immediateBoxes
        lensFullTranslatedText = immediateBoxes.map(\.translatedText).joined(separator: "\n")

        guard !missingTexts.isEmpty else {
            isTranslating = false
            return
        }

        isTranslating = true
        Task { @MainActor in
            let batchResults = await self.translateBatchLines(missingTexts, to: target)
            guard self.lensTranslationGeneration == gen else { return }
            self.isTranslating = false

            var updated = self.lensBoxes
            for (offset, boxIndex) in missingIndices.enumerated() where offset < batchResults.count && boxIndex < updated.count {
                let trLine = batchResults[offset]
                let orig = missingTexts[offset]
                self.storeInCache(text: orig, from: nil, to: target, translated: trLine)
                updated[boxIndex].translatedText = trLine
            }
            self.lensBoxes = updated
            self.lensFullTranslatedText = updated.map(\.translatedText).joined(separator: "\n")
        }
    }

    // MARK: - Fast LLM Translation Pipeline (Groq Llama 3.3 70B -> Gemini 2.5 Flash -> Offline Phrasebook)

    private func cacheKey(text: String, from: KaonaUILanguage?, to: KaonaUILanguage) -> String {
        let norm = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(from?.rawValue ?? "auto")>\(to.rawValue)|\(norm)"
    }

    private func storeInCache(text: String, from: KaonaUILanguage?, to: KaonaUILanguage, translated: String) {
        if translationCache.count > 650 {
            translationCache.removeAll(keepingCapacity: true)
        }
        translationCache[cacheKey(text: text, from: from, to: to)] = translated
    }

    func translateText(_ text: String, from sourceLang: KaonaUILanguage?, to targetLang: KaonaUILanguage) async -> String {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "" }
        if sourceLang == targetLang { return clean }

        let key = cacheKey(text: clean, from: sourceLang, to: targetLang)
        if let cached = translationCache[key] {
            return cached
        }

        let targetName = KaonaTranslateL10n.languageDisplayName(targetLang)
        let sourceClause: String
        if let src = sourceLang {
            sourceClause = "from \(KaonaTranslateL10n.languageDisplayName(src)) (\(src.rawValue)) "
        } else {
            sourceClause = ""
        }

        let sysPrompt = """
        You are Kaona Flow's real-time pocket interpreter. Translate the user's message \(sourceClause)into natural, idiomatic \(targetName) (\(targetLang.rawValue)). Preserve tone, politeness, numbers, and names. Output ONLY the translated text with zero explanations or quotes.
        """

        let networkAllowed = KaonaOfflinePolicy.shared.allowsNetwork
        let groqKey = networkAllowed ? KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if !groqKey.isEmpty {
            if let groqOut = await Self.callGroqChat(apiKey: groqKey, systemPrompt: sysPrompt, userText: clean),
               groqOut.caseInsensitiveCompare(clean) != .orderedSame {
                statusBanner = ""
                storeInCache(text: clean, from: sourceLang, to: targetLang, translated: groqOut)
                return groqOut
            }
        }

        let geminiKey = networkAllowed ? KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if !geminiKey.isEmpty && geminiKey.hasPrefix("AIza") {
            if let gemOut = await Self.callGeminiFlash(apiKey: geminiKey, systemPrompt: sysPrompt, userText: clean),
               gemOut.caseInsensitiveCompare(clean) != .orderedSame {
                statusBanner = ""
                storeInCache(text: clean, from: sourceLang, to: targetLang, translated: gemOut)
                return gemOut
            }
        }

        // No key (or the cloud failed): Apple's on-device translation (iOS 18+), never a keyless third-party
        // service (Google's undocumented endpoint and MyMemory are gone). Apple needs to know
        // the source language: detect it when the caller didn't say.
        let appleSource = sourceLang ?? Self.detectDominantKaonaLanguage(for: clean)
        if let localOut = await KaonaOfflineTranslator.shared.translate(clean, from: appleSource, to: targetLang) {
            statusBanner = ""
            storeInCache(text: clean, from: sourceLang, to: targetLang, translated: localOut)
            return localOut
        }

        // Nothing translated it: point to the offline pack.
        statusBanner = KaonaOfflinePolicy.shared.allowsNetwork
            ? KaonaOfflineL10n.tr("banner.get_pack", FlowAudioDaemon.shared.uiLanguage)
            : KaonaOfflineL10n.tr("banner.no_pack", FlowAudioDaemon.shared.uiLanguage)
        let fallback = KaonaOfflinePhrasebook.translateFallback(clean, to: targetLang)
        // Never poison the cache with an untranslated echo if the device was temporarily offline!
        if fallback.caseInsensitiveCompare(clean) != .orderedSame {
            storeInCache(text: clean, from: sourceLang, to: targetLang, translated: fallback)
        }
        return fallback
    }

    private func translateBatchLines(_ lines: [String], to targetLang: KaonaUILanguage) async -> [String] {
        guard !lines.isEmpty else { return [] }
        let detectedSource = Self.detectDominantKaonaLanguage(for: lines.joined(separator: " "))
        if lines.count == 1 {
            let single = await translateText(lines[0], from: detectedSource, to: targetLang)
            return [single]
        }
        if !KaonaOfflinePolicy.shared.allowsNetwork {
            // Strict / offline: line by line, on-device only (no online request is ever sent).
            var offlineOut: [String] = []
            for line in lines {
                offlineOut.append(await translateText(line, from: detectedSource, to: targetLang))
            }
            return offlineOut
        }

        let targetName = KaonaTranslateL10n.languageDisplayName(targetLang)
        let numberedInput = lines.enumerated().map { "[[\($0.offset + 1)]] \($0.element)" }.joined(separator: "\n")
        let sysPrompt = """
        You are an AR camera OCR sign & menu translator. Translate each numbered line into concise, natural \(targetName) (\(targetLang.rawValue)).
        Keep the exact [[N]] prefix at the start of every line (1 line per item). If a line is purely a price/number, keep it unchanged with its [[N]] prefix. Output ONLY the [[N]] lines.
        """

        var rawBatch: String? = nil
        let groqKey = KaonaSharedConfig.groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !groqKey.isEmpty {
            rawBatch = await Self.callGroqChat(apiKey: groqKey, systemPrompt: sysPrompt, userText: numberedInput)
        }
        if rawBatch == nil {
            let geminiKey = KaonaSharedConfig.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !geminiKey.isEmpty && geminiKey.hasPrefix("AIza") {
                rawBatch = await Self.callGeminiFlash(apiKey: geminiKey, systemPrompt: sysPrompt, userText: numberedInput)
            }
        }

        if let rawBatch = rawBatch, !rawBatch.isEmpty {
            statusBanner = ""
            return Self.parseNumberedBatchResponse(rawBatch, originalLines: lines, targetLang: targetLang)
        }

        // No key (or the cloud failed): Apple's on-device translation line by line, never a keyless
        // third-party service. Lines it can't do fall back to the built-in phrasebook.
        var localLines: [String] = []
        var allTranslatedOnDevice = true
        for line in lines {
            let source = detectedSource ?? Self.detectDominantKaonaLanguage(for: line)
            if let localOut = await KaonaOfflineTranslator.shared.translate(line, from: source, to: targetLang) {
                localLines.append(localOut)
            } else {
                allTranslatedOnDevice = false
                localLines.append(KaonaOfflinePhrasebook.translateFallback(line, to: targetLang))
            }
        }
        statusBanner = allTranslatedOnDevice ? "" : KaonaOfflineL10n.tr("banner.get_pack", FlowAudioDaemon.shared.uiLanguage)
        return localLines
    }

    private static func parseNumberedBatchResponse(
        _ response: String,
        originalLines: [String],
        targetLang: KaonaUILanguage
    ) -> [String] {
        var mapped: [Int: String] = [:]
        let respLines = response
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for line in respLines {
            if line.hasPrefix("[["), let closeRange = line.range(of: "]]") {
                let numStr = String(line[line.index(line.startIndex, offsetBy: 2)..<closeRange.lowerBound])
                if let num = Int(numStr), num >= 1 && num <= originalLines.count {
                    let value = String(line[closeRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty {
                        mapped[num - 1] = value
                    }
                }
            }
        }

        if mapped.count == originalLines.count {
            return (0..<originalLines.count).map { mapped[$0] ?? originalLines[$0] }
        }
        if respLines.count == originalLines.count && mapped.isEmpty {
            return respLines
        }
        return originalLines.enumerated().map { idx, orig in
            mapped[idx] ?? KaonaOfflinePhrasebook.translateFallback(orig, to: targetLang)
        }
    }

    private static func detectDominantKaonaLanguage(for text: String) -> KaonaUILanguage? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let dom = recognizer.dominantLanguage else { return nil }
        switch dom {
        case .english: return .en
        case .french: return .fr
        case .spanish: return .es
        case .german: return .de
        case .italian: return .it
        case .portuguese: return .pt
        case .dutch: return .nl
        case .polish: return .pl
        case .turkish: return .tr
        case .russian: return .ru
        case .arabic: return .ar
        case .swedish: return .sv
        case .japanese: return .ja
        case .korean: return .ko
        case .simplifiedChinese, .traditionalChinese: return .zh
        default: return nil
        }
    }

    // MARK: - Network Helpers (Groq Llama 3.3 70B / 3.1 8B, Gemini 2.5 Flash, Groq Whisper v3 Turbo)

    private static func callGroqChat(apiKey: String, systemPrompt: String, userText: String) async -> String? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/chat/completions") else { return nil }
        for model in ["llama-3.3-70b-versatile", "llama-3.1-8b-instant"] {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 3.5
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")

            let payload: [String: Any] = [
                "model": model,
                "temperature": 0.12,
                "max_tokens": 800,
                "messages": [
                    ["role": "system", "content": systemPrompt],
                    ["role": "user", "content": userText]
                ]
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
            guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
                  let http = resp as? HTTPURLResponse else {
                continue
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return nil
            }
            guard http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let msg = choices.first?["message"] as? [String: Any],
                  let content = msg["content"] as? String else {
                continue
            }
            let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return nil
    }

    private static func callGeminiFlash(apiKey: String, systemPrompt: String, userText: String) async -> String? {
        for modelName in ["gemini-3.8-flash", "gemini-flash-latest", "gemini-flash-lite-latest", "gemini-2.5-flash"] {
            guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: apiKey, timeout: 3.5) else { continue }

            var genCfg: [String: Any] = [
                "temperature": 0.12,
                "maxOutputTokens": 800
            ]
            if modelName.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }

            let bodyDict: [String: Any] = [
                "system_instruction": ["parts": [["text": systemPrompt]]],
                "contents": [["role": "user", "parts": [["text": userText]]]],
                "generationConfig": genCfg
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: bodyDict)
            guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
                  let http = resp as? HTTPURLResponse else {
                continue
            }
            if http.statusCode == 401 || http.statusCode == 402 || http.statusCode == 403 {
                return nil
            }
            guard http.statusCode == 200,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]] else {
                continue
            }
            let cleaned = parts
                .filter { ($0["thought"] as? Bool) != true }
                .compactMap { $0["text"] as? String }
                .joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
        }
        return nil
    }

    private static func callGroqWhisperTurbo(apiKey: String, wavData: Data, lang: KaonaUILanguage?) async -> String? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else { return nil }
        let boundary = "KaonaTrBoundary-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 3.4
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func appendField(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(value)\r\n".data(using: .utf8)!)
        }

        appendField("model", "whisper-large-v3-turbo")
        appendField("response_format", "json")
        appendField("temperature", "0")
        if let lang = lang {
            appendField("language", lang.rawValue)
        }

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/wav\r\n\r\n".data(using: .utf8)!)
        body.append(wavData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        guard let (data, resp) = try? await KaonaNetworkGate.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            return nil
        }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }

    private static func encodeMono16kWav(samples: [Int16], sampleRate: UInt32 = 16000) -> Data {
        let dataSize = UInt32(samples.count * 2)
        let fileSize = 36 + dataSize
        var data = Data(capacity: Int(44 + dataSize))
        data.append("RIFF".data(using: .ascii)!)
        withUnsafeBytes(of: fileSize.littleEndian) { data.append(contentsOf: $0) }
        data.append("WAVEfmt ".data(using: .ascii)!)
        let fmtSize: UInt32 = 16
        let audioFormat: UInt16 = 1
        let numChannels: UInt16 = 1
        let byteRate: UInt32 = sampleRate * 2
        let blockAlign: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        withUnsafeBytes(of: fmtSize.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: audioFormat.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: numChannels.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: sampleRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: byteRate.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: blockAlign.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: bitsPerSample.littleEndian) { data.append(contentsOf: $0) }
        data.append("data".data(using: .ascii)!)
        withUnsafeBytes(of: dataSize.littleEndian) { data.append(contentsOf: $0) }
        samples.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                data.append(UnsafeBufferPointer(start: UnsafeRawPointer(base).assumingMemoryBound(to: UInt8.self), count: Int(dataSize)))
            }
        }
        return data
    }
}

// MARK: - Public SwiftUI Tab View (`KaonaTranslateTabView`)

public struct KaonaTranslateTabView: View {
    @ObservedObject private var manager = KaonaTranslateManager.shared
    @ObservedObject private var daemon = FlowAudioDaemon.shared

    @State private var selectedPhotoItem: PhotosPickerItem? = nil
    @State private var showHistoryDrawer: Bool = false
    @State private var showTypeSheet: Bool = false
    @State private var typedDraft: String = ""
    @State private var isLensCardExpanded: Bool = true
    @State private var showOriginalOCRInCard: Bool = false
    @State private var didCopyLensToast: Bool = false
    @State private var showOfflinePacks: Bool = false
    @ObservedObject private var offlinePolicy = KaonaOfflinePolicy.shared

    private var uiLang: KaonaUILanguage { daemon.uiLanguage }
    private let kaonaMint = Color(red: 0.56, green: 0.90, blue: 0.84)

    public init() {}

    public var body: some View {
        ZStack {
            ambientBackground

            VStack(spacing: 10) {
                if !manager.isAnyFullscreenActive {
                    topModeSwitcherHeader
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                }

                if manager.subMode == 0 {
                    faceToFaceBody
                } else {
                    cameraLensBody
                }
            }

            if manager.isAnyFullscreenActive {
                fullscreenTranslatedOverlay
                    .transition(.opacity)
                    .zIndex(50)
            }
        }
        .background(KaonaOfflineTranslationHost(role: .translate))
        .toolbar(manager.isAnyFullscreenActive ? .hidden : .visible, for: .tabBar)
        .statusBarHidden(manager.isAnyFullscreenActive)
        .onAppear {
            manager.onTabAppear()
        }
        .onDisappear {
            manager.onTabDisappear()
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem = newItem else { return }
            Task { @MainActor in
                if let data = try? await newItem.loadTransferable(type: Data.self),
                   let uiImage = UIImage(data: data) {
                    manager.importPhotoForLens(uiImage)
                }
                selectedPhotoItem = nil
            }
        }
        .sheet(isPresented: $showHistoryDrawer) {
            conversationHistorySheet
                .presentationDetents([.medium, .large])
                .preferredColorScheme(.dark)
        }
        .onChange(of: manager.myLang) { _, _ in manager.statusBanner = "" }
        .onChange(of: manager.partnerLang) { _, _ in manager.statusBanner = "" }
        .sheet(isPresented: $showOfflinePacks) {
            KaonaOfflinePacksView()
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showTypeSheet) {
            quickTypeTranslateSheet
                .presentationDetents([.height(260), .medium])
                .preferredColorScheme(.dark)
        }
    }

    // MARK: - Ambient Background & Sub-Mode Header

    private var ambientBackground: some View {
        LinearGradient(
            colors: [
                Color(red: 0.04, green: 0.05, blue: 0.07),
                Color(red: 0.06, green: 0.09, blue: 0.11),
                Color(red: 0.03, green: 0.04, blue: 0.06)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .ignoresSafeArea()
    }

    private var topModeSwitcherHeader: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    subModeButton(index: 0, label: KaonaTranslateL10n.tr("mode.face", uiLang))
                    subModeButton(index: 1, label: KaonaTranslateL10n.tr("mode.lens", uiLang))
                }
                .padding(4)
                .background(Capsule().fill(Color.white.opacity(0.08)))
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.8))

            }

            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showOfflinePacks = true
            }) {
                HStack(spacing: 6) {
                    Image(systemName: offlinePolicy.strictMode ? "airplane" : "arrow.down.circle")
                    Text(KaonaOfflineL10n.tr("title", uiLang) + (offlinePolicy.strictMode ? " · ON" : ""))
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(offlinePolicy.strictMode ? .black : Color(white: 0.9))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Capsule().fill(offlinePolicy.strictMode ? kaonaMint : Color.white.opacity(0.10)))
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))
            }
            .buttonStyle(.plain)

            if !manager.statusBanner.isEmpty {
                Text(manager.statusBanner)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.orange)
                    .lineLimit(1)
            }
        }
    }

    private func subModeButton(index: Int, label: String) -> some View {
        let isSelected = (manager.subMode == index)
        return Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                manager.subMode = index
            }
        }) {
            Text(label)
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(isSelected ? .black : Color(white: 0.84))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(isSelected ? kaonaMint : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Sub-Mode 0: Face-to-Face Dual-Orientation Split View

    private var faceToFaceBody: some View {
        VStack(spacing: 8) {
            faceLanguageBar
                .padding(.horizontal, 14)

            // Top Half: Partner's Side (Rotated 180° so person across reads right-side-up!)
            partnerHalfCard
                .rotationEffect(.degrees(180))
                .padding(.horizontal, 12)

            // Center Control Strip
            centerControlStrip
                .padding(.horizontal, 12)

            // Bottom Half: User's Side (Upright 0°)
            myHalfCard
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
        }
    }

    private var faceLanguageBar: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(KaonaUILanguage.allCases) { item in
                    Button(action: { manager.myLang = item }) {
                        HStack {
                            Text(item.nativeLabel)
                            if item == manager.myLang {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(manager.myLang.nativeLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(white: 0.65))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background(Capsule().fill(Color.white.opacity(0.09)))
            }

            Button(action: {
                manager.swapLanguages()
            }) {
                Text("⇄")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(kaonaMint)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)

            Menu {
                ForEach(KaonaUILanguage.allCases) { item in
                    Button(action: { manager.partnerLang = item }) {
                        HStack {
                            Text(item.nativeLabel)
                            if item == manager.partnerLang {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(manager.partnerLang.nativeLabel)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Color(white: 0.65))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background(Capsule().fill(Color.white.opacity(0.09)))
            }

            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                manager.autoSpeakEnabled.toggle()
            }) {
                Image(systemName: manager.autoSpeakEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(manager.autoSpeakEnabled ? .black : Color(white: 0.65))
                    .frame(width: 34, height: 34)
                    .background(
                        Circle().fill(
                            manager.autoSpeakEnabled ? kaonaMint : Color.white.opacity(0.09)
                        )
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(KaonaTranslateL10n.tr(manager.autoSpeakEnabled ? "face.auto_speak_on" : "face.auto_speak_off", uiLang))
        }
    }

    private var partnerHalfCard: some View {
        let isPartnerListening = (manager.activeVoiceSide == .partner)
        let isSpeakingPartner = (manager.speakingTag == "partner")
        let hasText = !manager.partnerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(KaonaUILanguage.allCases) { item in
                        Button(action: { manager.partnerLang = item }) {
                            HStack {
                                Text("\(KaonaTranslateL10n.languageFlag(item)) \(item.nativeLabel)")
                                if item == manager.partnerLang {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(KaonaTranslateL10n.languageFlag(manager.partnerLang)) \(manager.partnerLang.nativeLabel)")
                            .font(.system(size: 12, weight: .bold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundColor(kaonaMint)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(kaonaMint.opacity(0.16)))
                }

                if isPartnerListening {
                    Text(KaonaTranslateL10n.tr("face.listening", manager.partnerLang))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.red)
                } else if manager.isTranslating {
                    ProgressView()
                        .scaleEffect(0.72)
                        .tint(kaonaMint)
                }

                Spacer()

                Button(action: {
                    manager.speak(manager.partnerText, language: manager.partnerLang, tag: "partner")
                }) {
                    Image(systemName: isSpeakingPartner ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(isSpeakingPartner ? .black : .white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(isSpeakingPartner ? kaonaMint : Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .disabled(!hasText)
                .opacity(hasText ? 1.0 : 0.42)

                Button(action: {
                    manager.enterManualFullscreen(orientation: .upsideDown180)
                }) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }

            ScrollView(showsIndicators: false) {
                Text(hasText ? manager.partnerText : KaonaTranslateL10n.tr("face.partner_hint", manager.partnerLang))
                    .font(.system(size: adaptiveSplitFontSize(for: manager.partnerText), weight: .bold, design: .rounded))
                    .foregroundColor(hasText ? .white : Color(white: 0.42))
                    .multilineTextAlignment(.leading)
                    .minimumScaleFactor(0.55)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, manager.partnerLang.isRTL ? .rightToLeft : .leftToRight)
                    .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Spacer()
                micCircleButton(
                    isRecording: isPartnerListening,
                    accentColor: Color(red: 0.42, green: 0.78, blue: 0.98),
                    size: 52
                ) {
                    manager.toggleVoiceCapture(for: .partner)
                }
                Spacer()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 24)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 24)
                        .stroke(
                            isPartnerListening ? Color.red.opacity(0.70) : kaonaMint.opacity(0.24),
                            lineWidth: isPartnerListening ? 1.8 : 1.0
                        )
                )
        )
    }

    private var centerControlStrip: some View {
        HStack(spacing: 8) {
            Button(action: {
                manager.swapLanguages()
            }) {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 34)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)

            Button(action: {
                manager.enterManualFullscreen(orientation: .upright)
            }) {
                HStack(spacing: 5) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 12, weight: .bold))
                    Text("⛶ \(KaonaTranslateL10n.tr("face.fullscreen", uiLang))")
                        .font(.system(size: 12.5, weight: .bold))
                        .lineLimit(1)
                }
                .foregroundColor(.black)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Capsule().fill(kaonaMint))
            }
            .buttonStyle(.plain)

            Button(action: {
                typedDraft = manager.myText
                showTypeSheet = true
            }) {
                Image(systemName: "keyboard")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 34)
                    .background(Capsule().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 2)

            Button(action: {
                manager.clearConversationScreen()
            }) {
                Image(systemName: "trash")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.78))
                    .frame(width: 36, height: 34)
                    .background(Capsule().fill(Color.white.opacity(0.09)))
            }
            .buttonStyle(.plain)

            Button(action: {
                showHistoryDrawer = true
            }) {
                HStack(spacing: 4) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 12.5, weight: .semibold))
                    if !manager.conversationTurns.isEmpty {
                        Text("\(manager.conversationTurns.count)")
                            .font(.system(size: 11, weight: .bold))
                    }
                }
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(Capsule().fill(Color.white.opacity(0.10)))
            }
            .buttonStyle(.plain)
        }
    }

    private var myHalfCard: some View {
        let isMyListening = (manager.activeVoiceSide == .me)
        let hasMyText = !manager.myText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasPartnerText = !manager.partnerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isSpeakingAny = (manager.speakingTag == "me" || manager.speakingTag == "partner")

        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(KaonaUILanguage.allCases) { item in
                        Button(action: { manager.myLang = item }) {
                            HStack {
                                Text("\(KaonaTranslateL10n.languageFlag(item)) \(item.nativeLabel)")
                                if item == manager.myLang {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(KaonaTranslateL10n.languageFlag(manager.myLang)) \(manager.myLang.nativeLabel)")
                            .font(.system(size: 12, weight: .bold))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }

                if isMyListening {
                    Text(KaonaTranslateL10n.tr("face.listening", uiLang))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(.red)
                } else if manager.isTranslating {
                    Text(KaonaTranslateL10n.tr("face.translating", uiLang))
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(kaonaMint)
                }

                Spacer()

                Button(action: {
                    if hasPartnerText {
                        manager.speak(manager.partnerText, language: manager.partnerLang, tag: "partner")
                    } else if hasMyText {
                        manager.speak(manager.myText, language: manager.myLang, tag: "me")
                    }
                }) {
                    Image(systemName: isSpeakingAny ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(isSpeakingAny ? .black : .white)
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(isSpeakingAny ? kaonaMint : Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
                .disabled(!hasMyText && !hasPartnerText)
                .opacity((hasMyText || hasPartnerText) ? 1.0 : 0.42)

                Button(action: {
                    manager.enterManualFullscreen(orientation: .upright)
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .bold))
                        Text(KaonaTranslateL10n.tr("face.fullscreen", uiLang))
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .frame(height: 32)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)
            }

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(hasMyText ? manager.myText : KaonaTranslateL10n.tr("face.my_hint", uiLang))
                        .font(.system(size: adaptiveSplitFontSize(for: manager.myText) - 2, weight: .bold, design: .rounded))
                        .foregroundColor(hasMyText ? .white : Color(white: 0.44))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .environment(\.layoutDirection, manager.myLang.isRTL ? .rightToLeft : .leftToRight)

                    if hasPartnerText {
                        Button(action: {
                            manager.speak(manager.partnerText, language: manager.partnerLang, tag: "partner")
                        }) {
                            HStack(spacing: 6) {
                                Text(KaonaTranslateL10n.languageFlag(manager.partnerLang))
                                    .font(.system(size: 12))
                                Text(manager.partnerText)
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundColor(kaonaMint)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 11).fill(kaonaMint.opacity(0.11)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack {
                Spacer()
                micCircleButton(
                    isRecording: isMyListening,
                    accentColor: kaonaMint,
                    size: 58
                ) {
                    manager.toggleVoiceCapture(for: .me)
                }
                Spacer()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 24)
                .fill(Color.white.opacity(0.07))
                .overlay(
                    RoundedRectangle(cornerRadius: 24)
                        .stroke(
                            isMyListening ? Color.red.opacity(0.75) : Color.white.opacity(0.14),
                            lineWidth: isMyListening ? 1.8 : 1.0
                        )
                )
        )
    }

    private func micCircleButton(
        isRecording: Bool,
        accentColor: Color,
        size: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        let pulseScale = isRecording ? (1.0 + CGFloat(manager.liveAudioLevel) * 0.28) : 1.0
        return Button(action: action) {
            ZStack {
                Circle()
                    .fill((isRecording ? Color.red : accentColor).opacity(isRecording ? 0.28 : 0.18))
                    .frame(width: size + 16, height: size + 16)
                    .scaleEffect(pulseScale)
                    .animation(.easeOut(duration: 0.10), value: manager.liveAudioLevel)

                Circle()
                    .fill(isRecording ? Color(red: 0.90, green: 0.20, blue: 0.18) : accentColor)
                    .frame(width: size, height: size)
                    .shadow(color: (isRecording ? Color.red : accentColor).opacity(0.45), radius: 10, y: 3)

                Image(systemName: isRecording ? "stop.fill" : "mic.fill")
                    .font(.system(size: size * 0.38, weight: .bold))
                    .foregroundColor(isRecording ? .white : .black)
            }
        }
        .buttonStyle(.plain)
    }

    private func adaptiveSplitFontSize(for text: String) -> CGFloat {
        let count = text.count
        if count <= 38 { return 34 }
        if count <= 80 { return 28 }
        if count <= 140 { return 24 }
        return 22
    }

    // MARK: - Fullscreen Translated Overlay (Auto 180° Tilt, Auto Landscape ±90°, Manual Fullscreen)

    private var fullscreenTranslatedOverlay: some View {
        GeometryReader { geo in
            let isWindowNativeLandscape = geo.size.width > geo.size.height
            let targetMode = effectiveFullscreenTransform(isWindowNativeLandscape: isWindowNativeLandscape)
            let containerW = targetMode.swapDimensions ? geo.size.height : geo.size.width
            let containerH = targetMode.swapDimensions ? geo.size.width : geo.size.height

            let primaryDisplay = !manager.partnerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? manager.partnerText
                : (!manager.myText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? manager.myText
                    : KaonaTranslateL10n.tr("face.partner_hint", manager.partnerLang))
            let isSpeakingPartner = (manager.speakingTag == "partner")

            ZStack {
                Color(red: 0.03, green: 0.04, blue: 0.06)
                    .ignoresSafeArea()

                VStack(spacing: 14) {
                    // Always-visible Fullscreen Control Header
                    HStack(spacing: 8) {
                        Menu {
                            ForEach(KaonaUILanguage.allCases) { item in
                                Button(action: { manager.partnerLang = item }) {
                                    HStack {
                                        Text("\(KaonaTranslateL10n.languageFlag(item)) \(item.nativeLabel)")
                                        if item == manager.partnerLang {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text("\(KaonaTranslateL10n.languageFlag(manager.partnerLang)) \(manager.partnerLang.nativeLabel)")
                                    .font(.system(size: 13, weight: .bold))
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                            .foregroundColor(kaonaMint)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(kaonaMint.opacity(0.16)))
                        }

                        // Manual Orientation Switches (180° Flip & Landscape Toggle)
                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            let wasFlipped = (abs(targetMode.degrees - 180) < 1)
                            manager.manualFullscreen = true
                            manager.suppressAutoFullscreenUntilUpright = true
                            manager.motionFullscreenState = .none
                            manager.manualOrientation = wasFlipped ? .upright : .upsideDown180
                        }) {
                            Text(KaonaTranslateL10n.tr("face.flip_180", uiLang))
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(abs(targetMode.degrees - 180) < 1 ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(
                                        abs(targetMode.degrees - 180) < 1 ? kaonaMint : Color.white.opacity(0.12)
                                    )
                                )
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            let wasLandscape = (abs(abs(targetMode.degrees) - 90) < 1)
                            manager.manualFullscreen = true
                            manager.suppressAutoFullscreenUntilUpright = true
                            manager.motionFullscreenState = .none
                            manager.manualOrientation = wasLandscape ? .upright : .landscapeCW90
                        }) {
                            Text(KaonaTranslateL10n.tr("face.landscape", uiLang))
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(abs(abs(targetMode.degrees) - 90) < 1 ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    Capsule().fill(
                                        abs(abs(targetMode.degrees) - 90) < 1 ? kaonaMint : Color.white.opacity(0.12)
                                    )
                                )
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            manager.speak(primaryDisplay, language: manager.partnerLang, tag: "partner")
                        }) {
                            Image(systemName: isSpeakingPartner ? "stop.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(isSpeakingPartner ? .black : .white)
                                .frame(width: 34, height: 34)
                                .background(Circle().fill(isSpeakingPartner ? kaonaMint : Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        // Guaranteed 1-Tap Return to Normal View Button (Always Visible!)
                        Button(action: {
                            manager.exitFullscreenToNormalView()
                        }) {
                            Text(KaonaTranslateL10n.tr("face.normal_view", uiLang))
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(Color.white))
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 8)

                    Text(primaryDisplay)
                        .font(.system(size: fullscreenAdaptiveFontSize(for: primaryDisplay), weight: .heavy, design: .rounded))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .minimumScaleFactor(0.32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .environment(\.layoutDirection, manager.partnerLang.isRTL ? .rightToLeft : .leftToRight)

                    Spacer(minLength: 8)

                    if !manager.myText.isEmpty {
                        Text("\(KaonaTranslateL10n.languageFlag(manager.myLang)) \(manager.myText)")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(Color(white: 0.62))
                            .lineLimit(2)
                    }
                }
                .padding(.horizontal, targetMode.swapDimensions ? 52 : 22)
                .padding(.vertical, targetMode.swapDimensions ? 22 : 52)
                .frame(width: containerW, height: containerH)
                .rotationEffect(.degrees(targetMode.degrees))
                .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
            }
        }
        .ignoresSafeArea()
    }

    private func effectiveFullscreenTransform(isWindowNativeLandscape: Bool) -> (degrees: Double, swapDimensions: Bool) {
        if !manager.suppressAutoFullscreenUntilUpright {
            switch manager.motionFullscreenState {
            case .landscapeCCW90:
                return isWindowNativeLandscape ? (0, false) : (-90, true)
            case .landscapeCW90:
                return isWindowNativeLandscape ? (0, false) : (90, true)
            case .upsideDown180:
                return (180, false)
            case .none:
                break
            }
        }

        switch manager.manualOrientation {
        case .upright:
            return (0, false)
        case .upsideDown180:
            return (180, false)
        case .landscapeCW90:
            return isWindowNativeLandscape ? (0, false) : (90, true)
        }
    }

    private func fullscreenAdaptiveFontSize(for text: String) -> CGFloat {
        let count = text.count
        if count <= 30 { return 58 }
        if count <= 65 { return 46 }
        if count <= 120 { return 38 }
        return 32
    }

    // MARK: - Sub-Mode 1: Camera Lens Live AR OCR + Photo / Screenshot Import

    private var cameraLensBody: some View {
        VStack(spacing: 8) {
            lensTopToolbar
                .padding(.horizontal, 12)

            ZStack(alignment: .bottom) {
                lensARViewport
                    .clipShape(RoundedRectangle(cornerRadius: 24))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24)
                            .stroke(Color.white.opacity(0.14), lineWidth: 1)
                    )

                if !manager.lensFullTranslatedText.isEmpty || manager.activeVoiceSide == .lensReply || !manager.lensReplyTranslated.isEmpty {
                    lensBottomResultCard
                        .padding(10)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }

    private var lensTopToolbar: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(KaonaUILanguage.allCases) { item in
                    Button(action: {
                        manager.setLensTargetLanguageManually(item)
                    }) {
                        HStack {
                            Text(item.nativeLabel)
                            if item == manager.lensTargetLang {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if let det = manager.detectedLensSourceLang {
                        Text(KaonaTranslateL10n.languageFlag(det))
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .bold))
                    }
                    Text("→ \(manager.lensTargetLang.nativeLabel)")
                        .font(.system(size: 12.5, weight: .bold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                }
                .foregroundColor(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Capsule().fill(Color.white.opacity(0.10)))
            }

            if manager.myLang != manager.partnerLang {
                let altLang = (manager.lensTargetLang == manager.myLang) ? manager.partnerLang : manager.myLang
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    manager.setLensTargetLanguageManually(altLang)
                }) {
                    Text(KaonaTranslateL10n.languageFlag(altLang))
                        .font(.system(size: 14))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.09)))
                }
                .buttonStyle(.plain)
            }

            Spacer(minLength: 2)

            if manager.isCameraAuthorized && manager.isCameraHardwareAvailable && manager.lensImportedImage == nil {
                Button(action: {
                    manager.cameraController.toggleTorch()
                }) {
                    Text("🔦")
                        .font(.system(size: 14))
                        .frame(width: 34, height: 34)
                        .background(
                            Circle().fill(manager.isTorchActive ? kaonaMint : Color.white.opacity(0.10))
                        )
                }
                .buttonStyle(.plain)
            }

            if (manager.isCameraAuthorized && manager.isCameraHardwareAvailable) || manager.lensImportedImage != nil {
                let showLiveLabel = manager.isLensFrozen || manager.lensImportedImage != nil
                Button(action: {
                    manager.toggleLensFreeze()
                }) {
                    Text(KaonaTranslateL10n.tr(showLiveLabel ? "lens.live" : "lens.freeze", uiLang))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(showLiveLabel ? .black : .white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            Capsule().fill(showLiveLabel ? kaonaMint : Color.white.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)
            }

            PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)

            Button(action: {
                _ = manager.pasteClipboardImageForLens()
            }) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)
        }
    }

    private var lensARViewport: some View {
        GeometryReader { geo in
            ZStack {
                Color.black

                if let imported = manager.lensImportedImage {
                    Image(uiImage: imported)
                        .resizable()
                        .scaledToFit()
                        .frame(width: geo.size.width, height: geo.size.height)

                    arBoxesLayer(viewportSize: geo.size, aspectFill: false)
                } else if let frozen = manager.lensFrozenImage, manager.isLensFrozen {
                    Image(uiImage: frozen)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()

                    arBoxesLayer(viewportSize: geo.size, aspectFill: true)
                } else if manager.isCameraAuthorized && manager.isCameraHardwareAvailable {
                    KaonaLensCameraPreview(session: manager.cameraController.session)
                        .frame(width: geo.size.width, height: geo.size.height)

                    arBoxesLayer(viewportSize: geo.size, aspectFill: true)

                    if manager.lensBoxes.isEmpty {
                        VStack {
                            HStack(spacing: 6) {
                                Image(systemName: "viewfinder")
                                    .foregroundColor(kaonaMint)
                                Text(KaonaTranslateL10n.tr("lens.scanning", uiLang))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.black.opacity(0.68)))
                            .padding(.top, 14)
                            Spacer()
                        }
                    }
                } else {
                    cameraFallbackImportCard
                        .padding(20)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func arBoxesLayer(viewportSize: CGSize, aspectFill: Bool) -> some View {
        ForEach(manager.lensBoxes) { box in
            let rect = mapNormalizedRect(
                box.topLeftNormalizedRect,
                imageSize: manager.lensFrameSize,
                viewSize: viewportSize,
                aspectFill: aspectFill
            )
            let w = min(viewportSize.width - 8, max(32, rect.width + 10))
            let h = max(20, rect.height + 6)
            let clampedX = min(max(w * 0.5 + 4, rect.midX), max(w * 0.5 + 4, viewportSize.width - w * 0.5 - 4))
            let clampedY = min(max(h * 0.5 + 4, rect.midY), max(h * 0.5 + 4, viewportSize.height - h * 0.5 - 4))
            let fontPt = min(22, max(10.5, rect.height * 0.68))

            Button(action: {
                UIPasteboard.general.string = box.translatedText
                manager.speak(box.translatedText, language: manager.lensTargetLang, tag: "box-\(box.id)")
            }) {
                Text(box.translatedText)
                    .font(.system(size: fontPt, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
                    .minimumScaleFactor(0.42)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .frame(width: w, height: h)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.black.opacity(0.82))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(kaonaMint.opacity(0.45), lineWidth: 0.9)
                    )
            }
            .buttonStyle(.plain)
            .position(x: clampedX, y: clampedY)
        }
    }

    private func mapNormalizedRect(
        _ norm: CGRect,
        imageSize: CGSize,
        viewSize: CGSize,
        aspectFill: Bool
    ) -> CGRect {
        let imgW = max(1.0, imageSize.width)
        let imgH = max(1.0, imageSize.height)
        let scale = aspectFill
            ? max(viewSize.width / imgW, viewSize.height / imgH)
            : min(viewSize.width / imgW, viewSize.height / imgH)
        let scaledW = imgW * scale
        let scaledH = imgH * scale
        let offsetX = (viewSize.width - scaledW) * 0.5
        let offsetY = (viewSize.height - scaledH) * 0.5

        return CGRect(
            x: offsetX + norm.origin.x * scaledW,
            y: offsetY + norm.origin.y * scaledH,
            width: norm.width * scaledW,
            height: norm.height * scaledH
        )
    }

    private var cameraFallbackImportCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.viewfinder")
                .font(.system(size: 40, weight: .semibold))
                .foregroundColor(kaonaMint)

            Text(KaonaTranslateL10n.tr("lens.cam_unavailable_title", uiLang))
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)

            Text(KaonaTranslateL10n.tr("lens.cam_unavailable_sub", uiLang))
                .font(.system(size: 13))
                .foregroundColor(Color(white: 0.70))
                .multilineTextAlignment(.center)

            PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                Text(KaonaTranslateL10n.tr("lens.import_hero", uiLang))
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Capsule().fill(kaonaMint))
            }
            .buttonStyle(.plain)

            Button(action: {
                _ = manager.pasteClipboardImageForLens()
            }) {
                Text(KaonaTranslateL10n.tr("lens.paste_hero", uiLang))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
            }
            .buttonStyle(.plain)

            if manager.isCameraHardwareAvailable && !manager.isCameraAuthorized {
                Button(action: {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }) {
                    Text(KaonaTranslateL10n.tr("lens.open_settings", uiLang))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(kaonaMint)
                        .padding(.top, 4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(22)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
    }

    private var lensBottomResultCard: some View {
        let isRecordingReply = (manager.activeVoiceSide == .lensReply)
        let isSpeakingLens = (manager.speakingTag == "lensFull")

        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                HStack(spacing: 6) {
                    Text(KaonaTranslateL10n.tr("lens.translated_label", uiLang))
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(kaonaMint)
                    if manager.isTranslating {
                        ProgressView()
                            .scaleEffect(0.65)
                            .tint(kaonaMint)
                    }
                }
                Spacer()

                if !manager.lensFullDetectedText.isEmpty {
                    Button(action: {
                        showOriginalOCRInCard.toggle()
                    }) {
                        Text(KaonaTranslateL10n.tr("lens.detected_label", uiLang))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(showOriginalOCRInCard ? .black : Color(white: 0.76))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(showOriginalOCRInCard ? kaonaMint : Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.85)) {
                        isLensCardExpanded.toggle()
                    }
                }) {
                    Image(systemName: isLensCardExpanded ? "chevron.down" : "chevron.up")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }

            if isLensCardExpanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if showOriginalOCRInCard && !manager.lensFullDetectedText.isEmpty {
                            Text(manager.lensFullDetectedText)
                                .font(.system(size: 12))
                                .foregroundColor(Color(white: 0.68))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Divider().background(Color.white.opacity(0.15))
                        }

                        Text(manager.lensFullTranslatedText)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxHeight: 96)

                if !manager.lensReplyTranslated.isEmpty || isRecordingReply {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(KaonaTranslateL10n.tr("lens.reply_label", uiLang))
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(kaonaMint)
                            Spacer()
                            if !manager.lensReplyTranslated.isEmpty {
                                Button(action: {
                                    let replyLang = manager.detectedLensSourceLang ?? manager.partnerLang
                                    manager.speak(manager.lensReplyTranslated, language: replyLang, tag: "lensReply")
                                }) {
                                    Image(systemName: "speaker.wave.2.fill")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(kaonaMint)
                                }
                                .buttonStyle(.plain)

                                Button(action: {
                                    let replyLang = manager.detectedLensSourceLang ?? manager.partnerLang
                                    manager.presentQuickTranslation(
                                        original: manager.lensReplyOriginal,
                                        translated: manager.lensReplyTranslated,
                                        sourceLang: manager.myLang,
                                        targetLang: replyLang,
                                        speakAloud: false
                                    )
                                    manager.enterManualFullscreen(orientation: .upright)
                                }) {
                                    Text("⛶")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundColor(.white)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Text(isRecordingReply ? (manager.lensReplyOriginal.isEmpty ? KaonaTranslateL10n.tr("face.listening", uiLang) : manager.lensReplyOriginal) : manager.lensReplyTranslated)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 14).fill(kaonaMint.opacity(0.16)))
                }

                HStack(spacing: 8) {
                    Button(action: {
                        manager.speak(manager.lensFullTranslatedText, language: manager.lensTargetLang, tag: "lensFull")
                    }) {
                        Text(isSpeakingLens ? "⏹ Stop" : KaonaTranslateL10n.tr("lens.listen", uiLang))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(isSpeakingLens ? .black : .white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(isSpeakingLens ? kaonaMint : Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        UIPasteboard.general.string = manager.lensFullTranslatedText
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                        didCopyLensToast = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
                            didCopyLensToast = false
                        }
                    }) {
                        Text(KaonaTranslateL10n.tr(didCopyLensToast ? "lens.copied" : "lens.copy", uiLang))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(Color.white.opacity(0.14)))
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        manager.toggleVoiceCapture(for: .lensReply)
                    }) {
                        Text(KaonaTranslateL10n.tr(isRecordingReply ? "lens.stop_reply" : "lens.dictate_reply", uiLang))
                            .font(.system(size: 12, weight: .bold))
                            .foregroundColor(isRecordingReply ? .white : .black)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(isRecordingReply ? Color.red : kaonaMint))
                    }
                    .buttonStyle(.plain)
                }

                if !manager.lensFullTranslatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    KaonaQuickScheduleStripView(sourceText: manager.lensFullTranslatedText, lang: uiLang)
                }
            }
        }
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 20)
                .fill(Color.black.opacity(0.86))
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color.white.opacity(0.16), lineWidth: 1)
                )
        )
    }

    // MARK: - Conversation History Drawer & Quick Type Sheet

    private var conversationHistorySheet: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.05, green: 0.06, blue: 0.08).ignoresSafeArea()

                if manager.conversationTurns.isEmpty {
                    Text(KaonaTranslateL10n.tr("face.history_empty", uiLang))
                        .font(.system(size: 14))
                        .foregroundColor(Color(white: 0.58))
                        .multilineTextAlignment(.center)
                        .padding(24)
                } else {
                    ScrollView {
                        VStack(spacing: 10) {
                            ForEach(manager.conversationTurns) { turn in
                                Button(action: {
                                    manager.myLang = turn.speakerIsPartner ? turn.targetLang : turn.sourceLang
                                    manager.partnerLang = turn.speakerIsPartner ? turn.sourceLang : turn.targetLang
                                    manager.myText = turn.speakerIsPartner ? turn.translatedText : turn.sourceText
                                    manager.partnerText = turn.speakerIsPartner ? turn.sourceText : turn.translatedText
                                    showHistoryDrawer = false
                                }) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text("\(KaonaTranslateL10n.languageFlag(turn.sourceLang)) → \(KaonaTranslateL10n.languageFlag(turn.targetLang))")
                                                .font(.system(size: 12, weight: .bold))
                                                .foregroundColor(kaonaMint)
                                            Spacer()
                                            Text(turn.timeLabel)
                                                .font(.system(size: 11))
                                                .foregroundColor(Color(white: 0.55))
                                        }
                                        Text(turn.sourceText)
                                            .font(.system(size: 13))
                                            .foregroundColor(Color(white: 0.78))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        Text(turn.translatedText)
                                            .font(.system(size: 14.5, weight: .bold))
                                            .foregroundColor(.white)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .padding(13)
                                    .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.07)))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            .navigationTitle(KaonaTranslateL10n.tr("face.history", uiLang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !manager.conversationTurns.isEmpty {
                        Button(KaonaTranslateL10n.tr("face.clear", uiLang)) {
                            manager.clearSavedTurnHistory()
                        }
                        .foregroundColor(.orange)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(KaonaL10n.finishButton(uiLang)) {
                        showHistoryDrawer = false
                    }
                    .foregroundColor(kaonaMint)
                }
            }
        }
    }

    private var quickTypeTranslateSheet: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.05, green: 0.06, blue: 0.08).ignoresSafeArea()
                VStack(spacing: 12) {
                    TextEditor(text: $typedDraft)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                        .foregroundColor(.white)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
                        .frame(height: 110)

                    Button(action: {
                        let txt = typedDraft
                        showTypeSheet = false
                        manager.translateTypedInput(txt, fromPartner: false)
                    }) {
                        Text("\(KaonaTranslateL10n.tr("face.translate_btn", uiLang)) → \(manager.partnerLang.nativeLabel)")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.black)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Capsule().fill(kaonaMint))
                    }
                    .buttonStyle(.plain)
                }
                .padding(16)
            }
            .navigationTitle(KaonaTranslateL10n.tr("face.type_prompt", uiLang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(KaonaL10n.cancelButton(uiLang)) {
                        showTypeSheet = false
                    }
                    .foregroundColor(Color(white: 0.75))
                }
            }
        }
    }
}
