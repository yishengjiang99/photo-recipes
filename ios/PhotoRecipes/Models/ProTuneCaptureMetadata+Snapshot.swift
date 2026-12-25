import Foundation

extension ProTuneCaptureMetadata {
    /// Camera-only payload used when Auto Optimize state is not available
    /// (bracket bursts, tests, or a capture that skipped the finder).
    @MainActor
    static func cameraOnly(session: CameraSession, capturedAt: Date = Date()) -> ProTuneCaptureMetadata {
        make(
            camera: session.captureMetadataCamera(),
            optimizations: Optimizations(
                autoOptimizeRan: false,
                recipeId: session.appliedRecipeId,
                recipeName: session.appliedRecipeTitle,
                scorer: nil,
                scorerConfidence: nil,
                topFeatures: [],
                top2Margin: nil,
                creativeLookId: session.activeCreativeLook?.id,
                creativeLookIntensity: session.activeCreativeLook?.resolvedIntensity,
                hsl: HSL(session.colorGrade),
                exposureVerify: nil,
                scenePrompt: nil
            ),
            capturedAt: capturedAt
        )
    }

    /// Full shutter snapshot: live camera dials plus the last Auto Optimize run.
    @MainActor
    static func snapshot(
        session: CameraSession,
        optimizer: AutoOptimizeController,
        scenePrompt: String?,
        capturedAt: Date = Date()
    ) -> ProTuneCaptureMetadata {
        let typed = scenePrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let stored = optimizer.lastSceneNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = typed.isEmpty ? stored : typed
        let autoOptimizeRan: Bool = {
            if case .ready = optimizer.phase { return true }
            return false
        }()
        return make(
            camera: session.captureMetadataCamera(),
            optimizations: Optimizations(
                autoOptimizeRan: autoOptimizeRan,
                recipeId: optimizer.chosenRecipeId ?? session.appliedRecipeId,
                recipeName: optimizer.chosenRecipeTitle ?? session.appliedRecipeTitle,
                scorer: autoOptimizeRan ? optimizer.lastServedScorer : nil,
                scorerConfidence: autoOptimizeRan ? optimizer.lastScorerConfidence : nil,
                topFeatures: autoOptimizeRan ? optimizer.lastTopFeatures : [],
                top2Margin: autoOptimizeRan ? optimizer.lastTop2Margin : nil,
                creativeLookId: session.activeCreativeLook?.id,
                creativeLookIntensity: session.activeCreativeLook?.resolvedIntensity,
                hsl: HSL(session.colorGrade),
                exposureVerify: autoOptimizeRan ? optimizer.lastVerifySnapshot : nil,
                scenePrompt: prompt.isEmpty ? nil : prompt
            ),
            capturedAt: capturedAt
        )
    }
}
