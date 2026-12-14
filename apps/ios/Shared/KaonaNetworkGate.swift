import CryptoKit
import Foundation
import Security
import Speech

/// The one door for every request that leaves this iPhone, in the app, the keyboard, the share
/// extension and the widgets.
///
/// « Mode sans réseau strict » (`kaona_strict_offline_mode`, switched in the « Packs hors ligne »
/// screen through `KaonaOfflinePolicy`) is read from the shared Keychain on every call. The app has
/// no app group entitlement, so `sharedDefaults` is private to each process; the shared Keychain
/// group (`keychain-access-groups`) is what the app, the keyboard, the share extension and the
/// widgets really share. Read on every call because those run in their own processes and a cached
/// value could be stale.
///
/// In strict mode:
/// - every request to another machine is refused before anything is sent: `data(for:)`, `bytes(from:)`
///   and `dataTask(with:)` throw (or complete with) `KaonaStrictOfflineError`. The PC at home on the
///   local network counts as another machine. Only loopback (`127.0.0.1`, `localhost`, `::1`) and
///   `file:` URLs pass: the keyboard talks to the app on this same iPhone through `127.0.0.1:28765`,
///   and what the app then sends elsewhere goes through this gate too;
/// - speech recognition runs on the device or not at all (`applyRecognitionPolicy`).
///
/// Connectivity (airplane mode, no signal) is not this gate's business: a request without network
/// fails on its own, and `KaonaOfflinePolicy.isNetworkReachable` drives the app's offline banners.
///
/// `apps/ios/scripts/check-network-gate.mjs` fails if a Swift file sends a request, loads a web view
/// or starts a speech request without going through here.
///
/// Not covered: the Apple Watch app (its own device: the iPhone's Keychain does not reach it), and
/// what iOS itself downloads when the user asks for it (Translation and dictation language packs).
public enum KaonaNetworkGate {
    public static let strictModeKey = "kaona_strict_offline_mode"

    /// Stored values in the shared Keychain. Off is written as `"0"` (not deleted) so that an old
    /// `sharedDefaults` value cannot come back through the fallback below.
    public static let strictOnValue = "1"
    public static let strictOffValue = "0"

    /// The user asked for zero network calls. Shared Keychain first (the only store every process
    /// sees); `sharedDefaults` only when nothing was ever written there, i.e. a value saved before the
    /// Keychain copy existed, in the app's own process.
    public static var isStrictMode: Bool {
        if let stored = KaonaSharedConfig.getSharedKeychainString(forKey: strictModeKey) {
            return stored == strictOnValue
        }
        return KaonaSharedConfig.sharedDefaults.bool(forKey: strictModeKey)
    }

    /// `127.0.0.1`, `localhost` or `::1`: the request stays on this iPhone.
    public static func isLoopback(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
    }

    /// Whether a request to `url` may be sent now.
    public static func permits(_ url: URL?) -> Bool {
        if let url = url, url.isFileURL || isLoopback(url) { return true }
        return !isStrictMode
    }

    /// Throws `KaonaStrictOfflineError` when strict mode forbids reaching `url` (or the network at all
    /// when `url` is nil). Use it at the top of a feature to stop before any work is done.
    public static func ensureAllowed(_ url: URL? = nil) throws {
        if !permits(url) { throw KaonaStrictOfflineError() }
    }

    /// `URLSession.data(for:)` behind the gate. Without an explicit `session`, a request to the paired
    /// PC gateway over `https` goes through the pinned session (`gatewaySession(for:)`), any other
    /// request through `URLSession.shared`.
    public static func data(for request: URLRequest, session: URLSession? = nil) async throws -> (Data, URLResponse) {
        try ensureAllowed(request.url)
        let chosen = session ?? gatewaySession(for: request.url) ?? URLSession.shared
        return try await chosen.data(for: request)
    }

    /// `URLSession.bytes(from:)` behind the gate (same session choice as `data(for:)`).
    public static func bytes(from url: URL, session: URLSession? = nil) async throws -> (URLSession.AsyncBytes, URLResponse) {
        try ensureAllowed(url)
        let chosen = session ?? gatewaySession(for: url) ?? URLSession.shared
        return try await chosen.bytes(from: url)
    }

    /// `URLSession.dataTask(with:completionHandler:)` behind the gate; the task is already resumed.
    /// Refused: the handler gets `KaonaStrictOfflineError` on a background queue, as URLSession would.
    /// Same session choice as `data(for:)`.
    @discardableResult
    public static func dataTask(
        with request: URLRequest,
        session: URLSession? = nil,
        completionHandler: @escaping @Sendable (Data?, URLResponse?, Error?) -> Void
    ) -> URLSessionDataTask? {
        guard permits(request.url) else {
            DispatchQueue.global(qos: .utility).async {
                completionHandler(nil, nil, KaonaStrictOfflineError())
            }
            return nil
        }
        let chosen = session ?? gatewaySession(for: request.url) ?? URLSession.shared
        let task = chosen.dataTask(with: request, completionHandler: completionHandler)
        task.resume()
        return task
    }

    // MARK: - Pinned TLS to the paired PC gateway (pairing v3)
    //
    // The PC gateway serves HTTPS with a self-signed certificate. Its SHA-256 (DER) comes from the
    // pairing QR code and is stored in the shared Keychain (`KaonaSharedConfig.gatewayCertFingerprint`).
    // A connection is accepted if and only if the leaf certificate hashes to that value: no chain of
    // trust, no host name check (the certificate does not carry the IP), no HTTP fallback. Pinning
    // applies only to the dedicated sessions below, never to `URLSession.shared`.

    /// The pinned session when `url` is `https` to the host of `engineBaseURL` or
    /// `tailscaleEngineBaseURL` and a v3 fingerprint is stored; nil otherwise (normal session).
    public static func gatewaySession(for url: URL?) -> URLSession? {
        guard let url = url, url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        let fingerprint = KaonaSharedConfig.gatewayCertFingerprint
        guard KaonaGatewayPairingV3.isValidFingerprint(fingerprint) else { return nil }
        for base in [KaonaSharedConfig.engineBaseURL, KaonaSharedConfig.tailscaleEngineBaseURL] {
            guard let baseURL = URL(string: base.trimmingCharacters(in: .whitespacesAndNewlines)),
                  baseURL.scheme?.lowercased() == "https",
                  baseURL.host?.lowercased() == host else { continue }
            return pinnedSession(fingerprint: fingerprint)
        }
        return nil
    }

    private static let pinnedLock = NSLock()
    private static var pinnedCache: (fingerprint: String, session: URLSession)?

    /// One long-lived pinned session per stored fingerprint (replaced when the fingerprint changes).
    private static func pinnedSession(fingerprint: String) -> URLSession {
        pinnedLock.lock()
        defer { pinnedLock.unlock() }
        if let cached = pinnedCache, cached.fingerprint == fingerprint {
            return cached.session
        }
        pinnedCache?.session.finishTasksAndInvalidate()
        let session = makePinnedSession(fingerprint: fingerprint)
        pinnedCache = (fingerprint, session)
        return session
    }

    /// A new session that only trusts the certificate whose SHA-256 (DER) is `fingerprint`
    /// (64 lowercase hex). Used as is for enrolment, with the fingerprint from the QR code; the
    /// caller must `finishTasksAndInvalidate()` it afterwards (a session retains its delegate).
    public static func makePinnedSession(fingerprint: String) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        return URLSession(
            configuration: config,
            delegate: KaonaPinnedTrustDelegate(fingerprint: fingerprint),
            delegateQueue: nil
        )
    }

    /// Hex SHA-256 of the leaf certificate (DER) presented by the server, or nil.
    public static func leafCertificateSHA256(_ trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// Strict mode: the audio must never leave the phone. Forces on-device recognition and returns
    /// `true`, or returns `false` when this recognizer can't run on the device (language not
    /// installed): the caller must not start the request and should say why
    /// (`KaonaL10n.tr("strict.no_dictation")`). Outside strict mode: changes nothing, returns `true`.
    public static func applyRecognitionPolicy(to request: SFSpeechRecognitionRequest, recognizer: SFSpeechRecognizer?) -> Bool {
        guard isStrictMode else { return true }
        guard let recognizer = recognizer, recognizer.supportsOnDeviceRecognition else { return false }
        request.requiresOnDeviceRecognition = true
        return true
    }
}

/// Server-trust check of the pinned gateway sessions: accepts the connection only when the leaf
/// certificate's SHA-256 equals the expected fingerprint, otherwise cancels it. Other challenges
/// (none expected from the gateway) get the default handling.
final class KaonaPinnedTrustDelegate: NSObject, URLSessionDelegate {
    private let fingerprint: String

    init(fingerprint: String) {
        self.fingerprint = fingerprint.lowercased()
    }

    // Explicit selector: URLSession looks it up with respondsToSelector, so the check runs even if a
    // newer SDK changes the closure's Swift annotations.
    @objc(URLSession:didReceiveChallenge:completionHandler:)
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard let trust = challenge.protectionSpace.serverTrust,
              let actual = KaonaNetworkGate.leafCertificateSHA256(trust),
              Self.constantTimeEquals(actual, fingerprint) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        guard x.count == y.count, !x.isEmpty else { return false }
        var diff: UInt8 = 0
        for i in 0..<x.count {
            diff |= x[i] ^ y[i]
        }
        return diff == 0
    }
}

/// A request refused by the strict no-network mode: nothing was sent.
public struct KaonaStrictOfflineError: LocalizedError {
    public init() {}

    public var errorDescription: String? {
        KaonaL10n.tr("strict.blocked")
    }
}
