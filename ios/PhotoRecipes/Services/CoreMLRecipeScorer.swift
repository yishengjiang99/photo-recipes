import Foundation
import CoreML
import os.log

/// Core ML recipe scorer — the future trained model behind the same
/// `RecipeScoring` protocol as `JSONRecipeScorer`.
///
/// Contract with the training script (`scripts/train-recipe-scorer/`):
/// - Input: one feature per `SceneFeatures.vectorFeatureNames` (45 doubles),
///   in that exact order. New features are appended and bump the schema.
///   Live scoring quantizes to 2 decimals to match telemetry `feature_vector`
///   (the training distribution).
/// - Output: a probability distribution over the auto-select candidates.
///   Either a classifier `classProbability` dict keyed by recipe id, or a
///   multiarray with one element per `SceneFeatures.autoSelectCandidates`
///   entry, in that order. Class labels, when present, are recipe ids or
///   candidate indices — never zipped after a string sort (`"10"` < `"2"`).
/// - The compiled model lives in the app bundle as `RecipeScorer.mlmodelc`
///   (Xcode compiles a bundled `RecipeScorer.mlmodel` automatically).
///
/// No trained model ships yet — until one does, init falls back to nil and
/// `RecipeScorerSelector` keeps the JSON scorer. Nothing here sends pixels
/// anywhere; it scores the numeric feature vector only.
final class CoreMLRecipeScorer: RecipeScoring {
    let candidateIds = SceneFeatures.autoSelectCandidates

    /// Phase 4 reject option: when the model's max candidate probability is
    /// below this, `score()` falls back to `JSONRecipeScorer`. Default 0.5.
    var confidenceThreshold: Double = 0.5

    /// Last successful `MLModel` load duration in milliseconds.
    private(set) var loadLatencyMs: Double? = nil
    /// Last `prediction(from:)` duration in milliseconds.
    private(set) var lastPredictionLatencyMs: Double? = nil

    private let model: MLModel?
    private let jsonFallback = JSONRecipeScorer()
    private let inferenceLock = NSLock()
    private let log = Logger(subsystem: "com.ragnus.mvp", category: "RecipeScorer")

    /// Production init — looks for the compiled model in the app bundle.
    /// Nil model → the selector falls back to `JSONRecipeScorer`.
    init() {
        if let url = Bundle.main.url(forResource: "RecipeScorer", withExtension: "mlmodelc") {
            let loaded = Self.loadModel(at: url, log: Logger(subsystem: "com.ragnus.mvp", category: "RecipeScorer"))
            self.model = loaded.model
            self.loadLatencyMs = loaded.latencyMs
        } else {
            self.model = nil
        }
    }

    /// Test init — a pre-compiled model URL (e.g. compiled in-test from the
    /// `.mlmodel` in the test bundle via `MLModel.compileModel(at:)`).
    init(modelURL: URL) {
        let loaded = Self.loadModel(at: modelURL, log: log)
        self.model = loaded.model
        self.loadLatencyMs = loaded.latencyMs
    }

    /// 2-decimal vector matching `auto_optimize_success.feature_vector`.
    /// Training reads those logged strings, so serving must use the same
    /// rounding rather than the live full-precision `featureVector()`.
    static func servingFeatureVector(_ features: SceneFeatures) -> [Double] {
        servingFeatureVector(features.featureVector())
    }

    static func servingFeatureVector(_ vector: [Double]) -> [Double] {
        vector.map { value in
            Double(String(format: "%.2f", value)) ?? ((value * 100).rounded() / 100)
        }
    }

    /// Parse a logged `feature_vector` (`"0.90,0.00,…"`) back to doubles.
    static func parseLoggedFeatureVector(_ logged: String) -> [Double]? {
        let parts = logged.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == SceneFeatures.vectorFeatureNames.count else { return nil }
        var out: [Double] = []
        out.reserveCapacity(parts.count)
        for part in parts {
            guard let v = Double(part) else { return nil }
            out.append(v)
        }
        return out
    }

    /// Map a class label onto an auto-select recipe id.
    /// Recipe-id labels pass through. Integer labels (and integer strings
    /// such as `"2"` / `"10"`) index `autoSelectCandidates`. Unknown labels
    /// return nil so they cannot scramble neighbouring classes.
    static func recipeId(forClassLabel label: Any) -> String? {
        if let s = label as? String {
            if SceneFeatures.autoSelectCandidates.contains(s) { return s }
            if let i = Int(s) { return recipeId(forCandidateIndex: i) }
            return nil
        }
        if let n = label as? Int {
            return recipeId(forCandidateIndex: n)
        }
        if let n = label as? Int64 {
            return recipeId(forCandidateIndex: Int(n))
        }
        if let n = label as? NSNumber {
            return recipeId(forCandidateIndex: n.intValue)
        }
        return nil
    }

    static func recipeId(forCandidateIndex index: Int) -> String? {
        let ids = SceneFeatures.autoSelectCandidates
        guard ids.indices.contains(index) else { return nil }
        return ids[index]
    }

    /// Pair labels with probabilities by identity, not by sorting the labels
    /// as strings. `"10"` sorting before `"2"` must not swap those classes.
    static func probabilitiesByRecipe(labels: [Any], probabilities: [Double]) -> [String: Double]? {
        guard labels.count == probabilities.count, !labels.isEmpty else { return nil }
        var mapped: [String: Double] = [:]
        for (label, p) in zip(labels, probabilities) {
            guard let id = recipeId(forClassLabel: label) else { continue }
            mapped[id] = p
        }
        return mapped.isEmpty ? nil : mapped
    }

    /// Raw class probabilities over the model's output classes, in
    /// `SceneFeatures.autoSelectCandidates` order. Test seam; nil when no
    /// model loaded or the output cannot be mapped onto the 8 candidates.
    ///
    /// Handles both scorer forms from the production contract: a single
    /// multiarray input → 8-wide multiarray output (the dummy/test models),
    /// and a classifier with f0…f44 scalar inputs and a `classProbability`
    /// dict output.
    func predictProbabilities(_ vector: [Double]) -> [Double]? {
        guard let mapped = predictRecipeProbabilities(vector) else { return nil }
        return candidateIds.map { mapped[$0] ?? 0 }
    }

    /// Recipe-id → probability, using class labels when the model has them
    /// and positional `autoSelectCandidates` order for unlabeled multiarrays.
    func predictRecipeProbabilities(_ vector: [Double]) -> [String: Double]? {
        guard let model else { return nil }
        guard vector.count == SceneFeatures.vectorFeatureNames.count else {
            log.error("feature vector length \(vector.count) != \(SceneFeatures.vectorFeatureNames.count) — model contract broken")
            return nil
        }
        if let mapped = predictMultiArray(vector, model: model) { return mapped }
        return predictClassifier(vector, model: model)
    }

    /// Form 1: one multiarray input → one multiarray output.
    /// Input/output names come from the model description.
    private func predictMultiArray(_ vector: [Double], model: MLModel) -> [String: Double]? {
        let desc = model.modelDescription
        guard let (inputName, inputDesc) = desc.inputDescriptionsByName.first,
              desc.inputDescriptionsByName.count == 1,
              inputDesc.type == .multiArray,
              let array = try? MLMultiArray(
                shape: [vector.count as NSNumber], dataType: .float32)
        else { return nil }
        for (i, v) in vector.enumerated() { array[i] = NSNumber(value: v) }
        guard let provider = try? MLDictionaryFeatureProvider(
                dictionary: [inputName: MLFeatureValue(multiArray: array)]),
              let out = predict(model: model, from: provider)
        else { return nil }
        for outputName in desc.outputDescriptionsByName.keys {
            if let ma = out.featureValue(for: outputName)?.multiArrayValue,
               ma.count > 0 {
                let values = (0..<ma.count).map { ma[$0].doubleValue }
                return mapMultiArray(values, model: model)
            }
        }
        return nil
    }

    /// Form 2: classifier — f0…f44 scalar inputs, `classProbability` dict out.
    private func predictClassifier(_ vector: [Double], model: MLModel) -> [String: Double]? {
        var dict: [String: MLFeatureValue] = [:]
        dict.reserveCapacity(vector.count)
        for (i, v) in vector.enumerated() {
            dict["f\(i)"] = MLFeatureValue(double: v)
        }
        guard let provider = try? MLDictionaryFeatureProvider(dictionary: dict),
              let out = predict(model: model, from: provider),
              let probs = out.featureValue(for: "classProbability")?.dictionaryValue
        else { return nil }
        var mapped: [String: Double] = [:]
        for (key, value) in probs {
            guard let id = Self.recipeId(forClassLabel: key),
                  let p = (value as? NSNumber)?.doubleValue
            else { continue }
            mapped[id] = p
        }
        return mapped.isEmpty ? nil : mapped
    }

    /// Unlabeled multiarray: index `i` is `autoSelectCandidates[i]`.
    /// Labeled output: map each slot by its class label, in model order.
    private func mapMultiArray(_ values: [Double], model: MLModel) -> [String: Double]? {
        if let labels = model.modelDescription.classLabels, labels.count == values.count {
            return Self.probabilitiesByRecipe(labels: labels, probabilities: values)
        }
        guard values.count == candidateIds.count else {
            log.error("multiarray width \(values.count) != \(self.candidateIds.count) auto-select candidates — model contract broken")
            return nil
        }
        var mapped: [String: Double] = [:]
        for (i, id) in candidateIds.enumerated() {
            mapped[id] = values[i]
        }
        return mapped
    }

    func score(_ features: SceneFeatures) -> [RecipeScore] {
        score(features: features, vector: Self.servingFeatureVector(features))
    }

    /// Test seam: score an explicit vector (live full-precision or a parsed
    /// logged `feature_vector`) while still reading intent and scene labels
    /// from `features`. Production `score(_:)` always quantizes first.
    func score(features: SceneFeatures, vector: [Double]) -> [RecipeScore] {
        guard model != nil,
              let raw = predictRecipeProbabilities(vector)
        else {
            // No (usable) model — fall back to the hand-tuned JSON scorer.
            return jsonFallback.score(features)
        }
        let maxProbability = candidateIds.map { raw[$0] ?? 0 }.max() ?? 0
        if maxProbability < confidenceThreshold {
            // Phase 4 reject option: uncertain Core ML → rules.
            return jsonFallback.score(features)
        }
        return RecipeScoreAdjuster.calibratedScores(
            rawProbabilities: raw,
            features: features,
            intentBonus: jsonFallback.intentBonus,
            candidateIds: candidateIds
        )
    }

    // MARK: - Model load / prediction

    private static func modelConfiguration() -> MLModelConfiguration {
        let config = MLModelConfiguration()
        // Phase 4: allow CPU + GPU + Neural Engine. mlprogram/FLOAT16 models
        // stay ANE-eligible; `.all` lets Core ML pick the placement.
        config.computeUnits = .all
        return config
    }

    private static func loadModel(at url: URL, log: Logger) -> (model: MLModel?, latencyMs: Double?) {
        let started = CFAbsoluteTimeGetCurrent()
        do {
            let loaded = try MLModel(contentsOf: url, configuration: modelConfiguration())
            return (loaded, (CFAbsoluteTimeGetCurrent() - started) * 1000)
        } catch {
            log.error("RecipeScorer model failed to load: \(error.localizedDescription, privacy: .public) — falling back to JSON")
            return (nil, nil)
        }
    }

    private func predict(model: MLModel, from provider: MLFeatureProvider) -> MLFeatureProvider? {
        inferenceLock.lock()
        defer { inferenceLock.unlock() }
        let started = CFAbsoluteTimeGetCurrent()
        let out = try? model.prediction(from: provider)
        lastPredictionLatencyMs = (CFAbsoluteTimeGetCurrent() - started) * 1000
        return out
    }
}

// MARK: - Selector

/// Picks the Pass 1 scorer. JSON v1 is the default; the Core ML model is
/// opt-in via Settings until a trained model ships and proves itself.
enum RecipeScorerSelector {
    static let useCoreMLDefaultsKey = "recipeScorer.useCoreML"

    static var useCoreML: Bool {
        get { UserDefaults.standard.bool(forKey: useCoreMLDefaultsKey) }
        set { UserDefaults.standard.set(newValue, forKey: useCoreMLDefaultsKey) }
    }

    static func scorer() -> RecipeScoring {
        if useCoreML {
            let ml = CoreMLRecipeScorer()
            // CoreMLRecipeScorer falls back to JSON internally when no model
            // is bundled; still route through it so a future bundled model
            // lights up without an app update to this switch.
            return ml
        }
        return JSONRecipeScorer()
    }
}
