import XCTest
@testable import PhotoRecipes

/// Remote-config scorer weights (docs/remote-config.md): the validator is
/// the safety net — a bad payload must never change scoring — and the
/// store's version gate is what makes publishes monotonic and rollbacks
/// safe (republish old values under a new version).
final class ScorerWeightsTests: XCTestCase {

    // MARK: - helpers

    private func validPayload(version: String = "2026-12-26.1") -> ScorerWeightsPayload {
        ScorerWeightsPayload(
            version: version,
            featureSchemaVersion: SceneFeatures.currentSchemaVersion,
            model: JSONRecipeScorer.bundledModel())
    }

    private func tempCacheURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("scorer-weights-test-\(UUID().uuidString).json")
    }

    // MARK: - Validator

    func testValidator_acceptsBundledEquivalentPayload() {
        XCTAssertTrue(ScorerWeightsValidator.validate(validPayload()))
    }

    func testValidator_rejectsWrongFeatureSchema() {
        var p = validPayload()
        p.featureSchemaVersion = SceneFeatures.currentSchemaVersion + 1
        XCTAssertFalse(ScorerWeightsValidator.validate(p))
    }

    func testValidator_rejectsBadVersionFormats() {
        for v in ["v2", "2026-12-26", "2026-12-26.", "", "26-12-26.1"] {
            XCTAssertFalse(ScorerWeightsValidator.isValidVersion(v), v)
        }
        XCTAssertTrue(ScorerWeightsValidator.isValidVersion("2026-12-26.1"))
        XCTAssertTrue(ScorerWeightsValidator.isValidVersion("2027-01-03.12"))
    }

    func testValidator_rejectsTamperedFeatureOrder() {
        var p = validPayload()
        p.model.featureOrder.swapAt(0, 1)
        XCTAssertFalse(ScorerWeightsValidator.validate(p))
    }

    func testValidator_rejectsMissingCandidate() {
        var p = validPayload()
        p.model.recipes["portrait-pop"] = nil
        XCTAssertFalse(ScorerWeightsValidator.validate(p))
    }

    func testValidator_rejectsUnknownRecipeAndFeature() {
        var p = validPayload()
        p.model.recipes["not-a-recipe"] = .init(bias: 0, weights: [:])
        XCTAssertFalse(ScorerWeightsValidator.validate(p))

        var q = validPayload()
        q.model.recipes["portrait-pop"]?.weights["sem.doesNotExist"] = 1.0
        XCTAssertFalse(ScorerWeightsValidator.validate(q))
    }

    func testValidator_rejectsNonFiniteAndOutOfRangeValues() {
        var p = validPayload()
        p.model.recipes["portrait-pop"]?.bias = .nan
        XCTAssertFalse(ScorerWeightsValidator.validate(p))

        var q = validPayload()
        q.model.recipes["portrait-pop"]?.weights["sem.person"] = .infinity
        XCTAssertFalse(ScorerWeightsValidator.validate(q))

        var r = validPayload()
        r.model.temperature = 0
        XCTAssertFalse(ScorerWeightsValidator.validate(r))

        var s = validPayload()
        s.model.intentBonus = -1
        XCTAssertFalse(ScorerWeightsValidator.validate(s))
    }

    func testValidator_rejectsNewerModelFormat() {
        var p = validPayload()
        p.model.schemaVersion = ScorerWeightsValidator.supportedModelSchemaVersion + 1
        XCTAssertFalse(ScorerWeightsValidator.validate(p))
    }

    // MARK: - Version ordering

    func testVersionOrdering_isLexicographic() {
        XCTAssertTrue(ScorerWeightsValidator.isNewer("2026-12-27.1", than: "2026-12-26.1"))
        XCTAssertTrue(ScorerWeightsValidator.isNewer("2026-12-26.2", than: "2026-12-26.1"))
        XCTAssertTrue(ScorerWeightsValidator.isNewer("2027-01-01.1", than: "2026-12-26.9"))
        XCTAssertFalse(ScorerWeightsValidator.isNewer("2026-12-26.1", than: "2026-12-26.1"))
        XCTAssertFalse(ScorerWeightsValidator.isNewer("2026-12-25.3", than: "2026-12-26.1"))
    }

    // MARK: - Store

    func testStore_fallsBackToBundledWithoutCache() {
        let store = ScorerWeightsStore(cacheFileURL: tempCacheURL())
        let snap = store.currentSnapshot()
        XCTAssertEqual(snap.source, .bundled)
        XCTAssertEqual(snap.version, ScorerWeightsStore.bundledVersion)
        XCTAssertEqual(snap.model.temperature, 1.0)
        XCTAssertEqual(snap.model.intentBonus, 4.0)
        XCTAssertEqual(store.telemetryProps["weights_source"], "bundled")
        XCTAssertEqual(store.telemetryProps["weights_version"], ScorerWeightsStore.bundledVersion)
    }

    func testStore_appliesNewerPayloadAndPersistsCache() {
        let url = tempCacheURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ScorerWeightsStore(cacheFileURL: url)
        XCTAssertTrue(store.applyFetched(validPayload()))
        let snap = store.currentSnapshot()
        XCTAssertEqual(snap.source, .remote)
        XCTAssertEqual(snap.version, "2026-12-26.1")
        XCTAssertEqual(store.telemetryProps["weights_source"], "remote")

        // A fresh store over the same cache comes up on the remote weights.
        let relaunched = ScorerWeightsStore(cacheFileURL: url)
        XCTAssertEqual(relaunched.currentSnapshot().source, .remote)
        XCTAssertEqual(relaunched.currentSnapshot().version, "2026-12-26.1")
    }

    func testStore_ignoresOlderOrSameVersion() {
        let store = ScorerWeightsStore(cacheFileURL: nil)
        XCTAssertTrue(store.applyFetched(validPayload(version: "2026-12-26.2")))
        XCTAssertFalse(store.applyFetched(validPayload(version: "2026-12-26.2")))
        XCTAssertFalse(store.applyFetched(validPayload(version: "2026-12-26.1")))
        XCTAssertEqual(store.currentSnapshot().version, "2026-12-26.2")
    }

    func testStore_ignoresInvalidPayload() {
        let store = ScorerWeightsStore(cacheFileURL: nil)
        var bad = validPayload()
        bad.featureSchemaVersion = -1
        XCTAssertFalse(store.applyFetched(bad))
        XCTAssertEqual(store.currentSnapshot().source, .bundled)
    }

    func testStore_rejectsCacheFromAnotherFeatureSchema() throws {
        // A cache written by an older build (schema N-1) must not apply
        // after an app update bumps the feature schema.
        let url = tempCacheURL()
        defer { try? FileManager.default.removeItem(at: url) }
        var stale = validPayload()
        stale.featureSchemaVersion = SceneFeatures.currentSchemaVersion - 1
        // Bypass the validator the way a genuinely old cache would exist:
        // write the payload JSON directly.
        let data = try JSONEncoder().encode(stale)
        try data.write(to: url)
        let store = ScorerWeightsStore(cacheFileURL: url)
        XCTAssertEqual(store.currentSnapshot().source, .bundled)
    }

    // MARK: - Scorer integration

    func testProductionScorerUsesBundledValuesByDefault() {
        // With no remote payload applied anywhere in the test process, the
        // production scorer must score exactly like the bundled model.
        let features = SceneFeatures()
        let production = JSONRecipeScorer().score(features)
        let bundled = JSONRecipeScorer(model: JSONRecipeScorer.bundledModel()).score(features)
        XCTAssertEqual(production.map(\.recipeId), bundled.map(\.recipeId))
        XCTAssertEqual(production.map(\.probability), bundled.map(\.probability))
    }
}
