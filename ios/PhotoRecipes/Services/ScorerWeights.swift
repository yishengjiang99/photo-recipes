import Foundation
import os.log

// MARK: - Payload

/// Server-delivered recipe-scorer weights (remote config —
/// docs/remote-config.md). Served by `GET /api/scorer-weights` from
/// `server/scorer-weights.json`; the app treats it strictly as data:
/// validated against this build's feature schema before it can influence
/// a single score, with the bundled weights as the permanent fallback.
struct ScorerWeightsPayload: Codable {
    /// `YYYY-MM-DD.N` — lexicographic order is publish order.
    var version: String
    /// The `SceneFeatures` schema the weights were tuned for. Must equal
    /// `SceneFeatures.currentSchemaVersion` or the payload is rejected.
    var featureSchemaVersion: Int
    var model: JSONRecipeScorer.Model
}

// MARK: - Validation

/// Pure acceptance rules for a remote weights payload. Every check must
/// pass or the payload is dropped whole — there is no partial apply, so a
/// bad publish can never change (or break) scoring on any device.
enum ScorerWeightsValidator {
    /// Weights-file format this build consumes (the bundled file's
    /// `schemaVersion`). A payload in a newer format is rejected.
    static let supportedModelSchemaVersion = 1

    private static let versionRegex = try? NSRegularExpression(
        pattern: #"^\d{4}-\d{2}-\d{2}\.\d+$"#)

    static func isValidVersion(_ version: String) -> Bool {
        guard let versionRegex else { return false }
        let range = NSRange(version.startIndex..., in: version)
        return versionRegex.firstMatch(in: version, range: range) != nil
    }

    /// Date-versioned payloads sort lexicographically, so "newer" is a
    /// plain string compare. Rollback is done by republishing old values
    /// under a NEW version, never by re-serving an old one.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        candidate > current
    }

    static func validate(_ payload: ScorerWeightsPayload) -> Bool {
        guard isValidVersion(payload.version) else { return false }
        // Feature-schema targeting: weights tuned for another schema would
        // index the wrong features — the one payload that must never apply.
        guard payload.featureSchemaVersion == SceneFeatures.currentSchemaVersion else { return false }
        let model = payload.model
        guard model.schemaVersion == supportedModelSchemaVersion else { return false }
        guard model.featureOrder == SceneFeatures.vectorFeatureNames else { return false }
        guard model.temperature.isFinite, model.temperature > 0, model.temperature <= 10 else { return false }
        guard model.intentBonus.isFinite, model.intentBonus >= 0, model.intentBonus <= 20 else { return false }
        // Every auto-select candidate must be present — a payload missing a
        // recipe would silently shrink the candidate set.
        for id in SceneFeatures.autoSelectCandidates {
            guard model.recipes[id] != nil else { return false }
        }
        let knownRecipes = Set(SceneFeatures.recipeOrder)
        let knownFeatures = Set(model.featureOrder)
        for (id, entry) in model.recipes {
            guard knownRecipes.contains(id) else { return false }
            guard entry.bias.isFinite, abs(entry.bias) <= 100 else { return false }
            for (feature, w) in entry.weights {
                guard knownFeatures.contains(feature) else { return false }
                guard w.isFinite, abs(w) <= 100 else { return false }
            }
        }
        return true
    }
}

// MARK: - Store

/// Holds the scorer weights currently in effect and refreshes them from
/// the server once per process.
///
/// Resolution order at launch: last cached remote payload (re-validated
/// against this build) → bundled weights. A fetched payload replaces the
/// current one only when it validates AND its version is newer; because
/// `JSONRecipeScorer` is rebuilt per Auto Optimize run, a swap applies
/// from the next run onward and never mid-run. Every failure path keeps
/// the weights already in effect and only logs.
final class ScorerWeightsStore {
    static let shared = ScorerWeightsStore()

    /// Version reported for the in-binary weights (the bundled file is
    /// `recipe-scorer-v1.json`).
    static let bundledVersion = "bundled-v1"

    enum Source: String {
        case bundled
        case remote
    }

    struct Snapshot {
        var model: JSONRecipeScorer.Model
        var version: String
        var source: Source
    }

    private static let log = Logger(subsystem: "com.ragnus.mvp", category: "ScorerWeights")

    private let lock = NSLock()
    private var snapshot: Snapshot
    private let cacheFileURL: URL?
    private let fetcher: () async throws -> ScorerWeightsPayload
    private let refreshGate = VisionWarmupGate()

    init(
        cacheFileURL: URL? = ScorerWeightsStore.defaultCacheURL,
        bundledModel: JSONRecipeScorer.Model = JSONRecipeScorer.bundledModel(),
        fetcher: @escaping () async throws -> ScorerWeightsPayload = {
            try await APIClient.shared.scorerWeights()
        }
    ) {
        self.cacheFileURL = cacheFileURL
        self.fetcher = fetcher
        if let cacheFileURL,
           let data = try? Data(contentsOf: cacheFileURL),
           let payload = try? JSONDecoder().decode(ScorerWeightsPayload.self, from: data),
           ScorerWeightsValidator.validate(payload) {
            self.snapshot = Snapshot(model: payload.model, version: payload.version, source: .remote)
        } else {
            self.snapshot = Snapshot(model: bundledModel, version: Self.bundledVersion, source: .bundled)
        }
    }

    static var defaultCacheURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("scorer-weights-cache.json")
    }

    func currentSnapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return snapshot
    }

    /// The weights the next `JSONRecipeScorer` scores with.
    func effectiveModel() -> JSONRecipeScorer.Model {
        currentSnapshot().model
    }

    /// Telemetry identity of the weights in effect (merged into
    /// `recipe_scorer_shadow` and `auto_optimize_success`).
    var telemetryProps: [String: String] {
        let snap = currentSnapshot()
        return [
            "weights_version": snap.version,
            "weights_source": snap.source.rawValue,
        ]
    }

    /// Validate + version-gate + persist + swap a fetched payload.
    /// Returns true when the effective weights changed.
    @discardableResult
    func applyFetched(_ payload: ScorerWeightsPayload) -> Bool {
        guard ScorerWeightsValidator.validate(payload) else {
            Self.log.error("scorer weights payload \(payload.version, privacy: .public) failed validation — keeping current weights")
            return false
        }
        lock.lock()
        let current = snapshot
        if current.source == .remote,
           !ScorerWeightsValidator.isNewer(payload.version, than: current.version) {
            lock.unlock()
            Self.log.info("scorer weights \(payload.version, privacy: .public) not newer than \(current.version, privacy: .public) — ignoring")
            return false
        }
        snapshot = Snapshot(model: payload.model, version: payload.version, source: .remote)
        lock.unlock()
        if let cacheFileURL, let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: cacheFileURL, options: .atomic)
        }
        Self.log.info("scorer weights updated to \(payload.version, privacy: .public) (remote)")
        return true
    }

    /// Once per process, fire-and-forget. Call at session start (camera
    /// pipeline start); never blocks the caller, and a failed fetch leaves
    /// the weights in effect untouched. Emits `scorer_weights_refresh`
    /// with the round-trip duration — the refresh is async and off the
    /// optimize path, but until this event existed its cost was the one
    /// uninstrumented gap in the first-run latency picture.
    func refreshIfNeeded() {
        guard refreshGate.claim() else { return }
        Task { [weak self] in
            guard let self else { return }
            let started = DispatchTime.now().uptimeNanoseconds
            let outcome: String
            do {
                let payload = try await self.fetcher()
                outcome = self.applyFetched(payload) ? "updated" : "unchanged"
            } catch {
                Self.log.error("scorer weights refresh failed — keeping current weights: \(error.localizedDescription, privacy: .public)")
                outcome = "failed"
            }
            let durationMs = Int(
                (DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000)
            let snap = self.currentSnapshot()
            Task { @MainActor in
                Analytics.shared.track("scorer_weights_refresh", props: [
                    "duration_ms": "\(durationMs)",
                    "outcome": outcome,
                    "weights_version": snap.version,
                    "weights_source": snap.source.rawValue,
                ])
            }
        }
    }
}
