import CryptoKit
import Foundation
#if canImport(UIKit) && !os(watchOS)
import UIKit
import UniformTypeIdentifiers
#endif
#if canImport(LocalAuthentication) && !os(watchOS)
import LocalAuthentication
#endif

// MARK: - Smart Clipboard & Express Vault Models (Shared between App & Keyboard via Encrypted Shared Keychain)

public enum KaonaClipboardItemKind: String, Codable, Equatable {
    case text
    case image
}

public struct KaonaClipboardItem: Codable, Identifiable, Equatable {
    public var id: String
    public var kind: KaonaClipboardItemKind
    public var text: String
    public var imageWidth: Int
    public var imageHeight: Int
    public var imageBytes: Int
    public var contentHash: String
    public var isPinned: Bool
    public var timestampMs: Int64
    public var sourceHint: String

    public init(
        id: String = UUID().uuidString,
        kind: KaonaClipboardItemKind,
        text: String,
        imageWidth: Int = 0,
        imageHeight: Int = 0,
        imageBytes: Int = 0,
        contentHash: String,
        isPinned: Bool = false,
        timestampMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000.0),
        sourceHint: String = ""
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.imageBytes = imageBytes
        self.contentHash = contentHash
        self.isPinned = isPinned
        self.timestampMs = timestampMs
        self.sourceHint = sourceHint
    }

    public var relativeTimeBadge: String {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)
        let deltaSec = max(0, Int((nowMs - timestampMs) / 1000))
        if deltaSec < 45 { return "now" }
        if deltaSec < 3600 { return "\(deltaSec / 60)m" }
        if deltaSec < 86_400 { return "\(deltaSec / 3600)h" }
        return "\(deltaSec / 86_400)j"
    }
}

public enum KaonaVaultCategory: String, Codable, CaseIterable, Identifiable {
    case bank = "bank"
    case identity = "identity"
    case address = "address"
    case code = "code"
    case link = "link"
    case note = "note"

    public var id: String { rawValue }

    public var sfSymbol: String {
        switch self {
        case .bank: return "creditcard.fill"
        case .identity: return "person.text.rectangle.fill"
        case .address: return "mappin.and.ellipse"
        case .code: return "key.fill"
        case .link: return "link"
        case .note: return "lock.doc.fill"
        }
    }

    public func title(for lang: KaonaUILanguage) -> String {
        switch self {
        case .bank: return lang == .fr ? "Banque / IBAN" : "Bank / IBAN"
        case .identity: return lang == .fr ? "Identité / SIRET" : "Identity / Tax ID"
        case .address: return lang == .fr ? "Adresse" : "Address"
        case .code: return lang == .fr ? "Codes / IDs" : "Codes / IDs"
        case .link: return lang == .fr ? "Liens / Contact" : "Links / Contact"
        case .note: return lang == .fr ? "Note coffre" : "Vault Note"
        }
    }
}

public struct KaonaVaultItem: Codable, Identifiable, Equatable {
    public var id: String
    public var label: String
    public var value: String
    public var category: KaonaVaultCategory
    public var requiresBiometrics: Bool
    public var createdAtMs: Int64

    public init(
        id: String = UUID().uuidString,
        label: String,
        value: String,
        category: KaonaVaultCategory = .note,
        requiresBiometrics: Bool = true,
        createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000.0)
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.category = category
        self.requiresBiometrics = requiresBiometrics
        self.createdAtMs = createdAtMs
    }

    /// Safe masked preview for keyboard chips so secrets (IBAN, SIRET, codes) are never exposed to shoulder-surfers.
    public var maskedPreview: String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "••••" }
        if category == .link {
            let cleaned = trimmed
                .replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
            return String(cleaned.prefix(28))
        }
        if trimmed.count <= 4 {
            return "••••"
        }
        let suffix4 = String(trimmed.suffix(4))
        return "•••• \(suffix4)"
    }
}

#if canImport(UIKit) && !os(watchOS)
public enum KaonaClipboardVaultStore {
    public static let maxRecentItems: Int = 15
    public static let maxPinnedItems: Int = 24
    public static let vaultUnlockWindowSeconds: TimeInterval = 600.0 // 10 min

    private static let historyKey = "kaona_clipboard_items_v1"
    private static let vaultKey = "kaona_vault_items_v1"
    private static let lastChangeCountKey = "kaona_clip_last_cc_v1"
    private static let vaultUnlockUntilKey = "kaona_vault_unlock_until_v1"

    private static func imageStorageKey(_ id: String) -> String { "kaona_clip_img_\(id)" }
    private static func thumbStorageKey(_ id: String) -> String { "kaona_clip_thumb_\(id)" }

    /// Standard concealed / password-manager pasteboard UTIs — checked without reading pasteboard contents (zero iOS paste prompt!).
    private static let concealedPasteboardTypeTokens: [String] = [
        "concealed",
        "password",
        "onepassword",
        "1password",
        "bitwarden",
        "dashlane",
        "keepass",
        "lastpass",
        "transienttype",
        "org.nspasteboard.auto"
    ]

    // MARK: - Clipboard Items Persistence

    public static func loadItems() -> [KaonaClipboardItem] {
        guard let data = KaonaSharedConfig.getSharedKeychainData(forKey: historyKey),
              let items = try? JSONDecoder().decode([KaonaClipboardItem].self, from: data) else {
            return []
        }
        return items
    }

    public static func saveItems(_ items: [KaonaClipboardItem], notify: Bool = true) {
        let pinned = items.filter(\.isPinned).sorted { $0.timestampMs > $1.timestampMs }
        let recents = items.filter { !$0.isPinned }.sorted { $0.timestampMs > $1.timestampMs }

        let keptPinned = Array(pinned.prefix(maxPinnedItems))
        let keptRecents = Array(recents.prefix(maxRecentItems))
        let kept = keptPinned + keptRecents
        let keptIds = Set(kept.map(\.id))

        // Clean up any evicted image blobs from Shared Keychain so storage stays ultra-lean!
        for dropped in items where dropped.kind == .image && !keptIds.contains(dropped.id) {
            deleteImageBlobs(for: dropped.id)
        }

        if let data = try? JSONEncoder().encode(kept) {
            KaonaSharedConfig.setSharedKeychainData(data, forKey: historyKey)
            if notify {
                KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
            }
        }
    }

    public static var lastCapturedChangeCount: Int {
        get {
            guard let raw = KaonaSharedConfig.getSharedKeychainString(forKey: lastChangeCountKey),
                  let val = Int(raw) else {
                return -1
            }
            return val
        }
        set {
            KaonaSharedConfig.setSharedKeychainString(String(newValue), forKey: lastChangeCountKey)
        }
    }

    /// True if the system pasteboard has a newer `changeCount` than our last captured item (0 iOS paste prompts!).
    public static var hasUncapturedSystemClipboardChange: Bool {
        let pb = UIPasteboard.general
        let cc = pb.changeCount
        guard cc != lastCapturedChangeCount else { return false }
        if isSystemPasteboardConcealed(pb) { return false }
        return pb.hasImages || pb.hasStrings || pb.hasURLs
    }

    public static func isSystemPasteboardConcealed(_ pb: UIPasteboard = .general) -> Bool {
        let types = pb.types.map { $0.lowercased() }
        for t in types {
            for tok in concealedPasteboardTypeTokens where t.contains(tok) {
                return true
            }
        }
        return false
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Captures the current system `UIPasteboard.general` (image OR text/URL) into the rolling 15-item history.
    /// Returns the captured/updated item if anything new was captured.
    @discardableResult
    public static func captureSystemPasteboardIfChanged(force: Bool = false) -> KaonaClipboardItem? {
        let pb = UIPasteboard.general
        let cc = pb.changeCount
        if !force && cc == lastCapturedChangeCount {
            return nil
        }
        if isSystemPasteboardConcealed(pb) {
            lastCapturedChangeCount = cc
            return nil
        }

        // 1. Check Images FIRST (screenshots, Photos, Safari Copy Image, Discord images, Stickers)
        if pb.hasImages {
            if let img = extractBestPasteboardImage(from: pb) {
                lastCapturedChangeCount = cc
                return storeImageItem(img)
            }
        }

        // 2. Check Text / URLs
        if pb.hasStrings || pb.hasURLs {
            var rawText = (pb.string ?? pb.strings?.first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if rawText.isEmpty, let url = pb.url {
                rawText = url.absoluteString
            }
            if !rawText.isEmpty {
                lastCapturedChangeCount = cc
                return storeTextItem(rawText)
            }
        }

        lastCapturedChangeCount = cc
        return nil
    }

    private static func extractBestPasteboardImage(from pb: UIPasteboard) -> UIImage? {
        if let img = pb.image {
            return img
        }
        let candidateUTIs = [
            UTType.png.identifier,
            UTType.jpeg.identifier,
            UTType.heic.identifier,
            UTType.webP.identifier,
            "public.image"
        ]
        for uti in candidateUTIs {
            if let data = pb.data(forPasteboardType: uti), let img = UIImage(data: data) {
                return img
            }
        }
        return nil
    }

    @discardableResult
    public static func storeTextItem(_ rawText: String, pinned: Bool = false) -> KaonaClipboardItem? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let bounded = String(trimmed.prefix(4000))
        let hash = sha256Hex(Data(bounded.utf8))
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)

        var items = loadItems()
        if let idx = items.firstIndex(where: { $0.kind == .text && $0.contentHash == hash }) {
            items[idx].timestampMs = nowMs
            if pinned { items[idx].isPinned = true }
            let updated = items[idx]
            saveItems(items)
            return updated
        }

        let hint = detectTextSourceHint(bounded)
        let entry = KaonaClipboardItem(
            kind: .text,
            text: bounded,
            contentHash: hash,
            isPinned: pinned,
            timestampMs: nowMs,
            sourceHint: hint
        )
        items.insert(entry, at: 0)
        saveItems(items)
        return entry
    }

    @discardableResult
    public static func storeImageItem(_ image: UIImage, pinned: Bool = false) -> KaonaClipboardItem? {
        guard let encoded = encodeBoundedClipboardImage(image) else { return nil }
        let hash = sha256Hex(encoded.fullData)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000.0)

        var items = loadItems()
        if let idx = items.firstIndex(where: { $0.kind == .image && $0.contentHash == hash }) {
            items[idx].timestampMs = nowMs
            if pinned { items[idx].isPinned = true }
            // Ensure blobs exist
            if KaonaSharedConfig.getSharedKeychainData(forKey: imageStorageKey(items[idx].id)) == nil {
                KaonaSharedConfig.setSharedKeychainData(encoded.fullData, forKey: imageStorageKey(items[idx].id))
                KaonaSharedConfig.setSharedKeychainData(encoded.thumbData, forKey: thumbStorageKey(items[idx].id))
            }
            let updated = items[idx]
            saveItems(items)
            return updated
        }

        let newId = UUID().uuidString
        KaonaSharedConfig.setSharedKeychainData(encoded.fullData, forKey: imageStorageKey(newId))
        KaonaSharedConfig.setSharedKeychainData(encoded.thumbData, forKey: thumbStorageKey(newId))

        let entry = KaonaClipboardItem(
            id: newId,
            kind: .image,
            text: "\(encoded.pixelW)×\(encoded.pixelH)",
            imageWidth: encoded.pixelW,
            imageHeight: encoded.pixelH,
            imageBytes: encoded.fullData.count,
            contentHash: hash,
            isPinned: pinned,
            timestampMs: nowMs,
            sourceHint: "Image"
        )
        items.insert(entry, at: 0)
        saveItems(items)
        return entry
    }

    private static func detectTextSourceHint(_ text: String) -> String {
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") {
            return "URL"
        }
        if text.contains("@") && text.contains(".") && !text.contains(" ") && text.count <= 96 {
            return "Email"
        }
        let digitsOnly = text.filter(\.isNumber)
        if digitsOnly.count >= 6 && digitsOnly.count <= 16 && text.count <= 24 {
            return "Num"
        }
        if text.contains("\n") || text.contains("{") || text.contains("```") {
            return "Bloc"
        }
        return ""
    }

    private struct EncodedClipboardImage {
        let fullData: Data
        let thumbData: Data
        let pixelW: Int
        let pixelH: Int
    }

    /// Downscales & compresses copied images cleanly so Shared Keychain stays fast (< 280 KB full HD JPEG, ~6 KB thumbnail)
    /// and Keyboard Extension stays comfortably inside its strict ~50 MB iOS memory limit.
    private static func encodeBoundedClipboardImage(_ rawImage: UIImage) -> EncodedClipboardImage? {
        let maxFullBytes = 280_000
        let scales: [(maxSide: CGFloat, quality: CGFloat)] = [
            (1280, 0.78),
            (1024, 0.70),
            (840, 0.62),
            (640, 0.56)
        ]

        var chosenData: Data? = nil
        var chosenW: Int = Int(rawImage.size.width * rawImage.scale)
        var chosenH: Int = Int(rawImage.size.height * rawImage.scale)

        for step in scales {
            let resized = downscaleImage(rawImage, maxLongestSidePx: step.maxSide)
            if let jpeg = resized.jpegData(compressionQuality: step.quality) {
                chosenData = jpeg
                chosenW = max(1, Int(resized.size.width * resized.scale))
                chosenH = max(1, Int(resized.size.height * resized.scale))
                if jpeg.count <= maxFullBytes {
                    break
                }
            }
        }
        guard let fullData = chosenData, !fullData.isEmpty else { return nil }

        let thumbImg = downscaleImage(rawImage, maxLongestSidePx: 180)
        let thumbData = thumbImg.jpegData(compressionQuality: 0.65) ?? fullData
        return EncodedClipboardImage(fullData: fullData, thumbData: thumbData, pixelW: chosenW, pixelH: chosenH)
    }

    private static func downscaleImage(_ image: UIImage, maxLongestSidePx: CGFloat) -> UIImage {
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        let longest = max(pixelW, pixelH)
        guard longest > 1 else { return image }

        let ratio = min(1.0, maxLongestSidePx / longest)
        let targetSize = CGSize(
            width: max(1, floor(pixelW * ratio)),
            height: max(1, floor(pixelH * ratio))
        )

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    public static func loadThumbnailImage(for itemId: String) -> UIImage? {
        if let data = KaonaSharedConfig.getSharedKeychainData(forKey: thumbStorageKey(itemId)),
           let img = UIImage(data: data) {
            return img
        }
        if let data = KaonaSharedConfig.getSharedKeychainData(forKey: imageStorageKey(itemId)),
           let img = UIImage(data: data) {
            return img
        }
        return nil
    }

    public static func loadFullImageData(for itemId: String) -> Data? {
        KaonaSharedConfig.getSharedKeychainData(forKey: imageStorageKey(itemId))
    }

    /// Writes a saved clipboard image directly back into `UIPasteboard.general` (0 permission prompts!)
    /// so the user can immediately tap Paste in Messages, Discord, WhatsApp, Notes, or Mail.
    @discardableResult
    public static func writeImageItemToSystemPasteboard(_ item: KaonaClipboardItem) -> Bool {
        guard item.kind == .image, let data = loadFullImageData(forKey: item.id) else {
            return false
        }
        let pb = UIPasteboard.general
        pb.setData(data, forPasteboardType: UTType.jpeg.identifier)
        lastCapturedChangeCount = pb.changeCount
        return true
    }

    private static func loadFullImageData(forKey id: String) -> Data? {
        KaonaSharedConfig.getSharedKeychainData(forKey: imageStorageKey(id))
    }

    private static func deleteImageBlobs(for itemId: String) {
        KaonaSharedConfig.setSharedKeychainData(nil, forKey: imageStorageKey(itemId))
        KaonaSharedConfig.setSharedKeychainData(nil, forKey: thumbStorageKey(itemId))
    }

    public static func togglePin(id: String) -> [KaonaClipboardItem] {
        var items = loadItems()
        if let idx = items.firstIndex(where: { $0.id == id }) {
            items[idx].isPinned.toggle()
            items[idx].timestampMs = Int64(Date().timeIntervalSince1970 * 1000.0)
            saveItems(items)
        }
        return loadItems()
    }

    public static func deleteItem(id: String) -> [KaonaClipboardItem] {
        var items = loadItems()
        if let removed = items.first(where: { $0.id == id }), removed.kind == .image {
            deleteImageBlobs(for: removed.id)
        }
        items.removeAll { $0.id == id }
        saveItems(items)
        return loadItems()
    }

    public static func clearRecentUnpinned() -> [KaonaClipboardItem] {
        let items = loadItems()
        for item in items where !item.isPinned && item.kind == .image {
            deleteImageBlobs(for: item.id)
        }
        let pinnedOnly = items.filter(\.isPinned)
        saveItems(pinnedOnly)
        return loadItems()
    }

    // MARK: - Express Vault Persistence & Face ID Unlock

    public static func loadVaultItems() -> [KaonaVaultItem] {
        guard let data = KaonaSharedConfig.getSharedKeychainData(forKey: vaultKey),
              let items = try? JSONDecoder().decode([KaonaVaultItem].self, from: data) else {
            return []
        }
        return items
    }

    public static func saveVaultItems(_ items: [KaonaVaultItem], notify: Bool = true) {
        let bounded = Array(items.prefix(60))
        if let data = try? JSONEncoder().encode(bounded) {
            KaonaSharedConfig.setSharedKeychainData(data, forKey: vaultKey)
            if notify {
                KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
            }
        }
    }

    public static func addVaultItem(
        label: String,
        value: String,
        category: KaonaVaultCategory,
        requiresBiometrics: Bool
    ) -> [KaonaVaultItem] {
        let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanLabel.isEmpty, !cleanValue.isEmpty else { return loadVaultItems() }
        var items = loadVaultItems()
        items.insert(
            KaonaVaultItem(
                label: cleanLabel,
                value: cleanValue,
                category: category,
                requiresBiometrics: requiresBiometrics
            ),
            at: 0
        )
        saveVaultItems(items)
        return loadVaultItems()
    }

    public static func deleteVaultItem(id: String) -> [KaonaVaultItem] {
        var items = loadVaultItems()
        items.removeAll { $0.id == id }
        saveVaultItems(items)
        return loadVaultItems()
    }

    public static var vaultUnlockUntil: TimeInterval {
        get {
            guard let raw = KaonaSharedConfig.getSharedKeychainString(forKey: vaultUnlockUntilKey),
                  let ts = Double(raw) else {
                return 0
            }
            return ts
        }
        set {
            if newValue <= 0 {
                KaonaSharedConfig.setSharedKeychainString(nil, forKey: vaultUnlockUntilKey)
            } else {
                KaonaSharedConfig.setSharedKeychainString(String(newValue), forKey: vaultUnlockUntilKey)
            }
            KaonaSharedConfig.postDarwinNotification(KaonaSharedConfig.darwinSettingsChanged)
        }
    }

    public static var isVaultCurrentlyUnlocked: Bool {
        Date().timeIntervalSince1970 < vaultUnlockUntil
    }

    public static var vaultRemainingSeconds: Int {
        max(0, Int(vaultUnlockUntil - Date().timeIntervalSince1970))
    }

    public static func markVaultUnlocked(duration: TimeInterval = vaultUnlockWindowSeconds) {
        vaultUnlockUntil = Date().timeIntervalSince1970 + duration
    }

    public static func lockVaultImmediately() {
        vaultUnlockUntil = 0
    }

    /// Evaluates Face ID / Touch ID / iPhone Passcode via `LAContext`.
    /// Returns `(success: true, needsAppFallback: false)` on unlock, or `needsAppFallback: true` if running inside
    /// a restricted keyboard extension sandbox that blocks biometric presentation so the caller can hop to `kaonaspeech://unlock-vault`.
    public static func authenticateVaultWithBiometrics(reason: String) async -> (success: Bool, needsAppFallback: Bool) {
        #if canImport(LocalAuthentication)
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        var error: NSError?
        let policy: LAPolicy = .deviceOwnerAuthentication
        guard ctx.canEvaluatePolicy(policy, error: &error) else {
            return (false, true)
        }
        do {
            let ok = try await ctx.evaluatePolicy(policy, localizedReason: reason)
            if ok {
                markVaultUnlocked()
                return (true, false)
            }
            return (false, false)
        } catch let laErr as LAError {
            switch laErr.code {
            case .userCancel, .systemCancel, .appCancel:
                return (false, false)
            default:
                return (false, true)
            }
        } catch {
            return (false, true)
        }
        #else
        return (false, true)
        #endif
    }
}
#endif
