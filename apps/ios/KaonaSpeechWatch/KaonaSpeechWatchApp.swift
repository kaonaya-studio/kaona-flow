import AVFoundation
import Combine
import CryptoKit
import Foundation
import Security
import SwiftUI

#if canImport(WatchKit)
import WatchKit
#endif

#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

// MARK: - 15-Language Kaona Pack for Standalone watchOS (Zero UIKit Dependency)
enum WatchLanguage: String, CaseIterable, Codable, Identifiable {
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

    var id: String { rawValue }
    var isRTL: Bool { self == .ar }

    var nativeLabel: String {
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

    static func detectFromSystem() -> WatchLanguage {
        for pref in Locale.preferredLanguages {
            let code = String(pref.lowercased().prefix(2))
            if let matched = WatchLanguage(rawValue: code) {
                return matched
            }
        }
        return .en
    }
}

enum WatchL10n {
    static func tr(_ key: String, _ lang: WatchLanguage) -> String {
        if let dict = strings[lang], let val = dict[key] {
            return val
        }
        return strings[.en]?[key] ?? key
    }

    private static let strings: [WatchLanguage: [String: String]] = [
        .en: [
            "tap_record": "Tap Orb to Dictate",
            "listening": "Listening… Tap to Finish",
            "transcribing": "Transcribing…",
            "notes_title": "Recent Notes",
            "notes_empty": "No wrist notes yet. Tap the Kaona Orb to dictate.",
            "settings": "Settings",
            "pair_title": "Kaona ID & API Keys",
            "sync_iphone": "Sync from iPhone",
            "iphone_ready": "iPhone Connected",
            "standalone": "Standalone Mode",
            "email_prompt": "Kaona ID Email",
            "send_code": "Send 6-Digit Code",
            "code_prompt": "6-Digit Code",
            "verify_code": "Pair Watch",
            "groq_key": "Groq API Key (gsk_…)",
            "save": "Save",
            "saved": "Saved ✓",
            "language": "Language",
            "auto_lang": "✨ Automatic",
            "need_key": "Sync with iPhone or pair Kaona ID in Settings to transcribe.",
            "mic_denied": "Allow Microphone in Watch Settings.",
            "bug_report": "Report a Bug",
            "bug_desc": "Describe issue (8+ chars)…",
            "bug_contact": "Contact (optional)",
            "bug_send": "Send Alert",
            "bug_sent": "Sent ✓",
            "delete": "Delete",
            "sync_cloud": "Sync Cloud"
        ],
        .fr: [
            "tap_record": "Touche l’Orbe pour dicter",
            "listening": "Écoute… Touche pour finir",
            "transcribing": "Transcription…",
            "notes_title": "Notes récentes",
            "notes_empty": "Aucune note vocale. Touche l’Orbe Kaona pour dicter.",
            "settings": "Paramètres",
            "pair_title": "Kaona ID & Clés API",
            "sync_iphone": "Synchroniser l’iPhone",
            "iphone_ready": "iPhone connecté",
            "standalone": "Mode autonome",
            "email_prompt": "E-mail Kaona ID",
            "send_code": "Code à 6 chiffres",
            "code_prompt": "Code reçu",
            "verify_code": "Jumeler la montre",
            "groq_key": "Clé API Groq (gsk_…)",
            "save": "Enregistrer",
            "saved": "Enregistré ✓",
            "language": "Langue",
            "auto_lang": "✨ Automatique",
            "need_key": "Synchronise l’iPhone ou connecte Kaona ID dans Paramètres.",
            "mic_denied": "Autorise le Micro dans Réglages Watch.",
            "bug_report": "Signaler un bug",
            "bug_desc": "Décris le souci (8+ car.)…",
            "bug_contact": "Contact (optionnel)",
            "bug_send": "Envoyer",
            "bug_sent": "Envoyé ✓",
            "delete": "Supprimer",
            "sync_cloud": "Sync Cloud"
        ],
        .es: [
            "tap_record": "Toca el Orbe para dictar",
            "listening": "Escuchando… Toca para terminar",
            "transcribing": "Transcribiendo…",
            "notes_title": "Notas recientes",
            "settings": "Ajustes",
            "bug_report": "Reportar un error",
            "save": "Guardar"
        ],
        .de: [
            "tap_record": "Tippe zum Diktieren",
            "listening": "Hört zu… Tippen zum Beenden",
            "transcribing": "Transkribiert…",
            "notes_title": "Notizen",
            "settings": "Optionen",
            "bug_report": "Fehler melden",
            "save": "Speichern"
        ],
        .it: [
            "tap_record": "Tocca per dettare",
            "listening": "In ascolto…",
            "transcribing": "Trascrizione…",
            "notes_title": "Note recenti",
            "settings": "Impostazioni",
            "bug_report": "Segnala un bug",
            "save": "Salva"
        ],
        .pt: [
            "tap_record": "Toque para ditar",
            "listening": "Ouvindo…",
            "transcribing": "Transcrevendo…",
            "notes_title": "Notas recentes",
            "settings": "Ajustes",
            "bug_report": "Relatar um bug",
            "save": "Salvar"
        ],
        .nl: [
            "tap_record": "Tik om te dicteren",
            "listening": "Luisteren…",
            "transcribing": "Transcriberen…",
            "notes_title": "Notities",
            "settings": "Instellingen",
            "bug_report": "Meld een bug",
            "save": "Opslaan"
        ],
        .pl: [
            "tap_record": "Dotknij, aby dyktować",
            "listening": "Słucham…",
            "transcribing": "Transkrypcja…",
            "notes_title": "Notatki",
            "settings": "Ustawienia",
            "bug_report": "Zgłoś błąd",
            "save": "Zapisz"
        ],
        .tr: [
            "tap_record": "Dikte için dokun",
            "listening": "Dinleniyor…",
            "transcribing": "Çevriliyor…",
            "notes_title": "Notlar",
            "settings": "Ayarlar",
            "bug_report": "Hata bildir",
            "save": "Kaydet"
        ],
        .ru: [
            "tap_record": "Нажмите для диктовки",
            "listening": "Слушаю…",
            "transcribing": "Обработка…",
            "notes_title": "Заметки",
            "settings": "Настройки",
            "bug_report": "Сообщить об ошибке",
            "save": "Сохранить"
        ],
        .ar: [
            "tap_record": "المس للإملاء",
            "listening": "جارٍ الاستماع…",
            "transcribing": "جارٍ التحويل…",
            "notes_title": "الملاحظات",
            "settings": "الإعدادات",
            "bug_report": "الإبلاغ عن مشكلة",
            "save": "حفظ"
        ],
        .sv: [
            "tap_record": "Tryck för att diktera",
            "listening": "Lyssnar…",
            "transcribing": "Transkriberar…",
            "notes_title": "Anteckningar",
            "settings": "Inställningar",
            "bug_report": "Rapportera ett fel",
            "save": "Spara"
        ],
        .ja: [
            "tap_record": "タップして音声入力",
            "listening": "聞き取り中…",
            "transcribing": "文字起こし中…",
            "notes_title": "最近のメモ",
            "settings": "設定",
            "bug_report": "バグを報告",
            "save": "保存"
        ],
        .ko: [
            "tap_record": "탭하여 받아쓰기",
            "listening": "듣는 중…",
            "transcribing": "변환 중…",
            "notes_title": "최근 노트",
            "settings": "설정",
            "bug_report": "버그 신고",
            "save": "저장"
        ],
        .zh: [
            "tap_record": "轻点开始语音输入",
            "listening": "正在聆听…",
            "transcribing": "正在转写…",
            "notes_title": "最近笔记",
            "settings": "设置",
            "bug_report": "报告问题",
            "save": "保存"
        ]
    ]
}

// MARK: - Watch Note Model
struct WatchNoteItem: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var content: String
    var createdAt: String
    var timestampMs: Int64
    var engine: String

    init(
        id: String = UUID().uuidString,
        title: String,
        content: String,
        createdAt: String? = nil,
        timestampMs: Int64? = nil,
        engine: String = "Groq Whisper v3"
    ) {
        let now = Date()
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt ?? ISO8601DateFormatter().string(from: now)
        self.timestampMs = timestampMs ?? Int64(now.timeIntervalSince1970 * 1000.0)
        self.engine = engine
    }

    var formattedShortTime: String {
        let date = Date(timeIntervalSince1970: Double(timestampMs) / 1000.0)
        let df = DateFormatter()
        df.dateFormat = "dd/MM HH:mm"
        return df.string(from: date)
    }
}

// MARK: - WatchConnectivity Bridge (Syncs Groq/Gemini Keys, Kaona ID Token & Notes with iPhone)
#if canImport(WatchConnectivity)
private final class WatchSyncBridge: NSObject, WCSessionDelegate, @unchecked Sendable {
    var onPayloadReceived: (@Sendable ([String: Any]) -> Void)?
    var onReachabilityChanged: (@Sendable (Bool) -> Void)?

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func requestSyncFromPhone() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.activationState != .activated {
            session.activate()
            return
        }
        let existingCtx = session.receivedApplicationContext
        if !existingCtx.isEmpty {
            onPayloadReceived?(existingCtx)
        }
        if session.isReachable {
            session.sendMessage(["request": "sync_credentials"]) { [weak self] reply in
                self?.onPayloadReceived?(reply)
            } errorHandler: { _ in }
        }
    }

    func pushNoteToPhone(_ note: WatchNoteItem) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let dict: [String: Any] = [
            "action": "watch_note_created",
            "id": note.id,
            "title": note.title,
            "content": note.content,
            "createdAt": note.createdAt,
            "timestampMs": note.timestampMs,
            "engine": note.engine
        ]
        if session.isReachable {
            session.sendMessage(dict, replyHandler: nil, errorHandler: nil)
        }
        session.transferUserInfo(dict)
    }

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        onReachabilityChanged?(activationState == .activated && session.isReachable)
        let ctx = session.receivedApplicationContext
        if !ctx.isEmpty {
            onPayloadReceived?(ctx)
        }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        onReachabilityChanged?(session.isReachable)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        onPayloadReceived?(applicationContext)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        onPayloadReceived?(userInfo)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        onPayloadReceived?(message)
    }

    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        onPayloadReceived?(message)
        replyHandler(["ok": true])
    }

    #if os(iOS)
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
    #endif
}
#endif

// MARK: - Kaona ID token in the Keychain

/// The Kaona ID session token lives in the Watch's Keychain, not in UserDefaults (a plain file in the
/// app container, copied into unencrypted backups).
private enum WatchKeychain {
    private static let service = "fr.lucasmoreau.kaonaspeech.watch"

    static func string(forKey key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { return nil }
        return value
    }

    /// Replaces the stored value; an empty value only deletes it. Returns false if the Keychain refused.
    @discardableResult
    static func set(_ value: String, forKey key: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// Service addresses of the build, from the watch app's Info.plist (hosts only). A missing or
/// invalid host gives no URL: the feature is off and nothing is sent.
enum KaonaWatchServices {
    static func origin(infoKey: String) -> String {
        let host = ((Bundle.main.object(forInfoDictionaryKey: infoKey) as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard host.range(of: #"^[a-z0-9.-]+\.[a-z0-9-]+$"#, options: .regularExpression) != nil else { return "" }
        return "https://" + host
    }

    static func url(infoKey: String, path: String) -> URL? {
        let base = origin(infoKey: infoKey)
        return base.isEmpty ? nil : URL(string: base + path)
    }
}

// MARK: - Main Watch Voice & Cloud Coordinator
@MainActor
final class KaonaWatchStore: ObservableObject {
    enum RecordingState: Equatable {
        case idle
        case recording
        case transcribing
    }

    @Published var recordingState: RecordingState = .idle
    @Published var elapsedSeconds: Double = 0.0
    @Published var meterLevel: Double = 0.08
    @Published var meterBars: [Double] = Array(repeating: 0.12, count: 9)
    @Published var statusBanner: String = ""
    @Published var isPhoneReachable: Bool = false
    @Published var isSyncingCloud: Bool = false

    @Published var notes: [WatchNoteItem] = []
    @Published var groqApiKey: String = ""
    @Published var geminiApiKey: String = ""
    @Published var kaonaIdToken: String = ""
    @Published var kaonaEmail: String = ""
    @Published var localePreference: String = "auto"

    private let defaults: UserDefaults = UserDefaults(suiteName: "group.fr.lucasmoreau.kaonaspeech") ?? .standard
    // Kaona ID server and bug-report relay of the build: hosts from the watch app's Info.plist
    // (KaonaApiHost, KaonaRelayHost, see Config/Kaona.xcconfig). Missing: the feature is off.
    private func kaonaApiURL(_ path: String) -> URL? { KaonaWatchServices.url(infoKey: "KaonaApiHost", path: path) }
    private static let tokenKey = "kaona_id_token"

    /// Keychain only: the UserDefaults copy of older versions is removed once the Keychain has it.
    private func persistKaonaIdToken(_ token: String) {
        if WatchKeychain.set(token, forKey: Self.tokenKey) {
            defaults.removeObject(forKey: Self.tokenKey)
        }
    }

    private var audioRecorder: AVAudioRecorder?
    private var meterTask: Task<Void, Never>?

    #if canImport(WatchConnectivity)
    private let syncBridge = WatchSyncBridge()
    #endif

    var activeLanguage: WatchLanguage {
        if localePreference == "auto" {
            return WatchLanguage.detectFromSystem()
        }
        return WatchLanguage(rawValue: localePreference) ?? .en
    }

    var formattedTimer: String {
        let totalTenths = Int(elapsedSeconds * 10.0)
        let mins = (totalTenths / 10) / 60
        let secs = (totalTenths / 10) % 60
        let tenths = totalTenths % 10
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }

    private var captureFileURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("kaona_watch_16k.m4a")
    }

    init() {
        loadPersistedState()
        setupWatchConnectivity()
        if !kaonaIdToken.isEmpty {
            Task {
                await pullCloudKeysAndNotes()
            }
        }
    }

    private func loadPersistedState() {
        localePreference = defaults.string(forKey: "kaona:locale") ?? "auto"
        groqApiKey = defaults.string(forKey: "kaona_groq_api_key") ?? ""
        geminiApiKey = defaults.string(forKey: "kaona_gemini_api_key") ?? ""
        // One-time move of a token saved by an older version from UserDefaults to the Keychain.
        if let legacyToken = defaults.string(forKey: Self.tokenKey), !legacyToken.isEmpty,
           WatchKeychain.set(legacyToken, forKey: Self.tokenKey) {
            defaults.removeObject(forKey: Self.tokenKey)
        }
        // (The UserDefaults copy is only left if the Keychain refused it: it is retried next launch.)
        kaonaIdToken = WatchKeychain.string(forKey: Self.tokenKey) ?? defaults.string(forKey: Self.tokenKey) ?? ""
        kaonaEmail = defaults.string(forKey: "kaona_id_email") ?? ""

        if let data = defaults.data(forKey: "kaona_watch_notes_v1"),
           let decoded = try? JSONDecoder().decode([WatchNoteItem].self, from: data) {
            notes = decoded
        }
    }

    private func persistNotes() {
        let trimmed = Array(notes.prefix(60))
        notes = trimmed
        if let data = try? JSONEncoder().encode(trimmed) {
            defaults.set(data, forKey: "kaona_watch_notes_v1")
        }
    }

    func updateLocalePreference(_ newValue: String) {
        localePreference = newValue
        defaults.set(newValue, forKey: "kaona:locale")
    }

    func saveApiKeys(groq: String) {
        let clean = groq.trimmingCharacters(in: .whitespacesAndNewlines)
        groqApiKey = clean
        defaults.set(clean, forKey: "kaona_groq_api_key")
        playHaptic(.success)
    }

    // MARK: - WatchConnectivity Wiring
    private func setupWatchConnectivity() {
        #if canImport(WatchConnectivity)
        syncBridge.onReachabilityChanged = { [weak self] reachable in
            Task { @MainActor in
                self?.isPhoneReachable = reachable
            }
        }
        syncBridge.onPayloadReceived = { [weak self] payload in
            // Convert non-Sendable dictionary values into pure Sendable strings on arrival
            let groq = (payload["groqApiKey"] as? String) ?? (payload["kaona_groq_api_key"] as? String)
            let gemini = (payload["geminiApiKey"] as? String) ?? (payload["kaona_gemini_api_key"] as? String)
            let token = (payload["kaonaIdToken"] as? String) ?? (payload["kaona_id_token"] as? String)
            let email = (payload["kaonaEmail"] as? String) ?? (payload["kaona_id_email"] as? String)
            let locale = (payload["kaona:locale"] as? String) ?? (payload["locale"] as? String)
            let incomingNotesData: Data? = {
                if let d = payload["notesData"] as? Data { return d }
                if let arr = payload["notes"] as? [[String: Any]] {
                    return try? JSONSerialization.data(withJSONObject: arr)
                }
                return nil
            }()

            Task { @MainActor in
                guard let self = self else { return }
                if let groq = groq, !groq.isEmpty {
                    self.groqApiKey = groq
                    self.defaults.set(groq, forKey: "kaona_groq_api_key")
                }
                if let gemini = gemini, !gemini.isEmpty {
                    self.geminiApiKey = gemini
                    self.defaults.set(gemini, forKey: "kaona_gemini_api_key")
                }
                if let token = token, !token.isEmpty {
                    self.kaonaIdToken = token
                    self.persistKaonaIdToken(token)
                }
                if let email = email, !email.isEmpty {
                    self.kaonaEmail = email
                    self.defaults.set(email, forKey: "kaona_id_email")
                }
                if let locale = locale, !locale.isEmpty {
                    self.localePreference = locale
                    self.defaults.set(locale, forKey: "kaona:locale")
                }
                if let notesData = incomingNotesData,
                   let synced = try? JSONDecoder().decode([WatchNoteItem].self, from: notesData) {
                    self.mergeRemoteNotes(synced)
                }
            }
        }
        syncBridge.activate()
        syncBridge.requestSyncFromPhone()
        #endif
    }

    func triggerPhoneSync() {
        #if canImport(WatchConnectivity)
        syncBridge.requestSyncFromPhone()
        #endif
        if !kaonaIdToken.isEmpty {
            Task {
                await pullCloudKeysAndNotes()
            }
        }
        playHaptic(.click)
    }

    // MARK: - 16 kHz Mono .m4a (AAC) Recording & Groq Whisper v3 Turbo Transcription
    func toggleRecording() {
        switch recordingState {
        case .idle:
            Task { await startRecording() }
        case .recording:
            Task { await stopAndTranscribe() }
        case .transcribing:
            break
        }
    }

    func cancelRecording() {
        meterTask?.cancel()
        meterTask = nil
        audioRecorder?.stop()
        audioRecorder = nil
        try? AVAudioSession.sharedInstance().setActive(false)
        try? FileManager.default.removeItem(at: captureFileURL)
        recordingState = .idle
        elapsedSeconds = 0
        meterLevel = 0.08
        playHaptic(.stop)
    }

    private func startRecording() async {
        statusBanner = ""
        let granted = await AVAudioApplication.requestRecordPermission()
        guard granted else {
            statusBanner = WatchL10n.tr("mic_denied", activeLanguage)
            playHaptic(.failure)
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default)
            try session.setActive(true)

            try? FileManager.default.removeItem(at: captureFileURL)

            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 16_000.0,
                AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 32_000,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]

            let recorder = try AVAudioRecorder(url: captureFileURL, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord(), recorder.record() else {
                statusBanner = "Recorder unavailable"
                playHaptic(.failure)
                return
            }

            self.audioRecorder = recorder
            self.elapsedSeconds = 0
            self.recordingState = .recording
            playHaptic(.start)

            let startedAt = Date()
            meterTask?.cancel()
            meterTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    guard let self = self, let rec = self.audioRecorder, rec.isRecording else { break }
                    rec.updateMeters()
                    let db = rec.averagePower(forChannel: 0) // -160 ... 0 dB
                    let normalized = max(0.08, min(1.0, Double((db + 52.0) / 46.0)))
                    self.elapsedSeconds = Date().timeIntervalSince(startedAt)
                    self.meterLevel = normalized
                    var nextBars = self.meterBars
                    nextBars.removeFirst()
                    nextBars.append(normalized)
                    self.meterBars = nextBars
                }
            }
        } catch {
            statusBanner = error.localizedDescription
            playHaptic(.failure)
        }
    }

    private func stopAndTranscribe() async {
        meterTask?.cancel()
        meterTask = nil
        audioRecorder?.stop()
        audioRecorder = nil
        try? AVAudioSession.sharedInstance().setActive(false)
        playHaptic(.stop)

        guard let m4aData = try? Data(contentsOf: captureFileURL), m4aData.count > 512 else {
            recordingState = .idle
            return
        }

        recordingState = .transcribing
        let lang = activeLanguage

        // Auto-pull keys from Kaona ID if paired with token but key not cached yet
        if groqApiKey.isEmpty && geminiApiKey.isEmpty && !kaonaIdToken.isEmpty {
            await pullCloudKeysAndNotes()
        }

        let gKey = groqApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let gemKey = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)

        if gKey.isEmpty && gemKey.isEmpty {
            recordingState = .idle
            statusBanner = WatchL10n.tr("need_key", lang)
            playHaptic(.failure)
            return
        }

        var transcriptText: String? = nil
        var engineUsed = "Groq Whisper v3"

        if !gKey.isEmpty {
            transcriptText = await Self.transcribeViaGroqWhisper(apiKey: gKey, m4aData: m4aData)
        }
        if transcriptText == nil && !gemKey.isEmpty {
            transcriptText = await Self.transcribeViaGeminiFlash(apiKey: gemKey, m4aData: m4aData)
            engineUsed = "Gemini 2.5 Flash"
        }

        try? FileManager.default.removeItem(at: captureFileURL)

        guard let raw = transcriptText, !raw.isEmpty else {
            recordingState = .idle
            statusBanner = "Cloud unreachable"
            playHaptic(.failure)
            return
        }

        let polished = Self.cleanWatchTranscript(raw)
        let words = polished.split(whereSeparator: { $0.isWhitespace }).prefix(5).joined(separator: " ")
        let title = words.isEmpty ? "Watch Note" : words

        let newNote = WatchNoteItem(
            title: title,
            content: polished,
            engine: engineUsed
        )
        notes.insert(newNote, at: 0)
        persistNotes()

        #if canImport(WatchConnectivity)
        syncBridge.pushNoteToPhone(newNote)
        #endif

        if !kaonaIdToken.isEmpty {
            Task {
                await pushNoteToKaonaCloud(newNote)
            }
        }

        recordingState = .idle
        elapsedSeconds = 0
        meterLevel = 0.08
        playHaptic(.success)
    }

    func deleteNote(at offsets: IndexSet) {
        notes.remove(atOffsets: offsets)
        persistNotes()
    }

    private func mergeRemoteNotes(_ incoming: [WatchNoteItem]) {
        var map: [String: WatchNoteItem] = [:]
        for n in notes { map[n.id] = n }
        for n in incoming {
            if let existing = map[n.id] {
                if n.timestampMs >= existing.timestampMs { map[n.id] = n }
            } else {
                map[n.id] = n
            }
        }
        notes = map.values.sorted { $0.timestampMs > $1.timestampMs }
        persistNotes()
    }

    // MARK: - Kaona ID Quick Pairing (6-Digit Code) & Cloud Sync
    func requestPairingCode(email: String) async throws {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let url = kaonaApiURL("/v1/auth/magic-link") else {
            throw NSError(domain: "KaonaWatch", code: 503, userInfo: [NSLocalizedDescriptionKey: "Kaona ID is not configured in this build"])
        }
        guard cleanEmail.contains("@") else {
            throw NSError(domain: "KaonaWatch", code: 400, userInfo: [NSLocalizedDescriptionKey: "Invalid email"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: ["email": cleanEmail])
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "KaonaWatch", code: 502, userInfo: [NSLocalizedDescriptionKey: "Code send failed"])
        }
    }

    func verifyPairingCode(email: String, code: String) async throws {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = kaonaApiURL("/v1/auth/magic-link/verify") else { return }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "email": cleanEmail,
            "code": cleanCode,
            "device": "Kaona Speech · Apple Watch (watchOS)"
        ])

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tok = json["token"] as? String, !tok.isEmpty else {
            throw NSError(domain: "KaonaWatch", code: 401, userInfo: [NSLocalizedDescriptionKey: "Invalid code"])
        }

        kaonaIdToken = tok
        kaonaEmail = cleanEmail
        persistKaonaIdToken(tok)
        defaults.set(cleanEmail, forKey: "kaona_id_email")

        await pullCloudKeysAndNotes()
        playHaptic(.success)
    }

    func pullCloudKeysAndNotes() async {
        guard !kaonaIdToken.isEmpty else { return }
        isSyncingCloud = true
        defer { isSyncingCloud = false }

        // 1. Fetch Groq / Gemini API keys from Kaona ID
        if let keysURL = kaonaApiURL("/v1/me/speech/keys") {
            var req = URLRequest(url: keysURL)
            req.timeoutInterval = 10.0
            req.setValue("Bearer \(kaonaIdToken)", forHTTPHeaderField: "Authorization")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let keys = json["keys"] as? [String: Any] {
                if let g = keys["groq"] as? String, !g.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    groqApiKey = g.trimmingCharacters(in: .whitespacesAndNewlines)
                    defaults.set(groqApiKey, forKey: "kaona_groq_api_key")
                }
                if let gem = keys["gemini"] as? String, !gem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    geminiApiKey = gem.trimmingCharacters(in: .whitespacesAndNewlines)
                    defaults.set(geminiApiKey, forKey: "kaona_gemini_api_key")
                }
            }
        }

        // 2. Fetch recent notes from Kaona ID
        if let syncURL = kaonaApiURL("/v1/me/speech?since=0") {
            var req = URLRequest(url: syncURL)
            req.timeoutInterval = 12.0
            req.setValue("Bearer \(kaonaIdToken)", forHTTPHeaderField: "Authorization")
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let items = json["items"] as? [[String: Any]] {
                var pulledNotes: [WatchNoteItem] = []
                for item in items where (item["kind"] as? String) == "note" {
                    let deleted = (item["deleted"] as? Bool) ?? false
                    guard !deleted, let d = item["data"] as? [String: Any] else { continue }
                    let content = ((d["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !content.isEmpty else { continue }
                    let id = (d["id"] as? String) ?? UUID().uuidString
                    let title = (d["title"] as? String) ?? "Voice Note"
                    let created = (d["created_at"] as? String) ?? ISO8601DateFormatter().string(from: Date())
                    let ts: Int64 = (d["timestamp_ms"] as? Int64)
                        ?? Int64((d["timestamp_ms"] as? Int) ?? Int(Date().timeIntervalSince1970 * 1000))
                    pulledNotes.append(
                        WatchNoteItem(id: id, title: title, content: content, createdAt: created, timestampMs: ts, engine: "Kaona ID")
                    )
                }
                if !pulledNotes.isEmpty {
                    mergeRemoteNotes(pulledNotes)
                }
            }
        }
    }

    private func pushNoteToKaonaCloud(_ note: WatchNoteItem) async {
        guard !kaonaIdToken.isEmpty,
              let url = kaonaApiURL("/v1/me/speech") else { return }
        let digest = Insecure.SHA1.hash(data: Data(note.id.lowercased().utf8))
        let shaId = digest.map { String(format: "%02x", $0) }.joined()

        let payload: [String: Any] = [
            "items": [
                [
                    "kind": "note",
                    "id": shaId,
                    "at": note.timestampMs,
                    "data": [
                        "id": note.id,
                        "title": note.title,
                        "content": note.content,
                        "created_at": note.createdAt,
                        "updated_at": note.createdAt,
                        "timestamp_ms": note.timestampMs
                    ]
                ]
            ]
        ]

        var req = URLRequest(url: url)
        req.httpMethod = "PUT"
        req.timeoutInterval = 12.0
        req.setValue("Bearer \(kaonaIdToken)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        _ = try? await URLSession.shared.data(for: req)
    }

    // MARK: - Cloud ASR Helpers
    nonisolated private static func transcribeViaGroqWhisper(apiKey: String, m4aData: Data) async -> String? {
        guard let url = URL(string: "https://api.groq.com/openai/v1/audio/transcriptions") else { return nil }
        let boundary = "KaonaWatch-\(UUID().uuidString)"
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20.0
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        var body = Data()
        func addField(_ name: String, _ val: String) {
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".data(using: .utf8)!)
            body.append("\(val)\r\n".data(using: .utf8)!)
        }
        addField("model", "whisper-large-v3-turbo")
        addField("response_format", "json")
        addField("temperature", "0")
        addField("prompt", "Kaona Flow, Kaona OS, Uppwind, Antigravity, Claude Code")

        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"watch.m4a\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: audio/mp4\r\n\r\n".data(using: .utf8)!)
        body.append(m4aData)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        req.httpBody = body

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = json["text"] as? String else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated private static func transcribeViaGeminiFlash(apiKey: String, m4aData: Data) async -> String? {
        let b64Audio = m4aData.base64EncodedString()
        for modelName in ["gemini-3.8-flash", "gemini-flash-latest", "gemini-2.5-flash"] {
            guard var req = KaonaGeminiRequest.generateContent(model: modelName, apiKey: apiKey, timeout: 20.0) else { continue }

            var genCfg: [String: Any] = [
                "temperature": 0.1,
                "maxOutputTokens": 1024
            ]
            if modelName.hasPrefix("gemini-3") {
                genCfg["thinkingConfig"] = ["thinkingLevel": "MINIMAL"]
            }

            let payload: [String: Any] = [
                "contents": [
                    [
                        "role": "user",
                        "parts": [
                            [
                                "inline_data": [
                                    "mime_type": "audio/mp4",
                                    "data": b64Audio
                                ]
                            ],
                            ["text": "Transcribe accurately in the spoken language without fillers. Return ONLY the clean text."]
                        ]
                    ]
                ],
                "generationConfig": genCfg
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

            guard let (data, resp) = try? await URLSession.shared.data(for: req),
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
                  let parts = content["parts"] as? [[String: Any]],
                  let text = parts.first?["text"] as? String else {
                continue
            }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    nonisolated private static func cleanWatchTranscript(_ raw: String) -> String {
        var out = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns: [(String, String)] = [
            ("(?i)\\b(?:e+u+h+|h+e+u+|h+u+m+|u+h+|u+m+)\\b[,\\s]*", " "),
            ("(?i)\\bSous-titres?\\s+[^.!?\\n]{2,40}[.,!?\\s]*", ""),
            ("\\s{2,}", " ")
        ]
        for (pat, rep) in patterns {
            if let rx = try? NSRegularExpression(pattern: pat) {
                let range = NSRange(out.startIndex..<out.endIndex, in: out)
                out = rx.stringByReplacingMatches(in: out, range: range, withTemplate: rep)
            }
        }
        out = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if let f = out.first, f.isLowercase {
            out = f.uppercased() + out.dropFirst()
        }
        if let l = out.last, !".!?,;:".contains(l) {
            out.append(".")
        }
        return out
    }

    // MARK: - Secure Bug Relay to the Kaona team (no webhook in the binary)
    func submitBugReport(category: String, message: String, contact: String) async throws {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = KaonaWatchServices.url(infoKey: "KaonaRelayHost", path: "/api/kaona-os/bug-report") else {
            throw NSError(domain: "KaonaWatchBug", code: 503, userInfo: [NSLocalizedDescriptionKey: "Bug reports are not configured in this build"])
        }
        guard trimmed.count >= 8 else {
            throw NSError(domain: "KaonaWatchBug", code: 400, userInfo: [NSLocalizedDescriptionKey: "Min 8 chars"])
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "app": "kaona-flow",
            "version": "3.0.0",
            "platform": "watchos",
            "locale": activeLanguage.rawValue,
            "category": category,
            "message": String(trimmed.prefix(2000)),
            "contact": String(contact.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)),
            "diagnostics": [
                "notesCount": "\(notes.count)",
                "hasGroqKey": "\(!groqApiKey.isEmpty)",
                "pairedKaonaID": "\(!kaonaIdToken.isEmpty)"
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "KaonaWatchBug", code: 502, userInfo: [NSLocalizedDescriptionKey: "Relay error"])
        }
        playHaptic(.success)
    }

    private func playHaptic(_ kind: WatchHapticKind) {
        #if canImport(WatchKit)
        switch kind {
        case .start: WKInterfaceDevice.current().play(.start)
        case .stop: WKInterfaceDevice.current().play(.stop)
        case .success: WKInterfaceDevice.current().play(.success)
        case .failure: WKInterfaceDevice.current().play(.failure)
        case .click: WKInterfaceDevice.current().play(.click)
        }
        #endif
    }

    private enum WatchHapticKind {
        case start, stop, success, failure, click
    }
}

// MARK: - watchOS 10+ Standalone SwiftUI App Entry Point
@main
struct KaonaSpeechWatchApp: App {
    @StateObject private var store = KaonaWatchStore()

    var body: some Scene {
        WindowGroup {
            WatchRootPagerView(store: store)
        }
    }
}

// MARK: - Sleek Dark Wrist Views
private struct WatchRootPagerView: View {
    @ObservedObject var store: KaonaWatchStore
    @State private var showSettingsSheet: Bool = false
    @State private var showBugSheet: Bool = false
    @State private var selectedNote: WatchNoteItem? = nil

    private var lang: WatchLanguage { store.activeLanguage }
    private var kaonaMint: Color { Color(red: 0.56, green: 0.90, blue: 0.84) }

    var body: some View {
        NavigationStack {
            TabView {
                recorderPage
                recentNotesPage
            }
            #if os(watchOS)
            .tabViewStyle(.verticalPage)
            #endif
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: { showBugSheet = true }) {
                        Image(systemName: "exclamationmark.bubble")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Color(white: 0.78))
                    }
                    .accessibilityLabel(WatchL10n.tr("bug_report", lang))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: { showSettingsSheet = true }) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(kaonaMint)
                    }
                    .accessibilityLabel(WatchL10n.tr("settings", lang))
                }
            }
            .sheet(isPresented: $showSettingsSheet) {
                WatchSettingsSheet(store: store)
            }
            .sheet(isPresented: $showBugSheet) {
                WatchBugReportSheet(store: store)
            }
            .sheet(item: $selectedNote) { note in
                WatchNoteDetailSheet(note: note)
            }
        }
        .environment(\.layoutDirection, lang.isRTL ? .rightToLeft : .leftToRight)
    }

    private var recorderPage: some View {
        ZStack {
            RadialGradient(
                colors: [
                    store.recordingState == .recording
                        ? Color(red: 0.24, green: 0.78, blue: 0.68).opacity(0.32)
                        : Color(red: 0.16, green: 0.44, blue: 0.42).opacity(0.18),
                    Color.black
                ],
                center: .center,
                startRadius: 6,
                endRadius: 115
            )
            .ignoresSafeArea()

            VStack(spacing: 6) {
                if store.recordingState == .recording {
                    Text(store.formattedTimer)
                        .font(.system(size: 15, weight: .bold, design: .monospaced))
                        .foregroundColor(kaonaMint)
                } else {
                    Text("Kaona Flow")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                }

                // Pulsing Kaona Mic Orb Button
                Button(action: {
                    store.toggleRecording()
                }) {
                    ZStack {
                        Circle()
                            .fill(kaonaMint.opacity(store.recordingState == .recording ? 0.26 : 0.10))
                            .frame(
                                width: CGFloat(74.0 + store.meterLevel * 22.0),
                                height: CGFloat(74.0 + store.meterLevel * 22.0)
                            )
                            .animation(.easeOut(duration: 0.12), value: store.meterLevel)

                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: store.recordingState == .recording
                                        ? [Color(red: 0.92, green: 0.28, blue: 0.24), Color(red: 0.72, green: 0.14, blue: 0.16)]
                                        : [Color(red: 0.62, green: 0.94, blue: 0.88), Color(red: 0.24, green: 0.62, blue: 0.58)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 64, height: 64)
                            .shadow(color: kaonaMint.opacity(0.35), radius: 8)

                        if store.recordingState == .transcribing {
                            ProgressView()
                                .tint(.black)
                        } else {
                            Image(systemName: store.recordingState == .recording ? "stop.fill" : "waveform")
                                .font(.system(size: 24, weight: .bold))
                                .foregroundColor(store.recordingState == .recording ? .white : .black)
                        }
                    }
                }
                .buttonStyle(.plain)

                if store.recordingState == .recording {
                    HStack(spacing: 3) {
                        ForEach(0..<store.meterBars.count, id: \.self) { idx in
                            let val = store.meterBars[idx]
                            Capsule()
                                .fill(kaonaMint)
                                .frame(width: 3, height: max(4, CGFloat(val * 18.0)))
                        }
                    }
                    .frame(height: 18)

                    Button(action: { store.cancelRecording() }) {
                        Text("✕")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(white: 0.75))
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(
                        store.recordingState == .transcribing
                            ? WatchL10n.tr("transcribing", lang)
                            : (!store.statusBanner.isEmpty ? store.statusBanner : WatchL10n.tr("tap_record", lang))
                    )
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(!store.statusBanner.isEmpty ? .orange : Color(white: 0.78))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 6)
                }
            }
        }
    }

    private var recentNotesPage: some View {
        List {
            Section {
                if store.notes.isEmpty {
                    Text(WatchL10n.tr("notes_empty", lang))
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.65))
                        .padding(.vertical, 8)
                } else {
                    ForEach(store.notes) { note in
                        Button(action: { selectedNote = note }) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(note.title)
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(kaonaMint)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(note.formattedShortTime)
                                        .font(.system(size: 9.5))
                                        .foregroundColor(Color(white: 0.55))
                                }
                                Text(note.content)
                                    .font(.system(size: 12))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .onDelete { offsets in
                        store.deleteNote(at: offsets)
                    }
                }
            } header: {
                HStack {
                    Text(WatchL10n.tr("notes_title", lang))
                    Spacer()
                    if !store.kaonaIdToken.isEmpty {
                        Button(action: {
                            Task { await store.pullCloudKeysAndNotes() }
                        }) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

// MARK: - Note Detail Sheet
private struct WatchNoteDetailSheet: View {
    let note: WatchNoteItem

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(note.title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))

                Text("\(note.formattedShortTime) • \(note.engine)")
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(white: 0.6))

                Divider()

                Text(note.content)
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }
}

// MARK: - Settings, iPhone WCSession Sync & Quick 6-Digit Pairing Sheet
private struct WatchSettingsSheet: View {
    @ObservedObject var store: KaonaWatchStore

    @State private var groqInput: String = ""
    @State private var emailInput: String = ""
    @State private var codeInput: String = ""
    @State private var codeSent: Bool = false
    @State private var busy: Bool = false
    @State private var feedback: String = ""

    private var lang: WatchLanguage { store.activeLanguage }
    private var kaonaMint: Color { Color(red: 0.56, green: 0.90, blue: 0.84) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                // 1. Language Selector (Automatic + 15 Official Kaona Languages)
                Picker(
                    WatchL10n.tr("language", lang),
                    selection: Binding(
                        get: { store.localePreference },
                        set: { store.updateLocalePreference($0) }
                    )
                ) {
                    Text(WatchL10n.tr("auto_lang", lang)).tag("auto")
                    ForEach(WatchLanguage.allCases) { item in
                        Text(item.nativeLabel).tag(item.rawValue)
                    }
                }

                // 2. iPhone Companion Sync
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.isPhoneReachable ? WatchL10n.tr("iphone_ready", lang) : WatchL10n.tr("standalone", lang))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(store.isPhoneReachable ? kaonaMint : Color(white: 0.68))

                    Button(action: { store.triggerPhoneSync() }) {
                        HStack {
                            Image(systemName: "iphone.radiowaves.left.and.right")
                            Text(WatchL10n.tr("sync_iphone", lang))
                        }
                        .font(.system(size: 12, weight: .semibold))
                    }
                }

                Divider()

                // 3. Quick Pairing via Kaona ID 6-Digit Code
                Text(WatchL10n.tr("pair_title", lang))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(kaonaMint)

                TextField(WatchL10n.tr("email_prompt", lang), text: $emailInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                if !codeSent {
                    Button(action: {
                        Task {
                            busy = true
                            defer { busy = false }
                            do {
                                try await store.requestPairingCode(email: emailInput)
                                codeSent = true
                                feedback = "✓"
                            } catch {
                                feedback = error.localizedDescription
                            }
                        }
                    }) {
                        Text(busy ? "…" : WatchL10n.tr("send_code", lang))
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .disabled(busy || !emailInput.contains("@"))
                } else {
                    TextField(WatchL10n.tr("code_prompt", lang), text: $codeInput)
                        .autocorrectionDisabled(true)

                    Button(action: {
                        Task {
                            busy = true
                            defer { busy = false }
                            do {
                                try await store.verifyPairingCode(email: emailInput, code: codeInput)
                                groqInput = store.groqApiKey
                                feedback = WatchL10n.tr("saved", lang)
                            } catch {
                                feedback = error.localizedDescription
                            }
                        }
                    }) {
                        Text(busy ? "…" : WatchL10n.tr("verify_code", lang))
                            .font(.system(size: 12, weight: .bold))
                    }
                    .disabled(busy || codeInput.count < 4)
                }

                Divider()

                // 4. Direct Groq Key Entry
                SecureField(WatchL10n.tr("groq_key", lang), text: $groqInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)

                Button(action: {
                    store.saveApiKeys(groq: groqInput)
                    feedback = WatchL10n.tr("saved", lang)
                }) {
                    Text(WatchL10n.tr("save", lang))
                        .font(.system(size: 12, weight: .bold))
                }

                if !feedback.isEmpty {
                    Text(feedback)
                        .font(.system(size: 11))
                        .foregroundColor(kaonaMint)
                }

                // Discreet Bug Report Link right inside Settings as well
                Divider()
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .onAppear {
            groqInput = store.groqApiKey
            emailInput = store.kaonaEmail
        }
    }
}

// MARK: - Secure Bug Report Sheet (-> <relay>/api/kaona-os/bug-report)
private struct WatchBugReportSheet: View {
    @ObservedObject var store: KaonaWatchStore
    @Environment(\.dismiss) private var dismiss

    @State private var category: String = "bug"
    @State private var message: String = ""
    @State private var contact: String = ""
    @State private var sending: Bool = false
    @State private var sent: Bool = false

    private var lang: WatchLanguage { store.activeLanguage }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text(WatchL10n.tr("bug_report", lang))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))

                Picker("Category", selection: $category) {
                    Text("Bug").tag("bug")
                    Text("Crash").tag("crash")
                    Text("UI").tag("ui")
                    Text("Speed").tag("performance")
                    Text("Other").tag("other")
                }

                TextField(WatchL10n.tr("bug_desc", lang), text: $message)
                TextField(WatchL10n.tr("bug_contact", lang), text: $contact)
                    .textInputAutocapitalization(.never)

                Button(action: {
                    Task {
                        sending = true
                        defer { sending = false }
                        do {
                            try await store.submitBugReport(category: category, message: message, contact: contact)
                            sent = true
                            try? await Task.sleep(nanoseconds: 900_000_000)
                            dismiss()
                        } catch {}
                    }
                }) {
                    Text(sent ? WatchL10n.tr("bug_sent", lang) : (sending ? "…" : WatchL10n.tr("bug_send", lang)))
                        .font(.system(size: 12, weight: .bold))
                }
                .disabled(sending || message.trimmingCharacters(in: .whitespacesAndNewlines).count < 8)
            }
            .padding(.horizontal, 6)
        }
    }
}
