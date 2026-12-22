import Foundation
import Security

/// Last verified Pro entitlement, persisted so a cold launch with no signal
/// can unlock on-device Pro before StoreKit or the network responds.
struct CachedProEntitlement: Codable, Equatable {
    var plan: SubscriptionPlan?
    var productId: String?
    var expiresAt: Date?
    var lastVerifiedAt: Date
    var storeKitVerified: Bool

    /// Auto-renewal can lag while the device is offline. Keep Pro for this
    /// window after `expiresAt` unless StoreKit or the server explicitly
    /// reports expiry or revocation.
    static let offlineGrace: TimeInterval = 7 * 24 * 3600

    /// `expiresAt == nil` is treated as lifetime / unknown and stays active.
    /// A date in the future is active. A date slightly in the past stays
    /// active through `offlineGrace`.
    func isActive(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return true }
        if expiresAt > now { return true }
        return now.timeIntervalSince(expiresAt) <= Self.offlineGrace
    }

    /// True when `expiresAt` is known and already in the past (grace may still apply).
    func isExpired(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    /// True when `expiresAt` is more than `offlineGrace` in the past.
    func isPastGrace(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return now.timeIntervalSince(expiresAt) > Self.offlineGrace
    }
}

protocol ProEntitlementCaching: AnyObject {
    func load() -> CachedProEntitlement?
    func save(_ entitlement: CachedProEntitlement)
    func clear()
}

/// In-memory cache for unit tests and previews.
final class InMemoryProEntitlementCache: ProEntitlementCaching {
    private var stored: CachedProEntitlement?

    init(stored: CachedProEntitlement? = nil) {
        self.stored = stored
    }

    func load() -> CachedProEntitlement? { stored }

    func save(_ entitlement: CachedProEntitlement) {
        stored = entitlement
    }

    func clear() {
        stored = nil
    }
}

/// Keychain-backed Pro cache. Survives reinstalls of UserDefaults and is
/// readable synchronously during `EntitlementsStore.init()`.
final class KeychainProEntitlementCache: ProEntitlementCaching {
    static let shared = KeychainProEntitlementCache()

    private let service: String
    private let account: String
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(
        service: String = "com.ragnus.mvp.pro-entitlement",
        account: String = "verified-pro"
    ) {
        self.service = service
        self.account = account
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func load() -> CachedProEntitlement? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return try? decoder.decode(CachedProEntitlement.self, from: data)
    }

    func save(_ entitlement: CachedProEntitlement) {
        _ = saveWithStatus(entitlement)
    }

    /// Writes the entitlement and returns the Keychain `OSStatus`.
    /// Unsigned simulator runners (CI `CODE_SIGNING_ALLOWED=NO`) typically
    /// return `errSecMissingEntitlement` (`-34018`).
    @discardableResult
    func saveWithStatus(_ entitlement: CachedProEntitlement) -> OSStatus {
        guard let data = try? encoder.encode(entitlement) else { return errSecParam }
        let query = baseQuery()
        let update: [String: Any] = [kSecValueData as String: data]
        let updated = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if updated == errSecSuccess { return errSecSuccess }
        if updated != errSecItemNotFound { return updated }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil)
    }

    func clear() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Copy for server-only features when a local Pro subscriber cannot reach the API.
enum ServerFeatureCopy {
    static let offlineMessage =
        "You're offline — Auto Optimize still works on-device, and Ask/Recommend will work once you're back online"

    static func userFacing(_ error: Error, isPro: Bool) -> String {
        guard isPro else { return error.localizedDescription }
        if isOfflineOrUnverified(error) { return offlineMessage }
        return error.localizedDescription
    }

    static func isOfflineOrUnverified(_ error: Error) -> Bool {
        if let api = error as? APIError {
            switch api {
            case .offlinePro, .transport:
                return true
            case .http(let code, let body):
                if code == 402 { return true }
                if let body, body.localizedCaseInsensitiveContains("couldn't verify") { return true }
                if let body, body.localizedCaseInsensitiveContains("offline") { return true }
                return false
            default:
                break
            }
        }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return true }
        let text = error.localizedDescription.lowercased()
        return text.contains("offline")
            || text.contains("internet connection")
            || text.contains("timed out")
            || text.contains("network")
            || text.contains("couldn't verify")
    }
}
