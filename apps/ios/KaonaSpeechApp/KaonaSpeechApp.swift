import SwiftUI
import AppIntents
import AVFoundation
import PhotosUI
import Speech
import UIKit

// MARK: - iPhone 16 Pro Max Action Button & Siri Shortcuts AppIntents
@available(iOS 16.0, *)
struct KaonaToggleDictationIntent: AppIntent {
    static var title: LocalizedStringResource = "Dictate with Kaona Flow"
    static var description = IntentDescription("Starts or finishes a Kaona Flow voice dictation (Action Button, Back Tap, or Shortcuts).")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let daemon = FlowAudioDaemon.shared
        if !daemon.isDaemonRunning {
            daemon.startBackgroundFlowSession()
        }
        daemon.toggleRecording(asVoiceNote: false)
        let lang = daemon.uiLanguage
        let msg = daemon.state == "listening"
            ? KaonaL10n.speakNowPrompt(lang)
            : KaonaL10n.aiCleanupPrompt(lang)
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

@available(iOS 16.0, *)
struct KaonaVoiceNoteIntent: AppIntent {
    static var title: LocalizedStringResource = "New Voice Note in Kaona Flow"
    static var description = IntentDescription("Dictates and saves a quick Voice Note synced via Kaona ID.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let daemon = FlowAudioDaemon.shared
        if !daemon.isDaemonRunning {
            daemon.startBackgroundFlowSession()
        }
        daemon.toggleRecording(asVoiceNote: true)
        let lang = daemon.uiLanguage
        let msg = daemon.state == "listening"
            ? KaonaL10n.speakNowPrompt(lang)
            : KaonaL10n.aiCleanupPrompt(lang)
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

@available(iOS 16.0, *)
struct KaonaAskAssistantIntent: AppIntent {
    static var title: LocalizedStringResource = "Ask Kaona (Voice Agent)"
    static var description = IntentDescription("Triggers the 'Dis Kaona / Hey Kaona' voice agent to create calendar events, reminders, notes, translations, or PC tasks.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 0)
        KaonaAssistantAgent.shared.startVoicePrompt()
        let lang = FlowAudioDaemon.shared.uiLanguage
        let msg = lang == .fr ? "Je t’écoute, que puis-je faire ?" : "Listening, how can I help?"
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

@available(iOS 16.0, *)
struct KaonaPromptArchitectIntent: AppIntent {
    static var title: LocalizedStringResource = "Prompt Architect Mobile (Claude Code / Antigravity)"
    static var description = IntentDescription("Opens Kaona Prompt Architect in continuous street brain-dump mode to structure and inject a prompt into Antigravity or Claude Code on your PC.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 0)
        NotificationCenter.default.post(name: .kaonaOpenPromptArchitect, object: true)
        let lang = FlowAudioDaemon.shared.uiLanguage
        let msg = lang == .fr ? "Mode Prompt Architect prêt — flux de pensée libre activé." : "Prompt Architect ready — free-flow voice capture armed."
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

@available(iOS 16.0, *)
struct KaonaTimeMachineShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "Catch Last 30s (Kaona Time-Machine)"
    static var description = IntentDescription("Retroactively captures and transcribes the last 30–60 seconds from the circular RAM ring buffer into your Voice Notes and Clipboard.")
    static var openAppWhenRun: Bool = false

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let daemon = FlowAudioDaemon.shared
        let lang = daemon.uiLanguage
        if let text = await daemon.captureTimeMachineRetroactive(injectToKeyboard: true), !text.isEmpty {
            return .result(dialog: IntentDialog(stringLiteral: text))
        }
        let msg = lang == .fr
            ? "Aucune audio récente en mémoire (active d’abord le Mode Balade Time-Machine)."
            : "No recent audio buffered in RAM (arm Walk Time-Machine mode first)."
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

@available(iOS 16.0, *)
enum KaonaHostAppChoice: String, AppEnum {
    case claude = "claude"
    case messages = "messages"
    case discord = "discord"
    case whatsapp = "whatsapp"
    case telegram = "telegram"
    case messenger = "messenger"
    case mail = "mail"
    case gmail = "gmail"
    case outlook = "outlook"
    case slack = "slack"
    case notion = "notion"
    case notes = "notes"
    case chatgpt = "chatgpt"
    case instagram = "instagram"
    case chrome = "chrome"
    case pokemongo = "pokemongo"

    static var typeDisplayRepresentation: TypeDisplayRepresentation = "Host App"

    static var caseDisplayRepresentations: [KaonaHostAppChoice: DisplayRepresentation] = [
        .claude: "Claude",
        .messages: "Messages",
        .discord: "Discord",
        .whatsapp: "WhatsApp",
        .telegram: "Telegram",
        .messenger: "Messenger",
        .mail: "Mail",
        .gmail: "Gmail",
        .outlook: "Outlook",
        .slack: "Slack",
        .notion: "Notion",
        .notes: "Notes",
        .chatgpt: "ChatGPT",
        .instagram: "Instagram",
        .chrome: "Chrome",
        .pokemongo: "Pokémon GO"
    ]
}

@available(iOS 16.0, *)
struct KaonaRememberHostAppIntent: AppIntent {
    static var title: LocalizedStringResource = "Remember Active App for Auto-Return"
    static var description = IntentDescription("Silently records the foreground app in Kaona Flow so any Cold-Start keyboard dictation bounces right back to that app automatically.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Opened App")
    var app: KaonaHostAppChoice

    @MainActor
    func perform() async throws -> some IntentResult {
        KaonaSharedConfig.recordForegroundHostApp(id: app.rawValue)
        return .result()
    }
}

@available(iOS 16.0, *)
struct KaonaTrackOpenedAppIntent: AppIntent {
    static var title: LocalizedStringResource = "Track Opened App Dynamically (Shortcut Input)"
    static var description = IntentDescription("Pass 'Shortcut Input' in a single multi-app iOS Personal Automation ('App -> Is Opened -> Run Immediately') so Kaona Flow always knows the exact previous app to bounce back to.")
    static var openAppWhenRun: Bool = false

    @Parameter(title: "Opened App Name (Shortcut Input)")
    var appName: String

    @MainActor
    func perform() async throws -> some IntentResult {
        KaonaSharedConfig.recordForegroundHostApp(id: appName)
        return .result()
    }
}

@available(iOS 16.0, *)
struct KaonaShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: KaonaToggleDictationIntent(),
            phrases: [
                "Dictate with \(.applicationName)",
                "Dicter avec \(.applicationName)"
            ],
            shortTitle: "Dictate (Kaona)",
            systemImageName: "waveform.circle.fill"
        )
        AppShortcut(
            intent: KaonaTimeMachineShortcutIntent(),
            phrases: [
                "Catch last 30 seconds with \(.applicationName)",
                "Rattraper avec \(.applicationName)"
            ],
            shortTitle: "Time-Machine -30s",
            systemImageName: "gobackward.30"
        )
        AppShortcut(
            intent: KaonaPromptArchitectIntent(),
            phrases: [
                "Prompt Architect with \(.applicationName)",
                "Architecte prompt \(.applicationName)"
            ],
            shortTitle: "Prompt Architect",
            systemImageName: "terminal.fill"
        )
        AppShortcut(
            intent: KaonaAskAssistantIntent(),
            phrases: [
                "Ask \(.applicationName)",
                "Hey \(.applicationName)",
                "Demander à \(.applicationName)"
            ],
            shortTitle: "Dis Kaona",
            systemImageName: "waveform.badge.sparkles"
        )
        AppShortcut(
            intent: KaonaVoiceNoteIntent(),
            phrases: [
                "Voice note with \(.applicationName)",
                "Note vocale avec \(.applicationName)"
            ],
            shortTitle: "Voice Note",
            systemImageName: "note.text.badge.plus"
        )
    }
}

private extension Notification.Name {
    static let kaonaSelectDashboardTab = Notification.Name("fr.lucasmoreau.kaonaspeech.selectDashboardTab")
    static let kaonaSelectNotesSubMode = Notification.Name("fr.lucasmoreau.kaonaspeech.selectNotesSubMode")
    static let kaonaOpenPromptArchitect = Notification.Name("fr.lucasmoreau.kaonaspeech.openPromptArchitect")
    static let kaonaOpenClipboardVault = Notification.Name("fr.lucasmoreau.kaonaspeech.openClipboardVault")
}

// MARK: - Main App
public struct KaonaPendingPairing: Identifiable {
    public let id = UUID()
    public let host: String
    public let port: String
    public let psk: String
    public let pcName: String
}

@main
struct KaonaSpeechApp: App {
    @StateObject private var daemon = FlowAudioDaemon.shared
    @State private var pendingPairing: KaonaPendingPairing? = nil
    /// Lien d'appairage v3 en attente de confirmation et du code affiché sur le PC.
    @State private var pendingPairingV3: KaonaGatewayPairingV3.Link? = nil
    /// Lien à l'ancien format refusé, car un appairage v3 existe.
    @State private var legacyPairingBlocked: Bool = false

    private func isPrivateOrTailscaleHost(_ rawHost: String) -> Bool {
        KaonaGatewayPairingV3.isPrivateOrTailscaleHost(rawHost)
    }

    /// `kaonaspeech://pair` : v3 (`v=3`, TLS épinglé, code saisi) ou ancien format v2 (`psk`).
    /// Un lien v3 ne retombe jamais sur le chemin v2.
    private func handlePairLink(_ url: URL) {
        guard let comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        // Une clé en double (`host=a&host=b`) faisait planter
        // uniqueKeysWithValues ; on garde la première valeur.
        let q = Dictionary((comps.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        }, uniquingKeysWith: { first, _ in first })

        let version = q["v"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if version == "3" {
            if let link = KaonaGatewayPairingV3.parseLink(q) {
                pendingPairingV3 = link
            }
            return
        }
        guard version == nil || version == "2" else { return }
        // Tant qu'un appairage v3 (TLS épinglé) existe, un lien à l'ancien format
        // (HTTP clair, psk) est refusé ; sinon un lien reçu d'ailleurs rétrograderait en silence.
        // Pour revenir à l'ancien format : « Oublier ce PC » dans les réglages, puis le lien.
        if KaonaSharedConfig.hasV3Pairing {
            legacyPairingBlocked = true
            return
        }

        // Format v2: Secret must be in `psk`, host must be private/mesh-VPN,
        // and confirmation alert must be displayed before applying.
        // L'hôte ne contient que des caractères de nom ou d'IPv4, et le
        // port est un entier. Sinon `host=evil.com/a.local` ou `port=1@evil.com`
        // passaient le contrôle et envoyaient dictées et secret vers un autre serveur.
        if let host = q["host"], KaonaGatewayPairingV3.hasSafeHostCharacters(host),
           let token = q["psk"], !token.isEmpty,
           isPrivateOrTailscaleHost(host),
           let portNum = Int(q["port"] ?? "18766"), (1...65535).contains(portNum) {
            let port = String(portNum)
            let pc = q["pc"] ?? q["name"] ?? "PC"
            pendingPairing = KaonaPendingPairing(host: host, port: port, psk: token, pcName: pc)
        }
    }

    var body: some Scene {
        WindowGroup {
            KaonaSpeechDashboardView()
                .environmentObject(daemon)
                .environment(\.layoutDirection, daemon.uiLanguage.isRTL ? .rightToLeft : .leftToRight)
                .preferredColorScheme(.dark)
                .alert(item: $pendingPairing) { pairing in
                    let isFr = (daemon.uiLanguage == .fr)
                    let title = isFr ? "Appairer avec un ordinateur ?" : "Pair with Computer?"
                    let msg = isFr
                        ? "Nom : \(pairing.pcName)\nAdresse : \(pairing.host):\(pairing.port)\n\nConfirmez-vous l'appairage ? Vos futures dictées audio seront transmises à cet ordinateur."
                        : "Name: \(pairing.pcName)\nAddress: \(pairing.host):\(pairing.port)\n\nDo you want to pair with this PC? Your future voice dictations will be routed to it."
                    let btnText = isFr ? "Appairer" : "Pair"
                    return Alert(
                        title: Text(title),
                        message: Text(msg),
                        primaryButton: .default(Text(btnText), action: {
                            // Jamais par-dessus un appairage v3 (contrôlé encore ici, au
                            // moment d'appliquer).
                            if KaonaSharedConfig.hasV3Pairing {
                                legacyPairingBlocked = true
                                return
                            }
                            let endpoint = "http://\(pairing.host):\(pairing.port)"
                            KaonaSharedConfig.engineBaseURL = endpoint
                            KaonaSharedConfig.mobileEngineToken = pairing.psk
                            KaonaSharedConfig.pairedPcName = pairing.pcName
                            KaonaSharedConfig.useHomePcWhenAvailable = true
                            daemon.probePcReachabilityInBackground(force: true)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
                        }),
                        secondaryButton: .cancel()
                    )
                }
                .alert(
                    daemon.uiLanguage == .fr ? "Lien d'appairage refusé" : "Pairing link refused",
                    isPresented: $legacyPairingBlocked
                ) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text(daemon.uiLanguage == .fr
                        ? "Cet iPhone est appairé en connexion chiffrée : un lien à l'ancien format (HTTP non chiffré) est refusé. Pour l'utiliser quand même, touche d'abord « Oublier ce PC » dans les réglages."
                        : "This iPhone is paired over an encrypted connection: an old-format link (unencrypted HTTP) is refused. To use one anyway, first tap \"Forget this PC\" in Settings.")
                }
                .sheet(item: $pendingPairingV3) { link in
                    KaonaGatewayPairingV3Sheet(
                        link: link,
                        isFr: daemon.uiLanguage == .fr,
                        onPaired: {
                            pendingPairingV3 = nil
                            daemon.probePcReachabilityInBackground(force: true)
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
                        },
                        onCancel: { pendingPairingV3 = nil }
                    )
                }
                .onOpenURL { url in
                    switch url.host {
                    case "start-flow-session":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 0)
                        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                        let isAutoHop = comps?.queryItems?.contains(where: { $0.name == "autohop" && $0.value == "1" }) ?? false
                        let hostHint = comps?.queryItems?.first(where: { $0.name == "host" })?.value
                        daemon.handleAutoHopColdStartURL(isAutoHop: isAutoHop, hostHint: hostHint)
                    case "translate":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 1)
                    case "conference", "meeting":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 2)
                    case "ask-kaona":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 0)
                        KaonaAssistantAgent.shared.startVoicePrompt()
                    case "new-voice-note":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 3)
                        NotificationCenter.default.post(name: .kaonaSelectNotesSubMode, object: 0)
                        daemon.startBackgroundFlowSession()
                        if daemon.state != "listening" && daemon.state != "processing" {
                            daemon.toggleRecording(asVoiceNote: true)
                        }
                    case "open-notes":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 3)
                        NotificationCenter.default.post(name: .kaonaSelectNotesSubMode, object: 0)
                        daemon.ingestExtensionAddedNotes()
                    case "memory", "ask-memory":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 3)
                        NotificationCenter.default.post(name: .kaonaSelectNotesSubMode, object: 2)
                    case "prompt-architect", "architect":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 0)
                        NotificationCenter.default.post(name: .kaonaOpenPromptArchitect, object: true)
                    case "clipboard-vault", "clipboard", "vault":
                        NotificationCenter.default.post(name: .kaonaSelectDashboardTab, object: 0)
                        NotificationCenter.default.post(name: .kaonaOpenClipboardVault, object: url.host == "vault" ? 2 : 0)
                    case "unlock-vault":
                        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                        let isAutoHop = comps?.queryItems?.contains(where: { $0.name == "autohop" && $0.value == "1" }) ?? false
                        let hostHint = comps?.queryItems?.first(where: { $0.name == "host" })?.value
                        Task { @MainActor in
                            let reason = daemon.uiLanguage == .fr
                                ? "Déverrouiller le Coffre Express Kaona"
                                : "Unlock Kaona Express Vault"
                            let res = await KaonaClipboardVaultStore.authenticateVaultWithBiometrics(reason: reason)
                            if res.success {
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                if isAutoHop, let hint = hostHint, hint != "__none__",
                                   let target = KaonaHostAppTarget.target(for: hint),
                                   let targetURL = target.launchURL {
                                    await UIApplication.shared.open(targetURL)
                                } else {
                                    NotificationCenter.default.post(name: .kaonaOpenClipboardVault, object: 2)
                                }
                            } else {
                                NotificationCenter.default.post(name: .kaonaOpenClipboardVault, object: 2)
                            }
                        }
                    case "pair":
                        handlePairLink(url)
                    default:
                        break
                    }
                }
                .onAppear {
                    // Creating the policy copies the strict no-network flag to the shared Keychain,
                    // where the keyboard and the share extension read it (no app group).
                    _ = KaonaOfflinePolicy.shared
                    daemon.requestPermissionsAndStartSession()
                }
        }
    }
}

// MARK: - Appairage v3 : confirmation + code affiché sur le PC
/// Montre le nom du PC et son adresse, demande un groupe de l'empreinte et le code à 8 chiffres
/// affichés sur le PC, puis inscrit l'appareil en TLS épinglé sur l'empreinte du lien.
/// L'empreinte du lien n'est pas affichée (l'utilisateur la recopierait) ; le groupe
/// demandé est tiré au hasard et comparé au lien avant tout envoi.
/// En cas de refus, le texte `detail` du PC s'affiche et l'utilisateur peut réessayer.
struct KaonaGatewayPairingV3Sheet: View {
    let link: KaonaGatewayPairingV3.Link
    let isFr: Bool
    let onPaired: () -> Void
    let onCancel: () -> Void

    @State private var code: String = ""
    @State private var fingerprintGroupInput: String = ""
    @State private var fingerprintGroup: Int = KaonaGatewayPairingV3.randomFingerprintGroup()
    @State private var busy: Bool = false
    @State private var errorText: String? = nil

    private var digitsCount: Int {
        code.filter { $0.isASCII && $0.isNumber }.count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(isFr ? "Nom" : "Name", value: link.pcName)
                    LabeledContent(isFr ? "Adresse" : "Address", value: "\(link.host):\(link.port)")
                } footer: {
                    Text(isFr
                        ? "Tes futures dictées seront transmises à cet ordinateur, en connexion chiffrée."
                        : "Your future dictations will be sent to this computer over an encrypted connection.")
                }

                Section {
                    TextField(isFr ? "Groupe n° \(fingerprintGroup + 1)" : "Group no. \(fingerprintGroup + 1)", text: $fingerprintGroupInput)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.title3, design: .monospaced))
                        .disabled(busy)
                } header: {
                    Text(isFr ? "Empreinte affichée sur le PC" : "Fingerprint shown on the PC")
                } footer: {
                    Text(isFr
                        ? "Sur le PC, l'empreinte du certificat s'affiche en 4 groupes de 4 caractères. Saisis le groupe n° \(fingerprintGroup + 1)."
                        : "On the PC, the certificate fingerprint is shown as 4 groups of 4 characters. Type group no. \(fingerprintGroup + 1).")
                }

                Section {
                    TextField(isFr ? "Code affiché sur le PC" : "Code shown on the PC", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.system(.title3, design: .monospaced))
                        .disabled(busy)
                } header: {
                    Text(isFr ? "Code affiché sur le PC" : "Code shown on the PC")
                } footer: {
                    if let errorText = errorText {
                        Text(errorText)
                            .foregroundColor(.red)
                    }
                }

                Section {
                    Button(action: submit) {
                        HStack {
                            Text(isFr ? "Appairer" : "Pair")
                            if busy {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(busy || digitsCount < 8)
                }
            }
            .navigationTitle(isFr ? "Appairer avec un ordinateur ?" : "Pair with Computer?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(isFr ? "Annuler" : "Cancel") { onCancel() }
                        .disabled(busy)
                }
            }
        }
        .interactiveDismissDisabled(busy)
    }

    private func submit() {
        guard !busy else { return }
        guard KaonaGatewayPairingV3.fingerprintGroupMatches(link.fingerprint, group: fingerprintGroup, typed: fingerprintGroupInput) else {
            // Rien n'est envoyé : le lien ne correspond pas à l'écran du PC.
            errorText = isFr
                ? "Cette empreinte ne correspond pas au lien : il ne vient peut-être pas de ton PC. Rien n'a été envoyé. Rescanne le QR Code affiché sur le PC."
                : "This fingerprint does not match the link: it may not come from your PC. Nothing was sent. Scan the QR code shown on the PC again."
            return
        }
        busy = true
        errorText = nil
        let typed = code
        let deviceName = UIDevice.current.name
        Task { @MainActor in
            do {
                let enrollment = try await KaonaGatewayPairingV3.enroll(
                    link: link,
                    code: typed,
                    deviceName: deviceName,
                    isFr: isFr
                )
                KaonaGatewayPairingV3.apply(enrollment, link: link)
                busy = false
                onPaired()
            } catch {
                busy = false
                code = ""
                errorText = (error as? KaonaGatewayPairingV3.EnrollError)?.message
                    ?? (isFr ? "Appairage impossible." : "Pairing failed.")
            }
        }
    }
}

// MARK: - 4-Tab Kaona OS iOS Dashboard (v3.0)
struct KaonaSpeechDashboardView: View {
    @EnvironmentObject var daemon: FlowAudioDaemon
    @ObservedObject private var modelManager = KaonaLocalModelManager.shared
    @ObservedObject private var memoryEngine = KaonaMemoryEngine.shared
    @ObservedObject private var promptArchitect = KaonaPromptArchitectCoordinator.shared
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: Int = 0
    @State private var notesSubMode: Int = 1
    @State private var showPromptArchitectSheet: Bool = false
    @State private var showDictionarySheet: Bool = false
    @State private var dictionarySheetTab: Int = 0
    @State private var dictionarySearch: String = ""
    @State private var showClipboardVaultSheet: Bool = false
    @State private var clipboardVaultTab: Int = 0
    @State private var clipboardItems: [KaonaClipboardItem] = KaonaClipboardVaultStore.loadItems()
    @State private var vaultItems: [KaonaVaultItem] = KaonaClipboardVaultStore.loadVaultItems()
    @State private var isVaultUnlockedInApp: Bool = KaonaClipboardVaultStore.isVaultCurrentlyUnlocked
    @State private var newVaultLabel: String = ""
    @State private var newVaultValue: String = ""
    @State private var newVaultCategory: KaonaVaultCategory = .bank
    @State private var newVaultRequiresBiometrics: Bool = true
    @State private var revealedVaultItemIds: Set<String> = []
    @State private var selectedClipboardPhotoItem: PhotosPickerItem? = nil
    @State private var clipboardSheetStatus: String = ""
    @State private var showAdvancedDictateTools: Bool = false
    @State private var sandboxText: String = ""
    @State private var noteDraft: String = ""
    @State private var historySearch: String = ""
    @State private var copiedHistoryBadgeKey: String? = nil

    // Ask Kaona Memory (v3.4 Cross-Device PC + Mac + iPhone Semantic Q&A)
    @State private var memoryQuestionInput: String = ""
    @State private var memoryFilter: KaonaMemoryFilterKind = .all
    @State private var isAskingMemory: Bool = false
    @State private var currentMemoryAnswer: KaonaMemoryAnswer? = nil
    @State private var expandedMemorySourceId: String? = nil

    // Settings Inputs
    @State private var groqKeyInput: String = KaonaSharedConfig.storedGroqApiKey
    @State private var geminiKeyInput: String = KaonaSharedConfig.storedGeminiApiKey
    // App Store 5.1.2(i): nothing goes to Groq / Google before the user says yes.
    @State private var cloudAIConsentGranted: Bool = KaonaSharedConfig.cloudAIConsent == true
    @State private var showCloudAIConsentAlert: Bool = false
    @State private var saveKeysAfterCloudAIConsent: Bool = false
    @State private var useHomePc: Bool = KaonaSharedConfig.useHomePcWhenAvailable
    @State private var serverURL: String = KaonaSharedConfig.engineBaseURL
    @State private var mobileTokenInput: String = KaonaSharedConfig.mobileEngineToken
    @State private var showSavedKeysBanner: Bool = false

    // Dictionary & Snippets Inputs
    @State private var newDictWord: String = ""
    @State private var newDictRepl: String = ""
    @State private var newSnippetTrigger: String = ""
    @State private var newSnippetExpansion: String = ""
    @State private var syncedAppleReplacements: [KaonaSnippetEntry] = KaonaSharedConfig.syncedAppleTextReplacements

    // Synced Custom Style Creator (Kaona ID)
    @State private var showCreateCustomStyleForm: Bool = false
    @State private var newStyleName: String = ""
    @State private var newStyleTonePrompt: String = ""
    @State private var newStyleLanguage: String = ""
    @State private var isSyncingPogoSphere: Bool = false
    @State private var pogoSyncedJustNow: Bool = false
    @State private var pogoUsernameDraft: String = KaonaSharedConfig.pogoProfileUsername

    // Kaona ID Auth Inputs
    @State private var kaonaEmailInput: String = KaonaIdClient.shared.email ?? ""
    @State private var kaonaCodeInput: String = ""
    @State private var kaonaCodeSent: Bool = false
    @State private var kaonaAuthBusy: Bool = false
    @State private var kaonaAuthError: String = ""
    @State private var showDeleteAccountConfirm: Bool = false
    @State private var deleteAccountBusy: Bool = false
    @State private var deleteAccountError: String = ""
    @State private var accountDeletedNotice: Bool = false
    @State private var accountSessionEndedNotice: Bool = false

    // Bug Report Modal State (secure relay to the Kaona team)
    @State private var showBugReportSheet: Bool = false
    @State private var bugCategory: KaonaBugCategory = .bug
    @State private var bugMessage: String = ""
    @State private var bugContact: String = ""
    @State private var isSubmittingBug: Bool = false
    @State private var bugSentSuccess: Bool = false
    @State private var bugErrorText: String = ""

    @FocusState private var isSandboxFocused: Bool

    private var lang: KaonaUILanguage { daemon.uiLanguage }

    private var filteredHistory: [KaonaHistoryEntry] {
        let q = historySearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return daemon.history }
        return daemon.history.filter {
            $0.text.lowercased().contains(q)
                || ($0.rawText ?? "").lowercased().contains(q)
                || $0.device.lowercased().contains(q)
                || $0.engine.lowercased().contains(q)
        }
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            AnyView(dictateTab)
                .tabItem {
                    Label(KaonaL10n.tr("tab.dictate", lang), systemImage: "waveform.circle.fill")
                }
                .tag(0)

            KaonaTranslateTabView()
                .tabItem {
                    Label(KaonaL10n.tr("tab.translate", lang), systemImage: "character.bubble.fill")
                }
                .tag(1)

            KaonaConferenceTabView()
                .tabItem {
                    Label(KaonaL10n.tr("tab.conference", lang), systemImage: "person.3.fill")
                }
                .tag(2)

            AnyView(notesAndHistoryTab)
                .tabItem {
                    Label(KaonaL10n.tr("tab.memory", lang), systemImage: "brain.head.profile")
                }
                .tag(3)

            AnyView(settingsTab)
                .tabItem {
                    Label(KaonaL10n.tr("tab.settings", lang), systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
        .sheet(isPresented: $showBugReportSheet) {
            AnyView(kaonaBugReportModalView)
                .presentationDetents([.medium, .large])
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showPromptArchitectSheet) {
            KaonaPromptArchitectSheetView()
                .presentationDetents([.large])
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showDictionarySheet) {
            AnyView(personalDictionarySheetView)
                .presentationDetents([.large])
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented: $showClipboardVaultSheet) {
            AnyView(clipboardVaultSheetView)
                .presentationDetents([.large])
                .preferredColorScheme(.dark)
        }
        .onReceive(NotificationCenter.default.publisher(for: .kaonaOpenClipboardVault)) { note in
            if let tab = note.object as? Int {
                clipboardVaultTab = tab
            }
            clipboardItems = KaonaClipboardVaultStore.loadItems()
            vaultItems = KaonaClipboardVaultStore.loadVaultItems()
            isVaultUnlockedInApp = KaonaClipboardVaultStore.isVaultCurrentlyUnlocked
            showClipboardVaultSheet = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .kaonaOpenPromptArchitect)) { note in
            showPromptArchitectSheet = true
            if (note.object as? Bool) == true && !promptArchitect.isRecording {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    if !promptArchitect.isRecording {
                        promptArchitect.startContinuousThoughtCapture()
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kaonaSelectDashboardTab)) { note in
            if let tab = note.object as? Int {
                selectedTab = tab
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .kaonaSelectNotesSubMode)) { note in
            if let sub = note.object as? Int {
                notesSubMode = sub
            }
        }
        .alert(KaonaL10n.tr("consent.cloud_title", lang), isPresented: $showCloudAIConsentAlert) {
            Button(KaonaL10n.tr("consent.cloud_allow", lang)) {
                KaonaSharedConfig.cloudAIConsent = true
                cloudAIConsentGranted = true
                if saveKeysAfterCloudAIConsent { saveCloudKeysAndEngine() }
                saveKeysAfterCloudAIConsent = false
            }
            Button(KaonaL10n.tr("consent.cloud_deny", lang), role: .cancel) {
                KaonaSharedConfig.cloudAIConsent = false
                cloudAIConsentGranted = false
                if saveKeysAfterCloudAIConsent { saveCloudKeysAndEngine() }
                saveKeysAfterCloudAIConsent = false
            }
        } message: {
            Text(KaonaL10n.tr("consent.cloud_message", lang))
        }
        .onAppear {
            consumePendingControlCenterActionIfNeeded()
            if KaonaSharedConfig.needsCloudAIConsentPrompt { showCloudAIConsentAlert = true }
            syncedAppleReplacements = KaonaSharedConfig.syncedAppleTextReplacements
            memoryEngine.loadIfNeeded()
            Task {
                await KaonaPogoSearchCatalog.syncLiveFromPogoSphereAPI()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                daemon.refreshKeyboardStatus()
                daemon.ingestExtensionAddedNotes()
                daemon.probePcReachabilityInBackground(force: true)
                consumePendingControlCenterActionIfNeeded()
                groqKeyInput = KaonaSharedConfig.storedGroqApiKey
                geminiKeyInput = KaonaSharedConfig.storedGeminiApiKey
                cloudAIConsentGranted = KaonaSharedConfig.cloudAIConsent == true
                if KaonaSharedConfig.needsCloudAIConsentPrompt { showCloudAIConsentAlert = true }
                syncedAppleReplacements = KaonaSharedConfig.syncedAppleTextReplacements
                clipboardItems = KaonaClipboardVaultStore.loadItems()
                vaultItems = KaonaClipboardVaultStore.loadVaultItems()
                isVaultUnlockedInApp = KaonaClipboardVaultStore.isVaultCurrentlyUnlocked
                Task {
                    await daemon.syncAll()
                    await KaonaPogoSearchCatalog.syncLiveFromPogoSphereAPI()
                    await promptArchitect.flushQueuedPrompts()
                }
            } else if newPhase == .background {
                if daemon.isAutoHopBannerVisible {
                    daemon.isAutoHopBannerVisible = false
                }
            }
        }
    }

    private func consumePendingControlCenterActionIfNeeded() {
        guard let pending = KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_pending_launch_action"),
              !pending.isEmpty else { return }
        KaonaSharedConfig.setSharedKeychainString(nil, forKey: "kaona_pending_launch_action")
        daemon.startBackgroundFlowSession()
        if pending == "voicenote" {
            selectedTab = 3
            notesSubMode = 0
            if daemon.state != "listening" && daemon.state != "processing" {
                daemon.toggleRecording(asVoiceNote: true)
            }
        } else if pending == "dictate" {
            selectedTab = 0
            if daemon.state != "listening" && daemon.state != "processing" {
                daemon.captureNextDictationAsNote = false
                daemon.startRecording()
            }
        }
    }

    // MARK: - Discreet Top-Bar Bug Report Button (Adjacent to Settings)
    private var discreetBugReportToolbarButton: some View {
        Button(action: {
            bugErrorText = ""
            bugSentSuccess = false
            showBugReportSheet = true
        }) {
            HStack(spacing: 4) {
                Image(systemName: "ladybug")
                    .font(.system(size: 11.5, weight: .medium))
                Text(KaonaL10n.tr("bug.button", lang))
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundColor(Color(white: 0.78))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(Capsule().fill(Color.white.opacity(0.09)))
            .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 1: Dictate (Clean, Scannable Dashboard + 1-Tap Personal Dictionary & Recent Dictations)
    private var dictateTab: some View {
        NavigationStack {
            ZStack {
                kaonaAmbientBackground

                ScrollView {
                    VStack(spacing: 14) {
                        if daemon.isAutoHopBannerVisible {
                            AnyView(autoHopActiveBanner)
                        }
                        AnyView(topStandbyPill)
                        AnyView(voiceOrbCard)
                        AnyView(dictateQuickShortcutsRow)
                        AnyView(clipboardVaultQuickBarCard)
                        if !daemon.lastTranscript.isEmpty {
                            AnyView(aiRewriteCard)
                        }
                        AnyView(recentDictationsCard)

                        settingsSectionHeader(
                            icon: "waveform.badge.mic",
                            title: lang == .fr ? "OUTILS VOCAUX" : "VOICE TOOLS",
                            tint: Color(red: 0.56, green: 0.90, blue: 0.84)
                        )
                        AnyView(liveDictationAndTimeMachineCard)
                        KaonaAssistantCardView()

                        // Clean collapsible drawer for secondary / testing tools so the main Dictate view stays super crisp & readable!
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showAdvancedDictateTools.toggle()
                            }
                        }) {
                            HStack(spacing: 8) {
                                Image(systemName: "slider.horizontal.3")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(Color(red: 0.62, green: 0.88, blue: 0.98))
                                Text(
                                    lang == .fr
                                        ? "Styles, Micro, Continuité & Bac à sable clavier"
                                        : "Styles, Mic Gate, Continuity & Keyboard Sandbox"
                                )
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(.white)
                                Spacer()
                                Image(systemName: showAdvancedDictateTools ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .foregroundColor(Color(white: 0.65))
                            }
                            .padding(.horizontal, 15)
                            .padding(.vertical, 13)
                            .background(.ultraThinMaterial)
                            .cornerRadius(18)
                            .overlay(
                                RoundedRectangle(cornerRadius: 18)
                                    .stroke(Color.white.opacity(0.11), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)

                        if showAdvancedDictateTools {
                            AnyView(styleProfileQuickCard)
                            AnyView(micSensitivityGateCard)
                            AnyView(continuityQuickCard)
                            AnyView(keyboardSandboxCard)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 7) {
                        Image("OrbSoft")
                            .resizable()
                            .scaledToFit()
                            .frame(width: 22, height: 22)
                        Text("Kaona Flow")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 6) {
                        Button(action: {
                            dictionarySheetTab = 0
                            showDictionarySheet = true
                        }) {
                            Image(systemName: "character.book.closed.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                        discreetBugReportToolbarButton
                        Button(action: {
                            selectedTab = 4
                        }) {
                            Image(systemName: "gearshape.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundColor(Color(white: 0.82))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func settingsSectionHeader(icon: String, title: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11.5, weight: .bold))
                .foregroundColor(tint)
            Text(title)
                .font(.system(size: 11.5, weight: .bold))
                .tracking(0.6)
                .foregroundColor(Color(white: 0.78))
            Spacer()
        }
        .padding(.horizontal, 4)
        .padding(.top, 6)
    }

    private var dictateQuickShortcutsRow: some View {
        let dictCount = daemon.customDictionary.count
        let queuedCount = promptArchitect.queuedPrompts.count
        return HStack(spacing: 10) {
            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                dictionarySheetTab = 0
                showDictionarySheet = true
            }) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(Color(red: 0.16, green: 0.44, blue: 0.40))
                                .frame(width: 30, height: 30)
                            Image(systemName: "character.book.closed.fill")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundColor(Color(red: 0.62, green: 0.96, blue: 0.88))
                        }
                        Spacer()
                        Text("\(dictCount)")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(Color(red: 0.62, green: 0.96, blue: 0.88))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.white.opacity(0.10)))
                    }
                    Text(lang == .fr ? "Dictionnaire perso" : "Personal Dictionary")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(lang == .fr ? "Mots protégés & raccourcis" : "Protected words & snippets")
                        .font(.system(size: 11))
                        .foregroundColor(Color(white: 0.68))
                        .lineLimit(1)
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial)
                .cornerRadius(20)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.32), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            Button(action: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showPromptArchitectSheet = true
            }) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(red: 0.56, green: 0.36, blue: 0.96), Color(red: 0.94, green: 0.54, blue: 0.24)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 30, height: 30)
                            Image(systemName: "terminal.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundColor(.white)
                        }
                        Spacer()
                        if queuedCount > 0 {
                            Text("\(queuedCount)")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(.black)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(Color.orange))
                        } else {
                            Circle()
                                .fill(promptArchitect.pcReachable ? Color.green : Color(white: 0.45))
                                .frame(width: 8, height: 8)
                        }
                    }
                    Text("Prompt Architect")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(lang == .fr ? "Envoi PC Antigravity / Claude" : "Send to PC Antigravity / Claude")
                        .font(.system(size: 11))
                        .foregroundColor(Color(white: 0.68))
                        .lineLimit(1)
                }
                .padding(13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.ultraThinMaterial)
                .cornerRadius(20)
                .overlay(
                    RoundedRectangle(cornerRadius: 20)
                        .stroke(Color(red: 0.64, green: 0.48, blue: 0.98).opacity(0.32), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var clipboardVaultQuickBarCard: some View {
        let recentCount = clipboardItems.filter { !$0.isPinned }.count
        let pinnedCount = clipboardItems.filter(\.isPinned).count
        let vaultCount = vaultItems.count
        return Button(action: {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            clipboardItems = KaonaClipboardVaultStore.loadItems()
            vaultItems = KaonaClipboardVaultStore.loadVaultItems()
            isVaultUnlockedInApp = KaonaClipboardVaultStore.isVaultCurrentlyUnlocked
            showClipboardVaultSheet = true
        }) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.16, green: 0.42, blue: 0.52), Color(red: 0.16, green: 0.50, blue: 0.44)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 36, height: 36)
                    Image(systemName: "doc.on.clipboard.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(lang == .fr ? "Presse-papiers & Coffre Express" : "Smart Clipboard & Express Vault")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(
                        lang == .fr
                            ? "\(recentCount)/15 récents (textes & images) · \(pinnedCount) épinglés · \(vaultCount) coffre 🔒"
                            : "\(recentCount)/15 recent (text & images) · \(pinnedCount) pinned · \(vaultCount) vault 🔒"
                    )
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.70))
                    .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(.ultraThinMaterial)
            .cornerRadius(20)
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .stroke(Color(red: 0.42, green: 0.84, blue: 0.92).opacity(0.32), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var clipboardVaultSheetView: some View {
        let recentItems = clipboardItems.filter { !$0.isPinned }
        let pinnedItems = clipboardItems.filter(\.isPinned)
        return NavigationStack {
            ZStack {
                kaonaAmbientBackground

                ScrollView {
                    VStack(spacing: 14) {
                        Picker("", selection: $clipboardVaultTab) {
                            Text(lang == .fr ? "Récents (\(recentItems.count)/15)" : "Recent (\(recentItems.count)/15)").tag(0)
                            Text(lang == .fr ? "Épinglés (\(pinnedItems.count))" : "Pinned (\(pinnedItems.count))").tag(1)
                            Text(lang == .fr ? "Coffre 🔒 (\(vaultItems.count))" : "Vault 🔒 (\(vaultItems.count))").tag(2)
                        }
                        .pickerStyle(.segmented)

                        if !clipboardSheetStatus.isEmpty {
                            Text(clipboardSheetStatus)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Color(red: 0.56, green: 0.94, blue: 0.84))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(
                                    RoundedRectangle(cornerRadius: 12)
                                        .fill(Color(red: 0.14, green: 0.34, blue: 0.32).opacity(0.55))
                                )
                        }

                        if clipboardVaultTab == 0 || clipboardVaultTab == 1 {
                            // Capture Current Clipboard (Text OR Image) + Pick Photo from Library
                            HStack(spacing: 9) {
                                Button(action: {
                                    if KaonaClipboardVaultStore.isSystemPasteboardConcealed() {
                                        flashClipboardSheetStatus(lang == .fr ? "🔒 Mot de passe ignoré automatiquement" : "🔒 Password skipped automatically")
                                    } else if let captured = KaonaClipboardVaultStore.captureSystemPasteboardIfChanged(force: true) {
                                        clipboardItems = KaonaClipboardVaultStore.loadItems()
                                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                                        flashClipboardSheetStatus(
                                            captured.kind == .image
                                                ? (lang == .fr ? "✓ Image copiée enregistrée (\(captured.text))" : "✓ Copied image saved (\(captured.text))")
                                                : (lang == .fr ? "✓ Texte copié enregistré" : "✓ Copied text saved")
                                        )
                                    } else {
                                        flashClipboardSheetStatus(lang == .fr ? "Presse-papiers vide" : "Clipboard is empty")
                                    }
                                }) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.down.doc.fill")
                                            .font(.system(size: 12, weight: .bold))
                                        Text(lang == .fr ? "Capturer le presse-papiers" : "Capture Clipboard")
                                            .font(.system(size: 12.5, weight: .bold))
                                    }
                                    .foregroundColor(.black)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                                }
                                .buttonStyle(.plain)

                                PhotosPicker(selection: $selectedClipboardPhotoItem, matching: .images) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "photo.badge.plus")
                                            .font(.system(size: 12.5, weight: .bold))
                                        Text(lang == .fr ? "+ Photo" : "+ Photo")
                                            .font(.system(size: 12.5, weight: .bold))
                                    }
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 11)
                                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.14)))
                                }
                                .buttonStyle(.plain)
                            }
                            .onChange(of: selectedClipboardPhotoItem) { _, newItem in
                                guard let item = newItem else { return }
                                Task {
                                    if let data = try? await item.loadTransferable(type: Data.self),
                                       let uiImg = UIImage(data: data) {
                                        await MainActor.run {
                                            _ = KaonaClipboardVaultStore.storeImageItem(uiImg, pinned: clipboardVaultTab == 1)
                                            clipboardItems = KaonaClipboardVaultStore.loadItems()
                                            selectedClipboardPhotoItem = nil
                                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                                            flashClipboardSheetStatus(
                                                lang == .fr
                                                    ? "✓ Photo ajoutée au clavier Kaona"
                                                    : "✓ Photo added to Kaona Keyboard"
                                            )
                                        }
                                    }
                                }
                            }

                            // Helpful iOS Paste Permission Tip
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                    .padding(.top, 1)
                                Text(
                                    lang == .fr
                                        ? "Astuce iOS : dans Réglages iPhone → Kaona Flow → « Coller depuis d’autres apps » → Autoriser, la capture dans le clavier devient instantanée sans pop-up Apple."
                                        : "iOS Tip: in iPhone Settings → Kaona Flow → 'Paste from Other Apps' → Allow for silent instant capture without Apple popups."
                                )
                                .font(.system(size: 11))
                                .foregroundColor(Color(white: 0.68))
                                .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(10)
                            .background(Color.black.opacity(0.28))
                            .cornerRadius(13)

                            let activeList = (clipboardVaultTab == 0) ? recentItems : pinnedItems
                            if activeList.isEmpty {
                                Text(
                                    clipboardVaultTab == 0
                                        ? (lang == .fr ? "Aucun élément récent pour le moment." : "No recent items yet.")
                                        : (lang == .fr ? "Aucun élément épinglé." : "No pinned items yet.")
                                )
                                .font(.system(size: 13))
                                .foregroundColor(Color(white: 0.58))
                                .padding(.vertical, 26)
                            } else {
                                ForEach(activeList) { item in
                                    appClipboardItemCard(item)
                                }

                                if clipboardVaultTab == 0 {
                                    Button(action: {
                                        clipboardItems = KaonaClipboardVaultStore.clearRecentUnpinned()
                                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    }) {
                                        Label(
                                            lang == .fr ? "Vider l'historique récent (garde les épinglés)" : "Clear recent history (keeps pinned)",
                                            systemImage: "trash"
                                        )
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(Color(red: 1.0, green: 0.56, blue: 0.56))
                                        .padding(.vertical, 10)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        } else {
                            // Vault Tab (Face ID Protected)
                            AnyView(appVaultManagerSection)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(lang == .fr ? "Presse-papiers & Coffre" : "Clipboard & Vault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(lang == .fr ? "Fermer" : "Done") {
                        showClipboardVaultSheet = false
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                }
            }
        }
    }

    private func appClipboardItemCard(_ item: KaonaClipboardItem) -> some View {
        HStack(spacing: 10) {
            if item.kind == .image, let thumb = KaonaClipboardVaultStore.loadThumbnailImage(for: item.id) {
                Image(uiImage: thumb)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
                    )
            }

            VStack(alignment: .leading, spacing: 4) {
                if item.kind == .image {
                    Text(lang == .fr ? "Image · \(item.text)" : "Image · \(item.text)")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundColor(.white)
                    Text(String(format: "%.0f Ko · %@", Double(item.imageBytes) / 1024.0, item.relativeTimeBadge))
                        .font(.system(size: 11))
                        .foregroundColor(Color(white: 0.62))
                } else {
                    Text(item.text)
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                        .lineLimit(3)
                    HStack(spacing: 6) {
                        if !item.sourceHint.isEmpty {
                            Text(item.sourceHint)
                                .font(.system(size: 10, weight: .bold))
                                .foregroundColor(Color(red: 0.56, green: 0.92, blue: 0.84))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                        }
                        Text(item.relativeTimeBadge)
                            .font(.system(size: 10.5))
                            .foregroundColor(Color(white: 0.55))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Button(action: {
                        if item.kind == .image {
                            _ = KaonaClipboardVaultStore.writeImageItemToSystemPasteboard(item)
                            flashClipboardSheetStatus(lang == .fr ? "✓ Image copiée dans le presse-papiers" : "✓ Image copied to pasteboard")
                        } else {
                            UIPasteboard.general.string = item.text
                            KaonaClipboardVaultStore.lastCapturedChangeCount = UIPasteboard.general.changeCount
                            flashClipboardSheetStatus(lang == .fr ? "✓ Texte copié" : "✓ Text copied")
                        }
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        clipboardItems = KaonaClipboardVaultStore.togglePin(id: item.id)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }) {
                        Image(systemName: item.isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(item.isPinned ? Color(red: 0.56, green: 0.92, blue: 0.84) : Color(white: 0.72))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            clipboardItems = KaonaClipboardVaultStore.deleteItem(id: item.id)
                        }
                    }) {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Color(red: 1.0, green: 0.56, blue: 0.56))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.red.opacity(0.14)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(12)
        .background(.ultraThinMaterial)
        .cornerRadius(16)
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.10), lineWidth: 0.9)
        )
    }

    private var appVaultManagerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Face ID Status & Lock/Unlock Header
            HStack(spacing: 10) {
                Image(systemName: isVaultUnlockedInApp ? "lock.open.fill" : "faceid")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(isVaultUnlockedInApp ? Color(red: 0.45, green: 0.94, blue: 0.72) : Color(red: 0.56, green: 0.90, blue: 0.84))
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        isVaultUnlockedInApp
                            ? (lang == .fr ? "Coffre déverrouillé (chiffré Keychain iOS)" : "Vault unlocked (iOS Keychain encrypted)")
                            : (lang == .fr ? "Coffre protégé par Face ID" : "Vault protected by Face ID")
                    )
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                    Text(
                        lang == .fr
                            ? "Insère IBAN, SIRET, adresse ou codes en 1 tap au clavier sans les afficher en clair."
                            : "Insert IBAN, tax ID, address or codes in 1 keyboard tap without exposing plaintext."
                    )
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.68))
                }
                Spacer()
                Button(action: {
                    if isVaultUnlockedInApp {
                        KaonaClipboardVaultStore.lockVaultImmediately()
                        isVaultUnlockedInApp = false
                        revealedVaultItemIds.removeAll()
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } else {
                        Task { @MainActor in
                            let res = await KaonaClipboardVaultStore.authenticateVaultWithBiometrics(
                                reason: lang == .fr ? "Accéder au Coffre Express Kaona" : "Access Kaona Express Vault"
                            )
                            isVaultUnlockedInApp = res.success
                            if res.success {
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                            }
                        }
                    }
                }) {
                    Text(isVaultUnlockedInApp ? (lang == .fr ? "Verrouiller" : "Lock") : "Face ID")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(isVaultUnlockedInApp ? Color.orange : Color(red: 0.56, green: 0.90, blue: 0.84)))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(.ultraThinMaterial)
            .cornerRadius(18)
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.32), lineWidth: 1)
            )

            // Add New Vault Secret Form
            VStack(alignment: .leading, spacing: 10) {
                Text(lang == .fr ? "AJOUTER AU COFFRE EXPRESS" : "ADD TO EXPRESS VAULT")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(KaonaVaultCategory.allCases) { cat in
                            let active = newVaultCategory == cat
                            Button(action: {
                                newVaultCategory = cat
                                if cat == .link {
                                    newVaultRequiresBiometrics = false
                                } else if cat == .bank || cat == .identity {
                                    newVaultRequiresBiometrics = true
                                }
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: cat.sfSymbol)
                                        .font(.system(size: 10.5, weight: .semibold))
                                    Text(cat.title(for: lang))
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundColor(active ? .black : .white)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(active ? Color(red: 0.56, green: 0.90, blue: 0.84) : Color.white.opacity(0.11)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                TextField(
                    lang == .fr ? "Nom du raccourci (ex. Mon IBAN, SIRET, Adresse)" : "Label (e.g. My IBAN, Tax ID, Address)",
                    text: $newVaultLabel
                )
                .font(.system(size: 13.5))
                .padding(11)
                .background(Color.black.opacity(0.38))
                .foregroundColor(.white)
                .cornerRadius(12)

                TextField(
                    lang == .fr ? "Valeur exacte à insérer (ex. FR76 3000…)" : "Exact value to insert",
                    text: $newVaultValue
                )
                .font(.system(size: 13.5))
                .padding(11)
                .background(Color.black.opacity(0.38))
                .foregroundColor(.white)
                .cornerRadius(12)

                Toggle(isOn: $newVaultRequiresBiometrics) {
                    Text(lang == .fr ? "Exiger Face ID avant insertion au clavier" : "Require Face ID before keyboard insertion")
                        .font(.system(size: 12.5))
                        .foregroundColor(.white)
                }
                .tint(Color(red: 0.56, green: 0.90, blue: 0.84))

                Button(action: {
                    guard !newVaultLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          !newVaultValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    vaultItems = KaonaClipboardVaultStore.addVaultItem(
                        label: newVaultLabel,
                        value: newVaultValue,
                        category: newVaultCategory,
                        requiresBiometrics: newVaultRequiresBiometrics
                    )
                    newVaultLabel = ""
                    newVaultValue = ""
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                    flashClipboardSheetStatus(lang == .fr ? "✓ Ajouté au Coffre Express (chiffré)" : "✓ Added to encrypted Vault")
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "plus.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(lang == .fr ? "Enregistrer dans le Coffre" : "Save to Vault")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .background(RoundedRectangle(cornerRadius: 13).fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                }
                .buttonStyle(.plain)
            }
            .padding(14)
            .background(.ultraThinMaterial)
            .cornerRadius(18)
            .overlay(
                RoundedRectangle(cornerRadius: 18)
                    .stroke(Color.white.opacity(0.11), lineWidth: 1)
            )

            // Vault Items List
            if vaultItems.isEmpty {
                Text(lang == .fr ? "Ton coffre est vide." : "Your vault is empty.")
                    .font(.system(size: 13))
                    .foregroundColor(Color(white: 0.58))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ForEach(vaultItems) { vItem in
                    let canReveal = isVaultUnlockedInApp || !vItem.requiresBiometrics
                    let isRevealed = canReveal && revealedVaultItemIds.contains(vItem.id)
                    HStack(spacing: 10) {
                        Image(systemName: vItem.category.sfSymbol)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                            .frame(width: 30, height: 30)
                            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.10)))

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(vItem.label)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundColor(.white)
                                if vItem.requiresBiometrics {
                                    Image(systemName: "faceid")
                                        .font(.system(size: 10))
                                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                }
                            }
                            Text(isRevealed ? vItem.value : vItem.maskedPreview)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(Color(white: 0.72))
                                .lineLimit(2)
                        }
                        Spacer()

                        if canReveal {
                            Button(action: {
                                if revealedVaultItemIds.contains(vItem.id) {
                                    revealedVaultItemIds.remove(vItem.id)
                                } else {
                                    revealedVaultItemIds.insert(vItem.id)
                                }
                            }) {
                                Image(systemName: isRevealed ? "eye.slash" : "eye")
                                    .font(.system(size: 12))
                                    .foregroundColor(Color(white: 0.78))
                                    .frame(width: 28, height: 28)
                                    .background(Circle().fill(Color.white.opacity(0.10)))
                            }
                            .buttonStyle(.plain)

                            Button(action: {
                                UIPasteboard.general.string = vItem.value
                                KaonaClipboardVaultStore.lastCapturedChangeCount = UIPasteboard.general.changeCount
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                                flashClipboardSheetStatus(lang == .fr ? "✓ \(vItem.label) copié" : "✓ Copied \(vItem.label)")
                            }) {
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 11.5))
                                    .foregroundColor(.white)
                                    .frame(width: 28, height: 28)
                                    .background(Circle().fill(Color.white.opacity(0.12)))
                            }
                            .buttonStyle(.plain)
                        }

                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                vaultItems = KaonaClipboardVaultStore.deleteVaultItem(id: vItem.id)
                            }
                        }) {
                            Image(systemName: "trash")
                                .font(.system(size: 11))
                                .foregroundColor(Color(red: 1.0, green: 0.56, blue: 0.56))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color.red.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(12)
                    .background(.ultraThinMaterial)
                    .cornerRadius(15)
                    .overlay(
                        RoundedRectangle(cornerRadius: 15)
                            .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
                    )
                }
            }
        }
    }

    private func flashClipboardSheetStatus(_ text: String) {
        clipboardSheetStatus = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) {
            if clipboardSheetStatus == text {
                clipboardSheetStatus = ""
            }
        }
    }

    private var filteredDictionaryEntries: [KaonaDictEntry] {
        let q = dictionarySearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return daemon.customDictionary }
        return daemon.customDictionary.filter {
            $0.word.lowercased().contains(q) || $0.replacement.lowercased().contains(q)
        }
    }

    private var personalDictionarySheetView: some View {
        NavigationStack {
            ZStack {
                kaonaAmbientBackground

                ScrollView {
                    VStack(spacing: 14) {
                        Picker("", selection: $dictionarySheetTab) {
                            Text(lang == .fr ? "Dictionnaire (\(daemon.customDictionary.count))" : "Dictionary (\(daemon.customDictionary.count))").tag(0)
                            Text(lang == .fr ? "Raccourcis (\(daemon.customSnippets.count + syncedAppleReplacements.count))" : "Snippets (\(daemon.customSnippets.count + syncedAppleReplacements.count))").tag(1)
                        }
                        .pickerStyle(.segmented)

                        if dictionarySheetTab == 0 {
                            // Clean Quick-Add Box
                            VStack(alignment: .leading, spacing: 10) {
                                Text(lang == .fr ? "AJOUTER OU PROTÉGER UN MOT" : "ADD OR PROTECT A WORD")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))

                                TextField(
                                    lang == .fr ? "Mot à protéger ou entendu (ex. Kaonaya)" : "Word to protect or heard (e.g. Kaonaya)",
                                    text: $newDictWord
                                )
                                .font(.system(size: 14))
                                .padding(11)
                                .background(Color.black.opacity(0.38))
                                .foregroundColor(.white)
                                .cornerRadius(12)

                                HStack(spacing: 8) {
                                    TextField(
                                        lang == .fr ? "Remplacer par (laisser vide = protéger tel quel)" : "Replace with (leave empty = keep exact)",
                                        text: $newDictRepl
                                    )
                                    .font(.system(size: 13.5))
                                    .padding(11)
                                    .background(Color.black.opacity(0.38))
                                    .foregroundColor(.white)
                                    .cornerRadius(12)

                                    Button(action: {
                                        let trimmed = newDictWord.trimmingCharacters(in: .whitespacesAndNewlines)
                                        guard !trimmed.isEmpty else { return }
                                        daemon.addDictionaryEntry(word: trimmed, replacement: newDictRepl)
                                        newDictWord = ""
                                        newDictRepl = ""
                                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    }) {
                                        HStack(spacing: 4) {
                                            Image(systemName: "plus")
                                                .font(.system(size: 12.5, weight: .bold))
                                            Text(lang == .fr ? "Ajouter" : "Add")
                                                .font(.system(size: 13, weight: .bold))
                                        }
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 11)
                                        .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(14)
                            .background(.ultraThinMaterial)
                            .cornerRadius(20)
                            .overlay(
                                RoundedRectangle(cornerRadius: 20)
                                    .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.28), lineWidth: 1)
                            )

                            // Search Bar
                            HStack(spacing: 8) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(white: 0.6))
                                TextField(
                                    lang == .fr ? "Rechercher dans mon dictionnaire…" : "Search my dictionary…",
                                    text: $dictionarySearch
                                )
                                .font(.system(size: 13.5))
                                .foregroundColor(.white)
                                if !dictionarySearch.isEmpty {
                                    Button(action: { dictionarySearch = "" }) {
                                        Image(systemName: "xmark.circle.fill")
                                            .foregroundColor(Color(white: 0.55))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(11)
                            .background(Color.black.opacity(0.34))
                            .cornerRadius(13)

                            // Full Dictionary List
                            VStack(spacing: 8) {
                                if filteredDictionaryEntries.isEmpty {
                                    Text(lang == .fr ? "Aucun mot trouvé." : "No matching words.")
                                        .font(.system(size: 13))
                                        .foregroundColor(Color(white: 0.6))
                                        .padding(.vertical, 18)
                                } else {
                                    ForEach(filteredDictionaryEntries) { item in
                                        let isProtectedOnly = item.word.caseInsensitiveCompare(item.replacement) == .orderedSame
                                        HStack(spacing: 10) {
                                            VStack(alignment: .leading, spacing: 2) {
                                                if isProtectedOnly {
                                                    Text(item.replacement)
                                                        .font(.system(size: 14.5, weight: .semibold))
                                                        .foregroundColor(.white)
                                                } else {
                                                    Text("\(item.word) → **\(item.replacement)**")
                                                        .font(.system(size: 14))
                                                        .foregroundColor(.white)
                                                }
                                            }
                                            Spacer()
                                            Text(isProtectedOnly ? (lang == .fr ? "Protégé" : "Protected") : (lang == .fr ? "Auto" : "Rule"))
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundColor(isProtectedOnly ? Color(red: 0.56, green: 0.94, blue: 0.84) : Color(white: 0.72))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(Capsule().fill(Color.white.opacity(0.09)))

                                            Button(action: {
                                                withAnimation(.easeInOut(duration: 0.16)) {
                                                    daemon.removeDictionaryEntry(id: item.id)
                                                }
                                            }) {
                                                Image(systemName: "trash")
                                                    .font(.system(size: 12))
                                                    .foregroundColor(Color(red: 1.0, green: 0.56, blue: 0.56))
                                                    .frame(width: 28, height: 28)
                                                    .background(Circle().fill(Color.red.opacity(0.14)))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 10)
                                        .background(.ultraThinMaterial)
                                        .cornerRadius(14)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14)
                                                .stroke(Color.white.opacity(0.09), lineWidth: 0.8)
                                        )
                                    }
                                }
                            }
                        } else {
                            // Snippets & Apple Text Replacements Tab
                            VStack(alignment: .leading, spacing: 10) {
                                Text(lang == .fr ? "NOUVEAU RACCOURCI TEXTE" : "NEW TEXT SHORTCUT")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))

                                HStack(spacing: 8) {
                                    TextField(KaonaL10n.tr("settings.snip_trig", lang), text: $newSnippetTrigger)
                                        .font(.system(size: 13.5))
                                        .padding(10)
                                        .background(Color.black.opacity(0.38))
                                        .foregroundColor(.white)
                                        .cornerRadius(11)
                                    TextField(KaonaL10n.tr("settings.snip_exp", lang), text: $newSnippetExpansion)
                                        .font(.system(size: 13.5))
                                        .padding(10)
                                        .background(Color.black.opacity(0.38))
                                        .foregroundColor(.white)
                                        .cornerRadius(11)
                                    Button(action: {
                                        daemon.addSnippetEntry(trigger: newSnippetTrigger, expansion: newSnippetExpansion)
                                        newSnippetTrigger = ""
                                        newSnippetExpansion = ""
                                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    }) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 14, weight: .bold))
                                            .foregroundColor(.black)
                                            .frame(width: 36, height: 36)
                                            .background(Circle().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(14)
                            .background(.ultraThinMaterial)
                            .cornerRadius(20)

                            ForEach(daemon.customSnippets) { snip in
                                HStack {
                                    Text("« \(snip.trigger) » → **\(snip.expansion)**")
                                        .font(.system(size: 13.5))
                                        .foregroundColor(.white)
                                    Spacer()
                                    Button(action: { daemon.removeSnippetEntry(id: snip.id) }) {
                                        Image(systemName: "trash")
                                            .font(.system(size: 12))
                                            .foregroundColor(Color(red: 1.0, green: 0.56, blue: 0.56))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 13)
                                .padding(.vertical, 10)
                                .background(.ultraThinMaterial)
                                .cornerRadius(14)
                            }

                            if !syncedAppleReplacements.isEmpty {
                                settingsSectionHeader(
                                    icon: "apple.logo",
                                    title: "\(KaonaL10n.tr("settings.apple_repl_badge", lang)) (\(syncedAppleReplacements.count))",
                                    tint: Color(red: 0.56, green: 0.90, blue: 0.84)
                                )
                                ForEach(syncedAppleReplacements) { appleSnip in
                                    HStack {
                                        Text("« \(appleSnip.trigger) » → **\(appleSnip.expansion)**")
                                            .font(.system(size: 13))
                                            .foregroundColor(Color(white: 0.88))
                                        Spacer()
                                        Text("iOS")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 3)
                                            .background(Capsule().fill(Color.white.opacity(0.09)))
                                    }
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 9)
                                    .background(Color.black.opacity(0.28))
                                    .cornerRadius(13)
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(lang == .fr ? "Dictionnaire & Raccourcis" : "Dictionary & Snippets")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(lang == .fr ? "Fermer" : "Done") {
                        showDictionarySheet = false
                    }
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                }
            }
        }
    }

    private var autoHopActiveBanner: some View {
        let installedApps = daemon.installedHostReturnApps()
        let pinnedId = daemon.keyboardSettings.preferredReturnAppId
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Color(red: 0.30, green: 0.88, blue: 0.66))
                Text(KaonaL10n.tr("autohop.title", lang))
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button(action: {
                    daemon.isAutoHopBannerVisible = false
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Color(white: 0.72))
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(Color.white.opacity(0.10)))
                }
                .buttonStyle(.plain)
            }

            Text(KaonaL10n.tr("autohop.subtitle", lang))
                .font(.system(size: 12))
                .foregroundColor(Color(white: 0.86))
                .fixedSize(horizontal: false, vertical: true)

            if !installedApps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(
                        lang == .fr
                            ? "TOUCHE « ◀ » EN HAUT À GAUCHE POUR REVENIR À TON APP, OU ACCÈS RAPIDE :"
                            : "TAP « ◀ » TOP-LEFT TO RETURN TO YOUR PREVIOUS APP, OR QUICK JUMP:"
                    )
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Color(red: 0.56, green: 0.94, blue: 0.80))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(installedApps) { target in
                                let isPinned = (pinnedId == target.id)
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                    daemon.jumpToHostApp(target, pinAsDefault: false)
                                }) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "arrow.uturn.backward")
                                            .font(.system(size: 10.5, weight: .bold))
                                        Text(target.displayName)
                                            .font(.system(size: 12, weight: .bold))
                                        if isPinned {
                                            Image(systemName: "pin.fill")
                                                .font(.system(size: 9))
                                        }
                                    }
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 7)
                                    .background(
                                        Capsule().fill(
                                            isPinned
                                                ? Color(red: 0.36, green: 0.94, blue: 0.72)
                                                : Color.white.opacity(0.94)
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(red: 0.08, green: 0.24, blue: 0.20).opacity(0.94))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(red: 0.30, green: 0.88, blue: 0.66).opacity(0.55), lineWidth: 1.2)
        )
    }

    // MARK: - v3.5: Prompt Architect Mobile → Direct Injection into Antigravity / Claude Code on PC
    private var promptArchitectQuickCard: some View {
        let fgTarget = promptArchitect.openTargets.first(where: { $0.isForeground }) ?? promptArchitect.openTargets.first
        let queuedCount = promptArchitect.queuedPrompts.count
        return Button(action: {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            showPromptArchitectSheet = true
        }) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 0.56, green: 0.36, blue: 0.96), Color(red: 0.94, green: 0.54, blue: 0.24)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 32, height: 32)
                        Image(systemName: "terminal.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundColor(.white)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Prompt Architect Mobile")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.white)
                            if queuedCount > 0 {
                                Text(lang == .fr ? "\(queuedCount) en file" : "\(queuedCount) queued")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.orange))
                            }
                        }
                        Text(
                            lang == .fr
                                ? "Flux de pensée libre → Antigravity / Claude Code sur ton PC"
                                : "Street brain-dump → Antigravity / Claude Code on your PC"
                        )
                        .font(.system(size: 11.5))
                        .foregroundColor(Color(white: 0.72))
                        .lineLimit(1)
                    }

                    Spacer()

                    Image(systemName: "chevron.right.circle.fill")
                        .font(.system(size: 19))
                        .foregroundColor(Color(red: 0.68, green: 0.54, blue: 1.0))
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(promptArchitect.pcReachable ? Color.green : Color(white: 0.45))
                        .frame(width: 6.5, height: 6.5)
                    if let fg = fgTarget, promptArchitect.pcReachable {
                        Text(
                            lang == .fr
                                ? "Cible live : \(fg.agentLabel) · \(fg.repoName.isEmpty ? fg.conversationHint : fg.repoName)"
                                : "Live target: \(fg.agentLabel) · \(fg.repoName.isEmpty ? fg.conversationHint : fg.repoName)"
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(red: 0.64, green: 0.94, blue: 0.84))
                        .lineLimit(1)
                    } else {
                        Text(
                            lang == .fr
                                ? "Choisis la fenêtre ouverte ou un nouveau projet • File hors-ligne rue incluse"
                                : "Pick exact open conversation or new repo thread • Street offline queue"
                        )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Color(white: 0.66))
                        .lineLimit(1)
                    }
                }
            }
            .padding(14)
            .background(.ultraThinMaterial)
            .cornerRadius(22)
            .overlay(
                RoundedRectangle(cornerRadius: 22)
                    .stroke(Color(red: 0.64, green: 0.48, blue: 0.98).opacity(0.36), lineWidth: 1.1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - v3.7: Automatic & Kaona ID Synced Style Profiles Card
    private var styleProfileQuickCard: some View {
        let selected = daemon.keyboardSettings.defaultStyleProfile
        let selectedCustomId = daemon.keyboardSettings.selectedCustomStyleId
        let activeCustom = KaonaSharedConfig.resolvedActiveCustomStyle()
        let effective = KaonaSharedConfig.resolvedEffectiveStyleProfile()
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(red: 0.62, green: 0.88, blue: 0.98))
                Text(KaonaL10n.tr("style.section", lang))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.65))
                    .lineLimit(1)
                Spacer()
                if let custom = activeCustom {
                    let langSuffix = custom.normalizedLanguageCode.map { " · \($0.uppercased())" } ?? ""
                    Text("☁️ \(custom.name)\(langSuffix)")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(red: 0.72, green: 0.62, blue: 1.0))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.09)))
                } else if selected == .auto {
                    Text("Auto → \(effective.shortTitle(for: lang))")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.white.opacity(0.09)))
                }
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showCreateCustomStyleForm.toggle()
                    }
                }) {
                    Image(systemName: showCreateCustomStyleForm ? "xmark.circle.fill" : "plus.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Color(red: 0.62, green: 0.88, blue: 0.98))
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(KaonaStyleProfile.allCases) { profile in
                        let isSel = selectedCustomId.isEmpty && (selected == profile)
                        Button(action: {
                            var next = daemon.keyboardSettings
                            next.defaultStyleProfile = profile
                            next.selectedCustomStyleId = ""
                            daemon.updateKeyboardSettings(next)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: profile.sfSymbol)
                                    .font(.system(size: 11, weight: .semibold))
                                Text(profile.shortTitle(for: lang))
                                    .font(.system(size: 12, weight: isSel ? .bold : .medium))
                            }
                            .foregroundColor(isSel ? .black : .white)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(
                                Capsule().fill(
                                    isSel
                                        ? Color(red: 0.56, green: 0.90, blue: 0.84)
                                        : Color.white.opacity(0.09)
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    ForEach(daemon.syncedStyles) { custom in
                        let isSel = (selectedCustomId == custom.id)
                        HStack(spacing: 4) {
                            Button(action: {
                                var next = daemon.keyboardSettings
                                next.selectedCustomStyleId = isSel ? "" : custom.id
                                daemon.updateKeyboardSettings(next)
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "icloud.fill")
                                        .font(.system(size: 10, weight: .semibold))
                                    Text(custom.name)
                                        .font(.system(size: 12, weight: isSel ? .bold : .medium))
                                    if let code = custom.normalizedLanguageCode {
                                        Text(code.uppercased())
                                            .font(.system(size: 9.5, weight: .heavy))
                                            .padding(.horizontal, 4)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(Color.black.opacity(isSel ? 0.18 : 0.35)))
                                    }
                                }
                                .foregroundColor(isSel ? .black : .white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(
                                    Capsule().fill(
                                        isSel
                                            ? Color(red: 0.72, green: 0.62, blue: 1.0)
                                            : Color(red: 0.50, green: 0.38, blue: 0.88).opacity(0.24)
                                    )
                                )
                            }
                            .buttonStyle(.plain)

                            if isSel && !custom.isBuiltin {
                                Button(action: {
                                    daemon.deleteCustomStyleProfile(id: custom.id)
                                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                                }) {
                                    Image(systemName: "trash.circle.fill")
                                        .font(.system(size: 15))
                                        .foregroundColor(Color.red.opacity(0.85))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            if showCreateCustomStyleForm {
                VStack(alignment: .leading, spacing: 8) {
                    Text(KaonaL10n.tr("style.synced_badge", lang))
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(Color(red: 0.72, green: 0.62, blue: 1.0))

                    TextField(KaonaL10n.tr("style.name_placeholder", lang), text: $newStyleName)
                        .font(.system(size: 13))
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)))
                        .foregroundColor(.white)

                    TextField(KaonaL10n.tr("style.prompt_placeholder", lang), text: $newStyleTonePrompt, axis: .vertical)
                        .lineLimit(2...4)
                        .font(.system(size: 12.5))
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)))
                        .foregroundColor(.white)

                    HStack(spacing: 8) {
                        Text(KaonaL10n.tr("style.lang_lock", lang))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(Color(white: 0.72))
                        Picker("", selection: $newStyleLanguage) {
                            Text(KaonaL10n.tr("style.lang_auto", lang)).tag("")
                            ForEach(KaonaUILanguage.allCases) { itemLang in
                                Text("\(itemLang.nativeLabel) (\(itemLang.rawValue.uppercased()))").tag(itemLang.rawValue)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(Color(red: 0.62, green: 0.88, blue: 0.98))

                        Spacer()

                        Button(action: {
                            let trimmedName = newStyleName.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmedName.isEmpty else { return }
                            let profile = KaonaSyncedStyleProfile(
                                name: trimmedName,
                                description: newStyleTonePrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                                tonePrompt: newStyleTonePrompt.trimmingCharacters(in: .whitespacesAndNewlines),
                                language: newStyleLanguage
                            )
                            daemon.saveCustomStyleProfile(profile, selectImmediately: true)
                            newStyleName = ""
                            newStyleTonePrompt = ""
                            newStyleLanguage = ""
                            showCreateCustomStyleForm = false
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        }) {
                            Text(KaonaL10n.tr("settings.save", lang))
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.26)))
            }

            if let custom = activeCustom {
                let sub = custom.tonePrompt.isEmpty ? custom.description : custom.tonePrompt
                Text(sub.isEmpty ? KaonaL10n.tr("style.synced_badge", lang) : sub)
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.68))
                    .lineLimit(2)
            } else {
                Text(selected.subtitle(for: lang))
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.68))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .background(.ultraThinMaterial)
        .cornerRadius(22)
        .overlay(
            RoundedRectangle(cornerRadius: 22)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    // MARK: - Tab 4: Ask Kaona Memory (`🧠`) + Voice Notes + Searchable Dictation History
    private var notesAndHistoryTabTitle: String {
        switch notesSubMode {
        case 2: return KaonaL10n.tr("tab.memory", lang)
        case 0: return KaonaL10n.tr("tab.notes", lang)
        default: return KaonaL10n.tr("tab.history", lang)
        }
    }

    private var notesAndHistoryTab: some View {
        NavigationStack {
            ZStack {
                kaonaAmbientBackground

                VStack(spacing: 0) {
                    Picker("", selection: $notesSubMode) {
                        Text("🕒 \(KaonaL10n.tr("tab.history", lang))").tag(1)
                        Text(KaonaL10n.tr("tab.notes", lang)).tag(0)
                        Text("🧠 \(KaonaL10n.tr("tab.memory", lang))").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 4)

                    if notesSubMode == 2 {
                        AnyView(memoryContentScroll)
                    } else if notesSubMode == 0 {
                        AnyView(notesContentScroll)
                    } else {
                        AnyView(historyContentScroll)
                    }
                }
            }
            .navigationTitle(notesAndHistoryTabTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    discreetBugReportToolbarButton
                }
            }
        }
    }

    private func triggerMemoryAsk(_ customQuestion: String? = nil) {
        let q = (customQuestion ?? memoryQuestionInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAskingMemory else { return }
        if customQuestion != nil {
            memoryQuestionInput = q
        }
        isAskingMemory = true
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        Task {
            let answer = await memoryEngine.ask(question: q, filterKind: memoryFilter, lang: lang)
            await MainActor.run {
                self.currentMemoryAnswer = answer
                self.isAskingMemory = false
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            }
        }
    }

    private func toggleVoiceMemoryQuestion() {
        if daemon.state == "listening" && daemon.isMemoryVoiceQuerySession {
            daemon.stopAndTranscribe()
            return
        }
        guard daemon.state != "listening" && daemon.state != "processing" else { return }
        daemon.isMemoryVoiceQuerySession = true
        daemon.onMemoryVoiceQuestionCaptured = { capturedQ in
            self.memoryQuestionInput = capturedQ
            self.triggerMemoryAsk(capturedQ)
        }
        daemon.captureNextDictationAsNote = false
        daemon.startRecording()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    private var memoryStarterPrompts: [String] {
        if lang == .fr {
            return [
                "Qu’est-ce que j’ai dicté sur mon PC aujourd’hui ?",
                "Résume mes dernières notes vocales",
                "Quels étaient les points clés de mes réunions ?",
                "Qu’ai-je écrit hier sur iPhone ou PC ?"
            ]
        } else {
            return [
                "What did I dictate on my PC today?",
                "Summarize my latest voice notes",
                "What were the key points from my meetings?",
                "What did I write yesterday on PC or iPhone?"
            ]
        }
    }

    private var memoryContentScroll: some View {
        let isRecordingQuestion = (daemon.state == "listening" && daemon.isMemoryVoiceQuerySession)
        let isSpeakingAnswer = (daemon.speakingItemId == "memory_answer")
        return ScrollView {
            VStack(spacing: 15) {
                // 1. Ask Kaona Memory Query Card
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                        Text(KaonaL10n.tr("memory.title", lang))
                            .font(.system(size: 15, weight: .bold))
                            .foregroundColor(.white)
                        Spacer()
                        Text(lang == .fr ? "\(memoryEngine.totalCount) souvenirs" : "\(memoryEngine.totalCount) memories")
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.14)))
                    }

                    Text(KaonaL10n.tr("memory.desc", lang))
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.72))
                        .fixedSize(horizontal: false, vertical: true)

                    // Source Filter Pills
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(KaonaMemoryFilterKind.allCases) { f in
                                let isSel = (memoryFilter == f)
                                Button(action: {
                                    memoryFilter = f
                                    if !memoryQuestionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && currentMemoryAnswer != nil {
                                        triggerMemoryAsk()
                                    }
                                }) {
                                    Text(f.title(for: lang))
                                        .font(.system(size: 11.5, weight: isSel ? .bold : .medium))
                                        .foregroundColor(isSel ? .black : Color(white: 0.88))
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 6)
                                        .background(
                                            Capsule().fill(
                                                isSel
                                                    ? Color(red: 0.56, green: 0.90, blue: 0.84)
                                                    : Color.white.opacity(0.09)
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    // Question Input + Voice Mic + Ask Button
                    HStack(spacing: 8) {
                        TextField(KaonaL10n.tr("memory.placeholder", lang), text: $memoryQuestionInput)
                            .font(.system(size: 13.5))
                            .foregroundColor(.white)
                            .submitLabel(.search)
                            .onSubmit {
                                triggerMemoryAsk()
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.black.opacity(0.36))
                            .cornerRadius(14)
                            .overlay(
                                RoundedRectangle(cornerRadius: 14)
                                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
                            )

                        Button(action: {
                            toggleVoiceMemoryQuestion()
                        }) {
                            Image(systemName: isRecordingQuestion ? "stop.fill" : "mic.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(isRecordingQuestion ? .white : .black)
                                .frame(width: 40, height: 40)
                                .background(
                                    Circle().fill(
                                        isRecordingQuestion
                                            ? Color(red: 0.90, green: 0.24, blue: 0.18)
                                            : Color.white
                                    )
                                )
                        }
                        .buttonStyle(.plain)

                        Button(action: {
                            triggerMemoryAsk()
                        }) {
                            if isAskingMemory {
                                ProgressView()
                                    .tint(.black)
                                    .frame(width: 42, height: 40)
                                    .background(RoundedRectangle(cornerRadius: 13).fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                            } else {
                                Image(systemName: "arrow.up.circle.fill")
                                    .font(.system(size: 18, weight: .bold))
                                    .foregroundColor(.black)
                                    .frame(width: 42, height: 40)
                                    .background(RoundedRectangle(cornerRadius: 13).fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isAskingMemory || memoryQuestionInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if isRecordingQuestion {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 7, height: 7)
                            Text(daemon.livePartialTranscript.isEmpty
                                 ? (lang == .fr ? "Pose ta question à voix haute, puis appuie sur Stop…" : "Speak your question aloud, then tap Stop…")
                                 : daemon.livePartialTranscript)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundColor(Color(red: 0.98, green: 0.78, blue: 0.72))
                                .lineLimit(2)
                        }
                    }

                    // Quick Starter Prompts
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(memoryStarterPrompts, id: \.self) { prompt in
                                Button(action: {
                                    triggerMemoryAsk(prompt)
                                }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "sparkles")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(prompt)
                                            .font(.system(size: 11.5, weight: .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundColor(Color(white: 0.86))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Capsule().fill(Color.white.opacity(0.08)))
                                    .overlay(Capsule().stroke(Color.white.opacity(0.11), lineWidth: 0.8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                .padding(16)
                .background(.ultraThinMaterial)
                .cornerRadius(24)
                .overlay(
                    RoundedRectangle(cornerRadius: 24)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )

                // 2. Grounded Answer Card + Cited Sources
                if let ans = currentMemoryAnswer {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Label(ans.engineUsed, systemImage: "sparkles")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3.5)
                                .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.14)))
                            Spacer()
                            Button(action: {
                                daemon.toggleSpeak(text: ans.answerText, itemId: "memory_answer")
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: isSpeakingAnswer ? "stop.fill" : "speaker.wave.2.fill")
                                        .font(.system(size: 10, weight: .bold))
                                    Text(KaonaL10n.tr(isSpeakingAnswer ? "tts.stop" : "tts.speak", lang))
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundColor(isSpeakingAnswer ? .black : .white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(
                                    Capsule().fill(
                                        isSpeakingAnswer
                                            ? Color(red: 0.56, green: 0.90, blue: 0.84)
                                            : Color.white.opacity(0.12)
                                    )
                                )
                            }
                            .buttonStyle(.plain)

                            Button(action: {
                                UIPasteboard.general.string = ans.answerText
                                UINotificationFeedbackGenerator().notificationOccurred(.success)
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 10, weight: .bold))
                                    Text(KaonaL10n.tr("sandbox.copy", lang))
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                            }
                            .buttonStyle(.plain)
                        }

                        Text(ans.answerText)
                            .font(.system(size: 14))
                            .foregroundColor(.white)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.black.opacity(0.32))
                            .cornerRadius(16)

                        if !ans.sources.isEmpty {
                            Text("\(KaonaL10n.tr("memory.sources_label", lang)) (\(ans.sources.count))")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(Color(white: 0.62))
                                .padding(.top, 2)

                            ForEach(ans.sources) { src in
                                let isExp = (expandedMemorySourceId == src.id)
                                Button(action: {
                                    withAnimation(.easeInOut(duration: 0.16)) {
                                        expandedMemorySourceId = isExp ? nil : src.id
                                    }
                                }) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 6) {
                                            Text(src.sourceBadge)
                                                .font(.system(size: 10.5, weight: .bold))
                                                .foregroundColor(Color(red: 0.62, green: 0.88, blue: 0.98))
                                            if !src.windowTitle.isEmpty {
                                                Text("• \(src.windowTitle)")
                                                    .font(.system(size: 10.5, weight: .medium))
                                                    .foregroundColor(Color(white: 0.68))
                                                    .lineLimit(1)
                                            }
                                            Spacer()
                                            Text(src.formattedDateLabel)
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundColor(Color(white: 0.55))
                                        }
                                        Text(src.content)
                                            .font(.system(size: 12))
                                            .foregroundColor(Color(white: 0.88))
                                            .lineLimit(isExp ? 16 : 2)
                                            .multilineTextAlignment(.leading)
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.white.opacity(0.06))
                                    .cornerRadius(12)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(16)
                    .background(.ultraThinMaterial)
                    .cornerRadius(24)
                    .overlay(
                        RoundedRectangle(cornerRadius: 24)
                            .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.28), lineWidth: 1)
                    )
                } else if !memoryEngine.recentPreviewEntries.isEmpty {
                    // 3. Recent Indexed Cross-Device Memories Preview
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(lang == .fr ? "DERNIERS SOUVENIRS SYNCHRONISÉS (PC • MAC • IPHONE)" : "RECENT SYNCED MEMORIES (PC • MAC • IPHONE)")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(Color(white: 0.60))
                            Spacer()
                            Button(action: {
                                Task { await daemon.syncAll() }
                            }) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(Color(white: 0.72))
                            }
                            .buttonStyle(.plain)
                        }

                        ForEach(memoryEngine.recentPreviewEntries) { item in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack(spacing: 6) {
                                    Text(item.sourceBadge)
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                    if !item.windowTitle.isEmpty {
                                        Text("• \(item.windowTitle)")
                                            .font(.system(size: 10.5))
                                            .foregroundColor(Color(white: 0.65))
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(item.formattedDateLabel)
                                        .font(.system(size: 10))
                                        .foregroundColor(Color(white: 0.52))
                                }
                                Text(item.content)
                                    .font(.system(size: 12.5))
                                    .foregroundColor(Color(white: 0.90))
                                    .lineLimit(3)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.ultraThinMaterial)
                            .cornerRadius(16)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .stroke(Color.white.opacity(0.10), lineWidth: 0.8)
                            )
                        }
                    }
                } else {
                    Text(KaonaL10n.tr("memory.empty_corpus", lang))
                        .font(.system(size: 12.5))
                        .foregroundColor(Color(white: 0.58))
                        .multilineTextAlignment(.center)
                        .padding(.vertical, 28)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 28)
        }
    }

    private var notesContentScroll: some View {
        ScrollView {
                    VStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(KaonaL10n.tr("notes.title", lang))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundColor(Color(white: 0.62))
                                Spacer()
                                Button(action: {
                                    daemon.toggleRecording(asVoiceNote: true)
                                }) {
                                    HStack(spacing: 5) {
                                        Image("OrbSoft")
                                            .resizable()
                                            .scaledToFit()
                                            .frame(width: 16, height: 16)
                                        Text(daemon.state == "listening" ? KaonaL10n.finishButton(lang) : KaonaL10n.dictateButton(lang))
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    .foregroundColor(daemon.state == "listening" ? .white : .black)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule().fill(
                                            daemon.state == "listening"
                                                ? Color(red: 0.88, green: 0.22, blue: 0.16)
                                                : Color.white
                                        )
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            ZStack(alignment: .topLeading) {
                                if noteDraft.isEmpty {
                                    Text(KaonaL10n.tr("notes.new_placeholder", lang))
                                        .font(.system(size: 13.5))
                                        .foregroundColor(Color(white: 0.45))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 16)
                                }
                                TextEditor(text: $noteDraft)
                                    .frame(height: 92)
                                    .scrollContentBackground(.hidden)
                                    .padding(8)
                                    .foregroundColor(.white)
                            }
                            .background(Color.black.opacity(0.35))
                            .cornerRadius(16)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16)
                                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
                            )

                            if !noteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                HStack {
                                    Spacer()
                                    Button(action: {
                                        daemon.saveVoiceNote(content: noteDraft)
                                        noteDraft = ""
                                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                                    }) {
                                        HStack(spacing: 5) {
                                            Image(systemName: "checkmark.circle.fill")
                                            Text(KaonaL10n.tr("notes.save", lang))
                                        }
                                        .font(.system(size: 12.5, weight: .semibold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(16)
                        .background(.ultraThinMaterial)
                        .cornerRadius(24)
                        .overlay(
                            RoundedRectangle(cornerRadius: 24)
                                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                        )

                        if daemon.notes.isEmpty {
                            Text(KaonaL10n.tr("notes.empty", lang))
                                .font(.system(size: 13))
                                .foregroundColor(Color(white: 0.55))
                                .multilineTextAlignment(.center)
                                .padding(.vertical, 28)
                                .padding(.horizontal, 20)
                        } else {
                            ForEach(daemon.notes) { note in
                                let isDigesting = (daemon.structuringNoteId == note.id)
                                let isSpeakingNote = (daemon.speakingItemId == note.id)
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 6) {
                                        Text(note.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                                            .lineLimit(1)
                                        Spacer()

                                        Button(action: {
                                            Task { await daemon.structureNoteAsMeetingDigest(noteId: note.id) }
                                        }) {
                                            HStack(spacing: 4) {
                                                if isDigesting {
                                                    ProgressView()
                                                        .scaleEffect(0.65)
                                                }
                                                Text(KaonaL10n.tr(isDigesting ? "notes.digesting" : "notes.digest_btn", lang))
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .lineLimit(1)
                                            }
                                            .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 5)
                                            .background(Capsule().fill(Color(red: 0.35, green: 0.78, blue: 0.70).opacity(0.16)))
                                            .overlay(
                                                Capsule().stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.32), lineWidth: 0.8)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isDigesting)

                                        Button(action: {
                                            daemon.toggleSpeak(text: note.content, itemId: note.id)
                                        }) {
                                            Image(systemName: isSpeakingNote ? "stop.fill" : "speaker.wave.2.fill")
                                                .font(.system(size: 11.5))
                                                .foregroundColor(isSpeakingNote ? Color(red: 0.56, green: 0.90, blue: 0.84) : .white)
                                                .frame(width: 28, height: 28)
                                                .background(
                                                    Circle().fill(
                                                        isSpeakingNote
                                                            ? Color(red: 0.35, green: 0.78, blue: 0.70).opacity(0.24)
                                                            : Color.white.opacity(0.12)
                                                    )
                                                )
                                        }
                                        .buttonStyle(.plain)

                                        Button(action: {
                                            UIPasteboard.general.string = note.content
                                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                                        }) {
                                            Image(systemName: "doc.on.doc")
                                                .font(.system(size: 12.5))
                                                .foregroundColor(.white)
                                                .frame(width: 28, height: 28)
                                                .background(Circle().fill(Color.white.opacity(0.12)))
                                        }
                                        .buttonStyle(.plain)

                                        ShareLink(item: note.content) {
                                            Image(systemName: "square.and.arrow.up")
                                                .font(.system(size: 12.5))
                                                .foregroundColor(.white)
                                                .frame(width: 28, height: 28)
                                                .background(Circle().fill(Color.white.opacity(0.12)))
                                        }
                                        .buttonStyle(.plain)

                                        Button(action: {
                                            daemon.deleteVoiceNote(id: note.id)
                                        }) {
                                            Image(systemName: "trash")
                                                .font(.system(size: 12))
                                                .foregroundColor(Color(white: 0.58))
                                                .frame(width: 28, height: 28)
                                                .background(Circle().fill(Color.white.opacity(0.08)))
                                        }
                                        .buttonStyle(.plain)
                                    }

                                    Text(note.content)
                                        .font(.system(size: 13.5))
                                        .foregroundColor(.white)
                                        .fixedSize(horizontal: false, vertical: true)

                                    KaonaQuickScheduleStripView(sourceText: note.content, lang: lang)
                                }
                                .padding(14)
                                .background(.ultraThinMaterial)
                                .cornerRadius(20)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 20)
                                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                                )
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
        }
    }

    private var historyContentScroll: some View {
        ScrollView {
                    VStack(spacing: 12) {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(white: 0.55))
                                TextField(KaonaL10n.tr("history.search", lang), text: $historySearch)
                                    .font(.system(size: 13.5))
                                    .foregroundColor(.white)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(14)

                            Button(action: {
                                Task { await daemon.syncAll() }
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                        .font(.system(size: 11, weight: .bold))
                                    Text(daemon.isSyncingHistory ? "…" : "Sync")
                                        .font(.system(size: 11.5, weight: .semibold))
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)

                            if !daemon.history.isEmpty {
                                Button(KaonaL10n.tr("history.clear", lang)) {
                                    daemon.clearHistory()
                                }
                                .font(.system(size: 11.5))
                                .foregroundColor(Color(white: 0.58))
                            }
                        }

                        if filteredHistory.isEmpty {
                            Text(KaonaL10n.tr("history.empty", lang))
                                .font(.system(size: 13))
                                .foregroundColor(Color(white: 0.55))
                                .padding(.vertical, 32)
                        } else {
                            ForEach(filteredHistory) { item in
                                historyEntryRowView(item, compact: false)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
        }
    }

    // MARK: - v3.7.1: Direct Dictation History on Dictate Tab + Verbatim Voice Recovery
    private func triggerCopiedBadge(_ key: String) {
        copiedHistoryBadgeKey = key
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedHistoryBadgeKey == key {
                copiedHistoryBadgeKey = nil
            }
        }
    }

    private var recentDictationsCard: some View {
        let recentItems = Array(daemon.history.prefix(6))
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Color(red: 0.56, green: 0.92, blue: 0.84))
                Text(KaonaL10n.tr("history.recent_title", lang))
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(.white)
                if !daemon.history.isEmpty {
                    Text("\(daemon.history.count)")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(Color(white: 0.72))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                }
                Spacer()
                if !daemon.history.isEmpty {
                    Button(action: {
                        notesSubMode = 1
                        selectedTab = 3
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    }) {
                        HStack(spacing: 4) {
                            Text(KaonaL10n.tr("history.see_all", lang))
                                .font(.system(size: 11.5, weight: .semibold))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundColor(Color(red: 0.58, green: 0.92, blue: 0.86))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(Color.white.opacity(0.09)))
                    }
                    .buttonStyle(.plain)
                }
            }

            if recentItems.isEmpty {
                Text(KaonaL10n.tr("history.empty", lang))
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(white: 0.58))
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 9) {
                    ForEach(recentItems) { item in
                        historyEntryRowView(item, compact: true)
                    }
                }
            }
        }
        .padding(15)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func historyEntryRowView(_ item: KaonaHistoryEntry, compact: Bool) -> some View {
        let hasWav = daemon.hasLocalDictationAudio(for: item)
        let isPlayingThis = daemon.speakingItemId == "raw_audio_\(item.id)" || daemon.speakingItemId == item.id
        let mainCopyKey = "main_\(item.id)"
        let rawCopyKey = "raw_\(item.id)"

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(item.device.hasPrefix("iPhone") ? "📱 iPhone" : "💻 \(item.device)")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(
                        item.device.hasPrefix("iPhone")
                            ? Color(red: 0.62, green: 0.92, blue: 0.86)
                            : Color(red: 0.76, green: 0.82, blue: 0.98)
                    )
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.09)))

                Text(item.time)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(Color(white: 0.58))

                if !compact, !item.engine.isEmpty {
                    Text(item.engine)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(Color(white: 0.50))
                        .lineLimit(1)
                } else if !compact, item.ms > 0 {
                    Text("\(item.ms) ms")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(Color(white: 0.48))
                }

                Spacer()

                Button(action: {
                    if hasWav {
                        daemon.togglePlayOriginalAudio(for: item)
                    } else {
                        daemon.toggleSpeak(text: item.rawText ?? item.text, itemId: item.id)
                    }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }) {
                    Image(systemName: isPlayingThis ? "stop.fill" : (hasWav ? "waveform" : "speaker.wave.2.fill"))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(isPlayingThis ? .black : (hasWav ? Color(red: 0.56, green: 0.92, blue: 0.84) : .white))
                        .frame(width: 26, height: 26)
                        .background(
                            Circle().fill(
                                isPlayingThis
                                    ? Color(red: 0.56, green: 0.92, blue: 0.84)
                                    : Color.white.opacity(0.12)
                            )
                        )
                }
                .buttonStyle(.plain)

                ShareLink(item: item.text) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11))
                        .foregroundColor(.white)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }
                .buttonStyle(.plain)

                Button(action: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        daemon.deleteHistoryEntry(id: item.id)
                    }
                    UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
                }) {
                    Image(systemName: "trash")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(red: 1.0, green: 0.56, blue: 0.56))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.red.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(KaonaL10n.tr("history.delete_one", lang))

                Button(action: {
                    UIPasteboard.general.string = item.text
                    triggerCopiedBadge(mainCopyKey)
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: copiedHistoryBadgeKey == mainCopyKey ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10, weight: .bold))
                        Text(KaonaL10n.tr(copiedHistoryBadgeKey == mainCopyKey ? "history.copied" : "sandbox.copy", lang))
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(copiedHistoryBadgeKey == mainCopyKey ? .black : .white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(
                            copiedHistoryBadgeKey == mainCopyKey
                                ? Color(red: 0.56, green: 0.92, blue: 0.84)
                                : Color.white.opacity(0.14)
                        )
                    )
                }
                .buttonStyle(.plain)
            }

            Text(item.text)
                .font(.system(size: compact ? 13 : 13.5))
                .foregroundColor(.white)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            if item.hasDistinctRawText, let rawVerbatim = item.rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !rawVerbatim.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(KaonaL10n.tr("history.verbatim_label", lang))
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(Color(red: 0.62, green: 0.94, blue: 0.86))
                            .lineLimit(1)

                        Spacer()

                        Button(action: {
                            UIPasteboard.general.string = rawVerbatim
                            triggerCopiedBadge(rawCopyKey)
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: copiedHistoryBadgeKey == rawCopyKey ? "checkmark" : "doc.on.doc.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text(KaonaL10n.tr(copiedHistoryBadgeKey == rawCopyKey ? "history.copied" : "history.copy_original", lang))
                                    .font(.system(size: 10.5, weight: .bold))
                            }
                            .foregroundColor(copiedHistoryBadgeKey == rawCopyKey ? .black : Color(red: 0.64, green: 0.96, blue: 0.88))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(
                                    copiedHistoryBadgeKey == rawCopyKey
                                        ? Color(red: 0.56, green: 0.92, blue: 0.84)
                                        : Color(red: 0.36, green: 0.82, blue: 0.72).opacity(0.18)
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Text(rawVerbatim)
                        .font(.system(size: 12.5))
                        .foregroundColor(Color(white: 0.88))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.black.opacity(0.32))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color(red: 0.46, green: 0.88, blue: 0.78).opacity(0.28), lineWidth: 1)
                )
            }
        }
        .padding(compact ? 11.5 : 13)
        .background(compact ? AnyShapeStyle(Color.black.opacity(0.26)) : AnyShapeStyle(.ultraThinMaterial))
        .cornerRadius(compact ? 16 : 18)
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 16 : 18)
                .stroke(Color.white.opacity(0.09), lineWidth: 1)
        )
        .contextMenu {
            Button {
                UIPasteboard.general.string = item.text
                triggerCopiedBadge(mainCopyKey)
            } label: {
                Label(KaonaL10n.tr("sandbox.copy", lang), systemImage: "doc.on.doc")
            }

            if item.hasDistinctRawText, let rawVerbatim = item.rawText?.trimmingCharacters(in: .whitespacesAndNewlines), !rawVerbatim.isEmpty {
                Button {
                    UIPasteboard.general.string = rawVerbatim
                    triggerCopiedBadge(rawCopyKey)
                } label: {
                    Label(KaonaL10n.tr("history.copy_original", lang), systemImage: "doc.on.doc.fill")
                }
            }

            Button(role: .destructive) {
                withAnimation(.easeInOut(duration: 0.18)) {
                    daemon.deleteHistoryEntry(id: item.id)
                }
                UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
            } label: {
                Label(KaonaL10n.tr("history.delete_one", lang), systemImage: "trash")
            }
        }
    }

    // MARK: - Tab 5: Settings (Grouped, Clean & Scannable — Personal Dictionary Front & Center!)
    private var settingsTab: some View {
        NavigationStack {
            ZStack {
                kaonaAmbientBackground

                ScrollView {
                    VStack(spacing: 14) {
                        settingsSectionHeader(
                            icon: "character.book.closed.fill",
                            title: lang == .fr ? "DICTIONNAIRE & RACCOURCIS" : "DICTIONARY & SNIPPETS",
                            tint: Color(red: 0.56, green: 0.90, blue: 0.84)
                        )
                        AnyView(lexiconAndSnippetsCard)

                        settingsSectionHeader(
                            icon: "keyboard.fill",
                            title: lang == .fr ? "LANGUE, CLAVIER & BATTERIE" : "LANGUAGE, KEYBOARD & BATTERY",
                            tint: Color(red: 0.62, green: 0.84, blue: 0.98)
                        )
                        AnyView(languageAndLayoutCard)
                        AnyView(keyboardExperienceCard)
                        AnyView(batteryAndPerformanceMonitorCard)

                        if KaonaSharedConfig.isPokemonGoAvailableInBuild {
                            AnyView(pokemonGoKeyboardCard)
                        }

                        settingsSectionHeader(
                            icon: "waveform",
                            title: lang == .fr ? "AUDIO, MODÈLES LOCAUX & PC" : "AUDIO, LOCAL MODELS & PC",
                            tint: Color(red: 0.72, green: 0.62, blue: 1.0)
                        )
                        AnyView(micSensitivityGateCard)
                        AnyView(localNeuralModelsCard)
                        AnyView(continuityQuickCard)
                        AnyView(KaonaClipboardPairingCard(lang: lang))

                        settingsSectionHeader(
                            icon: "person.crop.circle.fill",
                            title: lang == .fr ? "COMPTE KAONA ID & CLÉS API" : "KAONA ID & API KEYS",
                            tint: Color(red: 0.96, green: 0.78, blue: 0.44)
                        )
                        AnyView(kaonaIdSyncCard)
                        AnyView(apiKeysAndPrivacyCard)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .navigationTitle(KaonaL10n.tr("tab.settings", lang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    discreetBugReportToolbarButton
                }
            }
        }
    }

    // MARK: - Shared Subviews
    private var kaonaAmbientBackground: some View {
        ZStack {
            Color(red: 0.045, green: 0.045, blue: 0.052)
                .ignoresSafeArea()

            Circle()
                .fill(
                    daemon.state == "listening"
                        ? Color(red: 0.35, green: 0.72, blue: 0.66).opacity(0.18)
                        : Color(red: 0.45, green: 0.65, blue: 0.85).opacity(0.08)
                )
                .frame(width: 340, height: 340)
                .blur(radius: 90)
                .offset(y: -180)
        }
    }

    private var topStandbyPill: some View {
        let isSilentBridge = !daemon.isStandbyMicWarm && daemon.isSilentKeepAliveActive
        return Button(action: {
            daemon.toggleRecording(asVoiceNote: false)
        }) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(
                            daemon.state == "listening"
                                ? Color.red.opacity(0.28)
                                : (isSilentBridge ? Color(red: 0.30, green: 0.88, blue: 0.58).opacity(0.18) : Color.white.opacity(0.10))
                        )
                        .frame(width: 28, height: 28)
                    Image(
                        systemName: daemon.state == "listening"
                            ? "mic.fill"
                            : (daemon.isStandbyMicWarm ? "waveform" : (isSilentBridge ? "checkmark.circle.fill" : "mic.slash"))
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(
                        daemon.state == "listening"
                            ? Color(red: 1.0, green: 0.42, blue: 0.35)
                            : (daemon.isStandbyMicWarm
                                ? Color(red: 0.56, green: 0.90, blue: 0.84)
                                : (isSilentBridge ? Color(red: 0.36, green: 0.92, blue: 0.66) : Color(white: 0.68)))
                    )
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(
                        daemon.state == "listening"
                            ? KaonaL10n.tr("pill.listening", lang)
                            : daemon.state == "processing"
                            ? KaonaL10n.tr("pill.processing", lang)
                            : daemon.isStandbyMicWarm
                            ? KaonaL10n.tr("pill.warm", lang)
                            : isSilentBridge
                            ? KaonaL10n.tr("pill.silent_bridge", lang)
                            : KaonaL10n.tr("pill.idle", lang)
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)

                    Text(
                        daemon.state == "listening"
                            ? KaonaL10n.tr("pill.sub.listening", lang)
                            : daemon.isStandbyMicWarm
                            ? KaonaL10n.tr("pill.sub.warm", lang)
                            : isSilentBridge
                            ? KaonaL10n.tr("pill.sub.silent_bridge", lang)
                            : KaonaL10n.tr("pill.sub.idle", lang)
                    )
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.62))
                    .lineLimit(1)
                }

                Spacer()

                if daemon.state == "listening" {
                    Text(KaonaL10n.finishButton(lang))
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(red: 0.88, green: 0.22, blue: 0.16)))
                } else {
                    if daemon.isStandbyMicWarm {
                        Button(action: {
                            daemon.cutMicrophoneStandby(allowSilentKeepAlive: true)
                        }) {
                            Text(KaonaL10n.tr("pill.cut", lang))
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(Color(white: 0.78))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                        }
                        .buttonStyle(.plain)
                    }
                    Text(KaonaL10n.dictateButton(lang))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white))
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color.black)
            .clipShape(Capsule())
            .overlay(
                Capsule().stroke(
                    daemon.state == "listening"
                        ? Color(red: 0.48, green: 0.92, blue: 0.84).opacity(0.55)
                        : (isSilentBridge ? Color(red: 0.30, green: 0.88, blue: 0.58).opacity(0.35) : Color.white.opacity(0.18)),
                    lineWidth: 1
                )
            )
            .shadow(color: Color.black.opacity(0.45), radius: 8, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }

    private var voiceOrbCard: some View {
        VStack(spacing: 12) {
            Text(KaonaL10n.tr("orb.badge", lang))
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.08)))

            Button(action: {
                daemon.toggleRecording(asVoiceNote: false)
            }) {
                ZStack {
                    Circle()
                        .fill(
                            daemon.state == "listening"
                                ? Color(red: 0.41, green: 0.74, blue: 0.69).opacity(0.24)
                                : Color.white.opacity(0.06)
                        )
                        .frame(width: 96, height: 96)
                    Image("OrbSoft")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 76, height: 76)
                        .scaleEffect(daemon.state == "listening" ? 1.08 : 1.0)
                        .animation(.spring(response: 0.28, dampingFraction: 0.78), value: daemon.state)
                }
            }
            .buttonStyle(.plain)

            Text(
                daemon.state == "listening"
                    ? KaonaL10n.tr("orb.hint.listening", lang)
                    : daemon.state == "processing"
                    ? KaonaL10n.aiCleanupPrompt(lang)
                    : !daemon.statusMessage.isEmpty
                    ? daemon.statusMessage
                    : KaonaL10n.tr("orb.hint.idle", lang)
            )
            .font(.system(size: 13, weight: .medium))
            .foregroundColor(!daemon.statusMessage.isEmpty ? Color.orange : Color(white: 0.88))
            .multilineTextAlignment(.center)
            .lineLimit(1)

            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white.opacity(0.05))

                if !daemon.livePartialTranscript.isEmpty && (daemon.state == "listening" || daemon.state == "processing") {
                    Text(daemon.livePartialTranscript)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .truncationMode(.head)
                        .padding(.horizontal, 12)
                } else {
                    HStack(spacing: 4.5) {
                        ForEach(0..<16, id: \.self) { idx in
                            let val = idx < daemon.bars.count ? daemon.bars[idx] : 0.09
                            Capsule()
                                .fill(val > 0.15 ? Color(red: 0.56, green: 0.90, blue: 0.84) : Color.white.opacity(0.28))
                                .frame(width: 3.5, height: max(4, CGFloat(val * 30.0)))
                        }
                    }
                }
            }
            .frame(height: 52)

            if daemon.state == "listening" {
                HStack(spacing: 10) {
                    Button(action: {
                        daemon.cancelRecording()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "xmark")
                            Text(KaonaL10n.cancelButton(lang))
                        }
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.82))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        daemon.stopAndTranscribe()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 11, weight: .bold))
                            Text(KaonaL10n.tr("orb.stop_cut", lang))
                        }
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(Capsule().fill(Color(red: 0.88, green: 0.22, blue: 0.16)))
                    }
                    .buttonStyle(.plain)
                }
            } else if daemon.hasRecoverableAudio && daemon.state == "idle" {
                HStack(spacing: 8) {
                    Button(action: {
                        daemon.retryLastRecording()
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.clockwise")
                            Text(KaonaL10n.tr("orb.recover", lang))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.96, green: 0.82, blue: 0.45))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color(red: 0.96, green: 0.62, blue: 0.04).opacity(0.18)))
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        daemon.dismissRecoverable()
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(Color(white: 0.65))
                            .frame(width: 28, height: 28)
                            .background(Circle().fill(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(18)
        .background(.ultraThinMaterial)
        .cornerRadius(26)
        .overlay(
            RoundedRectangle(cornerRadius: 26)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
    }

    // MARK: - Mic Input Sensitivity, Noise Gate & Whisper Mode Card (v3.1)
    private var micSensitivityGateCard: some View {
        let gateEnabled = daemon.keyboardSettings.noiseGateEnabled
        let thresholdDb = daemon.keyboardSettings.inputNoiseGateDb
        let liveDb = daemon.liveInputDb
        let isAbove = !gateEnabled || (liveDb >= thresholdDb)
        let normLive = CGFloat(max(0.0, min(1.0, (liveDb + 60.0) / 60.0)))
        let normThreshold = CGFloat(max(0.0, min(1.0, (thresholdDb + 60.0) / 60.0)))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    Text(KaonaL10n.tr("mic_gate.title", lang))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.65))
                        .lineLimit(1)
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(isAbove ? Color(red: 0.30, green: 0.88, blue: 0.58) : Color(white: 0.42))
                        .frame(width: 6.5, height: 6.5)
                    Text(String(format: "%.0f dB", liveDb))
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(isAbove ? Color(red: 0.56, green: 0.96, blue: 0.74) : Color(white: 0.62))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.white.opacity(0.09)))
            }

            Text(KaonaL10n.tr("mic_gate.desc", lang))
                .font(.system(size: 11.5))
                .foregroundColor(Color(white: 0.72))

            // Live input bar with threshold marker
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let fillW = max(4, w * normLive)
                let markerX = min(w - 3, max(2, w * normThreshold))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.black.opacity(0.42))
                        .frame(height: 12)

                    if gateEnabled {
                        Capsule()
                            .fill(Color.orange.opacity(0.14))
                            .frame(width: markerX, height: 12)
                    }

                    Capsule()
                        .fill(
                            isAbove
                                ? LinearGradient(
                                    colors: [Color(red: 0.24, green: 0.78, blue: 0.56), Color(red: 0.52, green: 0.95, blue: 0.78)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                                : LinearGradient(
                                    colors: [Color(white: 0.34), Color(white: 0.48)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                        )
                        .frame(width: fillW, height: 12)
                        .animation(.linear(duration: 0.09), value: normLive)

                    if gateEnabled {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .frame(width: 3, height: 18)
                            .shadow(color: Color.black.opacity(0.6), radius: 2, x: 0, y: 1)
                            .offset(x: markerX - 1.5)
                    }
                }
            }
            .frame(height: 18)

            if gateEnabled {
                HStack(spacing: 10) {
                    Text("\(KaonaL10n.tr("mic_gate.threshold", lang)) : \(Int(thresholdDb)) dB")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(Color(white: 0.84))
                    Slider(
                        value: Binding(
                            get: { daemon.keyboardSettings.inputNoiseGateDb },
                            set: { val in
                                var next = daemon.keyboardSettings
                                next.inputNoiseGateDb = val
                                daemon.updateKeyboardSettings(next)
                            }
                        ),
                        in: -58.0 ... -22.0,
                        step: 1.0
                    )
                    .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
                }
            }

            kbToggleRow(titleKey: "mic_gate.toggle", get: \.noiseGateEnabled) { s, v in
                s.noiseGateEnabled = v
            }

            VStack(alignment: .leading, spacing: 2) {
                kbToggleRow(titleKey: "mic_gate.whisper", get: \.whisperBoostEnabled) { s, v in
                    s.whisperBoostEnabled = v
                }
                Text(KaonaL10n.tr("mic_gate.whisper_sub", lang))
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(white: 0.58))
            }

            Divider().background(Color.white.opacity(0.10))

            VStack(alignment: .leading, spacing: 2) {
                kbToggleRow(titleKey: "mic_gate.bt_hfp", get: \.useBluetoothMicHFP) { s, v in
                    s.useBluetoothMicHFP = v
                }
                Text(KaonaL10n.tr("mic_gate.bt_hfp_sub", lang))
                    .font(.system(size: 10.5))
                    .foregroundColor(Color(white: 0.58))
            }
        }
        .padding(15)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    // MARK: - Piste C: Continuity Wireless Mic Card (iPhone -> PC / Mac)
    private var continuityQuickCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Color(red: 0.56, green: 0.84, blue: 0.98))
                    Text(KaonaL10n.tr("continuity.title", lang))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.65))
                        .lineLimit(1)
                }
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(daemon.isPcConnected ? Color.green : Color(white: 0.42))
                        .frame(width: 6.5, height: 6.5)
                    Text(
                        daemon.isPcConnected
                            ? KaonaL10n.tr("continuity.connected", lang)
                            : KaonaL10n.tr("continuity.offline", lang)
                    )
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(daemon.isPcConnected ? Color(red: 0.62, green: 0.94, blue: 0.78) : Color(white: 0.62))
                    .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(Capsule().fill(Color.white.opacity(0.09)))
            }

            Text(KaonaL10n.tr("continuity.desc", lang))
                .font(.system(size: 11.5))
                .foregroundColor(Color(white: 0.72))

            kbToggleRow(titleKey: "continuity.toggle", get: \.continuityMicEnabled) { s, v in
                s.continuityMicEnabled = v
                if v && !KaonaSharedConfig.useHomePcWhenAvailable {
                    KaonaSharedConfig.useHomePcWhenAvailable = true
                    useHomePc = true
                }
            }

            if daemon.keyboardSettings.continuityMicEnabled {
                kbToggleRow(titleKey: "continuity.vad", get: \.continuityHandsFreeVAD) { s, v in
                    s.continuityHandsFreeVAD = v
                }
            }
        }
        .padding(15)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(
                    daemon.keyboardSettings.continuityMicEnabled
                        ? Color(red: 0.38, green: 0.78, blue: 0.98).opacity(0.38)
                        : Color.white.opacity(0.12),
                    lineWidth: 1
                )
        )
    }

    private var aiRewriteCard: some View {
        let isSpeakingLast = (daemon.speakingItemId == "last_transcript")
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(KaonaL10n.tr("ai.title", lang))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.62))
                Spacer()
                if daemon.isRewritingAI {
                    ProgressView()
                        .scaleEffect(0.75)
                } else {
                    Button(action: {
                        daemon.toggleSpeak(text: daemon.lastTranscript, itemId: "last_transcript")
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: isSpeakingLast ? "stop.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 10, weight: .bold))
                            Text(KaonaL10n.tr(isSpeakingLast ? "tts.stop" : "tts.speak", lang))
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundColor(isSpeakingLast ? .black : .white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(
                                isSpeakingLast
                                    ? Color(red: 0.56, green: 0.90, blue: 0.84)
                                    : Color.white.opacity(0.14)
                            )
                        )
                    }
                    .buttonStyle(.plain)

                    Button(KaonaL10n.tr("sandbox.copy", lang)) {
                        UIPasteboard.general.string = daemon.lastTranscript
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                }
            }

            Text(daemon.lastTranscript)
                .font(.system(size: 13.5))
                .foregroundColor(.white)
                .textSelection(.enabled)
                .lineLimit(6)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.28))
                .cornerRadius(14)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    aiChip(style: .fixGrammar, icon: "sparkles", labelKey: "ai.fix")
                    aiChip(style: .concise, icon: "arrow.down.right.and.arrow.up.left", labelKey: "ai.concise")
                    aiChip(style: .proEmail, icon: "envelope.fill", labelKey: "ai.email")
                    aiChip(style: .translateEN, icon: "globe", labelKey: "ai.translate_en")
                    aiChip(style: .translateFR, icon: "globe.europe.africa.fill", labelKey: "ai.translate_fr")
                    aiChip(style: .bulletList, icon: "list.bullet", labelKey: "ai.bullets")
                }
            }

            // Native Bridge to iOS Reminders, Apple Calendar & Google Calendar (`v3.5`)
            KaonaQuickScheduleStripView(
                sourceText: daemon.lastTranscript,
                lang: lang,
                alwaysShowCompactTrigger: true
            )
        }
        .padding(15)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func aiChip(style: KaonaAIRewriteStyle, icon: String, labelKey: String) -> some View {
        Button(action: {
            Task { await daemon.rewriteLastTranscript(style: style) }
        }) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(KaonaL10n.tr(labelKey, lang))
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .disabled(daemon.isRewritingAI)
    }

    private var keyboardSandboxCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(KaonaL10n.tr("sandbox.title", lang))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.62))
                    .lineLimit(1)
                Spacer()
                if isSandboxFocused {
                    Button(KaonaL10n.tr("sandbox.close", lang)) {
                        isSandboxFocused = false
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(white: 0.78))
                } else {
                    Button(KaonaL10n.tr("sandbox.open", lang)) {
                        isSandboxFocused = true
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                }
                if !sandboxText.isEmpty {
                    Button(KaonaL10n.tr("sandbox.copy", lang)) {
                        UIPasteboard.general.string = sandboxText
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.white)

                    Button(KaonaL10n.tr("sandbox.clear", lang)) {
                        sandboxText = ""
                    }
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.55))
                }
            }

            TextEditor(text: $sandboxText)
                .focused($isSandboxFocused)
                .frame(height: 88)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(Color.black.opacity(0.35))
                .foregroundColor(.white)
                .cornerRadius(18)
                .overlay(
                    RoundedRectangle(cornerRadius: 18)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    // MARK: - Settings Cards
    private var languageAndLayoutCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(KaonaL10n.tr("settings.lang_section", lang))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.62))
                Spacer()
                Button(action: {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(daemon.isKeyboardAddedInSettings ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(daemon.isKeyboardAddedInSettings ? "Kaona Keyboard ✓" : "iOS Settings →")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.white.opacity(0.14)))
                }
                .buttonStyle(.plain)
            }

            HStack {
                Text(KaonaL10n.tr("settings.ui_lang", lang))
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { daemon.languagePreference },
                        set: { daemon.setLanguagePreference($0) }
                    )
                ) {
                    Text(KaonaL10n.tr("settings.auto_detect", lang)).tag("auto")
                    ForEach(KaonaUILanguage.allCases) { item in
                        Text(item.nativeLabel).tag(item.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .tint(Color(red: 0.62, green: 0.92, blue: 0.86))
            }

            Divider().background(Color.white.opacity(0.12))

            HStack {
                Text(KaonaL10n.tr("settings.kb_layout", lang))
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { daemon.layoutPreference },
                        set: { daemon.setLayoutPreference($0) }
                    )
                ) {
                    Text("Auto (\(KaonaPhysicalLayout.auto.resolved(for: lang).rawValue.uppercased()))").tag(KaonaPhysicalLayout.auto)
                    Text("AZERTY").tag(KaonaPhysicalLayout.azerty)
                    Text("QWERTY").tag(KaonaPhysicalLayout.qwerty)
                    Text("QWERTZ").tag(KaonaPhysicalLayout.qwertz)
                }
                .pickerStyle(.menu)
                .tint(Color(red: 0.62, green: 0.92, blue: 0.86))
            }
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var batteryAndPerformanceMonitorCard: some View {
        let isWarm = daemon.isStandbyMicWarm || daemon.state == "listening"
        let isSilentBridge = !isWarm && daemon.isSilentKeepAliveActive
        let warmMins = daemon.warmMicSecondsToday / 60.0
        let warmLabel = warmMins < 1.0
            ? "\(Int(daemon.warmMicSecondsToday)) s"
            : String(format: "%.1f min", warmMins)
        let drainPct = daemon.estimatedBatteryDrainPercentToday
        let remSec = daemon.standbyRemainingSeconds
        let remLabel: String = {
            guard isWarm else { return "" }
            if daemon.keyboardSettings.standbyTimeoutMinutes == 0 {
                return " • ∞"
            }
            if remSec > 0 {
                return String(format: " • %dm%02ds", remSec / 60, remSec % 60)
            }
            return ""
        }()

        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                HStack(spacing: 6) {
                    Image(systemName: isWarm ? "bolt.badge.clock.fill" : "leaf.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isWarm ? Color.orange : Color(red: 0.36, green: 0.90, blue: 0.62))
                    Text(KaonaL10n.tr("battery.card_title", lang))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.65))
                }
                Spacer()
                if isWarm && daemon.state == "idle" {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        daemon.cutMicrophoneStandby(allowSilentKeepAlive: true)
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "power")
                                .font(.system(size: 10, weight: .bold))
                            Text(KaonaL10n.tr("battery.cut_now", lang))
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.orange.opacity(0.32)))
                    }
                    .buttonStyle(.plain)
                } else if isSilentBridge && daemon.state == "idle" {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        daemon.cutMicrophoneStandby(allowSilentKeepAlive: false)
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: "moon.zzz.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text(KaonaL10n.tr("pill.cut", lang))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundColor(Color(white: 0.78))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Circle()
                    .fill(isWarm ? Color.orange : Color(red: 0.30, green: 0.88, blue: 0.58))
                    .frame(width: 8, height: 8)
                Text(
                    isWarm
                        ? "\(KaonaL10n.tr("battery.mic_warm", lang))\(remLabel)"
                        : isSilentBridge
                        ? KaonaL10n.tr("battery.silent_bridge", lang)
                        : KaonaL10n.tr("battery.deep_sleep", lang)
                )
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(.white)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.32))
            .cornerRadius(13)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(KaonaL10n.tr("battery.warm_today", lang))
                        .font(.system(size: 10))
                        .foregroundColor(Color(white: 0.58))
                    Text(warmLabel)
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(KaonaL10n.tr("battery.est_drain", lang))
                        .font(.system(size: 10))
                        .foregroundColor(Color(white: 0.58))
                    Text(String(format: "~%.1f %%", drainPct))
                        .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                        .foregroundColor(drainPct < 3.0 ? Color(red: 0.45, green: 0.92, blue: 0.72) : Color.orange)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text(KaonaL10n.tr("battery.ram_thermal", lang))
                        .font(.system(size: 10))
                        .foregroundColor(Color(white: 0.58))
                    Text(String(format: "%.0f Mo • %@", daemon.processMemoryMB, daemon.thermalStateBadge))
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var keyboardExperienceCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(KaonaL10n.tr("settings.kb_prefs", lang))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color(white: 0.62))

            // Highlighted Auto-Correction, Live Field Dictation & Key Haptic Feedback Controls (`v3.6`)
            kbToggleRow(titleKey: "settings.live_field_stream", get: \.liveFieldStreamingDictation) { s, v in
                s.liveFieldStreamingDictation = v
                KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
            }
            Text(KaonaL10n.tr("settings.live_field_stream_sub", lang))
                .font(.system(size: 11))
                .foregroundColor(Color(white: 0.62))
                .padding(.bottom, 2)

            kbToggleRow(titleKey: "settings.eco_autoflush", get: \.ecoMobileDataAutoFlushEnabled) { s, v in
                s.ecoMobileDataAutoFlushEnabled = v
            }
            Text(KaonaL10n.tr("settings.eco_autoflush_sub", lang))
                .font(.system(size: 11))
                .foregroundColor(Color(white: 0.62))
                .padding(.bottom, 2)

            HStack(spacing: 8) {
                Text(lang == .fr ? "Fenêtre Time-Machine RAM" : "Time-Machine RAM window")
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.84))
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { daemon.keyboardSettings.timeMachineWindowSeconds },
                        set: { sec in
                            var next = daemon.keyboardSettings
                            next.timeMachineWindowSeconds = sec
                            daemon.updateKeyboardSettings(next)
                        }
                    )
                ) {
                    Text("-30 s (0,96 Mo)").tag(30)
                    Text("-60 s (1,83 Mo)").tag(60)
                }
                .pickerStyle(.segmented)
                .frame(width: 196)
            }
            .padding(.vertical, 2)

            Divider().background(Color.white.opacity(0.12))

            HStack(spacing: 8) {
                Text(lang == .fr ? "Apparence du clavier" : "Keyboard appearance")
                    .font(.system(size: 12))
                    .foregroundColor(Color(white: 0.84))
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { daemon.keyboardSettings.keyboardThemeMode },
                        set: { mode in
                            var next = daemon.keyboardSettings
                            next.keyboardThemeMode = mode
                            daemon.updateKeyboardSettings(next)
                        }
                    )
                ) {
                    Text("Auto").tag("auto")
                    Text(lang == .fr ? "Sombre" : "Dark").tag("dark")
                    Text(lang == .fr ? "Clair" : "Light").tag("light")
                }
                .pickerStyle(.segmented)
                .frame(width: 196)
            }
            .padding(.vertical, 2)

            kbToggleRow(titleKey: "settings.autocorrect", get: \.autoCorrectEnabled) { s, v in s.autoCorrectEnabled = v }

            VStack(alignment: .leading, spacing: 2) {
                Toggle(
                    isOn: Binding(
                        get: { daemon.keyboardSettings.contextualGrammarEnabled },
                        set: { v in
                            var next = daemon.keyboardSettings
                            next.contextualGrammarEnabled = v
                            daemon.updateKeyboardSettings(next)
                        }
                    )
                ) {
                    Text(lang == .fr ? "Correcteur grammatical contextuel FR" : "Contextual French Grammar Engine")
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                }
                .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
                Text(
                    lang == .fr
                        ? "Homophones (a/à, ou/où, et/est, son/sont, on/ont, ce/se, la/là, ça/sa, ces/c'est), -er/-é, élisions & doublons."
                        : "French homophones (a/à, ou/où, et/est, son/sont, on/ont, ce/se, la/là, ça/sa, ces/c'est), -er/-é, elisions & duplicates."
                )
                .font(.system(size: 10.5))
                .foregroundColor(Color(white: 0.60))
            }

            VStack(alignment: .leading, spacing: 2) {
                Toggle(
                    isOn: Binding(
                        get: { daemon.keyboardSettings.smartClipboardEnabled },
                        set: { v in
                            var next = daemon.keyboardSettings
                            next.smartClipboardEnabled = v
                            daemon.updateKeyboardSettings(next)
                        }
                    )
                ) {
                    Text(lang == .fr ? "Presse-papiers intelligent & Coffre Express" : "Smart Clipboard & Express Vault")
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                }
                .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
                Text(
                    lang == .fr
                        ? "15 derniers textes & images copiés + coffre protégé Face ID directement dans la barre du clavier."
                        : "Last 15 copied texts & images + Face ID protected Express Vault inside the keyboard bar."
                )
                .font(.system(size: 10.5))
                .foregroundColor(Color(white: 0.60))
            }

            kbToggleRow(titleKey: "settings.haptics", get: \.hapticFeedbackEnabled) { s, v in
                s.hapticFeedbackEnabled = v
                if v {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.55)
                }
            }

            if daemon.keyboardSettings.hapticFeedbackEnabled {
                HStack(spacing: 8) {
                    Text(lang == .fr ? "Intensité des vibrations" : "Vibration strength")
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.80))
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { daemon.keyboardSettings.hapticStrength },
                            set: { strength in
                                var next = daemon.keyboardSettings
                                next.hapticStrength = strength
                                daemon.updateKeyboardSettings(next)
                                switch strength {
                                case "strong":
                                    UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: 0.95)
                                case "medium":
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.82)
                                default:
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.45)
                                }
                            }
                        )
                    ) {
                        Text(lang == .fr ? "Léger" : "Light").tag("light")
                        Text(lang == .fr ? "Moyen" : "Medium").tag("medium")
                        Text(lang == .fr ? "Franc" : "Strong").tag("strong")
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 196)
                }
                .padding(.vertical, 2)
            }

            Divider().background(Color.white.opacity(0.12))

            kbToggleRow(titleKey: "settings.bilingual", get: \.bilingualKeyboardEnabled) { s, v in s.bilingualKeyboardEnabled = v }
            kbToggleRow(titleKey: "settings.text_replacements", get: \.textReplacementsEnabled) { s, v in s.textReplacementsEnabled = v }
            kbToggleRow(titleKey: "settings.autocap", get: \.autoCapitalizeEnabled) { s, v in s.autoCapitalizeEnabled = v }
            kbToggleRow(titleKey: "settings.doublespace", get: \.doubleSpacePeriodEnabled) { s, v in s.doubleSpacePeriodEnabled = v }
            kbToggleRow(titleKey: "settings.predictions", get: \.showPredictionsBar) { s, v in s.showPredictionsBar = v }
            kbToggleRow(titleKey: "settings.trackpad", get: \.spaceTrackpadEnabled) { s, v in s.spaceTrackpadEnabled = v }
            kbToggleRow(titleKey: "settings.smart_reply", get: \.smartReplyBarEnabled) { s, v in s.smartReplyBarEnabled = v }
            kbToggleRow(titleKey: "settings.swipe_type", get: \.swipeToTypeEnabled) { s, v in s.swipeToTypeEnabled = v }
            kbToggleRow(titleKey: "assistant.toggle_cmd", get: \.heyKaonaEnabled) { s, v in s.heyKaonaEnabled = v }

            Divider().background(Color.white.opacity(0.12))

            kbToggleRow(titleKey: "settings.bg_mic_keep_warm", get: \.backgroundMicKeepWarmEnabled) { s, v in
                s.backgroundMicKeepWarmEnabled = v
            }

            if daemon.keyboardSettings.backgroundMicKeepWarmEnabled {
                HStack {
                    Text(KaonaL10n.tr("settings.standby_timeout", lang))
                        .font(.system(size: 12))
                        .foregroundColor(Color(white: 0.88))
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { daemon.keyboardSettings.standbyTimeoutMinutes },
                            set: { mins in
                                var next = daemon.keyboardSettings
                                next.standbyTimeoutMinutes = mins
                                daemon.updateKeyboardSettings(next)
                            }
                        )
                    ) {
                        Text("1m").tag(1)
                        Text("5m").tag(5)
                        Text("15m").tag(15)
                        Text("30m").tag(30)
                        Text("∞").tag(0)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 205)
                }

                kbToggleRow(titleKey: "settings.dynamic_island_standby", get: \.showStandbyInDynamicIsland) { s, v in
                    s.showStandbyInDynamicIsland = v
                }
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    .padding(.top, 1)
                Text(KaonaL10n.tr("settings.standby_explain", lang))
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.68))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .background(Color.black.opacity(0.28))
            .cornerRadius(13)

            Divider().background(Color.white.opacity(0.12))

            HStack(spacing: 8) {
                Text(lang == .fr ? "App de retour auto (Cold Start)" : "Cold-Start Auto-Return App")
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(white: 0.90))
                Spacer()
                Picker(
                    "",
                    selection: Binding(
                        get: { daemon.keyboardSettings.preferredReturnAppId },
                        set: { nextId in
                            var next = daemon.keyboardSettings
                            next.preferredReturnAppId = nextId
                            if nextId.isEmpty {
                                KaonaSharedConfig.clearTrackedForegroundHostApp()
                            }
                            daemon.updateKeyboardSettings(next)
                        }
                    )
                ) {
                    Text(lang == .fr ? "Auto (App précédente)" : "Auto (Previous App)").tag("")
                    ForEach(daemon.installedHostReturnApps()) { appTarget in
                        Text(appTarget.displayName).tag(appTarget.id)
                    }
                }
                .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
            }

            kbToggleRow(titleKey: "settings.autoreturn_shortcut", get: \.autoReturnShortcutEnabled) { s, v in
                s.autoReturnShortcutEnabled = v
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 5) {
                    Text(KaonaL10n.tr("settings.autoreturn_explain", lang))
                        .font(.system(size: 11))
                        .foregroundColor(Color(white: 0.68))
                        .fixedSize(horizontal: false, vertical: true)
                    if let shortcutsURL = URL(string: "shortcuts://") {
                        Link(
                            lang == .fr
                                ? "Ouvrir Raccourcis iOS (Automatisation App) ↗"
                                : "Open Apple Shortcuts (App Automation) ↗",
                            destination: shortcutsURL
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    }
                }
            }
            .padding(10)
            .background(Color.black.opacity(0.28))
            .cornerRadius(13)
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func kbToggleRow(
        titleKey: String,
        get: KeyPath<KaonaKeyboardSettings, Bool>,
        set: @escaping (inout KaonaKeyboardSettings, Bool) -> Void
    ) -> some View {
        Toggle(
            isOn: Binding(
                get: { daemon.keyboardSettings[keyPath: get] },
                set: { newVal in
                    var next = daemon.keyboardSettings
                    set(&next, newVal)
                    daemon.updateKeyboardSettings(next)
                }
            )
        ) {
            Text(KaonaL10n.tr(titleKey, lang))
                .font(.system(size: 12.5))
                .foregroundColor(Color(white: 0.90))
        }
    }

    // MARK: - Piste D: On-Device A18 Pro Neural Engine Models Card
    private var localNeuralModelsCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                Text(KaonaL10n.tr("local_models.title", lang))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.65))
            }

            Text(KaonaL10n.tr("local_models.desc", lang))
                .font(.system(size: 11.5))
                .foregroundColor(Color(white: 0.72))

            ForEach(modelManager.availableModels) { spec in
                let isInstalled = modelManager.installedModelIds.contains(spec.id) || spec.isBuiltIn
                let isActive = (modelManager.activeModelId == spec.id)
                let isBusy = modelManager.isDownloading.contains(spec.id)
                let prog = modelManager.downloadProgress[spec.id] ?? 0.0

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(spec.name)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                Text(spec.speedBadge)
                                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                                    .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.white.opacity(0.09)))
                            }
                            Text("\(spec.subtitle) • \(modelManager.diskUsageString(for: spec.id) ?? spec.sizeLabel)")
                                .font(.system(size: 10.5))
                                .foregroundColor(Color(white: 0.62))
                                .lineLimit(1)
                        }

                        Spacer()

                        if isBusy {
                            Button(action: {
                                modelManager.cancelDownload(spec.id)
                            }) {
                                HStack(spacing: 4) {
                                    Text("\(Int(prog * 100))%")
                                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 12))
                                }
                                .foregroundColor(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                        } else if isActive {
                            Text(KaonaL10n.tr("local_models.active", lang))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                        } else if isInstalled {
                            Button(action: {
                                modelManager.selectModel(spec.id)
                                daemon.keyboardSettings = KaonaSharedConfig.keyboardSettings
                            }) {
                                Text(KaonaL10n.tr("local_models.use", lang))
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Capsule().fill(Color.white.opacity(0.16)))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button(action: {
                                Task { await modelManager.downloadModel(spec.id) }
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.down.circle.fill")
                                        .font(.system(size: 11))
                                    Text(KaonaL10n.tr("local_models.download", lang))
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundColor(.black)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Capsule().fill(Color.white))
                            }
                            .buttonStyle(.plain)
                        }

                        if isInstalled && !spec.isBuiltIn && !isBusy {
                            Button(action: {
                                modelManager.removeModel(spec.id)
                                daemon.keyboardSettings = KaonaSharedConfig.keyboardSettings
                            }) {
                                Image(systemName: "trash")
                                    .font(.system(size: 11))
                                    .foregroundColor(Color(white: 0.58))
                                    .frame(width: 26, height: 26)
                                    .background(Circle().fill(Color.white.opacity(0.08)))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if isBusy {
                        ProgressView(value: prog)
                            .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
                    }
                }
                .padding(10)
                .background(Color.black.opacity(0.28))
                .cornerRadius(14)
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(
                            isActive
                                ? Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.45)
                                : Color.white.opacity(0.08),
                            lineWidth: 1
                        )
                )
            }

            if let err = modelManager.lastError, !err.isEmpty {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundColor(.orange)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var kaonaIdSyncCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text(KaonaL10n.tr("settings.kaona_id", lang))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.62))
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(daemon.kaonaIdStatus.connected ? Color.green : Color(white: 0.45))
                        .frame(width: 7, height: 7)
                    Text(daemon.kaonaIdStatus.connected ? (daemon.kaonaIdStatus.email ?? "Kaona ID") : "Offline")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.white.opacity(0.12)))
            }

            Text(KaonaL10n.tr("settings.kaona_id.desc", lang))
                .font(.system(size: 11.5))
                .foregroundColor(Color(white: 0.70))

            if daemon.kaonaIdStatus.connected {
                HStack(spacing: 10) {
                    Button(action: {
                        Task {
                            await daemon.syncAll()
                            groqKeyInput = KaonaSharedConfig.storedGroqApiKey
                            geminiKeyInput = KaonaSharedConfig.storedGeminiApiKey
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text(daemon.isSyncingHistory ? "…" : KaonaL10n.tr("settings.sync_now", lang))
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                    }
                    .buttonStyle(.plain)

                    Button(KaonaL10n.tr("settings.logout", lang)) {
                        Task { await daemon.logoutKaonaId() }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color(white: 0.65))
                }

                // App Store 5.1.1(v) : le compte et tout ce qu'il garde, effacés sur kaona-api pour toutes les applis.
                Button(role: .destructive, action: {
                    deleteAccountError = ""
                    showDeleteAccountConfirm = true
                }) {
                    Text(deleteAccountBusy ? "…" : KaonaL10n.tr("account.delete", lang))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(red: 1.0, green: 0.45, blue: 0.42))
                }
                .buttonStyle(.plain)
                .disabled(deleteAccountBusy)

                if !deleteAccountError.isEmpty {
                    Text(KaonaL10n.tr("account.delete_failed", lang) + " " + deleteAccountError)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                }
            } else {
                HStack(spacing: 8) {
                    TextField(KaonaL10n.tr("settings.email_placeholder", lang), text: $kaonaEmailInput)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.system(size: 12.5))
                        .padding(9)
                        .background(Color.black.opacity(0.35))
                        .foregroundColor(.white)
                        .cornerRadius(11)

                    Button(action: {
                        kaonaAuthBusy = true
                        kaonaAuthError = ""
                        Task {
                            let err = await daemon.sendKaonaIdCode(email: kaonaEmailInput)
                            kaonaAuthBusy = false
                            if let err = err {
                                kaonaAuthError = err
                            } else {
                                kaonaCodeSent = true
                            }
                        }
                    }) {
                        Text(kaonaAuthBusy ? "…" : KaonaL10n.tr("settings.send_code", lang))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(Color.white))
                    }
                    .buttonStyle(.plain)
                    .disabled(kaonaAuthBusy)
                }

                if kaonaCodeSent {
                    HStack(spacing: 8) {
                        TextField("123456", text: $kaonaCodeInput)
                            .keyboardType(.numberPad)
                            .font(.system(size: 14, weight: .semibold, design: .monospaced))
                            .padding(9)
                            .background(Color.black.opacity(0.35))
                            .foregroundColor(.white)
                            .cornerRadius(11)

                        Button(action: {
                            kaonaAuthBusy = true
                            kaonaAuthError = ""
                            Task {
                                let err = await daemon.verifyKaonaIdCode(email: kaonaEmailInput, code: kaonaCodeInput)
                                kaonaAuthBusy = false
                                if let err = err {
                                    kaonaAuthError = err
                                } else {
                                    kaonaCodeSent = false
                                    kaonaCodeInput = ""
                                    accountDeletedNotice = false
                                    accountSessionEndedNotice = false
                                    groqKeyInput = KaonaSharedConfig.storedGroqApiKey
                                    geminiKeyInput = KaonaSharedConfig.storedGeminiApiKey
                                }
                            }
                        }) {
                            Text(KaonaL10n.tr("settings.verify_code", lang))
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                        }
                        .buttonStyle(.plain)
                        .disabled(kaonaAuthBusy)
                    }
                }

                if !kaonaAuthError.isEmpty {
                    Text(kaonaAuthError)
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                }

                if accountDeletedNotice {
                    Text(KaonaL10n.tr("account.deleted", lang))
                        .font(.system(size: 11))
                        .foregroundColor(Color(white: 0.70))
                }

                // Session refusée pendant la suppression : on ne sait pas si le compte existe encore.
                if accountSessionEndedNotice {
                    Text(KaonaL10n.tr("account.session_ended", lang))
                        .font(.system(size: 11))
                        .foregroundColor(.orange)
                }
            }
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .alert(KaonaL10n.tr("account.delete_title", lang), isPresented: $showDeleteAccountConfirm) {
            Button(KaonaL10n.tr("account.delete_confirm", lang), role: .destructive) {
                deleteAccountBusy = true
                deleteAccountError = ""
                Task {
                    let result = await daemon.deleteKaonaIdAccount()
                    deleteAccountBusy = false
                    switch result {
                    case .failed(let err):
                        deleteAccountError = err
                    case .deleted, .sessionEnded:
                        // Déconnecté dans les deux cas : la carte passe au formulaire, le message y est affiché.
                        if case .deleted = result {
                            accountDeletedNotice = true
                        } else {
                            accountSessionEndedNotice = true
                        }
                        kaonaCodeSent = false
                        kaonaCodeInput = ""
                        kaonaEmailInput = ""
                    }
                }
            }
            Button(KaonaL10n.tr("account.delete_cancel", lang), role: .cancel) {}
        } message: {
            Text(String(format: KaonaL10n.tr("account.delete_message", lang),
                        daemon.kaonaIdStatus.email ?? "Kaona ID"))
        }
    }

    // MARK: - Pokémon GO Keyboard Mode & PogoSphere Live Sync Card (off until a PogoSphere profile is chosen)
    private var pokemonGoKeyboardCard: some View {
        let pogoUser = KaonaSharedConfig.pogoProfileUsername
        let profileCount = KaonaPogoSearchCatalog.cachedPogoProfileSnapshot()?.missingByAttr.count ?? 0
        let remoteCount = KaonaPogoSearchCatalog.cachedRemoteKeywords().count
        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                HStack(spacing: 7) {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.94, green: 0.22, blue: 0.24), Color.white],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.black.opacity(0.75), lineWidth: 1))
                    Text(pogoUser.isEmpty
                         ? KaonaL10n.tr("settings.pogo_title", lang)
                         : "\(KaonaL10n.tr("settings.pogo_title", lang)) • \(pogoUser.uppercased())")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.65))
                        .lineLimit(1)
                }
                Spacer()
                Button(action: {
                    isSyncingPogoSphere = true
                    Task {
                        await KaonaPogoSearchCatalog.syncLiveFromPogoSphereAPI()
                        isSyncingPogoSphere = false
                        pogoSyncedJustNow = true
                        UINotificationFeedbackGenerator().notificationOccurred(.success)
                    }
                }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10, weight: .bold))
                        Text(
                            isSyncingPogoSphere
                                ? "…"
                                : (pogoSyncedJustNow
                                    ? KaonaL10n.tr("settings.pogo_synced", lang)
                                    : KaonaL10n.tr("settings.pogo_sync_btn", lang))
                        )
                        .font(.system(size: 10.5, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Capsule().fill(Color.white.opacity(0.13)))
                }
                .buttonStyle(.plain)
                .disabled(pogoUser.isEmpty || isSyncingPogoSphere)
            }

            Text(KaonaL10n.tr("settings.pogo_desc", lang))
                .font(.system(size: 11.5))
                .foregroundColor(Color(white: 0.72))

            HStack(spacing: 8) {
                TextField(
                    lang == .fr ? "Ton pseudo PogoSphere" : "Your PogoSphere username",
                    text: $pogoUsernameDraft
                )
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .font(.system(size: 12))
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.28))
                .cornerRadius(10)
                .onSubmit {
                    KaonaSharedConfig.pogoProfileUsername = pogoUsernameDraft
                    pogoUsernameDraft = KaonaSharedConfig.pogoProfileUsername
                }
                Button(lang == .fr ? "Enregistrer" : "Save") {
                    KaonaSharedConfig.pogoProfileUsername = pogoUsernameDraft
                    pogoUsernameDraft = KaonaSharedConfig.pogoProfileUsername
                    pogoSyncedJustNow = false
                    guard !pogoUsernameDraft.isEmpty else { return }
                    isSyncingPogoSphere = true
                    Task {
                        await KaonaPogoSearchCatalog.syncLiveFromPogoSphereAPI()
                        isSyncingPogoSphere = false
                        pogoSyncedJustNow = true
                    }
                }
                .font(.system(size: 11, weight: .semibold))
                .buttonStyle(.plain)
                .foregroundColor(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.white.opacity(0.13)))
            }

            kbToggleRow(titleKey: "settings.pogo_toggle", get: \.pokemonGoModeEnabled) { s, v in
                s.pokemonGoModeEnabled = v
            }

            if daemon.keyboardSettings.pokemonGoModeEnabled {
                kbToggleRow(titleKey: "settings.pogo_always_btn", get: \.alwaysShowPogoButtonInKeyboard) { s, v in
                    s.alwaysShowPogoButtonInKeyboard = v
                }
            }

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.system(size: 13))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        lang == .fr
                            ? (pogoUser.isEmpty
                                ? "Indique ton pseudo PogoSphere pour activer le mode : les filtres de ton profil (Shiny, Chanceux, XXL, XXS, Obscur, Purifié et 100%) se synchronisent ensuite en direct. Laisse vide pour le désactiver."
                                : "Synchronisé en direct avec ton profil PogoSphere (Shiny, Chanceux, XXL, XXS, Obscur, Purifié et 100%).")
                            : (pogoUser.isEmpty
                                ? "Enter your PogoSphere username to turn the mode on: your profile filters (Shiny, Lucky, XXL, XXS, Shadow, Purified & 100%) then live-sync. Leave empty to turn it off."
                                : "Live-synced with your PogoSphere profile (Shiny, Lucky, XXL, XXS, Shadow, Purified & 100%).")
                    )
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.72))
                    .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        if let profileURL = KaonaPogoSearchCatalog.profilePageURL {
                            Link("pogosphere.com/u/\(pogoUser) ↗", destination: profileURL)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                        }
                        Text("• \(profileCount)/7 profil + \(remoteCount) presets")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(Color(white: 0.55))
                    }
                }
            }
            .padding(10)
            .background(Color.black.opacity(0.28))
            .cornerRadius(13)
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private var lexiconAndSnippetsCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "character.book.closed.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    Text("\(KaonaL10n.tr("settings.lexicon", lang)) (\(daemon.customDictionary.count))")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundColor(.white)
                }
                Spacer()
                Button(action: {
                    dictionarySheetTab = 0
                    showDictionarySheet = true
                }) {
                    HStack(spacing: 4) {
                        Text(lang == .fr ? "Tout gérer" : "Manage all")
                            .font(.system(size: 11.5, weight: .bold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundColor(.black)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .background(Capsule().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 6) {
                TextField(
                    lang == .fr ? "Mot à protéger (ex. Kaonaya)" : "Word to protect (e.g. Kaonaya)",
                    text: $newDictWord
                )
                .font(.system(size: 13))
                .padding(9)
                .background(Color.black.opacity(0.35))
                .foregroundColor(.white)
                .cornerRadius(10)
                TextField(
                    lang == .fr ? "Remplacer (opt.)" : "Replace (opt.)",
                    text: $newDictRepl
                )
                .font(.system(size: 13))
                .padding(9)
                .background(Color.black.opacity(0.35))
                .foregroundColor(.white)
                .cornerRadius(10)
                Button("+") {
                    guard !newDictWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                    daemon.addDictionaryEntry(word: newDictWord, replacement: newDictRepl)
                    newDictWord = ""
                    newDictRepl = ""
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
                .font(.system(size: 15, weight: .bold))
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color(red: 0.56, green: 0.90, blue: 0.84)))
                .foregroundColor(.black)
            }

            // Compact preview of latest 5 protected/dictionary words (full searchable list opens via "Tout gérer")
            ForEach(daemon.customDictionary.prefix(5)) { item in
                let isProtectedOnly = item.word.caseInsensitiveCompare(item.replacement) == .orderedSame
                HStack {
                    if isProtectedOnly {
                        Text("**\(item.replacement)**")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                        Text(lang == .fr ? "· Protégé" : "· Protected")
                            .font(.system(size: 11))
                            .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                    } else {
                        Text("\(item.word) → **\(item.replacement)**")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                    }
                    Spacer()
                    Button(action: { daemon.removeDictionaryEntry(id: item.id) }) {
                        Image(systemName: "trash")
                            .font(.system(size: 11.5))
                            .foregroundColor(Color(white: 0.55))
                    }
                }
                .padding(.vertical, 2)
            }

            HStack(spacing: 8) {
                Button(action: {
                    dictionarySheetTab = 0
                    showDictionarySheet = true
                }) {
                    Text(
                        lang == .fr
                            ? "📖 Voir les \(daemon.customDictionary.count) mots du dictionnaire"
                            : "📖 View all \(daemon.customDictionary.count) dictionary words"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
                }
                .buttonStyle(.plain)
                Spacer()
                Button(action: {
                    dictionarySheetTab = 1
                    showDictionarySheet = true
                }) {
                    Text(
                        lang == .fr
                            ? "⚡ \(daemon.customSnippets.count + syncedAppleReplacements.count) raccourcis ›"
                            : "⚡ \(daemon.customSnippets.count + syncedAppleReplacements.count) shortcuts ›"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(white: 0.78))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color(red: 0.56, green: 0.90, blue: 0.84).opacity(0.28), lineWidth: 1)
        )
    }

    private func saveCloudKeysAndEngine() {
        KaonaSharedConfig.storedGroqApiKey = groqKeyInput
        KaonaSharedConfig.storedGeminiApiKey = geminiKeyInput
        if KaonaSharedConfig.hasV3Pairing {
            // Appairage v3 : l'adresse et le secret viennent du QR Code du PC. Les
            // champs peuvent dater d'avant l'appairage (adresse HTTP, ancien secret) : on ne les
            // écrit pas, on les remet à jour.
            serverURL = KaonaSharedConfig.engineBaseURL
            mobileTokenInput = ""
        } else {
            KaonaSharedConfig.engineBaseURL = serverURL
            KaonaSharedConfig.mobileEngineToken = mobileTokenInput
        }
        daemon.probePcReachabilityInBackground(force: true)
        showSavedKeysBanner = true
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            showSavedKeysBanner = false
        }
    }

    private var apiKeysAndPrivacyCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(KaonaL10n.tr("settings.cloud_keys", lang))
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Color(white: 0.62))

            HStack {
                Text("Groq API (Whisper Large v3 Turbo)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.85))
                Spacer()
                Link("Groq Console ↗", destination: URL(string: "https://console.groq.com/keys")!)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
            }
            SecureField("gsk_...", text: $groqKeyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 12, design: .monospaced))
                .padding(9)
                .background(Color.black.opacity(0.35))
                .foregroundColor(.white)
                .cornerRadius(10)

            HStack {
                Text("Google Gemini 2.5 Flash")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.85))
                Spacer()
                Link("Google AI Studio ↗", destination: URL(string: "https://aistudio.google.com/apikey")!)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Color(red: 0.62, green: 0.92, blue: 0.86))
            }
            SecureField("AIza...", text: $geminiKeyInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(size: 12, design: .monospaced))
                .padding(9)
                .background(Color.black.opacity(0.35))
                .foregroundColor(.white)
                .cornerRadius(10)

            Toggle(isOn: $cloudAIConsentGranted) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(KaonaL10n.tr("consent.cloud_toggle", lang))
                        .font(.system(size: 12.5))
                        .foregroundColor(Color(white: 0.88))
                    Text(KaonaL10n.tr("consent.cloud_toggle_hint", lang))
                        .font(.system(size: 10.5))
                        .foregroundColor(Color(white: 0.58))
                }
            }
            .onChange(of: cloudAIConsentGranted) { _, newValue in
                guard newValue != (KaonaSharedConfig.cloudAIConsent == true) else { return }
                if newValue {
                    // Turning it on goes through the same explicit question.
                    cloudAIConsentGranted = false
                    showCloudAIConsentAlert = true
                } else {
                    KaonaSharedConfig.cloudAIConsent = false
                }
            }

            Divider().background(Color.white.opacity(0.12))

            Toggle(isOn: $useHomePc) {
                Text("LAN / Tailscale Desktop Engine")
                    .font(.system(size: 12.5))
                    .foregroundColor(Color(white: 0.88))
            }
            .onChange(of: useHomePc) { _, newValue in
                KaonaSharedConfig.useHomePcWhenAvailable = newValue
                daemon.probePcReachabilityInBackground(force: true)
            }

            if useHomePc {
                if !KaonaSharedConfig.pairedPcName.isEmpty {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(daemon.isPcConnected ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(
                            daemon.isPcConnected
                                ? "Relié à \(KaonaSharedConfig.pairedPcName) (Zero-Trust Agent actif)"
                                : "\(KaonaSharedConfig.pairedPcName) jumelé (hors ligne Wi-Fi / Tailscale)"
                        )
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Color(white: 0.85))
                    }
                }
                TextField("http://192.0.2.10:18766", text: $serverURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 12, design: .monospaced))
                    .padding(9)
                    .background(Color.black.opacity(0.35))
                    .foregroundColor(.white)
                    .cornerRadius(10)

                SecureField("Secret d'appairage PC (auto via QR / Kaona ID)", text: $mobileTokenInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(size: 12, design: .monospaced))
                    .padding(9)
                    .background(Color.black.opacity(0.35))
                    .foregroundColor(.white)
                    .cornerRadius(10)

                if KaonaSharedConfig.hasV3Pairing {
                    // Seul moyen de quitter l'appairage v3 (un lien à l'ancien format
                    // est refusé tant qu'il existe).
                    Button(role: .destructive) {
                        KaonaSharedConfig.clearV3Pairing()
                        daemon.probePcReachabilityInBackground(force: true)
                    } label: {
                        Text(daemon.uiLanguage == .fr ? "Oublier ce PC" : "Forget this PC")
                            .font(.system(size: 12, weight: .semibold))
                    }
                }
            }

            HStack {
                Button(action: {
                    let hasKey = !(groqKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if hasKey && KaonaSharedConfig.cloudAIConsent == nil {
                        saveKeysAfterCloudAIConsent = true
                        showCloudAIConsentAlert = true
                    } else {
                        saveCloudKeysAndEngine()
                    }
                }) {
                    Text(showSavedKeysBanner ? "✓" : KaonaL10n.tr("settings.save", lang))
                        .font(.system(size: 12, weight: .bold))
                        .foregroundColor(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.white))
                }
                .buttonStyle(.plain)

                Spacer()
            }

            Text(KaonaL10n.tr("settings.privacy_note", lang))
                .font(.system(size: 11))
                .foregroundColor(Color(white: 0.60))
                .padding(.top, 4)
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    // MARK: - Secure Bug Report Modal (`POST <relay>/api/kaona-os/bug-report`, KaonaServices.relayBase)
    private var kaonaBugReportModalView: some View {
        NavigationStack {
            ZStack {
                Color(red: 0.05, green: 0.05, blue: 0.06).ignoresSafeArea()

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(KaonaL10n.tr("bug.subtitle", lang))
                            .font(.system(size: 12.5))
                            .foregroundColor(Color(white: 0.68))

                        HStack {
                            Text(KaonaL10n.tr("bug.category", lang))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white)
                            Spacer()
                            Picker("", selection: $bugCategory) {
                                ForEach(KaonaBugCategory.allCases) { cat in
                                    Text(KaonaL10n.tr("bug.cat.\(cat.rawValue)", lang)).tag(cat)
                                }
                            }
                            .pickerStyle(.menu)
                            .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
                        }
                        .padding(12)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(14)

                        ZStack(alignment: .topLeading) {
                            if bugMessage.isEmpty {
                                Text(KaonaL10n.tr("bug.message_placeholder", lang))
                                    .font(.system(size: 13))
                                    .foregroundColor(Color(white: 0.45))
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 16)
                            }
                            TextEditor(text: $bugMessage)
                                .frame(height: 120)
                                .scrollContentBackground(.hidden)
                                .padding(8)
                                .foregroundColor(.white)
                        }
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(16)
                        .overlay(
                            RoundedRectangle(cornerRadius: 16)
                                .stroke(Color.white.opacity(0.12), lineWidth: 1)
                        )

                        TextField(KaonaL10n.tr("bug.contact_placeholder", lang), text: $bugContact)
                            .font(.system(size: 13))
                            .padding(12)
                            .background(Color.white.opacity(0.06))
                            .foregroundColor(.white)
                            .cornerRadius(14)

                        if !bugErrorText.isEmpty {
                            Text(bugErrorText)
                                .font(.system(size: 12))
                                .foregroundColor(.orange)
                        }

                        if bugSentSuccess {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                                Text(KaonaL10n.tr("bug.sent", lang))
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundColor(.white)
                            }
                            .padding(.top, 4)
                        }

                        Button(action: {
                            submitBugReport()
                        }) {
                            HStack {
                                Spacer()
                                if isSubmittingBug {
                                    ProgressView()
                                        .tint(.black)
                                } else {
                                    Text(KaonaL10n.tr("bug.send", lang))
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundColor(.black)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 12)
                            .background(
                                Capsule().fill(
                                    bugMessage.trimmingCharacters(in: .whitespacesAndNewlines).count >= 8
                                        ? Color(red: 0.56, green: 0.90, blue: 0.84)
                                        : Color.white.opacity(0.25)
                                )
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSubmittingBug || bugMessage.trimmingCharacters(in: .whitespacesAndNewlines).count < 8)
                    }
                    .padding(18)
                }
            }
            .navigationTitle(KaonaL10n.tr("bug.title", lang))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(KaonaL10n.cancelButton(lang)) {
                        showBugReportSheet = false
                    }
                    .foregroundColor(Color(white: 0.78))
                }
            }
        }
        .environment(\.layoutDirection, lang.isRTL ? .rightToLeft : .leftToRight)
    }

    private var liveDictationAndTimeMachineCard: some View {
        let isLiveField = daemon.keyboardSettings.liveFieldStreamingDictation
        let tmWindow = daemon.keyboardSettings.timeMachineWindowSeconds
        let bufSec = min(tmWindow, daemon.timeMachineBufferedSeconds)
        let pendingTotal = daemon.pendingHomeRtxUpgradesCount + KaonaPromptArchitectCoordinator.shared.queuedPrompts.count

        return VStack(alignment: .leading, spacing: 12) {
            // 1. Live Field Streaming vs Kaona AI Cleanup Mode Switcher
            HStack(spacing: 7) {
                Image(systemName: isLiveField ? "bolt.fill" : "sparkles")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(isLiveField ? Color(red: 0.52, green: 0.94, blue: 0.84) : Color(red: 0.78, green: 0.64, blue: 1.0))
                Text(lang == .fr ? "MODE DICTÉE CLAVIER IOS" : "IOS KEYBOARD DICTATION MODE")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(Color(white: 0.65))
                Spacer()
            }

            HStack(spacing: 8) {
                Button(action: {
                    var next = daemon.keyboardSettings
                    next.liveFieldStreamingDictation = true
                    daemon.updateKeyboardSettings(next)
                    KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 11, weight: .bold))
                        Text(lang == .fr ? "Direct dans le champ" : "Live in Field")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundColor(isLiveField ? .black : .white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(isLiveField ? Color(red: 0.56, green: 0.92, blue: 0.84) : Color.white.opacity(0.08))
                    )
                }
                .buttonStyle(.plain)

                Button(action: {
                    var next = daemon.keyboardSettings
                    next.liveFieldStreamingDictation = false
                    daemon.updateKeyboardSettings(next)
                    KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }) {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 11, weight: .bold))
                        Text(lang == .fr ? "Nettoyage IA Kaona" : "Kaona AI Cleanup")
                            .font(.system(size: 12, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundColor(!isLiveField ? .white : Color(white: 0.82))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(!isLiveField ? Color(red: 0.44, green: 0.30, blue: 0.86) : Color.white.opacity(0.08))
                    )
                }
                .buttonStyle(.plain)
            }

            Text(
                isLiveField
                    ? (lang == .fr
                        ? "⚡ Dictée en direct : tes mots s’écrivent en direct dans le champ sélectionné pendant que tu parles (~0,1 s à la validation)."
                        : "⚡ Live dictation: words stream live directly into the selected field as you speak.")
                    : (lang == .fr
                        ? "✨ Nettoyage IA Kaona : reformule, ponctue et applique ton profil de ton (Moteur PC / Groq / Gemini) en fin de dictée."
                        : "✨ Kaona AI Cleanup: polishes grammar, punctuation & tone profile at the end of dictation.")
            )
            .font(.system(size: 11.5))
            .foregroundColor(Color(white: 0.72))
            .fixedSize(horizontal: false, vertical: true)

            Divider().background(Color.white.opacity(0.12))

            // 2. Retroactive Audio Time-Machine (-30s / -60s Circular RAM Ring Buffer + Auto-Cutout Walk Mode)
            HStack(spacing: 7) {
                Image(systemName: "gobackward.30")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(.orange)
                Text(KaonaL10n.tr("timemachine.title", lang))
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(Color(white: 0.65))
                Spacer()
                Text(
                    daemon.isStandbyMicWarm
                        ? (lang == .fr ? "RAM : \(bufSec)s / \(tmWindow)s" : "RAM: \(bufSec)s / \(tmWindow)s")
                        : (lang == .fr ? "Veille 0,0 % batt." : "0.0% Deep Sleep")
                )
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .foregroundColor(daemon.isStandbyMicWarm ? .orange : Color(white: 0.58))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.white.opacity(0.08)))
            }

            HStack(spacing: 8) {
                Button(action: {
                    Task {
                        _ = await daemon.captureTimeMachineRetroactive(seconds: tmWindow, injectToKeyboard: false)
                    }
                }) {
                    HStack(spacing: 6) {
                        if daemon.isCapturingTimeMachine {
                            ProgressView().scaleEffect(0.75).tint(.black)
                        } else {
                            Image(systemName: "gobackward.30")
                                .font(.system(size: 13, weight: .bold))
                        }
                        Text(
                            lang == .fr
                                ? "Rattraper -\(bufSec >= 2 ? bufSec : tmWindow) s"
                                : "Catch Last -\(bufSec >= 2 ? bufSec : tmWindow)s"
                        )
                        .font(.system(size: 12.5, weight: .bold))
                    }
                    .foregroundColor(bufSec >= 2 ? .black : Color(white: 0.85))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(bufSec >= 2 ? Color.orange : Color.white.opacity(0.10))
                    )
                }
                .buttonStyle(.plain)
                .disabled(daemon.isCapturingTimeMachine)

                if daemon.isTimeMachineWalkArmed {
                    Button(action: {
                        daemon.disarmTimeMachineWalkMode()
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: "stop.circle.fill")
                            Text(
                                lang == .fr
                                    ? "Couper Balade (\(max(1, daemon.timeMachineWalkRemainingSec / 60))m)"
                                    : "Stop Walk (\(max(1, daemon.timeMachineWalkRemainingSec / 60))m)"
                            )
                            .font(.system(size: 11.5, weight: .bold))
                            .lineLimit(1)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.72)))
                    }
                    .buttonStyle(.plain)
                } else {
                    Menu {
                        Button(lang == .fr ? "🚶 Balade 15 min (~0,7 % batterie)" : "🚶 15 min Walk (~0.7% battery)") {
                            daemon.armTimeMachineWalkMode(minutes: 15)
                        }
                        Button(lang == .fr ? "🚶 Balade 30 min (~1,4 % batterie)" : "🚶 30 min Walk (~1.4% battery)") {
                            daemon.armTimeMachineWalkMode(minutes: 30)
                        }
                        Button(lang == .fr ? "🚶 Discussion 60 min (~2,8 % batterie)" : "🚶 60 min Session (~2.8% battery)") {
                            daemon.armTimeMachineWalkMode(minutes: 60)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "figure.walk")
                                .font(.system(size: 12, weight: .bold))
                            Text(lang == .fr ? "Armer Mode Balade ▾" : "Arm Walk Mode ▾")
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.10)))
                    }
                }
            }

            // 3. Home Wi-Fi Auto-Flush & 4G/5G Zero-Data Live Status Strip
            if daemon.keyboardSettings.ecoMobileDataAutoFlushEnabled {
                HStack(spacing: 7) {
                    Image(systemName: daemon.isOnCellularOnly ? "antenna.radiowaves.left.and.right" : "wifi")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundColor(daemon.isOnCellularOnly ? .yellow : Color(red: 0.52, green: 0.94, blue: 0.84))
                    Text(
                        daemon.isOnCellularOnly
                            ? (lang == .fr
                                ? "Éco-Data 4G/5G actif (0 Mo audio exporté)\(pendingTotal > 0 ? " · \(pendingTotal) en attente RTX" : "")"
                                : "4G/5G Zero-Data active\(pendingTotal > 0 ? " · \(pendingTotal) queued for RTX" : "")")
                            : (daemon.isPcConnected
                                ? (lang == .fr ? "Wi-Fi Maison · Moteur PC prêt (< 1 s)" : "Home Wi-Fi · Local PC ready (< 1s)")
                                : (lang == .fr ? "Auto-Flush Wi-Fi Maison armé\(pendingTotal > 0 ? " (\(pendingTotal) en file)" : "")" : "Home Wi-Fi Auto-Flush armed"))
                    )
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(Color(white: 0.78))
                    .lineLimit(1)
                    Spacer()

                    if pendingTotal > 0 && !daemon.isOnCellularOnly {
                        Button(action: {
                            Task {
                                await daemon.triggerHomeWiFiAutoFlushIfNeeded(reason: "manual")
                            }
                        }) {
                            Text(daemon.isAutoFlushingHome ? "…" : "Flush RTX")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundColor(.black)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color(red: 0.56, green: 0.92, blue: 0.84)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    private func submitBugReport() {
        isSubmittingBug = true
        bugErrorText = ""
        let diagnostics: [String: String] = [
            "ios": UIDevice.current.systemVersion,
            "device": UIDevice.current.model,
            "state": daemon.state,
            "standbyWarm": daemon.isStandbyMicWarm ? "true" : "false",
            "localModel": modelManager.activeModelId,
            "kbAdded": daemon.isKeyboardAddedInSettings ? "true" : "false",
            "pcConnected": daemon.isPcConnected ? "true" : "false"
        ]
        Task { @MainActor in
            do {
                try await KaonaBugReportClient.submit(
                    category: bugCategory,
                    message: bugMessage,
                    contact: bugContact,
                    locale: lang.rawValue,
                    version: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "3.10.1",
                    diagnostics: diagnostics
                )
                isSubmittingBug = false
                bugSentSuccess = true
                bugMessage = ""
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    showBugReportSheet = false
                }
            } catch {
                isSubmittingBug = false
                bugErrorText = error.localizedDescription
            }
        }
    }
}

// MARK: - Kaona Clipboard v1 pairing card (relay; see KaonaClipboardRelay in Shared/KaonaSharedConfig.swift)
struct KaonaClipboardPairingCard: View {
    let lang: KaonaUILanguage
    @State private var paired: Bool = KaonaClipboardRelay.isPaired
    @State private var linkInput: String = ""
    @State private var status: String = ""
    /// Clé lue dans le lien collé, en attente de confirmation.
    @State private var pendingKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "doc.on.clipboard")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(red: 0.56, green: 0.90, blue: 0.84))
                Text("Kaona Clipboard")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Color(white: 0.65))
                Spacer()
                Text(KaonaClipboardRelay.t(paired ? "paired" : "not_paired", lang))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(paired ? Color(red: 0.62, green: 0.94, blue: 0.78) : Color(white: 0.62))
                    .lineLimit(1)
            }

            Text(KaonaClipboardRelay.t("desc", lang))
                .font(.system(size: 11.5))
                .foregroundColor(Color(white: 0.72))
                .fixedSize(horizontal: false, vertical: true)

            if paired {
                Button(KaonaClipboardRelay.t("unpair_btn", lang)) {
                    KaonaClipboardRelay.unpair()
                    paired = KaonaClipboardRelay.isPaired
                    status = ""
                }
                .buttonStyle(.bordered)
            } else {
                TextField(KaonaClipboardRelay.t("paste_hint", lang), text: $linkInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .keyboardType(.URL)
                    .font(.system(size: 12))
                    .padding(9)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.07)))
                Button(KaonaClipboardRelay.t("pair_btn", lang)) {
                    // « coller le lien » demande toujours confirmation.
                    if let key = KaonaClipboardRelay.parsePairingKey(linkInput.trimmingCharacters(in: .whitespacesAndNewlines)) {
                        pendingKey = key
                    } else {
                        status = KaonaClipboardRelay.t("pair_invalid", lang)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.56, green: 0.90, blue: 0.84))
                .foregroundColor(.black)
            }

            if !status.isEmpty {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundColor(Color(white: 0.8))
            }
        }
        .padding(15)
        .background(.ultraThinMaterial)
        .cornerRadius(24)
        .overlay(
            RoundedRectangle(cornerRadius: 24)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .onAppear { paired = KaonaClipboardRelay.isPaired }
        .alert(
            "Kaona Clipboard",
            isPresented: Binding(get: { pendingKey != nil }, set: { if !$0 { pendingKey = nil } }),
            presenting: pendingKey
        ) { key in
            Button(KaonaClipboardRelay.t("cancel", lang), role: .cancel) { pendingKey = nil }
            Button(KaonaClipboardRelay.t("pair_btn", lang)) {
                if KaonaClipboardRelay.pair(withKey: key) {
                    status = KaonaClipboardRelay.t("pair_ok", lang)
                    linkInput = ""
                } else {
                    status = KaonaClipboardRelay.t("pair_invalid", lang)
                }
                paired = KaonaClipboardRelay.isPaired
                pendingKey = nil
            }
        } message: { key in
            Text(KaonaClipboardRelay.pairingConfirmText(forNewKey: key, lang))
        }
    }
}
