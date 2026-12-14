import AVFoundation
import Combine
import Foundation
import Network
import Speech
import SwiftUI
#if canImport(Translation)
import Translation
#endif

// MARK: - Offline policy (strict mode + connectivity)

/// The app's view of the offline state, for the interface (toggle, banners).
/// - `strictMode`: the user asked for ZERO network calls (travel, privacy). Stored in the shared
///   Keychain (the app has no app group: `sharedDefaults` stays in this process) so that
///   `KaonaNetworkGate` (Shared/, the one door every request goes through, in the app, the keyboard
///   and the share extension) enforces it everywhere. `sharedDefaults` keeps a copy for the fallback.
/// - `isNetworkReachable`: live connectivity (airplane mode, no signal...).
@MainActor
public final class KaonaOfflinePolicy: ObservableObject {
    public static let shared = KaonaOfflinePolicy()

    private static let strictKey = KaonaNetworkGate.strictModeKey

    @Published public var strictMode: Bool {
        didSet { Self.persistStrictMode(strictMode) }
    }
    @Published public private(set) var isNetworkReachable: Bool = true

    private let monitor = NWPathMonitor()

    /// Writes the flag where the keyboard and the share extension can read it (shared Keychain),
    /// plus the app's own defaults.
    private static func persistStrictMode(_ on: Bool) {
        KaonaSharedConfig.setSharedKeychainString(
            on ? KaonaNetworkGate.strictOnValue : KaonaNetworkGate.strictOffValue,
            forKey: strictKey
        )
        KaonaSharedConfig.sharedDefaults.set(on, forKey: strictKey)
    }

    private init() {
        // Reads the Keychain first, falls back to a value saved before it existed, then copies the
        // result to the Keychain once (didSet does not run in init) so the extensions see it too.
        let initial = KaonaNetworkGate.isStrictMode
        self.strictMode = initial
        Self.persistStrictMode(initial)
        monitor.pathUpdateHandler = { [weak self] path in
            let ok = (path.status == .satisfied)
            Task { @MainActor [weak self] in
                self?.isNetworkReachable = ok
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
    }

    /// `false` in strict mode or when the device is offline: callers must skip every online request.
    public var allowsNetwork: Bool {
        !strictMode && isNetworkReachable
    }
}

// MARK: - Strings (fr / en; other languages fall back to English)

enum KaonaOfflineL10n {
    private static let strings: [KaonaUILanguage: [String: String]] = [
        .en: [
            "title": "Offline packs",
            "strict.title": "Strict no-network mode",
            "strict.desc": "No online request from the app, the keyboard or the share extension, home PC included: dictation and translation run on this iPhone, or are refused. Anything waiting to sync (home PC, Kaona account) is sent once you turn it off. Only packs you download yourself go through iOS. The Apple Watch is not covered.",
            "mine": "Your language",
            "ready": "Ready offline",
            "dictation": "Dictation",
            "translation": "Translation",
            "ok": "Installed",
            "missing": "Not installed",
            "unsupported": "Not available",
            "os18": "Needs iOS 18",
            "download": "Download",
            "downloading": "Downloading…",
            "size_note": "iOS shows the download size before it asks you to confirm.",
            "remove_note": "To free space, remove a language in the iOS Translate settings. Dictation languages are managed by iOS.",
            "banner.no_pack": "Offline: translation pack not installed for this language",
            "banner.get_pack": "No translation on this iPhone for this language: download the pack in Offline packs (or add a Groq or Gemini key).",
            "banner.no_dictation": "Offline: dictation not installed for this language",
            "close": "Done",
            "open": "Offline"
        ],
        .fr: [
            "title": "Packs hors ligne",
            "strict.title": "Mode sans réseau strict",
            "strict.desc": "Aucune requête en ligne depuis l'app, le clavier et le partage, PC maison compris : la dictée et la traduction se font sur cet iPhone, sinon elles sont refusées. Ce qui attend une synchronisation (PC maison, compte Kaona) partira quand tu le désactiveras. Seuls les packs que tu télécharges toi-même passent par iOS. L'Apple Watch n'est pas concernée.",
            "mine": "Ta langue",
            "ready": "Prêt hors ligne",
            "dictation": "Dictée",
            "translation": "Traduction",
            "ok": "Installée",
            "missing": "Non installée",
            "unsupported": "Indisponible",
            "os18": "Nécessite iOS 18",
            "download": "Télécharger",
            "downloading": "Téléchargement…",
            "size_note": "iOS affiche la taille du téléchargement avant de te demander de confirmer.",
            "remove_note": "Pour libérer de la place, supprime une langue dans les réglages iOS de Traduire. Les langues de dictée sont gérées par iOS.",
            "banner.no_pack": "Hors ligne : pack de traduction non installé pour cette langue",
            "banner.get_pack": "Pas de traduction sur cet iPhone pour cette langue : télécharge le pack dans Packs hors ligne (ou ajoute une clé Groq ou Gemini).",
            "banner.no_dictation": "Hors ligne : dictée non installée pour cette langue",
            "close": "Terminé",
            "open": "Hors ligne"
        ]
    ]

    static func tr(_ key: String, _ lang: KaonaUILanguage) -> String {
        strings[lang]?[key] ?? strings[.en]?[key] ?? key
    }
}

// MARK: - On-device translation (Apple Translation framework, iOS 18+)

public enum KaonaOfflinePackState: Sendable {
    case ready
    case needsDownload
    case unsupported
    case unavailableOS
    case unknown
}

public enum KaonaOfflineHostRole: Sendable {
    /// Hidden host living in the Translate tab: runs translations.
    case translate
    /// Host living in the "Offline packs" sheet: runs downloads (system sheet is presented from there).
    case prepare
}

struct KaonaOfflineJob: Equatable, Sendable {
    let id: UUID
    let role: KaonaOfflineHostRole
    let text: String?
    let source: Locale.Language?
    let target: Locale.Language
}

@MainActor
public final class KaonaOfflineTranslator: ObservableObject {
    public static let shared = KaonaOfflineTranslator()

    @Published private(set) var activeJob: KaonaOfflineJob?
    private var queue: [KaonaOfflineJob] = []
    private var continuations: [UUID: CheckedContinuation<String?, Never>] = [:]

    private init() {}

    // MARK: Language mapping

    nonisolated static func language(for lang: KaonaUILanguage) -> Locale.Language {
        switch lang {
        case .zh: return Locale.Language(identifier: "zh-Hans")
        case .pt: return Locale.Language(identifier: "pt-BR")
        case .en: return Locale.Language(identifier: "en-US")
        default: return Locale.Language(identifier: lang.rawValue)
        }
    }

    // MARK: Availability

    public var isFrameworkAvailable: Bool {
        #if canImport(Translation)
        if #available(iOS 18.0, *) { return true }
        #endif
        return false
    }

    /// Whether `from -> to` is installed and can run with no network.
    public func packState(from: KaonaUILanguage, to: KaonaUILanguage) async -> KaonaOfflinePackState {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            let status = await LanguageAvailability().status(
                from: Self.language(for: from),
                to: Self.language(for: to)
            )
            switch status {
            case .installed: return .ready
            case .supported: return .needsDownload
            case .unsupported: return .unsupported
            @unknown default: return .unknown
            }
        }
        #endif
        return .unavailableOS
    }

    /// Dictation can run fully on the device for this language.
    public nonisolated static func dictationWorksOnDevice(_ lang: KaonaUILanguage) -> Bool {
        SFSpeechRecognizer(locale: Locale(identifier: lang.primarySpeechLocale))?.supportsOnDeviceRecognition ?? false
    }

    // MARK: Translate / prepare

    /// Translates on the device. Returns `nil` when the pack is not installed, the source is unknown
    /// (we never let iOS pop a download prompt in the middle of a conversation) or anything fails.
    public func translate(_ text: String, from: KaonaUILanguage?, to: KaonaUILanguage) async -> String? {
        guard let from = from, from != to else { return nil }
        let state = await packState(from: from, to: to)
        guard state == .ready else { return nil }
        let result = await enqueue(
            role: .translate,
            text: text,
            source: Self.language(for: from),
            target: Self.language(for: to),
            timeout: 12
        )
        guard let out = result?.trimmingCharacters(in: .whitespacesAndNewlines), !out.isEmpty else { return nil }
        return out
    }

    /// Asks iOS to download the pair (system confirmation sheet). Needs a `.prepare` host on screen.
    public func prepare(from: KaonaUILanguage, to: KaonaUILanguage) async -> Bool {
        let result = await enqueue(
            role: .prepare,
            text: nil,
            source: Self.language(for: from),
            target: Self.language(for: to),
            timeout: 600
        )
        return result != nil
    }

    private func enqueue(
        role: KaonaOfflineHostRole,
        text: String?,
        source: Locale.Language?,
        target: Locale.Language,
        timeout: TimeInterval
    ) async -> String? {
        let job = KaonaOfflineJob(id: UUID(), role: role, text: text, source: source, target: target)
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            continuations[job.id] = cont
            queue.append(job)
            pump()
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                self?.finish(id: job.id, result: nil)
            }
        }
    }

    private func pump() {
        guard activeJob == nil, !queue.isEmpty else { return }
        activeJob = queue.removeFirst()
    }

    func currentJob(for role: KaonaOfflineHostRole) -> KaonaOfflineJob? {
        guard let job = activeJob, job.role == role else { return nil }
        return job
    }

    /// Resumes the waiting caller exactly once (host result, or timeout).
    func finish(id: UUID, result: String?) {
        guard let cont = continuations.removeValue(forKey: id) else { return }
        if activeJob?.id == id { activeJob = nil }
        queue.removeAll { $0.id == id }
        cont.resume(returning: result)
        pump()
    }
}

// MARK: - Hidden SwiftUI host (Translation sessions only exist inside a view)

#if canImport(Translation)
@available(iOS 18.0, *)
private struct KaonaOfflineTranslationHostImpl: View {
    let role: KaonaOfflineHostRole
    @ObservedObject private var translator = KaonaOfflineTranslator.shared
    @State private var configuration: TranslationSession.Configuration?
    @State private var handledJobID: UUID?

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .allowsHitTesting(false)
            .translationTask(configuration) { [role] session in
                guard let job = await KaonaOfflineTranslator.shared.currentJob(for: role) else { return }
                if let text = job.text {
                    do {
                        let response = try await session.translate(text)
                        await KaonaOfflineTranslator.shared.finish(id: job.id, result: response.targetText)
                    } catch {
                        await KaonaOfflineTranslator.shared.finish(id: job.id, result: nil)
                    }
                } else {
                    do {
                        try await session.prepareTranslation()
                        await KaonaOfflineTranslator.shared.finish(id: job.id, result: "ok")
                    } catch {
                        await KaonaOfflineTranslator.shared.finish(id: job.id, result: nil)
                    }
                }
            }
            .onAppear { claimIfNeeded() }
            .onChange(of: translator.activeJob) { _, _ in claimIfNeeded() }
    }

    private func claimIfNeeded() {
        guard let job = translator.activeJob, job.role == role, handledJobID != job.id else { return }
        handledJobID = job.id
        if var current = configuration, current.source == job.source, current.target == job.target {
            current.invalidate()
            configuration = current
        } else {
            configuration = TranslationSession.Configuration(source: job.source, target: job.target)
        }
    }
}
#endif

/// Add once as `.background(KaonaOfflineTranslationHost(role: .translate))` in the Translate tab,
/// and once with `.prepare` in the packs sheet. Renders nothing below iOS 18.
public struct KaonaOfflineTranslationHost: View {
    let role: KaonaOfflineHostRole

    public init(role: KaonaOfflineHostRole) {
        self.role = role
    }

    public var body: some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            KaonaOfflineTranslationHostImpl(role: role)
        } else {
            EmptyView()
        }
        #else
        EmptyView()
        #endif
    }
}

// MARK: - "Offline packs" screen

public struct KaonaOfflinePacksView: View {
    @ObservedObject private var policy = KaonaOfflinePolicy.shared
    @ObservedObject private var manager = KaonaTranslateManager.shared
    @ObservedObject private var daemon = FlowAudioDaemon.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @State private var states: [KaonaUILanguage: KaonaOfflinePackState] = [:]
    @State private var dictation: [KaonaUILanguage: Bool] = [:]
    @State private var downloading: Set<KaonaUILanguage> = []

    private var lang: KaonaUILanguage { daemon.uiLanguage }
    private var mine: KaonaUILanguage { manager.myLang }
    private let mint = Color(red: 0.56, green: 0.90, blue: 0.84)

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(isOn: $policy.strictMode) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(KaonaOfflineL10n.tr("strict.title", lang))
                                .font(.system(size: 15, weight: .semibold))
                            Text(KaonaOfflineL10n.tr("strict.desc", lang))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }
                    .tint(mint)
                }

                Section(header: Text(KaonaOfflineL10n.tr("mine", lang))) {
                    HStack {
                        Text(mine.nativeLabel)
                        Spacer()
                        pill(
                            KaonaOfflineL10n.tr("dictation", lang),
                            ok: dictation[mine] ?? false
                        )
                    }
                }

                Section(footer: Text(KaonaOfflineL10n.tr("size_note", lang) + "\n" + KaonaOfflineL10n.tr("remove_note", lang))) {
                    ForEach(KaonaUILanguage.allCases.filter { $0 != mine }) { item in
                        row(for: item)
                    }
                }
            }
            .navigationTitle(KaonaOfflineL10n.tr("title", lang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(KaonaOfflineL10n.tr("close", lang)) { dismiss() }
                }
            }
        }
        .background(KaonaOfflineTranslationHost(role: .prepare))
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .onChange(of: manager.myLang) { _, _ in
            Task { await refresh() }
        }
    }

    @ViewBuilder
    private func row(for item: KaonaUILanguage) -> some View {
        let state = states[item] ?? .unknown
        let dictOK = dictation[item] ?? false
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.nativeLabel)
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                if state == .ready && dictOK {
                    Label(KaonaOfflineL10n.tr("ready", lang), systemImage: "checkmark.seal.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(mint))
                }
            }
            HStack(spacing: 8) {
                pill(KaonaOfflineL10n.tr("translation", lang), ok: state == .ready, text: stateText(state))
                pill(KaonaOfflineL10n.tr("dictation", lang), ok: dictOK)
                Spacer()
                if state == .needsDownload {
                    if downloading.contains(item) {
                        ProgressView()
                    } else {
                        Button(KaonaOfflineL10n.tr("download", lang)) {
                            Task { await download(item) }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(mint)
                        .foregroundColor(.black)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func stateText(_ state: KaonaOfflinePackState) -> String {
        switch state {
        case .ready: return KaonaOfflineL10n.tr("ok", lang)
        case .needsDownload: return KaonaOfflineL10n.tr("missing", lang)
        case .unsupported, .unknown: return KaonaOfflineL10n.tr("unsupported", lang)
        case .unavailableOS: return KaonaOfflineL10n.tr("os18", lang)
        }
    }

    private func pill(_ title: String, ok: Bool, text: String? = nil) -> some View {
        let label = text ?? (ok ? KaonaOfflineL10n.tr("ok", lang) : KaonaOfflineL10n.tr("missing", lang))
        return HStack(spacing: 4) {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle.dashed")
            Text("\(title) · \(label)")
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundColor(ok ? mint : .secondary)
    }

    private func refresh() async {
        var newStates: [KaonaUILanguage: KaonaOfflinePackState] = [:]
        var newDictation: [KaonaUILanguage: Bool] = [:]
        for item in KaonaUILanguage.allCases {
            newDictation[item] = KaonaOfflineTranslator.dictationWorksOnDevice(item)
            if item != mine {
                newStates[item] = await KaonaOfflineTranslator.shared.packState(from: mine, to: item)
            }
        }
        states = newStates
        dictation = newDictation
    }

    private func download(_ item: KaonaUILanguage) async {
        downloading.insert(item)
        _ = await KaonaOfflineTranslator.shared.prepare(from: mine, to: item)
        downloading.remove(item)
        await refresh()
    }
}
