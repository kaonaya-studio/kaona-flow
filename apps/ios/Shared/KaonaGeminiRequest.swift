import Foundation

/// Gemini REST requests with the API key in the `x-goog-api-key` header, never in the URL: a URL ends
/// up in logs, enterprise proxies and crash reports (same as the desktop and
/// Android).
///
/// Foundation only, no other Kaona type: this file is compiled by the app, the keyboard, the share
/// extension and the Apple Watch app, which only has its own file besides this one.
public enum KaonaGeminiRequest {
    public static let apiKeyHeader = "x-goog-api-key"

    /// `POST https://generativelanguage.googleapis.com/v1beta/models/<model>:generateContent`, JSON body
    /// to add by the caller. Returns nil if the model name makes an invalid URL.
    public static func generateContent(model: String, apiKey: String, timeout: TimeInterval) -> URLRequest? {
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            return nil
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: apiKeyHeader)
        return req
    }
}
