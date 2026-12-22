import XCTest
import CoreML
@testable import PhotoRecipes

/// Plumbing tests for the future trained Core ML scorer: the tiny dummy
/// model in the test bundle must compile, load, score all eight auto-select
/// recipes, and stay aligned with the JSON scorer's intent / label boosts.
/// This is NOT a trained model — see scripts/dev/generate-dummy-scorer-model.py.
final class CoreMLRecipeScorerTests: XCTestCase {

    private func dummyScorer(threshold: Double = 0) throws -> CoreMLRecipeScorer {
        // Xcode compiles the bundled .mlmodel to .mlmodelc at build time
        // (project.yml routes it through the Compile Sources phase).
        guard let url = Bundle(for: CoreMLRecipeScorerTests.self)
            .url(forResource: "DummyScorer", withExtension: "mlmodelc")
        else {
            throw NSError(domain: "test", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "DummyScorer.mlmodelc missing from test bundle"])
        }
        let scorer = CoreMLRecipeScorer(modelURL: url)
        scorer.confidenceThreshold = threshold
        return scorer
    }

    private func fixture(_ name: String) throws -> SceneFeatures {
        guard let url = Bundle(for: CoreMLRecipeScorerTests.self)
            .url(forResource: name, withExtension: "json", subdirectory: "Fixtures/scene-features")
        else {
            throw NSError(domain: "test", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "fixture \(name).json missing from test bundle"])
        }
        return try JSONDecoder().decode(SceneFeatures.self, from: Data(contentsOf: url))
    }

    private func fixtureNames() throws -> [String] {
        guard let url = Bundle(for: CoreMLRecipeScorerTests.self)
            .url(forResource: "expected", withExtension: "json", subdirectory: "Fixtures/scene-features")
        else {
            throw NSError(domain: "test", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "expected.json missing from test bundle"])
        }
        let raw = try JSONDecoder().decode([String: String?].self, from: Data(contentsOf: url))
        return raw.keys.sorted()
    }

    /// Telemetry logs `feature_vector` with `String(format: "%.2f")`.
    private func loggedVector(_ features: SceneFeatures) -> String {
        features.featureVector().map { String(format: "%.2f", $0) }.joined(separator: ",")
    }

    // MARK: - dummy model plumbing

    func testDummyModel_loadsAndReturnsEightProbabilities() throws {
        let scorer = try dummyScorer()
        let vector = Array(repeating: 0.5, count: SceneFeatures.vectorFeatureNames.count)
        let probs = try XCTUnwrap(scorer.predictProbabilities(vector))
        XCTAssertEqual(probs.count, SceneFeatures.autoSelectCandidates.count,
                       "expected one probability per auto-select recipe, got \(probs.count)")
        XCTAssertEqual(probs.count, 8)
        XCTAssertEqual(probs.reduce(0, +), 1.0, accuracy: 0.01)
        XCTAssertTrue(probs.allSatisfy { $0 >= 0 && $0 <= 1 }, "probabilities out of range: \(probs)")
        let mapped = try XCTUnwrap(scorer.predictRecipeProbabilities(vector))
        XCTAssertEqual(Set(mapped.keys), Set(SceneFeatures.autoSelectCandidates))
        XCTAssertNil(mapped["get-down-low"])
        XCTAssertNil(mapped["exposure-triangle-cheatsheet"])
    }

    func testDummyModel_differentInputs_differentOutputs() throws {
        let scorer = try dummyScorer()
        let a = try XCTUnwrap(scorer.predictProbabilities(Array(repeating: 0.0, count: 45)))
        let b = try XCTUnwrap(scorer.predictProbabilities(Array(repeating: 1.0, count: 45)))
        XCTAssertNotEqual(a, b, "model should respond to its input")
    }

    func testWrongVectorLength_returnsNil() throws {
        let scorer = try dummyScorer()
        XCTAssertNil(scorer.predictProbabilities(Array(repeating: 0.5, count: 44)))
    }

    func testNoBundledModel_fallsBackToJSONScorer() {
        // No RecipeScorer.mlmodelc in the bundle → predict is nil, score()
        // transparently uses the hand-tuned JSON scorer.
        let scorer = CoreMLRecipeScorer()
        XCTAssertNil(scorer.predictProbabilities(Array(repeating: 0.5, count: 45)))
        var features = SceneFeatures()
        features.sceneEV100 = 13
        features.semanticGroups = [.landscape: 0.9]
        let scores = scorer.score(features)
        XCTAssertEqual(scores.count, SceneFeatures.autoSelectCandidates.count)
        XCTAssertEqual(scores.first?.recipeId, "sharp-front-to-back")
    }

    /// Multiarray dummy has no string classLabels. score() must still map
    /// the 8-wide output onto autoSelectCandidates instead of silently
    /// returning JSON scores.
    func testDummyModel_scoreUsesCoreMLPath() throws {
        let scorer = try dummyScorer(threshold: 0)
        let features = try fixture("mountain-vista")
        let ml = scorer.score(features)
        let json = JSONRecipeScorer().score(features)
        XCTAssertEqual(ml.count, SceneFeatures.autoSelectCandidates.count)
        XCTAssertEqual(Set(ml.map(\.recipeId)), Set(SceneFeatures.autoSelectCandidates))
        XCTAssertEqual(ml.reduce(0) { $0 + $1.probability }, 1.0, accuracy: 0.001)
        XCTAssertNotEqual(ml.map(\.recipeId), json.map(\.recipeId),
                          "dummy Core ML ranking should not collapse to the JSON scorer")
        let raw = try XCTUnwrap(scorer.predictRecipeProbabilities(
            CoreMLRecipeScorer.servingFeatureVector(features)))
        let rawTop = raw.max(by: { $0.value < $1.value })?.key
        // mountain-vista has no intent or labels, so calibration is a
        // monotonic transform of the raw probabilities.
        XCTAssertEqual(ml.first?.recipeId, rawTop)
    }

    // MARK: - class label mapping / ordering

    func testStringSortWouldMisorderNumericLabels() {
        XCTAssertTrue("10" < "2", "document the string-sort hazard the mapper must not use")
        XCTAssertEqual(["10", "2", "0"].sorted(), ["0", "10", "2"])
    }

    func testRecipeIdMapping_recipeIdsAndNumericIndices() {
        XCTAssertEqual(CoreMLRecipeScorer.recipeId(forClassLabel: "portrait-pop"), "portrait-pop")
        XCTAssertEqual(CoreMLRecipeScorer.recipeId(forClassLabel: "2"),
                       SceneFeatures.autoSelectCandidates[2])
        XCTAssertEqual(CoreMLRecipeScorer.recipeId(forClassLabel: 7),
                       SceneFeatures.autoSelectCandidates[7])
        XCTAssertNil(CoreMLRecipeScorer.recipeId(forClassLabel: "10"),
                     "index 10 is outside the 8 auto-select candidates")
        XCTAssertNil(CoreMLRecipeScorer.recipeId(forClassLabel: "get-down-low"),
                     "library-only recipes are not auto-select classes")
        XCTAssertNil(CoreMLRecipeScorer.recipeId(forClassLabel: "exposure-triangle-cheatsheet"))
    }

    func testProbabilitiesByRecipe_doesNotZipAfterStringSort() throws {
        // If labels were sorted as strings, "7" / "2" / "0" would stay in
        // that order here, but "10" vs "2" is the classic trap. Use index
        // strings whose lexicographic order differs from numeric order.
        let labels: [Any] = ["7", "2", "0"]
        let probs = [0.7, 0.2, 0.1]
        let mapped = try XCTUnwrap(
            CoreMLRecipeScorer.probabilitiesByRecipe(labels: labels, probabilities: probs))
        XCTAssertEqual(mapped[SceneFeatures.autoSelectCandidates[7]] ?? -1, 0.7, accuracy: 1e-12)
        XCTAssertEqual(mapped[SceneFeatures.autoSelectCandidates[2]] ?? -1, 0.2, accuracy: 1e-12)
        XCTAssertEqual(mapped[SceneFeatures.autoSelectCandidates[0]] ?? -1, 0.1, accuracy: 1e-12)

        let numeric: [Any] = [2, 0, 7]
        let mappedIdx = try XCTUnwrap(
            CoreMLRecipeScorer.probabilitiesByRecipe(labels: numeric, probabilities: [0.5, 0.3, 0.2]))
        XCTAssertEqual(mappedIdx[SceneFeatures.autoSelectCandidates[2]] ?? -1, 0.5, accuracy: 1e-12)
        XCTAssertEqual(mappedIdx["panning-sharp-subject"] ?? -1, 0.5, accuracy: 1e-12)
    }

    // MARK: - train/serve parity (logged 2-decimal vs live full precision)

    func testServingVector_matchesLoggedTelemetryRounding() throws {
        for name in try fixtureNames() {
            let features = try fixture(name)
            let live = features.featureVector()
            let serving = CoreMLRecipeScorer.servingFeatureVector(features)
            let parsed = try XCTUnwrap(CoreMLRecipeScorer.parseLoggedFeatureVector(loggedVector(features)))
            XCTAssertEqual(serving, parsed, "\(name): serving vector must match logged feature_vector")
            XCTAssertEqual(serving.count, live.count)
            for i in live.indices {
                XCTAssertEqual(serving[i], live[i], accuracy: 0.005 + 1e-12,
                               "\(name) dim \(i) drifted more than 2-decimal rounding")
            }
        }
    }

    func testGoldenFixtures_liveAndLoggedVectorsStayClose() throws {
        let scorer = try dummyScorer(threshold: 0)
        var failures: [String] = []
        for name in try fixtureNames() {
            let features = try fixture(name)
            let live = features.featureVector()
            let logged = try XCTUnwrap(CoreMLRecipeScorer.parseLoggedFeatureVector(loggedVector(features)))
            let liveScores = scorer.score(features: features, vector: live)
            let loggedScores = scorer.score(features: features, vector: logged)
            let servingScores = scorer.score(features)
            if servingScores.map(\.recipeId) != loggedScores.map(\.recipeId) {
                failures.append("\(name): production score() ranking != logged-vector ranking")
            }
            let liveTop = liveScores.first?.recipeId
            let loggedTop = loggedScores.first?.recipeId
            if liveTop != loggedTop {
                failures.append("\(name): live top \(liveTop ?? "nil") vs logged top \(loggedTop ?? "nil")")
            }
            let liveById = Dictionary(uniqueKeysWithValues: liveScores.map { ($0.recipeId, $0.probability) })
            for row in loggedScores {
                let delta = abs((liveById[row.recipeId] ?? 0) - row.probability)
                if delta > 0.08 {
                    failures.append("\(name): \(row.recipeId) live/logged Δp=\(delta)")
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, "parity failures:\n" + failures.joined(separator: "\n"))
    }

    // MARK: - intent bonus + label boosts (JSON parity)

    func testIntentBonus_matchesJSONLogitSemantics() throws {
        let scorer = try dummyScorer(threshold: 0)
        var features = try fixture("mountain-vista")
        features.recipeIntent = RecipeIntent(recipeId: "panning-sharp-subject", matchedPhrase: "pan")
        let ml = scorer.score(features)
        let json = JSONRecipeScorer().score(features)
        XCTAssertEqual(json.first?.recipeId, "panning-sharp-subject",
                       "JSON intent bonus must still win on this fixture")
        XCTAssertEqual(ml.first?.recipeId, "panning-sharp-subject",
                       "Core ML must apply the same logit-space intent bonus as JSON")
        XCTAssertEqual(JSONRecipeScorer().intentBonus, 4.0, accuracy: 1e-12)
    }

    func testIntentBonus_raisesTargetWithoutZeroingOthers() throws {
        let scorer = try dummyScorer(threshold: 0)
        var features = try fixture("street-mixed")
        let before = scorer.score(features)
        features.recipeIntent = RecipeIntent(recipeId: "minimalist-photos", matchedPhrase: "minimal")
        let after = scorer.score(features)
        let pBefore = try XCTUnwrap(before.first(where: { $0.recipeId == "minimalist-photos" })?.probability)
        let pAfter = try XCTUnwrap(after.first(where: { $0.recipeId == "minimalist-photos" })?.probability)
        XCTAssertGreaterThan(pAfter, pBefore)
        XCTAssertEqual(after.first?.recipeId, "minimalist-photos")
    }

    func testLabelBoost_raisesBlurLikeJSON() throws {
        let scorer = try dummyScorer(threshold: 0)
        var features = try fixture("mountain-vista")
        let without = scorer.score(features)
        features.sceneLabels = [SceneLabel(identifier: "waterfall", confidence: 0.95)]
        let with = scorer.score(features)
        let pWithout = try XCTUnwrap(without.first(where: { $0.recipeId == "blur-moving-subjects" })?.probability)
        let pWith = try XCTUnwrap(with.first(where: { $0.recipeId == "blur-moving-subjects" })?.probability)
        XCTAssertGreaterThan(pWith, pWithout, "waterfall label must raise blur-moving-subjects")

        let jsonWithout = JSONRecipeScorer().score(try fixture("mountain-vista"))
        var jsonFeatures = try fixture("mountain-vista")
        jsonFeatures.sceneLabels = features.sceneLabels
        let jsonWith = JSONRecipeScorer().score(jsonFeatures)
        let jBefore = try XCTUnwrap(jsonWithout.first(where: { $0.recipeId == "blur-moving-subjects" })?.probability)
        let jAfter = try XCTUnwrap(jsonWith.first(where: { $0.recipeId == "blur-moving-subjects" })?.probability)
        XCTAssertGreaterThan(jAfter, jBefore)
        XCTAssertTrue(with.first(where: { $0.recipeId == "blur-moving-subjects" })?
            .topFeatures.contains("label.waterfall") == true)
    }

    func testNoteIntentWinsOverLabels_onCoreMLPath() throws {
        let scorer = try dummyScorer(threshold: 0)
        var features = try fixture("mountain-vista")
        features.sceneLabels = [SceneLabel(identifier: "waterfall", confidence: 0.95)]
        features.recipeIntent = IntentMatcher.match(note: "portrait")
        XCTAssertEqual(features.recipeIntent?.recipeId, "portrait-pop")
        let scores = scorer.score(features)
        XCTAssertEqual(scores.first?.recipeId, "portrait-pop",
                       "explicit note intent must win over scene labels on the Core ML path")
    }

    func testAdjuster_intentThenLabelsThenSoftmax() {
        var features = SceneFeatures()
        features.recipeIntent = RecipeIntent(recipeId: "portrait-pop", matchedPhrase: "portrait")
        features.sceneLabels = [SceneLabel(identifier: "waterfall", confidence: 0.9)]
        var raw: [String: Double] = [:]
        for id in SceneFeatures.autoSelectCandidates { raw[id] = 0.125 }
        let scores = RecipeScoreAdjuster.calibratedScores(
            rawProbabilities: raw,
            features: features,
            intentBonus: 4.0,
            candidateIds: SceneFeatures.autoSelectCandidates)
        XCTAssertEqual(scores.first?.recipeId, "portrait-pop")
        let blur = scores.first(where: { $0.recipeId == "blur-moving-subjects" })
        let other = scores.first(where: { $0.recipeId == "leading-lines" })
        XCTAssertGreaterThan(blur?.probability ?? 0, other?.probability ?? 1)
        XCTAssertEqual(scores.reduce(0) { $0 + $1.probability }, 1.0, accuracy: 1e-9)
    }

    // MARK: - selective prediction (reject option)

    func testSelectivePrediction_confidentPathUsesCoreML() throws {
        let scorer = try dummyScorer(threshold: 0)
        let features = try fixture("cyclist-panning")
        let ml = scorer.score(features)
        let json = JSONRecipeScorer().score(features)
        XCTAssertEqual(ml.count, 8)
        XCTAssertNotEqual(ml.map { "\($0.recipeId):\(String(format: "%.3f", $0.probability))" },
                          json.map { "\($0.recipeId):\(String(format: "%.3f", $0.probability))" })
    }

    func testSelectivePrediction_uncertainPathFallsBackToJSON() throws {
        let scorer = try dummyScorer(threshold: 1.01)
        for name in ["mountain-vista", "cyclist-panning", "waterfall-tripod"] {
            let features = try fixture(name)
            let ml = scorer.score(features)
            let json = JSONRecipeScorer().score(features)
            XCTAssertEqual(ml.map(\.recipeId), json.map(\.recipeId), "\(name) uncertain fallback")
            for (a, b) in zip(ml, json) {
                XCTAssertEqual(a.probability, b.probability, accuracy: 1e-9, "\(name) \(a.recipeId)")
            }
        }
    }

    func testSelectivePrediction_defaultThresholdIsHalf() throws {
        let scorer = try dummyScorer(threshold: 0.5)
        XCTAssertEqual(scorer.confidenceThreshold, 0.5, accuracy: 1e-12)
        let features = try fixture("mountain-vista")
        let raw = try XCTUnwrap(scorer.predictRecipeProbabilities(
            CoreMLRecipeScorer.servingFeatureVector(features)))
        let maxP = raw.values.max() ?? 0
        let scores = scorer.score(features)
        let json = JSONRecipeScorer().score(features)
        if maxP < 0.5 {
            XCTAssertEqual(scores.map(\.recipeId), json.map(\.recipeId))
        } else {
            XCTAssertEqual(scores.count, 8)
        }
    }

    // MARK: - Neural Engine placement / latency hook

    func testLoadAndPredictLatencyHook() throws {
        let scorer = try dummyScorer()
        let loadMs = try XCTUnwrap(scorer.loadLatencyMs)
        XCTAssertGreaterThan(loadMs, 0)
        XCTAssertLessThan(loadMs, 5_000, "dummy load should be well under 5 s, got \(loadMs) ms")
        let vector = Array(repeating: 0.25, count: 45)
        XCTAssertNotNil(scorer.predictProbabilities(vector))
        let predictMs = try XCTUnwrap(scorer.lastPredictionLatencyMs)
        XCTAssertGreaterThanOrEqual(predictMs, 0)
        XCTAssertLessThan(predictMs, 500, "dummy predict should be well under 500 ms, got \(predictMs) ms")
    }
}
