import CoreGraphics
import XCTest
@testable import PhotoRecipes

/// Every recipe starts from the same camera state: nothing an earlier recipe,
/// Auto Optimize run or dial left behind shows up in the next recipe.
@MainActor
final class RecipeBaselineTests: XCTestCase {

    private func recipe(_ id: String) -> Recipe { BundledPresets.recipe(id: id)! }

    private func dirtyState(owner: LookOwner = .recipe) -> CameraResetState {
        CameraResetState(
            exposureLocked: true, focusLocked: true, whiteBalanceLocked: true, customExposure: true,
            exposureBias: -1, captureMode: .shutter, focusPoint: CGPoint(x: 0.2, y: 0.8),
            lens: .ultraWide, zoomFactor: 2, lensPosition: 0.1, flash: .on, torchOn: true,
            lowLightBoostOn: true, videoHDROn: true, preferredFrameRate: 24, subjectAreaMonitoring: true,
            activeLookId: "monoInk", activeLookOwner: owner, lookIntensity: 0.8,
            colorGrade: ColorGrade(hueDegrees: -8, saturation: 1.18, luminosity: -0.02),
            previewLUTId: "teal", hasPendingBracket: true,
            appliedRecipeId: "next", appliedRecipeTitle: "Next",
            clampMessages: ["old"], applyNotes: ["old"], optimizeReason: "old",
            apertureGuidance: "f/8", simulatedApertureCoach: "old",
            isFront: true, showGrid: false, mirrorFrontPhotos: false)
    }

    // MARK: - The baseline (pure)

    func testBaseline_returnsEveryRecipeLeverToAuto() {
        let r = CameraResetPlan.recipeBaseline(dirtyState(), keepsLook: false)
        XCTAssertFalse(r.exposureLocked || r.focusLocked || r.whiteBalanceLocked || r.customExposure)
        XCTAssertEqual(r.exposureBias, 0)
        XCTAssertEqual(r.captureMode, .auto)
        XCTAssertNil(r.focusPoint)
        XCTAssertEqual(r.lens, .wide)
        XCTAssertEqual(r.zoomFactor, 1)
        XCTAssertFalse(r.torchOn || r.lowLightBoostOn || r.videoHDROn)
        XCTAssertNil(r.preferredFrameRate)
        XCTAssertNil(r.activeLookId)
        XCTAssertNil(r.activeLookOwner)
        XCTAssertEqual(r.colorGrade, .identity)
        XCTAssertNil(r.previewLUTId)
        XCTAssertFalse(r.hasPendingBracket)
        XCTAssertTrue(r.applyNotes.isEmpty && r.clampMessages.isEmpty)
        XCTAssertNil(r.apertureGuidance)
    }

    func testBaseline_keepsRecipeNameFlashGridAndCamera() {
        let r = CameraResetPlan.recipeBaseline(dirtyState(), keepsLook: false)
        XCTAssertEqual(r.appliedRecipeId, "next")
        XCTAssertEqual(r.appliedRecipeTitle, "Next")
        XCTAssertEqual(r.flash, .on, "the user's flash choice")
        XCTAssertFalse(r.showGrid, "the user's grid choice")
        XCTAssertTrue(r.isFront)
    }

    func testBaseline_undoesFlashAndGridAnEarlierRecipeWrote() {
        var s = dirtyState()
        s.flash = .auto
        s.showGrid = true
        let r = CameraResetPlan.recipeBaseline(
            s, keepsLook: false,
            flash: RecipeOverride(user: .off, recipe: .auto),
            grid: RecipeOverride(user: false, recipe: true))
        XCTAssertEqual(r.flash, .off)
        XCTAssertFalse(r.showGrid)
        // Changed by hand after the recipe: that choice wins.
        s.flash = .on
        XCTAssertEqual(CameraResetPlan.recipeBaseline(
            s, keepsLook: false, flash: RecipeOverride(user: .off, recipe: .auto)).flash, .on)
    }

    func testKeepsLook_rules() {
        func keeps(_ active: String?, _ owner: LookOwner?, _ look: String?, intensity: Double = 0.55,
                   scene: Bool = true, same: Bool = false) -> Bool {
            CameraResetPlan.recipeKeepsLook(
                activeLookId: active, owner: owner, recipeLookId: look,
                recipeLookIntensity: intensity, isScenePack: scene, isSameRecipe: same)
        }
        XCTAssertFalse(keeps(nil, nil, "warmGlow"))
        XCTAssertFalse(keeps("monoInk", .user, "warmGlow"), "another look")
        // Same look: the user's intensity stays, another recipe's does not.
        XCTAssertTrue(keeps("warmGlow", .recipe, "warmGlow", same: true))
        XCTAssertTrue(keeps("warmGlow", .user, "warmGlow"))
        XCTAssertFalse(keeps("warmGlow", .recipe, "warmGlow"))
        XCTAssertFalse(keeps("monoInk", .user, "monoInk", intensity: 1), "the recipe needs the full look")
        XCTAssertTrue(keeps("monoInk", .recipe, "monoInk", intensity: 1, same: true))
        // Scene pack without a look: no look, whoever set it.
        for owner: LookOwner in [.auto, .user, .recipe, .forced] {
            XCTAssertFalse(keeps("monoInk", owner, nil), "\(owner)")
        }
        // Core recipe: only a hand-picked look stays.
        XCTAssertTrue(keeps("monoInk", .user, nil, scene: false))
        XCTAssertTrue(keeps("monoInk", .forced, nil, scene: false))
        XCTAssertFalse(keeps("monoInk", .recipe, nil, scene: false))
        XCTAssertFalse(keeps("monoInk", .auto, nil, scene: false))
    }

    // MARK: - Sequences (no capture device on CI: published state)

    /// Each recipe must look the same after any other recipe as on a fresh camera.
    func testSequence_everyRecipeIsIndependentOfThePreviousOne() async {
        // Front-camera recipes wait for a camera flip that CI has no device for.
        let recipes = BundledPresets.all.filter { SelfiePresets.preset(recipeId: $0.id) == nil }
        for next in recipes {
            let fresh = CameraSession()
            _ = await fresh.apply(recipe: next)
            for previous in ["look-street-bw", "video-cinematic", "night-neon-street", "everyday-architecture"]
            where previous != next.id {
                let session = CameraSession()
                _ = await session.apply(recipe: recipe(previous))
                // Dials a device would have been left with.
                session.evBias = -0.7
                session.exposureLocked = true
                session.whiteBalanceLocked = true
                session.lowLightBoostOn = true
                session.zoomFactor = 2
                session.selectedLens = .ultraWide
                session.preferredFrameRate = 24
                let ok = await session.apply(recipe: next)
                XCTAssertTrue(ok)
                XCTAssertEqual(session.resetState, fresh.resetState, "\(previous) → \(next.id)")
                XCTAssertEqual(session.mediaMode, fresh.mediaMode, "\(previous) → \(next.id)")
                XCTAssertEqual(session.colorGradeOwner, fresh.colorGradeOwner)
            }
        }
    }

    func testSequence_streetThenMacroHasNoLook() async {
        let session = CameraSession()
        _ = await session.apply(recipe: recipe("look-street-bw"))
        XCTAssertEqual(session.activeCreativeLook?.id, "monoInk")
        XCTAssertEqual(session.activeLookOwner, .recipe)
        _ = await session.apply(recipe: recipe("everyday-macro-detail"))
        XCTAssertNil(session.activeCreativeLook)
        XCTAssertEqual(session.colorGrade, .identity)
    }

    func testSequence_coreRecipeClearsRecipeLookButKeepsHandPickedLook() async {
        let session = CameraSession()
        _ = await session.apply(recipe: recipe("look-street-bw"))
        // Tuning the recipe's look does not make it hand-picked.
        session.setActiveLook(CreativeLook(id: "monoInk", intensity: 0.3), owner: .user)
        XCTAssertEqual(session.activeLookOwner, .recipe)
        _ = await session.apply(recipe: recipe("portrait-pop"))
        XCTAssertNil(session.activeCreativeLook)

        session.setActiveLook(CreativeLook(id: "softDream", intensity: 0.4), owner: .user)
        _ = await session.apply(recipe: recipe("leading-lines"))
        XCTAssertEqual(session.activeCreativeLook?.id, "softDream")
        XCTAssertEqual(session.activeCreativeLook?.intensity, 0.4)
        XCTAssertEqual(session.activeLookOwner, .user)
    }

    /// The finder message is about the recipe that is applied, so it goes when that recipe does.
    func testRecipeNotice_endsWithTheRecipe() async {
        let session = CameraSession()
        session.recipeNotice = "Too bright for a 1.0s shutter"
        _ = await session.apply(recipe: recipe("look-moody-overcast"))
        XCTAssertNil(session.recipeNotice, "another recipe")
        session.recipeNotice = "Too bright for a 1.0s shutter"
        session.resetToDefaults()
        XCTAssertNil(session.recipeNotice, "Reset camera")
        session.recipeNotice = "Too bright for a 1.0s shutter"
        session.clearRecipe()
        XCTAssertNil(session.recipeNotice, "Undo")
        session.recipeNotice = "Too bright for a 1.0s shutter"
        await session.setShutter(1.0 / 60)
        XCTAssertNil(session.recipeNotice, "shutter set by hand")
    }

    func testReapply_keepsTheIntensityTheUserChose() async {
        let session = CameraSession()
        _ = await session.apply(recipe: recipe("everyday-food-cafe"))
        session.setActiveLook(CreativeLook(id: "warmGlow", intensity: 0.2), owner: .user)
        _ = await session.apply(recipe: recipe("everyday-food-cafe"))
        XCTAssertEqual(session.activeCreativeLook?.intensity, 0.2)
        _ = await session.apply(recipe: recipe("night-candlelight"))
        XCTAssertEqual(session.activeCreativeLook?.intensity, CreativeLookCatalog.defaultIntensity,
                       "same look, another recipe: its own intensity")
    }

    func testSequence_architectureGridGoesBackToTheUsersSetting() async {
        let session = CameraSession()
        session.showGrid = false
        _ = await session.apply(recipe: recipe("everyday-architecture"))
        XCTAssertTrue(session.showGrid)
        _ = await session.apply(recipe: recipe("everyday-macro-detail"))
        XCTAssertFalse(session.showGrid)
    }

    func testSequence_videoRecipeThenCoreRecipeReturnsToPhoto() async {
        let session = CameraSession()
        _ = await session.apply(recipe: recipe("video-cinematic"))
        XCTAssertEqual(session.mediaMode, .video)
        _ = await session.apply(recipe: recipe("portrait-pop"))
        XCTAssertEqual(session.mediaMode, .photo)
    }

    func testApply_newerRecipeWinsOverOneStillRunning() async {
        let session = CameraSession()
        session.isFront = true // the first apply waits for a flip that never lands here
        let first = Task { await session.apply(recipe: self.recipe("look-street-bw")) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        session.isFront = false
        let second = await session.apply(recipe: recipe("everyday-macro-detail"))
        let firstLanded = await first.value
        XCTAssertTrue(second)
        XCTAssertFalse(firstLanded, "callers must not write the older recipe's extra targets")
        XCTAssertEqual(session.appliedRecipeId, "everyday-macro-detail")
        XCTAssertNil(session.activeCreativeLook)
    }

    // MARK: - Callers that write more after the apply

    func testResetToAgent_afterRecipeApply_restoresAutoOptimizeLookAndGrade() async {
        let session = CameraSession()
        let optimizer = AutoOptimizeController()
        let agent = ColorGrade(hueDegrees: 3, saturation: 1.08, luminosity: 0.03)
        optimizer.agentColorGrade = agent
        optimizer.chosenRecipeId = "portrait-pop"
        optimizer.agentBaseline = AutoOptimizeController.SettingsSnapshot(
            mode: "Auto", aperture: nil, shutter: "1/60", iso: "100", ev: "+0.0", wb: "Auto", focus: "Cont.")
        session.setActiveLook(CreativeLook(id: "warmGlow", intensity: 0.4), owner: .auto)
        session.setColorGrade(ColorGrade(hueDegrees: -6, saturation: 0.9, luminosity: -0.04), owner: .user)

        optimizer.resetToAgent(session: session)
        for _ in 0..<40 where session.appliedRecipeId == nil || session.colorGrade != agent
            || session.activeCreativeLook == nil {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(session.appliedRecipeId, "portrait-pop")
        XCTAssertEqual(session.colorGrade, agent)
        XCTAssertEqual(session.colorGradeOwner, .auto)
        XCTAssertEqual(session.activeCreativeLook?.id, "warmGlow")
        XCTAssertEqual(session.activeCreativeLook?.intensity, 0.4)
        XCTAssertEqual(session.activeLookOwner, .auto)
    }

    func testRecommend_phoneTargetsLandOnTopOfTheRecipe() async {
        let session = CameraSession()
        _ = await session.apply(recipe: recipe("look-street-bw"))
        // Same order as CameraView.applyRecommendToCamera / applyStagingIfNeeded.
        if await session.apply(recipe: recipe("portrait-pop")) {
            _ = await session.applyPhoneTargets(
                PhoneTargets(creativeLook: CreativeLook(id: "warmGlow", intensity: 0.5)), autoApplyLook: true)
        }
        XCTAssertEqual(session.appliedRecipeId, "portrait-pop")
        XCTAssertEqual(session.activeCreativeLook?.id, "warmGlow")
        XCTAssertEqual(session.activeLookOwner, .auto)
    }
}
