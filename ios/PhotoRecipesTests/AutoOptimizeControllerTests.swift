import XCTest
@testable import PhotoRecipes

@MainActor
final class AutoOptimizeControllerTests: XCTestCase {

    // MARK: - pinnedRecipeId

    func testPinnedRecipeId_aoOwnPickDoesNotPin() {
        // AO's previous pick fed back as applied → nil (scoring runs).
        XCTAssertNil(
            AutoOptimizeController.pinnedRecipeId(
                staged: nil, applied: "panning", aoChosen: "panning"))
    }

    func testPinnedRecipeId_userStagedWins() {
        XCTAssertEqual(
            AutoOptimizeController.pinnedRecipeId(
                staged: "blur", applied: "panning", aoChosen: "panning"),
            "blur")
    }

    func testPinnedRecipeId_userAppliedRecipePins() {
        // A recipe the user applied (not AO's pick) still pins the run.
        XCTAssertEqual(
            AutoOptimizeController.pinnedRecipeId(
                staged: nil, applied: "hdr", aoChosen: "panning"),
            "hdr")
    }

    func testPinnedRecipeId_nothingSet() {
        XCTAssertNil(
            AutoOptimizeController.pinnedRecipeId(
                staged: nil, applied: nil, aoChosen: nil))
    }

    // MARK: - Also-try lifetime

    func testAlsoTry_pinsOnlyTheRequestedRun() {
        let tap = AutoOptimizeController.recipePin(
            alsoTry: "hdr-brights-darks",
            staged: nil,
            applied: nil,
            aoChosen: "panning-sharp-subject")
        XCTAssertEqual(tap, AutoOptimizeController.RecipePin(
            recipeId: "hdr-brights-darks", reason: .alsoTry))

        // After that run, AO wrote applied == chosen. The next Auto Optimize
        // must score again — Also-try is not a lasting pin.
        XCTAssertNil(
            AutoOptimizeController.recipePin(
                alsoTry: nil,
                staged: nil,
                applied: "hdr-brights-darks",
                aoChosen: "hdr-brights-darks"))
    }

    func testAlsoTry_doesNotRequireRouterStaging() {
        // The Also-try tap must not depend on router.stagedRecipeId, which
        // previously survived every later Auto Optimize run.
        let pin = AutoOptimizeController.recipePin(
            alsoTry: "hdr-brights-darks",
            staged: nil,
            applied: "panning-sharp-subject",
            aoChosen: "panning-sharp-subject")
        XCTAssertEqual(pin?.recipeId, "hdr-brights-darks")
        XCTAssertEqual(pin?.reason, .alsoTry)
    }

    func testLibraryStagedRecipe_stillPinsLaterRuns() {
        // Apply to Camera from Library stages the recipe. After AO applies
        // that same id, applied == aoChosen, so only staging keeps the pin.
        let pin = AutoOptimizeController.recipePin(
            alsoTry: nil,
            staged: "portrait-pop",
            applied: "portrait-pop",
            aoChosen: "portrait-pop")
        XCTAssertEqual(pin, AutoOptimizeController.RecipePin(
            recipeId: "portrait-pop", reason: .staged))
    }

    func testUserAppliedRecipe_stillPinsUntilAOOwnsIt() {
        let pin = AutoOptimizeController.recipePin(
            alsoTry: nil,
            staged: nil,
            applied: "hdr-brights-darks",
            aoChosen: "panning-sharp-subject")
        XCTAssertEqual(pin, AutoOptimizeController.RecipePin(
            recipeId: "hdr-brights-darks", reason: .userApplied))
    }

    func testAlsoTry_selfieRecipeDoesNotPin() {
        XCTAssertNil(
            AutoOptimizeController.recipePin(
                alsoTry: "selfie-soft-glow",
                staged: nil,
                applied: nil,
                aoChosen: nil))
    }

    func testPinTelemetryProps_recordsReasonAndRecipe() {
        let pinned = AutoOptimizeController.pinTelemetryProps(
            pin: AutoOptimizeController.RecipePin(
                recipeId: "hdr-brights-darks", reason: .alsoTry))
        XCTAssertEqual(pinned["pin_recipe_id"], "hdr-brights-darks")
        XCTAssertEqual(pinned["pin_reason"], "also_try")

        let scored = AutoOptimizeController.pinTelemetryProps(pin: nil)
        XCTAssertEqual(scored["pin_recipe_id"], "")
        XCTAssertEqual(scored["pin_reason"], "")

        let resolved = AutoOptimizeController.resolvedPin(
            recipeId: "hdr-brights-darks", reason: "also_try", wasStaged: true)
        XCTAssertEqual(resolved?.reason, .alsoTry)
        XCTAssertNil(
            AutoOptimizeController.resolvedPin(
                recipeId: "hdr-brights-darks", reason: "also_try", wasStaged: false))
    }

    // MARK: - inferenceStageProps (per-stage inference attribution)

    func testInferenceStageProps_cachedSnapshot_allStagesEmpty() {
        // Cached path: no refreshNow pass ran, so there are no stage
        // timings to attribute — every stage prop is "" and the flag is 0.
        let props = AutoOptimizeController.inferenceStageProps(
            usedRefreshNow: false, timings: nil)
        XCTAssertEqual(props["inference_refresh_now"], "0")
        XCTAssertEqual(props["inference_classification_ms"], "")
        XCTAssertEqual(props["inference_subject_detection_ms"], "")
        XCTAssertEqual(props["inference_optical_flow_ms"], "")
        XCTAssertEqual(props["inference_gpu_stats_ms"], "")
    }

    func testInferenceStageProps_refreshPass_reportsEveryStage() {
        let props = AutoOptimizeController.inferenceStageProps(
            usedRefreshNow: true,
            timings: InferenceStageTimings(
                classificationMs: 120, subjectDetectionMs: 45,
                opticalFlowMs: 19660, gpuStatsMs: 300))
        XCTAssertEqual(props["inference_refresh_now"], "1")
        XCTAssertEqual(props["inference_classification_ms"], "120")
        XCTAssertEqual(props["inference_subject_detection_ms"], "45")
        XCTAssertEqual(props["inference_optical_flow_ms"], "19660")
        XCTAssertEqual(props["inference_gpu_stats_ms"], "300")
    }

    func testInferenceStageProps_stageThatDidNotRunIsEmptyNotZero() {
        // Probe fallback: no GPU-stats analyze; first frame: no flow pair.
        // "Did not run" must read "" — 0 would claim a free stage.
        let props = AutoOptimizeController.inferenceStageProps(
            usedRefreshNow: true,
            timings: InferenceStageTimings(
                classificationMs: 90, subjectDetectionMs: 30,
                opticalFlowMs: nil, gpuStatsMs: nil))
        XCTAssertEqual(props["inference_classification_ms"], "90")
        XCTAssertEqual(props["inference_subject_detection_ms"], "30")
        XCTAssertEqual(props["inference_optical_flow_ms"], "")
        XCTAssertEqual(props["inference_gpu_stats_ms"], "")
    }

    func testInferenceStageProps_failedRefreshHasNoStaleTimings() {
        // refreshNow resets its timings at pass start, so a failed pass
        // hands the fail event nil timings even though the flag is set.
        let props = AutoOptimizeController.inferenceStageProps(
            usedRefreshNow: true, timings: nil)
        XCTAssertEqual(props["inference_refresh_now"], "1")
        XCTAssertEqual(props["inference_classification_ms"], "")
        XCTAssertEqual(props["inference_gpu_stats_ms"], "")
    }

    // MARK: - verifyNotes copy

    func testVerifyNotes_minorResidual() {
        XCTAssertEqual(
            AutoOptimizeController.verifyNotes(
                residual: 0.4, iterations: 0, initialError: 0, yieldNote: nil),
            ["A bit bright"])
        XCTAssertEqual(
            AutoOptimizeController.verifyNotes(
                residual: -0.5, iterations: 0, initialError: 0, yieldNote: nil),
            ["A bit dark"])
    }

    func testVerifyNotes_multiStopMissIsExplicit() {
        XCTAssertEqual(
            AutoOptimizeController.verifyNotes(
                residual: 1.2, iterations: 0, initialError: 0, yieldNote: nil),
            ["~1 stops too bright"])
        XCTAssertEqual(
            AutoOptimizeController.verifyNotes(
                residual: 6, iterations: 0, initialError: 0, yieldNote: nil),
            ["~6 stops too bright"])
        XCTAssertEqual(
            AutoOptimizeController.verifyNotes(
                residual: -2, iterations: 0, initialError: 0, yieldNote: nil),
            ["~2 stops too dark"])
    }

    func testVerifyNotes_yieldNoteFirst() {
        let notes = AutoOptimizeController.verifyNotes(
            residual: 0, iterations: 0, initialError: 0,
            yieldNote: "Bright light: used 1/4000 s instead of 1/30 s — shade or an ND filter keeps the effect.")
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].hasPrefix("Bright light:"))
    }

    func testVerifyNotes_correctedLoop() {
        XCTAssertEqual(
            AutoOptimizeController.verifyNotes(
                residual: 0.1, iterations: 2, initialError: -2, yieldNote: nil),
            ["Brightened 2 stops"])
        XCTAssertEqual(
            AutoOptimizeController.verifyNotes(
                residual: 0.5, iterations: 1, initialError: 3, yieldNote: nil),
            ["Darkened 3 stops, still a bit bright"])
    }

    func testVerifyNotes_clean() {
        XCTAssertEqual(
            AutoOptimizeController.verifyNotes(
                residual: 0.1, iterations: 0, initialError: 0, yieldNote: nil),
            [])
    }

    // MARK: - subjectChangeDecision gate

    private func gate(
        secondsSinceRun: TimeInterval?, isRunning: Bool = false,
        currentRecipeId: String? = "hdr",
        topId: String? = "panning", topProb: Double = 0.7
    ) -> AutoOptimizeController.SubjectChangeDecision {
        let now = Date()
        let lastRun = secondsSinceRun.map { now.addingTimeInterval(-$0) }
        let top = topId.map { RecipeScore(recipeId: $0, probability: topProb, topFeatures: []) }
        return AutoOptimizeController.subjectChangeDecision(
            now: now, lastRunDate: lastRun, isRunning: isRunning,
            currentRecipeId: currentRecipeId, sceneTop: top)
    }

    func testSubjectChange_runningSkips() {
        XCTAssertEqual(gate(secondsSinceRun: 30, isRunning: true), .skip(reason: "running"))
    }

    func testSubjectChange_noResultSkips() {
        XCTAssertEqual(
            gate(secondsSinceRun: 30, currentRecipeId: nil),
            .skip(reason: "no_result"))
    }

    func testSubjectChange_cooldownSkips() {
        XCTAssertEqual(gate(secondsSinceRun: 3), .skip(reason: "cooldown"))
    }

    func testSubjectChange_sameRecipeSkips() {
        XCTAssertEqual(
            gate(secondsSinceRun: 12, topId: "hdr", topProb: 0.9),
            .skip(reason: "same_recipe"))
    }

    func testSubjectChange_lowConfidenceSkips() {
        XCTAssertEqual(
            gate(secondsSinceRun: 12, topId: "panning", topProb: 0.4),
            .skip(reason: "low_confidence"))
    }

    func testSubjectChange_confidentChangeReruns() {
        XCTAssertEqual(
            gate(secondsSinceRun: 12, topId: "panning", topProb: 0.7),
            .rerun)
    }

    // MARK: - resetForCameraFlip

    @MainActor
    private func makeFlipState(
        aoRecipe: String? = "panning-sharp-subject",
        appliedRecipe: String? = "panning-sharp-subject",
        aoLook: String? = "warm-glow", activeLook: String? = "warm-glow",
        phase: AutoOptimizeController.Phase = .ready
    ) -> (AutoOptimizeController, CameraSession) {
        let optimizer = AutoOptimizeController()
        let session = CameraSession()
        optimizer.chosenRecipeId = aoRecipe
        optimizer.autoAppliedLookId = aoLook
        optimizer.verifyWarning = "A bit bright"
        optimizer.phase = phase
        session.appliedRecipeId = appliedRecipe
        session.appliedRecipeTitle = "Panning"
        if let activeLook { session.activeCreativeLook = CreativeLook(id: activeLook) }
        return (optimizer, session)
    }

    @MainActor
    func testFlip_clearsAOState() {
        let (optimizer, session) = makeFlipState()
        optimizer.resetForCameraFlip(session: session)
        XCTAssertNil(optimizer.chosenRecipeId)
        XCTAssertNil(optimizer.verifyWarning)
        XCTAssertNil(optimizer.autoAppliedLookId)
        XCTAssertEqual(optimizer.phase, .idle)
        XCTAssertNil(session.appliedRecipeId)
        XCTAssertNil(session.activeCreativeLook, "AO auto-applied look must not survive the flip")
    }

    @MainActor
    func testFlip_keepsUserAppliedLook() {
        // User picked the look via the Look chip: autoAppliedLookId is nil.
        let (optimizer, session) = makeFlipState(aoLook: nil, activeLook: "user-look")
        optimizer.resetForCameraFlip(session: session)
        XCTAssertEqual(session.activeCreativeLook?.id, "user-look")
    }

    @MainActor
    func testFlip_keepsUserAppliedRecipe() {
        // appliedRecipeId is the user's own pick, not AO's.
        let (optimizer, session) = makeFlipState(
            aoRecipe: "panning-sharp-subject", appliedRecipe: "hdr-brights-darks")
        optimizer.resetForCameraFlip(session: session)
        XCTAssertEqual(session.appliedRecipeId, "hdr-brights-darks")
        XCTAssertNil(optimizer.chosenRecipeId, "AO state still resets")
    }

    @MainActor
    func testFlip_noAOState_noop() {
        let optimizer = AutoOptimizeController()
        let session = CameraSession()
        session.appliedRecipeId = "hdr-brights-darks"
        optimizer.resetForCameraFlip(session: session)
        XCTAssertEqual(session.appliedRecipeId, "hdr-brights-darks", "untouched without AO state")
        XCTAssertEqual(optimizer.phase, .idle)
    }

    @MainActor
    func testFlip_cancelsInFlightRun() {
        let (optimizer, session) = makeFlipState(phase: .verifying("Checking exposure…"))
        optimizer.resetForCameraFlip(session: session)
        XCTAssertEqual(optimizer.phase, .idle, "clear() bumps runGeneration and resets phase")
        XCTAssertNil(optimizer.chosenRecipeId)
    }

    // MARK: - Shadow Core ML deployment

    func testShadowGate_thermalCriticalWins() {
        let gate = AutoOptimizeController.shouldRunCoreML(
            shadowEnabled: true, serveCoreML: true,
            modelAvailable: true, thermalCritical: true)
        XCTAssertFalse(gate.run)
        XCTAssertEqual(gate.fallback, AutoOptimizeController.ShadowFallback.thermalCritical)
    }

    func testShadowGate_noModel() {
        let gate = AutoOptimizeController.shouldRunCoreML(
            shadowEnabled: true, serveCoreML: false,
            modelAvailable: false, thermalCritical: false)
        XCTAssertFalse(gate.run)
        XCTAssertEqual(gate.fallback, AutoOptimizeController.ShadowFallback.noModel)
    }

    func testShadowGate_runsWhenShadowEnabledAndModelPresent() {
        let gate = AutoOptimizeController.shouldRunCoreML(
            shadowEnabled: true, serveCoreML: false,
            modelAvailable: true, thermalCritical: false)
        XCTAssertTrue(gate.run)
        XCTAssertEqual(gate.fallback, "")
    }

    func testShadowGate_disabledAndNotServing() {
        let gate = AutoOptimizeController.shouldRunCoreML(
            shadowEnabled: false, serveCoreML: false,
            modelAvailable: true, thermalCritical: false)
        XCTAssertFalse(gate.run)
        XCTAssertEqual(gate.fallback, AutoOptimizeController.ShadowFallback.shadowDisabled)
    }

    func testShadowCompare_agreementAndDisagreement() {
        let json = [
            RecipeScore(recipeId: "hdr-brights-darks", probability: 0.62,
                        topFeatures: ["light.spreadStopsN", "light.highlightClip"]),
            RecipeScore(recipeId: "panning-sharp-subject", probability: 0.21, topFeatures: []),
        ]
        let agreeML = [
            RecipeScore(recipeId: "hdr-brights-darks", probability: 0.55, topFeatures: []),
        ]
        let disagreeML = [
            RecipeScore(recipeId: "panning-sharp-subject", probability: 0.71, topFeatures: []),
        ]
        let agreed = AutoOptimizeController.compareShadow(
            jsonScores: json, coreMLScores: agreeML, served: "json",
            shadowEnabled: true, shadowRan: true, fallbackReason: "")
        XCTAssertEqual(agreed.agreed, Optional(true))
        XCTAssertEqual(agreed.jsonTopId, "hdr-brights-darks")
        XCTAssertEqual(agreed.coreMLTopId, "hdr-brights-darks")
        XCTAssertEqual(agreed.served, "json")
        XCTAssertEqual(agreed.jsonTopFeatures, ["light.spreadStopsN", "light.highlightClip"])
        XCTAssertEqual(agreed.jsonTop2Margin, 0.41, accuracy: 1e-9)

        let disagreed = AutoOptimizeController.compareShadow(
            jsonScores: json, coreMLScores: disagreeML, served: "json",
            shadowEnabled: true, shadowRan: true, fallbackReason: "")
        XCTAssertEqual(disagreed.agreed, Optional(false))
        XCTAssertEqual(disagreed.coreMLTopId, "panning-sharp-subject")
        XCTAssertEqual(disagreed.coreMLTopProb, 0.71, accuracy: 1e-9)
    }

    func testShadowTelemetryProps_shareRunId() {
        let comparison = AutoOptimizeController.ShadowComparison(
            served: "json", shadowEnabled: true, shadowRan: true,
            jsonTopId: "hdr-brights-darks", jsonTopProb: 0.62,
            coreMLTopId: "panning-sharp-subject", coreMLTopProb: 0.71,
            agreed: false, fallbackReason: "",
            jsonTopFeatures: ["light.spreadStopsN", "light.highlightClip"],
            jsonTop2Margin: 0.41)
        let props = AutoOptimizeController.shadowTelemetryProps(
            runId: "run-shadow", trigger: "manual", comparison: comparison)
        XCTAssertEqual(props["run_id"], "run-shadow")
        XCTAssertEqual(props["json_top_id"], "hdr-brights-darks")
        XCTAssertEqual(props["json_top_p"], "0.62")
        XCTAssertEqual(props["json_top_features"], "light.spreadStopsN,light.highlightClip")
        XCTAssertEqual(props["json_top2_margin"], "0.41")
        XCTAssertEqual(props["coreml_top_id"], "panning-sharp-subject")
        XCTAssertEqual(props["coreml_top_p"], "0.71")
        XCTAssertEqual(props["shadow_agree"], "0")
        XCTAssertEqual(props["served_scorer"], "json")
        XCTAssertEqual(props["shadow_ran"], "1")
        XCTAssertEqual(props["shadow_fallback"], "")
    }

    func testShadowTelemetryProps_fallbackLeavesCoreMLProbEmpty() {
        let comparison = AutoOptimizeController.compareShadow(
            jsonScores: [RecipeScore(recipeId: "hdr-brights-darks", probability: 0.5, topFeatures: [])],
            coreMLScores: nil, served: "json",
            shadowEnabled: true, shadowRan: false,
            fallbackReason: AutoOptimizeController.ShadowFallback.thermalCritical)
        let props = AutoOptimizeController.shadowTelemetryProps(
            runId: "run-hot", trigger: "manual", comparison: comparison)
        XCTAssertEqual(props["shadow_ran"], "0")
        XCTAssertEqual(props["shadow_agree"], "")
        XCTAssertEqual(props["coreml_top_p"], "")
        XCTAssertEqual(props["shadow_fallback"], "thermal_critical")
        XCTAssertEqual(props["json_top_id"], "hdr-brights-darks")
    }

    @MainActor
    func testScoreRecipes_shadowServesJSONAndLogsCoreMLDisagreement() {
        let previousShadow = UserDefaults.standard.object(
            forKey: AutoOptimizeController.shadowCoreMLDefaultsKey)
        let previousServe = UserDefaults.standard.object(
            forKey: RecipeScorerSelector.useCoreMLDefaultsKey)
        AutoOptimizeController.shadowCoreMLEnabled = true
        RecipeScorerSelector.useCoreML = false
        defer {
            restoreDefault(previousShadow, key: AutoOptimizeController.shadowCoreMLDefaultsKey)
            restoreDefault(previousServe, key: RecipeScorerSelector.useCoreMLDefaultsKey)
        }

        let controller = AutoOptimizeController()
        controller.jsonScorerForTests = StubScorer(scores: [
            RecipeScore(recipeId: "hdr-brights-darks", probability: 0.60, topFeatures: []),
            RecipeScore(recipeId: "portrait-pop", probability: 0.25, topFeatures: []),
        ])
        controller.coreMLScorerForTests = StubScorer(scores: [
            RecipeScore(recipeId: "panning-sharp-subject", probability: 0.80, topFeatures: []),
            RecipeScore(recipeId: "hdr-brights-darks", probability: 0.10, topFeatures: []),
        ])
        controller.thermalCriticalForTests = false

        let pass = controller.scoreRecipes(features: SceneFeatures(), thermalCritical: false)
        XCTAssertEqual(pass.servedScores.first?.recipeId, "hdr-brights-darks",
                       "shadow mode must keep serving JSON")
        XCTAssertEqual(pass.comparison.served, "json")
        XCTAssertTrue(pass.comparison.shadowRan)
        XCTAssertEqual(pass.comparison.agreed, Optional(false))
        XCTAssertEqual(pass.comparison.coreMLTopId, "panning-sharp-subject")
        XCTAssertEqual(pass.comparison.jsonTopId, "hdr-brights-darks")
    }

    @MainActor
    func testScoreRecipes_thermalCriticalSkipsCoreML() {
        let previousShadow = UserDefaults.standard.object(
            forKey: AutoOptimizeController.shadowCoreMLDefaultsKey)
        AutoOptimizeController.shadowCoreMLEnabled = true
        defer { restoreDefault(previousShadow, key: AutoOptimizeController.shadowCoreMLDefaultsKey) }

        let controller = AutoOptimizeController()
        controller.jsonScorerForTests = StubScorer(scores: [
            RecipeScore(recipeId: "hdr-brights-darks", probability: 0.60, topFeatures: []),
        ])
        controller.coreMLScorerForTests = StubScorer(scores: [
            RecipeScore(recipeId: "panning-sharp-subject", probability: 0.90, topFeatures: []),
        ])

        let pass = controller.scoreRecipes(features: SceneFeatures(), thermalCritical: true)
        XCTAssertEqual(pass.servedScores.first?.recipeId, "hdr-brights-darks")
        XCTAssertFalse(pass.comparison.shadowRan)
        XCTAssertEqual(pass.comparison.fallbackReason,
                       AutoOptimizeController.ShadowFallback.thermalCritical)
        XCTAssertEqual(pass.comparison.coreMLTopId, "")
        XCTAssertNil(pass.comparison.agreed)
    }

    // MARK: - Selection-bias propensity

    func testPropensityProps_logsRunnerUpEvenWhenAlsoTryHidden() {
        let scores = [
            RecipeScore(recipeId: "panning-sharp-subject", probability: 0.78, topFeatures: []),
            RecipeScore(recipeId: "blur-moving-subjects", probability: 0.12, topFeatures: []),
            RecipeScore(recipeId: "hdr-brights-darks", probability: 0.10, topFeatures: []),
        ]
        let decision = RecipeDecision(
            recipeId: "panning-sharp-subject",
            recipeTitle: "Panning",
            scores: scores,
            probability: 0.78,
            runnerUp: nil,
            showAlsoTry: false,
            reason: "", teachWhy: "", senseSummary: "",
            wasStaged: false)
        let props = AutoOptimizeController.propensityProps(scores: scores, decision: decision)
        XCTAssertEqual(props["also_try_id"], "blur-moving-subjects")
        XCTAssertEqual(props["also_try_p"], "0.12")
        XCTAssertEqual(props["also_try_shown"], "0")
        XCTAssertEqual(props["top_p"], "0.78")
        XCTAssertEqual(props["score_margin"], "0.66")
        XCTAssertEqual(props["top2"], "panning-sharp-subject:0.78,blur-moving-subjects:0.12")
        XCTAssertEqual(props["was_staged"], "0")
    }

    func testPropensityProps_marksAlsoTryShownAndStaged() {
        let scores = [
            RecipeScore(recipeId: "hdr-brights-darks", probability: 0.40, topFeatures: []),
            RecipeScore(recipeId: "portrait-pop", probability: 0.35, topFeatures: []),
        ]
        let decision = RecipeDecision(
            recipeId: "blur-moving-subjects",
            recipeTitle: "Blur",
            scores: scores,
            probability: 1.0,
            runnerUp: nil,
            showAlsoTry: true,
            reason: "", teachWhy: "", senseSummary: "",
            wasStaged: true)
        let props = AutoOptimizeController.propensityProps(scores: scores, decision: decision)
        XCTAssertEqual(props["also_try_id"], "portrait-pop")
        XCTAssertEqual(props["also_try_shown"], "1")
        XCTAssertEqual(props["was_staged"], "1")
        XCTAssertEqual(props["score_margin"], "0.05")
        XCTAssertNil(props["pin_reason"], "propensity props stay compatible; pin reason is additive on success")
    }

    private func restoreDefault(_ previous: Any?, key: String) {
        if let previous {
            UserDefaults.standard.set(previous, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

/// Deterministic scorer for shadow-deployment tests.
private struct StubScorer: RecipeScoring {
    var scores: [RecipeScore]
    var candidateIds: [String] { scores.map(\.recipeId) }
    func score(_ features: SceneFeatures) -> [RecipeScore] { scores }
}
