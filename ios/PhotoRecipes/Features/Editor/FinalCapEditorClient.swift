import Foundation
import Security

/// Talks to the same FinalCap API the FinalCap iOS app uses (`https://grepawk.com`).
/// ProTune's own camera API stays on `photo.grepawk.com`.
enum FinalCapEditorConfig {
    static let defaultBaseURL = URL(string: "https://grepawk.com")!
    /// Pins the FinalCap iOS tool allowlist to the photo tools this editor runs on device.
    /// Build 42 is the last allowlist that still offers `adjust_*` and `apply_color_filter`
    /// for photos, and it does not offer grouped effects, reframe, or horizon tools.
    /// The server keys that allowlist on `User-Agent: FinalCap-iOS/<build>`.
    static let compatibilityBuild = 42
    static var userAgent: String { "FinalCap-iOS/\(compatibilityBuild)" }
    static let maxToolRounds = 15
}

enum FinalCapEditorError: LocalizedError, Equatable {
    case invalidURL
    case http(Int, String?)
    case dailyLimit(String)
    case decoding
    case transport(String)
    case roundsExceeded

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "The editor address is invalid."
        case .http(_, let body): return body ?? "The editor request failed."
        case .dailyLimit(let message): return message
        case .decoding: return "The editor returned a response this app could not read."
        case .transport(let message): return message
        case .roundsExceeded: return "This edit needed too many steps. Try a simpler request."
        }
    }
}

/// Per-install id for the FinalCap device session. Separate from ProTune's own identity.
enum FinalCapDeviceIdentity {
    private static let service = "com.ragnus.mvp.finalcap.device"
    private static let account = "install-id"

    static var installID: String {
        if let existing = read() { return existing }
        let value = UUID().uuidString.lowercased()
        save(value)
        return value
    }

    private static func read() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func save(_ value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
        ]
        SecItemAdd(query as CFDictionary, nil)
    }
}

protocol FinalCapTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct FinalCapURLSessionTransport: FinalCapTransport {
    var session: URLSession = .shared

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FinalCapEditorError.transport("No HTTP response")
        }
        return (data, http)
    }
}

/// Device-session client for FinalCap chat. Photo bytes are not uploaded on this path.
final class FinalCapEditorClient: @unchecked Sendable {
    var baseURL: URL
    private let transport: FinalCapTransport
    private let installID: () -> String
    private var accessToken: String?
    private var expiresAt: Date?

    init(
        baseURL: URL = FinalCapEditorConfig.defaultBaseURL,
        transport: FinalCapTransport = FinalCapURLSessionTransport(),
        installID: @escaping () -> String = { FinalCapDeviceIdentity.installID }
    ) {
        self.baseURL = baseURL
        self.transport = transport
        self.installID = installID
    }

    func ensureSession() async throws {
        if let expiresAt, expiresAt.timeIntervalSinceNow > 60, accessToken != nil { return }
        try await registerDevice()
    }

    func registerDevice() async throws {
        let body = try JSONEncoder().encode(["deviceInstallId": installID()])
        var request = try makeRequest(path: "/api/auth/mobile/device", method: "POST", body: body, auth: false)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, http) = try await transport.data(for: request)
        try Self.throwIfNeeded(status: http.statusCode, data: data)
        guard let decoded = try? JSONDecoder().decode(FinalCapDeviceAuthResponse.self, from: data) else {
            throw FinalCapEditorError.decoding
        }
        accessToken = decoded.accessToken
        // `expiresIn` is milliseconds on the FinalCap device-auth response.
        expiresAt = Date().addingTimeInterval(decoded.expiresIn / 1000)
    }

    func authStatus() async throws -> FinalCapAuthStatus {
        try await ensureSession()
        let request = try makeRequest(path: "/api/auth/status", method: "GET", body: nil, auth: true)
        let (data, http) = try await transport.data(for: request)
        try Self.throwIfNeeded(status: http.statusCode, data: data)
        guard let status = try? JSONDecoder().decode(FinalCapAuthStatus.self, from: data) else {
            throw FinalCapEditorError.decoding
        }
        return status
    }

    func sendChat(_ body: FinalCapChatRequest) async throws -> FinalCapChatResponse {
        try await ensureSession()
        let encoded = try JSONEncoder().encode(body)
        var request = try makeRequest(path: "/api/chat", method: "POST", body: encoded, auth: true)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, http) = try await transport.data(for: request)
        if http.statusCode == 401 {
            accessToken = nil
            try await registerDevice()
            var retry = try makeRequest(path: "/api/chat", method: "POST", body: encoded, auth: true)
            retry.setValue("application/json", forHTTPHeaderField: "Content-Type")
            retry.setValue("application/json", forHTTPHeaderField: "Accept")
            let (retryData, retryHTTP) = try await transport.data(for: retry)
            try Self.throwIfNeeded(status: retryHTTP.statusCode, data: retryData)
            return try decodeChat(retryData)
        }
        try Self.throwIfNeeded(status: http.statusCode, data: data)
        return try decodeChat(data)
    }

    private func decodeChat(_ data: Data) throws -> FinalCapChatResponse {
        guard let decoded = try? JSONDecoder().decode(FinalCapChatResponse.self, from: data) else {
            throw FinalCapEditorError.decoding
        }
        return decoded
    }

    private func makeRequest(path: String, method: String, body: Data?, auth: Bool) throws -> URLRequest {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw FinalCapEditorError.invalidURL
        }
        let basePath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let rel = path.hasPrefix("/") ? String(path.dropFirst()) : path
        components.path = basePath.isEmpty ? "/" + rel : "/" + basePath + "/" + rel
        guard let url = components.url else { throw FinalCapEditorError.invalidURL }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 90
        request.setValue(FinalCapEditorConfig.userAgent, forHTTPHeaderField: "User-Agent")
        if auth, let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        return request
    }

    static func throwIfNeeded(status: Int, data: Data) throws {
        guard !(200..<300).contains(status) else { return }
        let payload = (try? JSONDecoder().decode(ErrorPayload.self, from: data))
        let message = payload?.error ?? payload?.message ?? String(data: data, encoding: .utf8)
        if status == 429 || payload?.code == "daily_limit_reached" || payload?.code == "paywall" || status == 402 {
            throw FinalCapEditorError.dailyLimit(message ?? "Daily free edit limit reached.")
        }
        throw FinalCapEditorError.http(status, message)
    }

    private struct ErrorPayload: Decodable {
        var error: String?
        var code: String?
        var message: String?
    }
}
