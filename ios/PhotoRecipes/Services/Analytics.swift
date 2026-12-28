import Foundation
import UIKit

/// In-house funnel telemetry → POST /api/telemetry.
/// Soft no-op on network errors. Never send photos, base64, email, or GPS.
@MainActor
final class Analytics {
    static let shared = Analytics()

    private let anonKey = "telemetry.anonId"
    private let sessionKey = "telemetry.sessionId"
    private let sessionTsKey = "telemetry.sessionTs"
    private let sessionTTL: TimeInterval = 30 * 60

    private let api: APIClient
    private var didBoot = false

    init(api: APIClient = .shared) {
        self.api = api
    }

    var anonId: String {
        let existing = UserDefaults.standard.string(forKey: anonKey)
        if let existing, existing.count >= 8 { return existing }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: anonKey)
        return id
    }

    var sessionId: String {
        let now = Date().timeIntervalSince1970
        let prev = UserDefaults.standard.double(forKey: sessionTsKey)
        var sid = UserDefaults.standard.string(forKey: sessionKey)
        if sid == nil || prev == 0 || now - prev > sessionTTL {
            sid = UUID().uuidString
            UserDefaults.standard.set(sid, forKey: sessionKey)
        }
        UserDefaults.standard.set(now, forKey: sessionTsKey)
        return sid ?? UUID().uuidString
    }

    static let baseProps: [String: String] = {
        let info = Bundle.main.infoDictionary
        return [
            "app_version": info?["CFBundleShortVersionString"] as? String ?? "unknown",
            "build": info?["CFBundleVersion"] as? String ?? "unknown",
        ]
    }()

    /// Unstamped local / CI / simulator binaries keep `CURRENT_PROJECT_VERSION`
    /// 50 from `ios/project.yml`. Store and TestFlight archives overwrite it
    /// with the GitHub run number, so production builds never report 50.
    static let unstampedDevBuild = "50"

    static var isDebugBuild: Bool {
        #if DEBUG
        true
        #else
        false
        #endif
    }

    static var isSimulatorRuntime: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// Production telemetry is Release + physical device + a CI-stamped build.
    /// DEBUG, simulator, and the repo-default build 50 stay off the wire so
    /// they cannot inflate Admin Analytics or retention.
    static func shouldUploadProductionTelemetry(
        isDebugBuild: Bool,
        isSimulator: Bool,
        build: String
    ) -> Bool {
        if isDebugBuild || isSimulator { return false }
        if build == unstampedDevBuild { return false }
        return true
    }

    static var uploadsProductionTelemetry: Bool {
        shouldUploadProductionTelemetry(
            isDebugBuild: isDebugBuild,
            isSimulator: isSimulatorRuntime,
            build: baseProps["build"] ?? ""
        )
    }

    func bootstrap() {
        guard !didBoot else { return }
        didBoot = true
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        track("session_start")
        track("app_open", props: [
            "platform": "ios",
            "app_version": version ?? "unknown",
        ])
    }

    /// Default string-prop cap. Matches `sanitizeProps` in `server/telemetry.ts`.
    static let defaultMaxPropChars = 200
    /// `feature_vector` is 45 comma-separated `%.2f` values (typically 224–269
    /// chars). The old 200-char drop deleted the key on every success event.
    static let featureVectorMaxPropChars = 512
    static let longPropKeys: Set<String> = ["feature_vector"]

    static func maxPropChars(for key: String) -> Int {
        longPropKeys.contains(key) ? featureVectorMaxPropChars : defaultMaxPropChars
    }

    /// Privacy filter applied before POST /api/telemetry. Extracted so unit
    /// tests can assert `feature_vector` survives intact.
    static func sanitizeProps(_ props: [String: String]) -> [String: String] {
        var cleaned: [String: String] = [:]
        for (k, v) in props {
            // Coordinates are matched as whole keys only — the old substring "lat" also
            // dropped latency_ms and platform.
            if k.range(of: "email|phone|image|photo|base64|gps|token|password", options: .regularExpression) != nil
                || k.range(of: "^(lat|lng|lon|latitude|longitude)$", options: .regularExpression) != nil {
                continue
            }
            if v.hasPrefix("data:image") { continue }
            let maxChars = maxPropChars(for: k)
            if v.count > maxChars { continue }
            cleaned[k] = String(v.prefix(maxChars))
        }
        return cleaned
    }

    func track(_ event: String, props: [String: String] = [:]) {
        guard Self.uploadsProductionTelemetry else { return }
        // Event contract: every event carries app_version + build (+ install age) so
        // journeys reconstruct by version. Explicit props win.
        var merged = Self.baseProps
        let quota = FreeOptimizeQuota()
        merged["hours_since_install"] = "\(quota.hoursSinceInstall)"
        merged["is_new_user"] = quota.inWelcomeWindow ? "1" : "0"
        for (k, v) in props { merged[k] = v }
        let cleaned = Self.sanitizeProps(merged)
        Task {
            do {
                try await api.postTelemetry(
                    event: event,
                    anonId: anonId,
                    sessionId: sessionId,
                    props: cleaned
                )
            } catch {
                #if DEBUG
                print("[Analytics] soft fail \(event): \(error.localizedDescription)")
                #endif
            }
        }
    }
}
