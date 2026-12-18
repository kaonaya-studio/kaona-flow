import CryptoKit
import Foundation
import UIKit

public struct KaonaIdAccountStatus: Equatable {
    public var connected: Bool
    public var email: String?
    public var name: String?
    public var lastSyncAt: Date?
    public var lastError: String?
    public var pulledCount: Int
    public var pushedCount: Int

    public init(
        connected: Bool = false,
        email: String? = nil,
        name: String? = nil,
        lastSyncAt: Date? = nil,
        lastError: String? = nil,
        pulledCount: Int = 0,
        pushedCount: Int = 0
    ) {
        self.connected = connected
        self.email = email
        self.name = name
        self.lastSyncAt = lastSyncAt
        self.lastError = lastError
        self.pulledCount = pulledCount
        self.pushedCount = pushedCount
    }
}

public struct KaonaPendingCloudMutation: Codable, Equatable {
    public var kind: String
    public var itemId: String
    public var jsonPayload: String?
    public var deleted: Bool
    public var atMs: Int64

    public init(kind: String, itemId: String, jsonPayload: String?, deleted: Bool, atMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000.0)) {
        self.kind = kind
        self.itemId = itemId
        self.jsonPayload = jsonPayload
        self.deleted = deleted
        self.atMs = atMs
    }
}

public final class KaonaIdClient {
    public static let shared = KaonaIdClient()

    private let baseURL = KaonaSharedConfig.kaonaApiBaseURL
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12.0
        cfg.timeoutIntervalForResource = 20.0
        return URLSession(configuration: cfg)
    }()

    private init() {}

    // Exact match with Python `_key_id(natural)` in `engine/sync/kaona_id.py`
    public static func keyId(_ natural: String) -> String {
        let normalized = natural.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let digest = Insecure.SHA1.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    public var token: String? {
        get { KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_id_token") }
        set {
            KaonaSharedConfig.setSharedKeychainString(newValue, forKey: "kaona_id_token")
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        }
    }

    public var email: String? {
        get { KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_id_email") }
        set {
            let clean = newValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            KaonaSharedConfig.setSharedKeychainString(clean, forKey: "kaona_id_email")
            if let clean = clean, !clean.isEmpty {
                KaonaSharedConfig.sharedDefaults.set(clean, forKey: "kaona_id_authed_email")
            } else {
                KaonaSharedConfig.sharedDefaults.removeObject(forKey: "kaona_id_authed_email")
            }
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        }
    }

    public var userName: String? {
        get { KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_id_name") }
        set { KaonaSharedConfig.setSharedKeychainString(newValue, forKey: "kaona_id_name") }
    }

    public var userId: String? {
        get { KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_id_user_id") }
        set { KaonaSharedConfig.setSharedKeychainString(newValue, forKey: "kaona_id_user_id") }
    }

    private var cursor: Int64 {
        get {
            if let kc = KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_id_cursor_v2_kc"),
               let val = Int64(kc) {
                return val
            }
            guard let s = KaonaSharedConfig.sharedDefaults.string(forKey: "kaona_id_cursor_v2"),
                  let val = Int64(s) else { return 0 }
            return val
        }
        set {
            let str = String(newValue)
            KaonaSharedConfig.sharedDefaults.set(str, forKey: "kaona_id_cursor_v2")
            KaonaSharedConfig.setSharedKeychainString(str, forKey: "kaona_id_cursor_v2_kc")
        }
    }

    private var keyboardCursor: Int64 {
        get {
            if let kc = KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_id_kb_cursor_v1_kc"),
               let val = Int64(kc) {
                return val
            }
            guard let s = KaonaSharedConfig.sharedDefaults.string(forKey: "kaona_id_kb_cursor_v1"),
                  let val = Int64(s) else { return 0 }
            return val
        }
        set {
            let str = String(newValue)
            KaonaSharedConfig.sharedDefaults.set(str, forKey: "kaona_id_kb_cursor_v1")
            KaonaSharedConfig.setSharedKeychainString(str, forKey: "kaona_id_kb_cursor_v1_kc")
        }
    }

    private let extSyncLock = NSLock()
    private var isExtensionSyncInFlight: Bool = false

    private func tryAcquireExtensionSync() -> Bool {
        extSyncLock.lock()
        defer { extSyncLock.unlock() }
        if isExtensionSyncInFlight { return false }
        isExtensionSyncInFlight = true
        return true
    }

    private func releaseExtensionSync() {
        extSyncLock.lock()
        isExtensionSyncInFlight = false
        extSyncLock.unlock()
    }

    private var pendingMutations: [KaonaPendingCloudMutation] {
        get {
            if let kcData = KaonaSharedConfig.getSharedKeychainData(forKey: "kaona_id_pending_mutations"),
               let list = try? JSONDecoder().decode([KaonaPendingCloudMutation].self, from: kcData) {
                return list
            }
            guard let data = KaonaSharedConfig.sharedDefaults.data(forKey: "kaona_id_pending_mutations"),
                  let list = try? JSONDecoder().decode([KaonaPendingCloudMutation].self, from: data) else {
                return []
            }
            return list
        }
        set {
            if newValue.isEmpty {
                KaonaSharedConfig.sharedDefaults.removeObject(forKey: "kaona_id_pending_mutations")
                KaonaSharedConfig.setSharedKeychainData(nil, forKey: "kaona_id_pending_mutations")
            } else if let data = try? JSONEncoder().encode(Array(newValue.suffix(400))) {
                KaonaSharedConfig.sharedDefaults.set(data, forKey: "kaona_id_pending_mutations")
                KaonaSharedConfig.setSharedKeychainData(data, forKey: "kaona_id_pending_mutations")
            }
        }
    }

    public var isAuthenticated: Bool {
        !(token ?? "").isEmpty
    }

    public var currentStatus: KaonaIdAccountStatus {
        let tok = token
        let lastTs = KaonaSharedConfig.sharedDefaults.double(forKey: "kaona_id_last_sync_ts")
        return KaonaIdAccountStatus(
            connected: !(tok ?? "").isEmpty,
            email: email,
            name: userName,
            lastSyncAt: lastTs > 0 ? Date(timeIntervalSince1970: lastTs) : nil,
            lastError: nil,
            pulledCount: KaonaSharedConfig.sharedDefaults.integer(forKey: "kaona_id_last_pulled"),
            pushedCount: KaonaSharedConfig.sharedDefaults.integer(forKey: "kaona_id_last_pushed")
        )
    }

    // MARK: - Queue Outgoing Mutations From iPhone
    public func enqueueMutation(kind: String, naturalKey: String, dataDict: [String: Any]?, deleted: Bool) {
        let id = Self.keyId(naturalKey)
        var jsonStr: String? = nil
        if let d = dataDict, let encoded = try? JSONSerialization.data(withJSONObject: d) {
            jsonStr = String(data: encoded, encoding: .utf8)
        }
        var queue = pendingMutations.filter { !($0.kind == kind && $0.itemId == id) }
        queue.append(KaonaPendingCloudMutation(kind: kind, itemId: id, jsonPayload: jsonStr, deleted: deleted))
        pendingMutations = queue
    }

    // MARK: - Auth Flow (Magic Code by Email)
    public func sendMagicCode(to rawEmail: String) async throws {
        let cleanEmail = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleanEmail.contains("@") else {
            throw NSError(domain: "KaonaID", code: 400, userInfo: [NSLocalizedDescriptionKey: "Adresse e-mail invalide."])
        }
        _ = try await requestJSON(method: "POST", path: "/v1/auth/magic-link", body: ["email": cleanEmail], bearer: nil)
    }

    public func verifyMagicCode(email rawEmail: String, code rawCode: String) async throws -> KaonaIdAccountStatus {
        let cleanEmail = rawEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanCode = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let deviceLabel = await MainActor.run { "Kaona Speech · \(UIDevice.current.name) (iOS)" }

        let resp = try await requestJSON(
            method: "POST",
            path: "/v1/auth/magic-link/verify",
            body: [
                "email": cleanEmail,
                "code": cleanCode,
                "device": String(deviceLabel.prefix(120))
            ],
            bearer: nil
        )
        guard let newToken = resp["token"] as? String, !newToken.isEmpty else {
            throw NSError(domain: "KaonaID", code: 401, userInfo: [NSLocalizedDescriptionKey: "Code invalide ou expiré."])
        }

        let userObj = resp["user"] as? [String: Any]
        let newUid = userObj?["id"].map { "\($0)" } ?? cleanEmail
        if userId != newUid {
            cursor = 0
            keyboardCursor = 0
            pendingMutations = []
        }

        token = newToken
        userId = newUid
        await refreshAdminFlag()
        email = (userObj?["email"] as? String) ?? cleanEmail
        userName = (userObj?["name"] as? String)
            ?? (userObj?["handle"] as? String)
            ?? cleanEmail.components(separatedBy: "@").first

        return currentStatus
    }

    /// Mirrors `isAdmin` of GET /v1/auth/me into the shared flag read by the app and the keyboard.
    /// Network error: the last known value stays. Refused session (401): the flag falls.
    public func refreshAdminFlag() async {
        guard let tok = token, !tok.isEmpty else {
            KaonaSharedConfig.isKaonaAdminSession = false
            return
        }
        do {
            let me = try await requestJSON(method: "GET", path: "/v1/auth/me", body: nil, bearer: tok)
            KaonaSharedConfig.isKaonaAdminSession = (me["isAdmin"] as? Bool) == true
        } catch let error as NSError where error.domain == "KaonaID" && error.code == 401 {
            KaonaSharedConfig.isKaonaAdminSession = false
        } catch {
            // Offline or server unreachable: keep the last known value.
        }
    }

    public func logout() async {
        if let tok = token, !tok.isEmpty {
            _ = try? await requestJSON(method: "POST", path: "/v1/auth/logout", body: [:], bearer: tok)
        }
        token = nil
        email = nil
        KaonaSharedConfig.isKaonaAdminSession = false
        KaonaSharedConfig.sharedDefaults.removeObject(forKey: "kaona_id_last_sync_ts")
        KaonaSharedConfig.sharedDefaults.removeObject(forKey: "kaona_ipc_has_token")
        KaonaSharedConfig.sharedDefaults.removeObject(forKey: "kaona_ipc_authed_email")
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
    }

    /// « Delete my account » (App Store 5.1.1(v)) : kaona-api efface le compte Kaona ID
    /// et tout ce qu'il garde, pour toutes les applis Kaona (DELETE /v1/me, la route
    /// qu'utilise Kaona Player). Puis cet iPhone oublie le compte : session, file
    /// d'envoi et curseurs de synchro. Les dictées gardées sur l'iPhone restent.
    /// En cas d'échec (réseau, 5xx…), rien n'est effacé ici et l'erreur remonte.
    ///
    /// Un 401 est à part : kaona-api refuse le jeton, soit parce que la session a expiré,
    /// soit parce qu'une demande précédente a bien supprimé le compte et que sa réponse
    /// s'est perdue. Les deux cas ne se distinguent pas. L'iPhone oublie alors le compte
    /// (rien de lui ne doit repartir ailleurs) et renvoie `.sessionEnded`, sans affirmer
    /// que le compte est supprimé.
    public enum AccountDeletionOutcome {
        case deleted
        case sessionEnded
    }

    public func deleteAccount() async throws -> AccountDeletionOutcome {
        guard let tok = token, !tok.isEmpty else {
            forgetAccountLocally()
            return .sessionEnded
        }
        do {
            _ = try await requestJSON(method: "DELETE", path: "/v1/me", body: nil, bearer: tok, session: slowSession)
        } catch let error as NSError where error.domain == "KaonaID" && error.code == 401 {
            forgetAccountLocally()
            return .sessionEnded
        }
        forgetAccountLocally()
        return .deleted
    }

    /// La suppression efface tout le compte en une transaction : plus de temps que les 12 s habituelles.
    private let slowSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30.0
        cfg.timeoutIntervalForResource = 40.0
        return URLSession(configuration: cfg)
    }()

    /// Le compte n'existe plus : rien de lui ne doit repartir vers un autre compte.
    /// Les clés Groq et Gemini restent : celles tirées du compte (syncNow, « Pull API keys ») et
    /// celles saisies dans Réglages partagent le même emplacement du Trousseau, sans trace de leur
    /// origine. Les effacer pourrait supprimer la clé de l'utilisateur ; l'alerte de suppression
    /// (account.delete_message) dit donc qu'elles restent sur l'iPhone.
    private func forgetAccountLocally() {
        pendingMutations = []
        cursor = 0
        keyboardCursor = 0
        token = nil
        email = nil
        userName = nil
        userId = nil
        KaonaSharedConfig.isKaonaAdminSession = false
        for key in ["kaona_id_last_sync_ts", "kaona_id_last_pulled", "kaona_id_last_pushed",
                    "kaona_ipc_has_token", "kaona_ipc_authed_email"] {
            KaonaSharedConfig.sharedDefaults.removeObject(forKey: key)
        }
        KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
    }

    /// One-time local container bootstrap (used when pairing/provisioning an already-authenticated Kaona ID session).
    /// Immediately deletes the bootstrap file from disk after importing into the shared Keychain group.
    @discardableResult
    public func ingestDeviceBootstrapIfPresent() -> Bool {
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        let bootstrapURL = docs.appendingPathComponent("kaona_id_bootstrap.json")
        guard FileManager.default.fileExists(atPath: bootstrapURL.path) else {
            return false
        }
        defer {
            try? FileManager.default.removeItem(at: bootstrapURL)
        }
        guard let data = try? Data(contentsOf: bootstrapURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let bootToken = (json["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !bootToken.isEmpty,
              let bootEmail = (json["email"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              bootEmail.contains("@") else {
            return false
        }

        let bootUid = (json["user_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? bootEmail
        let bootName = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? bootEmail.components(separatedBy: "@").first

        if userId != bootUid && !(userId ?? "").isEmpty {
            cursor = 0
            keyboardCursor = 0
            pendingMutations = []
        }
        self.token = bootToken
        self.userId = bootUid
        self.email = bootEmail
        self.userName = bootName
        return true
    }

    // MARK: - Bidirectional Incremental Sync (Pull + Push + API Keys)
    public struct SyncOutcome {
        public let dictionary: [KaonaDictEntry]
        public let snippets: [KaonaSnippetEntry]
        public let styles: [KaonaSyncedStyleProfile]
        public let history: [KaonaHistoryEntry]
        public let notes: [KaonaNoteEntry]
        public let pulled: Int
        public let pushed: Int
        public let syncedKeysCount: Int
    }

    private static func isActiveFlag(_ raw: Any?) -> Bool {
        guard let raw = raw else { return true }
        if let b = raw as? Bool { return b }
        if let i = raw as? Int { return i != 0 }
        if let n = raw as? NSNumber { return n.intValue != 0 }
        if let s = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if s == "0" || s == "false" || s == "no" { return false }
        }
        return true
    }

    private static func boolFlag(_ raw: Any?, default defaultVal: Bool) -> Bool {
        guard let raw = raw else { return defaultVal }
        if let b = raw as? Bool { return b }
        if let i = raw as? Int { return i != 0 }
        if let n = raw as? NSNumber { return n.intValue != 0 }
        if let s = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            if s == "0" || s == "false" { return false }
            if s == "1" || s == "true" { return true }
        }
        return defaultVal
    }

    public func syncNow(
        currentDictionary: [KaonaDictEntry],
        currentSnippets: [KaonaSnippetEntry],
        currentStyles: [KaonaSyncedStyleProfile] = KaonaSharedConfig.syncedStyleProfiles,
        currentHistory: [KaonaHistoryEntry],
        currentNotes: [KaonaNoteEntry],
        useKeyboardCursor: Bool = false
    ) async throws -> SyncOutcome {
        guard let tok = token, !tok.isEmpty else {
            throw NSError(domain: "KaonaID", code: 401, userInfo: [NSLocalizedDescriptionKey: "Non connecté à Kaona ID."])
        }
        // Strict no-network mode: no sync at all, before anything is queued or marked as sent.
        try KaonaNetworkGate.ensureAllowed()

        // Administrator flag (Pokémon GO mode) refreshed from GET /v1/auth/me at each sync
        await refreshAdminFlag()

        // Ensure authenticated email is mirrored & refreshed
        if let existingEmail = email, !existingEmail.isEmpty {
            KaonaSharedConfig.sharedDefaults.set(existingEmail, forKey: "kaona_id_authed_email")
        } else if let meResp = try? await requestJSON(method: "GET", path: "/v1/auth/me", body: nil, bearer: tok) {
            let userDict = (meResp["user"] as? [String: Any]) ?? meResp
            if let fetchedEmail = userDict["email"] as? String, !fetchedEmail.isEmpty {
                self.email = fetchedEmail
            }
        }

        var dictList = currentDictionary
        var snipList = currentSnippets
        var styleList = currentStyles
        var histList = currentHistory
        var noteList = currentNotes

        var pulled = 0
        var cur = useKeyboardCursor ? keyboardCursor : cursor
        let didMigrateMemoryCorpus = KaonaSharedConfig.sharedDefaults.bool(forKey: "kaona_migrated_memory_v340")
        let didMigrateStylesAndConfs = KaonaSharedConfig.sharedDefaults.bool(forKey: "kaona_migrated_styles_v370")
        let didMigrateRawHist = KaonaSharedConfig.sharedDefaults.bool(forKey: "kaona_migrated_raw_hist_v371")
        if !useKeyboardCursor && (!didMigrateMemoryCorpus || !didMigrateStylesAndConfs || !didMigrateRawHist) {
            cur = 0
        }

        var memoryBatch: [KaonaMemoryEntry] = []
        var memoryDeletedIds = Set<String>()
        #if KAONA_MAIN_APP
        var pulledConferences: [KaonaConferenceRecord] = []
        var deletedConferenceKeyIds = Set<String>()
        var pulledVoiceprints: [(name: String, pitchHz: Double, samples: Int)] = []
        #endif

        // 1. Pull changes from Kaona ID since cursor
        var safetyPages = 0
        var reachedEndOfStream = true
        while safetyPages < 200 {
            safetyPages += 1
            let page = try await requestJSON(method: "GET", path: "/v1/me/speech?since=\(cur)", body: nil, bearer: tok)
            if let items = page["items"] as? [[String: Any]] {
                for item in items {
                    guard let kind = item["kind"] as? String else { continue }
                    let deleted = (item["deleted"] as? Bool) ?? false
                    let data = item["data"] as? [String: Any]
                    let itemId = (item["id"] as? String) ?? ""

                    switch kind {
                    case "dictionary":
                        let word = ((data?["word"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let isActive = Self.isActiveFlag(data?["is_active"])
                        if deleted || !isActive {
                            dictList.removeAll { Self.keyId($0.word) == itemId || (!word.isEmpty && $0.word.caseInsensitiveCompare(word) == .orderedSame) }
                        } else if !word.isEmpty {
                            let repl = ((data?["replacement"] as? String) ?? word).trimmingCharacters(in: .whitespacesAndNewlines)
                            if let idx = dictList.firstIndex(where: { $0.word.caseInsensitiveCompare(word) == .orderedSame }) {
                                dictList[idx].word = word
                                dictList[idx].replacement = repl.isEmpty ? word : repl
                            } else {
                                dictList.insert(KaonaDictEntry(word: word, replacement: repl.isEmpty ? word : repl), at: 0)
                            }
                            pulled += 1
                        }

                    case "snippet":
                        let trig = ((data?["trigger_phrase"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        let isActive = Self.isActiveFlag(data?["is_active"])
                        if deleted || !isActive {
                            snipList.removeAll { Self.keyId($0.trigger) == itemId || (!trig.isEmpty && $0.trigger.caseInsensitiveCompare(trig) == .orderedSame) }
                        } else if !trig.isEmpty {
                            let exp = ((data?["expansion"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !exp.isEmpty else { continue }
                            if let idx = snipList.firstIndex(where: { $0.trigger.caseInsensitiveCompare(trig) == .orderedSame }) {
                                snipList[idx].trigger = trig
                                snipList[idx].expansion = exp
                            } else {
                                snipList.insert(KaonaSnippetEntry(trigger: trig, expansion: exp), at: 0)
                            }
                            pulled += 1
                        }

                    case "style":
                        let sid = ((data?["id"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if deleted {
                            styleList.removeAll {
                                !$0.isBuiltin && (Self.keyId($0.id) == itemId || (!sid.isEmpty && $0.id == sid))
                            }
                        } else if let d = data, !sid.isEmpty {
                            let name = ((d["name"] as? String) ?? sid).trimmingCharacters(in: .whitespacesAndNewlines)
                            let desc = ((d["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let appPatterns = ((d["app_patterns"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let tonePrompt = ((d["tone_prompt"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let rawLang = ((d["language"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let cleanLang = (rawLang.lowercased() == "default" || rawLang.lowercased() == "auto") ? "" : rawLang
                            let defaultBuiltin = ["code", "chat", "email", "creative", "default"].contains(sid.lowercased())
                            let isBuiltin = Self.boolFlag(d["is_builtin"], default: defaultBuiltin)
                            // Skip unmodified desktop built-ins that already correspond to iOS native KaonaStyleProfile
                            // UNLESS the user customized their language lock or non-default tone on Desktop
                            if isBuiltin && cleanLang.isEmpty {
                                continue
                            }
                            let profile = KaonaSyncedStyleProfile(
                                id: sid,
                                name: name.isEmpty ? sid : name,
                                description: desc,
                                appPatterns: appPatterns,
                                tonePrompt: tonePrompt,
                                autoFormatLists: Self.boolFlag(d["auto_format_lists"], default: true),
                                preserveTechnicalTerms: Self.boolFlag(d["preserve_technical_terms"], default: true),
                                language: cleanLang,
                                isBuiltin: isBuiltin
                            )
                            if let idx = styleList.firstIndex(where: { $0.id == sid }) {
                                styleList[idx] = profile
                            } else {
                                styleList.append(profile)
                            }
                            pulled += 1
                        }

                    case "history":
                        let hid = (data?["id"] as? String) ?? ""
                        if deleted {
                            histList.removeAll { Self.keyId($0.id) == itemId || (!hid.isEmpty && $0.id == hid) }
                            if !hid.isEmpty { memoryDeletedIds.insert("hist_\(hid)") }
                        } else if let d = data {
                            let rawVal = ((d["raw_text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let polished = ((d["polished_text"] as? String) ?? rawVal).trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !polished.isEmpty else { continue }
                            let entryId = hid.isEmpty ? (itemId.isEmpty ? UUID().uuidString : itemId) : hid
                            let createdIso = (d["created_at"] as? String) ?? ISO8601DateFormatter().string(from: Date())
                            let tsMs: Int64 = (d["timestamp_ms"] as? Int64)
                                ?? Int64((d["timestamp_ms"] as? Int) ?? Int(Date().timeIntervalSince1970 * 1000))
                            let appName = (d["app_name"] as? String) ?? "Bureau"
                            let winTitle = ((d["window_title"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let isIOS = appName.lowercased().contains("ios") || appName.lowercased().contains("iphone")
                            let isMac = appName.lowercased().contains("mac")
                            let devLabel = isIOS ? "iPhone" : (isMac ? "Mac • \(appName)" : "PC • \(appName)")
                            let prov = (d["llm_provider"] as? String) ?? "Kaona Flow"
                            let existingIdx = histList.firstIndex(where: { $0.id == entryId })
                                ?? histList.firstIndex(where: { $0.text == polished && abs($0.timestampMs - tsMs) < 5000 })
                            let preservedLocalRaw = existingIdx.flatMap { histList[$0].rawText }
                            let preservedLocalAudio = existingIdx.flatMap { histList[$0].audioFileName }
                            let resolvedRaw: String? = {
                                if !rawVal.isEmpty && rawVal != polished {
                                    return rawVal
                                }
                                if let localRaw = preservedLocalRaw, !localRaw.isEmpty {
                                    return localRaw
                                }
                                return rawVal.isEmpty ? nil : rawVal
                            }()
                            let entry = KaonaHistoryEntry(
                                id: entryId,
                                text: polished,
                                rawText: resolvedRaw,
                                audioFileName: preservedLocalAudio,
                                time: Self.shortTime(fromISO: createdIso),
                                createdAtISO: createdIso,
                                timestampMs: tsMs,
                                ms: existingIdx.map { histList[$0].ms } ?? 0,
                                engine: prov,
                                device: devLabel,
                                syncedToPC: true,
                                syncedToCloud: true
                            )
                            if let idx = existingIdx {
                                histList[idx] = entry
                            } else {
                                histList.append(entry)
                            }
                            memoryBatch.append(
                                KaonaMemoryEntry(
                                    id: "hist_\(entryId)",
                                    kind: "history",
                                    title: "",
                                    content: polished,
                                    device: isIOS ? "iPhone" : (isMac ? "Mac" : "PC"),
                                    appName: appName,
                                    windowTitle: winTitle,
                                    createdAtISO: createdIso,
                                    timestampMs: tsMs
                                )
                            )
                            pulled += 1
                        }

                    case "note":
                        let nid = (data?["id"] as? String) ?? ""
                        if deleted {
                            noteList.removeAll { Self.keyId($0.id) == itemId || (!nid.isEmpty && $0.id == nid) }
                            if !nid.isEmpty { memoryDeletedIds.insert("note_\(nid)") }
                        } else if let d = data {
                            let content = ((d["content"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let title = ((d["title"] as? String) ?? "Note vocale").trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !content.isEmpty || !title.isEmpty else { continue }
                            let entryId = nid.isEmpty ? (itemId.isEmpty ? UUID().uuidString : itemId) : nid
                            let createdIso = (d["created_at"] as? String) ?? ISO8601DateFormatter().string(from: Date())
                            let updatedIso = (d["updated_at"] as? String) ?? createdIso
                            let tsMs: Int64 = (d["timestamp_ms"] as? Int64)
                                ?? Int64((d["timestamp_ms"] as? Int) ?? Int(Date().timeIntervalSince1970 * 1000))
                            let cleanTitle = title.isEmpty ? "Note vocale" : title
                            let note = KaonaNoteEntry(
                                id: entryId,
                                title: cleanTitle,
                                content: content,
                                createdAt: createdIso,
                                updatedAt: updatedIso,
                                timestampMs: tsMs
                            )
                            if let idx = noteList.firstIndex(where: { $0.id == entryId }) {
                                noteList[idx] = note
                            } else {
                                noteList.append(note)
                            }
                            memoryBatch.append(
                                KaonaMemoryEntry(
                                    id: "note_\(entryId)",
                                    kind: "note",
                                    title: cleanTitle,
                                    content: content,
                                    device: "Kaona ID",
                                    appName: "Notes",
                                    windowTitle: cleanTitle,
                                    createdAtISO: createdIso,
                                    timestampMs: tsMs
                                )
                            )
                            pulled += 1
                        }

                    case "conference":
                        let cid = (data?["id"] as? String) ?? ""
                        if deleted {
                            if !cid.isEmpty {
                                memoryDeletedIds.insert("conf_\(cid)")
                                #if KAONA_MAIN_APP
                                deletedConferenceKeyIds.insert(cid)
                                #endif
                            }
                            #if KAONA_MAIN_APP
                            if !itemId.isEmpty {
                                deletedConferenceKeyIds.insert(itemId)
                            }
                            #endif
                        } else if let d = data {
                            let title = ((d["title"] as? String) ?? "Réunion").trimmingCharacters(in: .whitespacesAndNewlines)
                            let hybridNotes = ((d["granola_summary"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let compacted = ((d["compacted_summary"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let humanNotes = ((d["human_notes"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let transcript = ((d["full_transcript"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let entryId = cid.isEmpty ? (itemId.isEmpty ? UUID().uuidString : itemId) : cid
                            let createdIso = (d["created_at"] as? String) ?? ISO8601DateFormatter().string(from: Date())
                            let tsMs: Int64 = (d["timestamp_ms"] as? Int64)
                                ?? Int64((d["timestamp_ms"] as? Int) ?? Int(Date().timeIntervalSince1970 * 1000))
                            #if KAONA_MAIN_APP
                            let durationSec = (d["duration_sec"] as? Double)
                                ?? Double((d["duration_sec"] as? Int) ?? 0)

                            if let decodedConf = KaonaConferenceManager.decodeCloudConferencePayload(
                                d,
                                fallbackId: entryId,
                                fallbackCreatedIso: createdIso,
                                fallbackDurationSec: durationSec
                            ) {
                                pulledConferences.append(decodedConf)
                            }
                            #endif

                            let combined = [hybridNotes, compacted, humanNotes, String(transcript.prefix(1800))]
                                .filter { !$0.isEmpty }
                                .joined(separator: "\n\n")
                            if !combined.isEmpty {
                                memoryBatch.append(
                                    KaonaMemoryEntry(
                                        id: "conf_\(entryId)",
                                        kind: "conference",
                                        title: title.isEmpty ? "Réunion" : title,
                                        content: combined,
                                        device: "Kaona ID",
                                        appName: "Réunion",
                                        windowTitle: title,
                                        createdAtISO: createdIso,
                                        timestampMs: tsMs
                                    )
                                )
                            }
                            pulled += 1
                        }

                    case "voiceprint":
                        #if KAONA_MAIN_APP
                        if !deleted,
                           let d = data,
                           let spkName = (d["speaker_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !spkName.isEmpty {
                            let f0 = (d["f0_hz"] as? Double) ?? Double((d["f0_hz"] as? Int) ?? 0)
                            let cnt = (d["sample_count"] as? Int) ?? 1
                            if f0 >= 75.0 && f0 <= 320.0 {
                                pulledVoiceprints.append((name: spkName, pitchHz: f0, samples: max(1, cnt)))
                            }
                        }
                        #else
                        break
                        #endif

                    case "setting":
                        // Appairage v3 : tant qu'il existe, cet ancien format v2 (psk,
                        // adresses HTTP) n'écrase ni le secret ni les adresses.
                        if !deleted,
                           !KaonaSharedConfig.hasV3Pairing,
                           let d = data,
                           (d["key"] as? String) == "pc_mobile_gateway_pairing",
                           let val = d["value"] as? [String: Any] {
                            // Format v2 : champ `psk`.
                            let tokVal = ((val["psk"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let lanUrl = ((val["lan_url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let tsUrl = ((val["tailscale_url"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            let hostName = ((val["hostname"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                            if !tokVal.isEmpty {
                                KaonaSharedConfig.mobileEngineToken = tokVal
                            }
                            if !tsUrl.isEmpty {
                                KaonaSharedConfig.tailscaleEngineBaseURL = tsUrl
                            }
                            if !lanUrl.isEmpty {
                                KaonaSharedConfig.engineBaseURL = lanUrl
                            } else if !tsUrl.isEmpty && KaonaSharedConfig.engineBaseURL.isEmpty {
                                KaonaSharedConfig.engineBaseURL = tsUrl
                            }
                            if !hostName.isEmpty {
                                KaonaSharedConfig.pairedPcName = hostName
                            }
                            if !lanUrl.isEmpty || !tsUrl.isEmpty {
                                KaonaSharedConfig.useHomePcWhenAvailable = true
                            }
                        }

                    default:
                        break
                    }
                }
            }
            if let nowVal = page["now"] as? Int64 {
                cur = nowVal
            } else if let nowInt = page["now"] as? Int {
                cur = Int64(nowInt)
            }
            let hasMore = (page["more"] as? Bool) ?? false
            if !hasMore {
                reachedEndOfStream = true
                break
            } else {
                reachedEndOfStream = false
            }
        }
        if useKeyboardCursor {
            keyboardCursor = cur
        } else {
            cursor = cur
            if reachedEndOfStream {
                if !didMigrateMemoryCorpus {
                    KaonaSharedConfig.sharedDefaults.set(true, forKey: "kaona_migrated_memory_v340")
                }
                if !didMigrateStylesAndConfs {
                    KaonaSharedConfig.sharedDefaults.set(true, forKey: "kaona_migrated_styles_v370")
                }
                if !didMigrateRawHist {
                    KaonaSharedConfig.sharedDefaults.set(true, forKey: "kaona_migrated_raw_hist_v371")
                }
            }
        }
        if !memoryBatch.isEmpty || !memoryDeletedIds.isEmpty {
            let batchToCommit = memoryBatch
            let deletedToCommit = memoryDeletedIds
            await MainActor.run {
                KaonaMemoryEngine.shared.upsertBatch(batchToCommit, deletedIds: deletedToCommit)
            }
        }
        #if KAONA_MAIN_APP
        if !pulledConferences.isEmpty || !deletedConferenceKeyIds.isEmpty || !pulledVoiceprints.isEmpty {
            let confBatch = pulledConferences
            let confDel = deletedConferenceKeyIds
            let vpBatch = pulledVoiceprints
            await MainActor.run {
                KaonaConferenceManager.shared.ingestSyncedConferencesFromCloud(
                    confBatch,
                    deletedIdsOrKeyIds: confDel,
                    voiceprintsBatch: vpBatch
                )
            }
        }
        #endif

        // Sort history & notes newest-first
        histList.sort { $0.timestampMs > $1.timestampMs }
        histList = Array(histList.prefix(100))
        noteList.sort { $0.timestampMs > $1.timestampMs }
        noteList = Array(noteList.prefix(150))

        // 2. Also enqueue any unsynced iPhone history entries
        for idx in histList.indices where histList[idx].device == "iPhone" && !histList[idx].syncedToCloud {
            let h = histList[idx]
            let rawVerbatim = (h.rawText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? h.rawText!.trimmingCharacters(in: .whitespacesAndNewlines)
                : h.text
            let wordCount = h.text.split(whereSeparator: { $0.isWhitespace }).count
            let histData: [String: Any] = [
                "id": h.id,
                "created_at": h.createdAtISO,
                "timestamp_ms": h.timestampMs,
                "raw_text": rawVerbatim,
                "polished_text": h.text,
                "mode": "hands_free",
                "llm_provider": h.engine,
                "llm_model": "ios",
                "app_name": "Kaona Speech iOS",
                "window_title": "iPhone",
                "style_id": "default",
                "duration_sec": 0.0,
                "word_count": wordCount,
                "wpm": 0,
                "status": "ok"
            ]
            enqueueMutation(kind: "history", naturalKey: h.id, dataDict: histData, deleted: false)
            histList[idx].syncedToCloud = true
        }

        // 3. Push queued iPhone mutations
        var pushed = 0
        let mutationsToSend = pendingMutations
        if !mutationsToSend.isEmpty {
            var outgoingItems: [[String: Any]] = []
            for m in mutationsToSend {
                if m.deleted {
                    outgoingItems.append([
                        "kind": m.kind,
                        "id": m.itemId,
                        "deleted": true,
                        "at": m.atMs
                    ])
                } else if let payloadStr = m.jsonPayload,
                          let payloadData = payloadStr.data(using: .utf8),
                          let jsonObj = try? JSONSerialization.jsonObject(with: payloadData) as? [String: Any] {
                    outgoingItems.append([
                        "kind": m.kind,
                        "id": m.itemId,
                        "data": jsonObj,
                        "at": m.atMs
                    ])
                }
            }
            if !outgoingItems.isEmpty {
                _ = try await requestJSON(method: "PUT", path: "/v1/me/speech", body: ["items": outgoingItems], bearer: tok)
                pushed = outgoingItems.count
            }
            pendingMutations = []
        }

        // 4. Pull API keys (Gemini / Groq) from Kaona ID so 5G ultra-fast cloud transcription works automatically!
        var keysCount = 0
        if let keysResp = try? await requestJSON(method: "GET", path: "/v1/me/speech/keys", body: nil, bearer: tok),
           let keysDict = keysResp["keys"] as? [String: Any] {
            if let gemini = keysDict["gemini"] as? String, !gemini.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                KaonaSharedConfig.geminiApiKey = gemini
                keysCount += 1
            }
            if let groq = keysDict["groq"] as? String, !groq.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                KaonaSharedConfig.groqApiKey = groq
                keysCount += 1
            }
        }

        let nowTs = Date().timeIntervalSince1970
        KaonaSharedConfig.sharedDefaults.set(nowTs, forKey: "kaona_id_last_sync_ts")
        KaonaSharedConfig.sharedDefaults.set(pulled, forKey: "kaona_id_last_pulled")
        KaonaSharedConfig.sharedDefaults.set(pushed, forKey: "kaona_id_last_pushed")

        if KaonaSharedConfig.isPokemonGoAuthorizedUser {
            await KaonaPogoSearchCatalog.syncLiveFromPogoSphereAPI()
        }

        return SyncOutcome(
            dictionary: dictList,
            snippets: snipList,
            styles: styleList,
            history: histList,
            notes: noteList,
            pulled: pulled,
            pushed: pushed,
            syncedKeysCount: keysCount
        )
    }

    /// Lightweight direct Kaona ID sync callable from `KaonaSpeechKeyboard` so dictionary words,
    /// text replacements, custom styles, API keys, and `+ Dico` learned entries stay 100% synced
    /// with PC/Mac even when `KaonaSpeechApp` has not been opened in the foreground yet.
    @discardableResult
    public func syncFromKeyboardExtensionIfStale(minIntervalSeconds: TimeInterval = 35.0) async -> Bool {
        guard isAuthenticated else { return false }
        let hasPending = !pendingMutations.isEmpty
        let lastKbSync = Double(KaonaSharedConfig.getSharedKeychainString(forKey: "kaona_id_kb_last_sync_kc") ?? "0")
            ?? KaonaSharedConfig.sharedDefaults.double(forKey: "kaona_id_kb_last_sync_ts")
        if !hasPending && (Date().timeIntervalSince1970 - lastKbSync) < minIntervalSeconds {
            return false
        }

        guard tryAcquireExtensionSync() else {
            return false
        }
        defer {
            releaseExtensionSync()
        }

        let curDict = KaonaSharedConfig.customDictionary
        let curSnips = KaonaSharedConfig.customSnippets
        let curStyles = KaonaSharedConfig.syncedStyleProfiles
        let curHist = KaonaSharedConfig.savedHistory
        let curNotes = KaonaSharedConfig.savedNotes

        do {
            let outcome = try await syncNow(
                currentDictionary: curDict,
                currentSnippets: curSnips,
                currentStyles: curStyles,
                currentHistory: curHist,
                currentNotes: curNotes,
                useKeyboardCursor: true
            )
            let nowStr = String(format: "%.1f", Date().timeIntervalSince1970)
            KaonaSharedConfig.sharedDefaults.set(Date().timeIntervalSince1970, forKey: "kaona_id_kb_last_sync_ts")
            KaonaSharedConfig.setSharedKeychainString(nowStr, forKey: "kaona_id_kb_last_sync_kc")

            var changed = false
            if outcome.dictionary != curDict {
                KaonaSharedConfig.customDictionary = outcome.dictionary
                changed = true
            }
            if outcome.snippets != curSnips {
                KaonaSharedConfig.customSnippets = outcome.snippets
                changed = true
            }
            if outcome.styles != curStyles {
                KaonaSharedConfig.syncedStyleProfiles = outcome.styles
                changed = true
            }
            if outcome.history != curHist {
                KaonaSharedConfig.savedHistory = outcome.history
            }
            if outcome.notes != curNotes {
                KaonaSharedConfig.savedNotes = outcome.notes
            }
            return changed
        } catch {
            return false
        }
    }

    private func requestJSON(method: String, path: String, body: [String: Any]?, bearer: String?, session: URLSession? = nil) async throws -> [String: Any] {
        let session = session ?? self.session
        guard !baseURL.isEmpty else {
            throw NSError(domain: "KaonaID", code: 503, userInfo: [NSLocalizedDescriptionKey: "Kaona ID n'est pas configuré dans cette version."])
        }
        guard let url = URL(string: baseURL + path) else {
            throw NSError(domain: "KaonaID", code: 400, userInfo: [NSLocalizedDescriptionKey: "URL invalide."])
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let bearer = bearer, !bearer.isEmpty {
            req.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization")
        }
        if let body = body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await KaonaNetworkGate.data(for: req, session: session)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 && bearer != nil {
            self.token = nil
            throw NSError(domain: "KaonaID", code: 401, userInfo: [NSLocalizedDescriptionKey: "Session Kaona ID expirée. Reconnecte-toi."])
        }
        let parsed = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        if status >= 400 {
            let errMsg = (parsed["error"] as? String) ?? (parsed["detail"] as? String) ?? "Erreur Kaona ID (\(status))"
            throw NSError(domain: "KaonaID", code: status, userInfo: [NSLocalizedDescriptionKey: errMsg])
        }
        return parsed
    }

    private static func shortTime(fromISO iso: String) -> String {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) {
            let df = DateFormatter()
            df.dateFormat = "HH:mm"
            return df.string(from: d)
        }
        if let tRange = iso.range(of: "T") {
            let sub = iso[tRange.upperBound...]
            if sub.count >= 5 { return String(sub.prefix(5)) }
        }
        return "Sync"
    }
}
