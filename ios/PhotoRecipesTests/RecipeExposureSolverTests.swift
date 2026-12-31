import XCTest
@testable import PhotoRecipes

/// Shutter floors and ISO caps must not change how bright the photo is.
final class RecipeExposureSolverTests: XCTestCase {

    private let limits = ExposurePlanner.DeviceLimits(
        minShutterSeconds: 1.0 / 20_000, maxShutterSeconds: 1, minISO: 50, maxISO: 6400)

    private func solve(
        _ request: RecipeExposureSolver.Request,
        shutter: Double, iso: Float, offset: Float = 0
    ) -> RecipeExposureSolver.Solution {
        RecipeExposureSolver.solve(
            request, metered: .init(shutterSeconds: shutter, iso: iso, targetOffset: offset), limits: limits)
    }

    private func custom(
        _ s: RecipeExposureSolver.Solution, file: StaticString = #filePath, line: UInt = #line
    ) -> (shutter: Double, iso: Double) {
        guard case .custom(let shutter, let iso) = s.exposure else {
            XCTFail("expected custom exposure, got \(s.exposure)", file: file, line: line)
            return (0, 0)
        }
        return (shutter, Double(iso))
    }

    /// Stops between what was written and what auto metered plus the recipe's EV.
    private func error(_ c: (shutter: Double, iso: Double), metered: Double, ev: Double = 0) -> Double {
        log2(c.shutter * c.iso / (metered * pow(2, ev)))
    }

    // MARK: - Shutter floor

    func testFloor_fasterShutterRaisesISO() {
        // Living room: auto picked 1/60s at ISO 400.
        let s = solve(.init(shutterFloorSeconds: 1.0 / 250), shutter: 1.0 / 60, iso: 400)
        let c = custom(s)
        XCTAssertEqual(c.shutter, 1.0 / 250, accuracy: 1e-6)
        XCTAssertEqual(c.iso, 1667, accuracy: 2)
        XCTAssertNil(s.notice, "the recipe fits this light")
        XCTAssertNotNil(s.note)
    }

    func testFloor_alreadyMet_staysInAuto() {
        let s = solve(.init(ev: -0.3, shutterFloorSeconds: 1.0 / 250), shutter: 1.0 / 2000, iso: 50)
        XCTAssertEqual(s, .init(exposure: .auto(ev: -0.3)), "auto keeps adapting, EV on the bias dial")
    }

    func testFloor_notReachable_exposureWinsAndSaysSo() {
        // 1/30s at ISO 3200: 1/250s would need ISO 26 667.
        let s = solve(.init(shutterFloorSeconds: 1.0 / 250), shutter: 1.0 / 30, iso: 3200)
        let c = custom(s)
        XCTAssertEqual(c.iso, 6400, accuracy: 1)
        XCTAssertEqual(c.shutter, 1.0 / 60, accuracy: 1e-4)
        XCTAssertEqual(error(c, metered: 3200.0 / 30), 0, accuracy: 0.05)
        XCTAssertEqual(s.notice, "Low light: shutter 1/60s instead of 1/250s to keep the photo bright.")
    }

    @MainActor
    func testPetsAndKids_indoorsAndOutdoors() {
        let pets = ScenePresets.preset(recipeId: "everyday-pets-kids")!.exposureRequest!
        // Lamp-lit room, 1/60s at ISO 800: the floor fits, two stops more ISO.
        let room = solve(pets, shutter: 1.0 / 60, iso: 800)
        XCTAssertEqual(custom(room).shutter, 1.0 / 250, accuracy: 1e-6)
        XCTAssertEqual(custom(room).iso, 3333, accuracy: 3)
        XCTAssertNil(room.notice)
        // Daylight: auto is already faster, so it stays on.
        XCTAssertEqual(solve(pets, shutter: 1.0 / 900, iso: 50).exposure, .auto(ev: 0))
    }

    // MARK: - ISO cap

    func testCap_lengthensShutterUpToTheHandheldLimit() {
        // 1/30s at ISO 3000, no floor: ISO 1600 needs 1/16s.
        let s = solve(.init(isoCap: 1600), shutter: 1.0 / 30, iso: 3000)
        let c = custom(s)
        XCTAssertEqual(c.iso, 1600, accuracy: 1)
        XCTAssertEqual(c.shutter, 1.0 / 16, accuracy: 1e-3)
        XCTAssertEqual(error(c, metered: 100), 0, accuracy: 0.05)
        XCTAssertNil(s.notice)
    }

    func testCap_beyondTheHandheldLimit_isoGoesPastTheCap() {
        let s = solve(.init(isoCap: 1600), shutter: 1.0 / 30, iso: 6000)
        let c = custom(s)
        XCTAssertEqual(c.shutter, RecipeExposureSolver.handheldLimitSeconds, accuracy: 1e-6)
        XCTAssertEqual(c.iso, 3000, accuracy: 2)
        XCTAssertEqual(s.notice, "Low light: ISO 3000 instead of 1600 to keep the photo bright.")
    }

    func testFloorAndCap_shutterStopsAtTheFloorBeforeISOPassesTheCap() {
        // Candlelight rules in a room twice too dark for them.
        let s = solve(.init(shutterFloorSeconds: 1.0 / 30, isoCap: 3200), shutter: 1.0 / 60, iso: 6400, offset: -1)
        let c = custom(s)
        XCTAssertEqual(c.shutter, 1.0 / 30, accuracy: 1e-6)
        XCTAssertEqual(c.iso, 6400, accuracy: 1)
        XCTAssertEqual(error(c, metered: 2 * 6400.0 / 60), 0, accuracy: 0.05)
    }

    // MARK: - Creative shutter (Cinematic)

    private let cinematic = RecipeExposureSolver.Request(shutterSeconds: 1.0 / 48)

    func testCinematic_indoors_holds180DegreeShutter() {
        let s = solve(cinematic, shutter: 1.0 / 100, iso: 200)
        let c = custom(s)
        XCTAssertEqual(c.shutter, 1.0 / 48, accuracy: 1e-6)
        XCTAssertEqual(c.iso, 96, accuracy: 1)
        XCTAssertNil(s.notice)
    }

    func testCinematic_inSun_goesFasterInsteadOfOverexposing() {
        let s = solve(cinematic, shutter: 1.0 / 2000, iso: 50)
        let c = custom(s)
        XCTAssertEqual(c.shutter, 1.0 / 2000, accuracy: 1e-6)
        XCTAssertEqual(c.iso, 50, accuracy: 0.1)
        XCTAssertEqual(
            s.notice,
            "Bright light: shutter 1/2000s instead of 1/48s. An ND filter or shade keeps the effect.")
    }

    func testCinematic_dark_neverLongerThanOneFrame() {
        var video = limits
        video.maxShutterSeconds = 1.0 / 24
        let s = RecipeExposureSolver.solve(
            cinematic, metered: .init(shutterSeconds: 1.0 / 24, iso: 6400, targetOffset: -2), limits: video)
        XCTAssertEqual(custom(s).shutter, 1.0 / 24, accuracy: 1e-6)
        XCTAssertEqual(custom(s).iso, 6400, accuracy: 1)
    }

    // MARK: - Tripod long exposures

    @MainActor
    func testTripodRecipes_neverWhiteInDaylight() {
        for id in ["smooth-water-reflections", "motion-blur-water", "capture-lightning", "night-light-trails"] {
            let request = ScenePresets.preset(recipeId: id)!.exposureRequest!
            XCTAssertTrue(request.isTripod, id)
            // Sun: 1/4000s at ISO 50. Shade: 1/200s at ISO 50.
            for shutter in [1.0 / 4000, 1.0 / 200] {
                let s = solve(request, shutter: shutter, iso: 50)
                XCTAssertEqual(error(custom(s), metered: shutter * 50), 0, accuracy: 0.05, id)
                XCTAssertTrue(s.notice?.contains("ND filter") == true, "\(id): \(s.notice ?? "nil")")
            }
        }
        let water = ScenePresets.preset(recipeId: "smooth-water-reflections")!.exposureRequest!
        XCTAssertEqual(
            solve(water, shutter: 1.0 / 200, iso: 50).notice,
            "Too bright for a 1.0s shutter: using 1/200s. Use an ND filter or wait for darker light.")
    }

    @MainActor
    func testTripodRecipes_inDarkUseTheLongestShutterAndKeepISOLow() {
        // Night: auto is at 1/30s, ISO 6000 (one second needs ISO 200).
        let trails = solve(ScenePresets.preset(recipeId: "night-light-trails")!.exposureRequest!, shutter: 1.0 / 30, iso: 6000)
        XCTAssertEqual(custom(trails).shutter, 1, accuracy: 1e-6)
        XCTAssertEqual(custom(trails).iso, 200, accuracy: 1)
        XCTAssertNil(trails.notice)
        let lightning = solve(ScenePresets.preset(recipeId: "capture-lightning")!.exposureRequest!, shutter: 1.0 / 30, iso: 6000)
        XCTAssertEqual(custom(lightning).shutter, 1, accuracy: 1e-6)
        XCTAssertEqual(custom(lightning).iso, 100, accuracy: 1, "ISO never chases the black sky")
        XCTAssertNil(lightning.notice)
        XCTAssertEqual(lightning.note, "Exposure set to 1.0s, ISO 100, -1.0 EV from auto.")
        // The 1/4s water blur lengthens on the tripod before the photo goes dark.
        let blur = solve(ScenePresets.preset(recipeId: "motion-blur-water")!.exposureRequest!, shutter: 1.0 / 30, iso: 3000)
        XCTAssertEqual(custom(blur).shutter, 0.5, accuracy: 1e-3)
        XCTAssertEqual(custom(blur).iso, 200, accuracy: 1)
    }

    func testMapper_autoShutterWithATripodHintStaysAuto() {
        var capabilities = DeviceCapabilities.unknown
        capabilities.supportsCustomExposure = true
        let front = RecipeCameraMapper.map(dials: BundledPresets.sharpFrontToBack.dials, capabilities: capabilities)
        XCTAssertNil(front.shutterSeconds)
        let blur = RecipeCameraMapper.map(dials: BundledPresets.blurMovingSubjects.dials, capabilities: capabilities)
        XCTAssertEqual(blur.shutterSeconds ?? 0, 0.5, accuracy: 1e-9)
    }

    // MARK: - Night recipes

    @MainActor
    func testCandlelight_holds130thUpToISO3200() {
        let candle = ScenePresets.preset(recipeId: "night-candlelight")!.exposureRequest!
        XCTAssertEqual(solve(candle, shutter: 1.0 / 30, iso: 3000).exposure, .auto(ev: 0), "auto already fits")
        // Auto chose 1/60s at ISO 5000: 1/39s at the cap is as bright and cleaner.
        let c = custom(solve(candle, shutter: 1.0 / 60, iso: 5000))
        XCTAssertEqual(c.iso, 3200, accuracy: 1)
        XCTAssertEqual(c.shutter, 1.0 / 38.4, accuracy: 1e-4)
        // Darker than the recipe can do: bright photo first, and it says so.
        let dark = solve(candle, shutter: 1.0 / 30, iso: 5000)
        XCTAssertEqual(custom(dark).shutter, 1.0 / 30, accuracy: 1e-6)
        XCTAssertEqual(custom(dark).iso, 5000, accuracy: 2)
        XCTAssertEqual(dark.notice, "Low light: ISO 5000 instead of 3200 to keep the photo bright.")
    }

    @MainActor
    func testNeonStreet_evIsAppliedOnce() {
        let neon = ScenePresets.preset(recipeId: "night-neon-street")!.exposureRequest!
        // −0.7 EV alone brings ISO 2400 under the cap, so auto stays on.
        XCTAssertEqual(solve(neon, shutter: 1.0 / 30, iso: 2400).exposure, .auto(ev: neon.ev))
        XCTAssertEqual(neon.ev, -0.7, accuracy: 1e-6)
        let c = custom(solve(neon, shutter: 1.0 / 30, iso: 4000))
        XCTAssertEqual(c.iso, 1600, accuracy: 1)
        XCTAssertEqual(error(c, metered: 4000.0 / 30, ev: -0.7), 0, accuracy: 0.02)
        XCTAssertEqual(c.shutter, 1.0 / 19.5, accuracy: 1e-3)
    }

    // MARK: - EV and dark scenes

    func testEV_isPartOfTheSolve() {
        let s = solve(.init(ev: -0.3, shutterFloorSeconds: 1.0 / 250), shutter: 1.0 / 60, iso: 400)
        XCTAssertEqual(error(custom(s), metered: 400.0 / 60, ev: -0.3), 0, accuracy: 0.02)
        XCTAssertEqual(s.note, "Exposure set to 1/250s, ISO 1354, -0.3 EV from auto.")
    }

    func testTooDark_neverSlowerThanHandheldAndSaysHowDark() {
        // Auto is maxed out and still 3 stops under.
        let s = solve(.init(shutterFloorSeconds: 1.0 / 250), shutter: 1.0 / 30, iso: 6400, offset: -3)
        let c = custom(s)
        XCTAssertEqual(c.shutter, RecipeExposureSolver.handheldLimitSeconds, accuracy: 1e-6)
        XCTAssertEqual(c.iso, 6400, accuracy: 1)
        XCTAssertTrue(s.notice?.hasPrefix("Too dark for this camera") == true, s.notice ?? "nil")
    }

    func testUnusableMeter_staysInAuto() {
        XCTAssertEqual(solve(.init(shutterFloorSeconds: 0.004), shutter: .nan, iso: 100).exposure, .auto(ev: 0))
        XCTAssertEqual(solve(.init(isoCap: 100), shutter: 0, iso: 100).exposure, .auto(ev: 0))
    }

    /// The rule itself, for every pack recipe with a floor or cap, from noon sun to a dim room.
    @MainActor
    func testPackRecipes_brightnessIsUnchangedAcrossLight() {
        let scenes: [(Double, Float)] = [
            (1.0 / 8000, 50), (1.0 / 1000, 50), (1.0 / 250, 50), (1.0 / 120, 100),
            (1.0 / 60, 400), (1.0 / 60, 1600), (1.0 / 30, 2500), (1.0 / 30, 6000),
        ]
        let presets = ScenePresets.all.filter { $0.exposureRequest?.isTripod == false }
        XCTAssertEqual(presets.map(\.recipeId), [
            "everyday-pets-kids", "everyday-macro-detail", "night-neon-street", "night-candlelight", "look-street-bw",
            "video-cinematic",
        ])
        for preset in presets {
            for (shutter, iso) in scenes {
                let request = preset.exposureRequest!
                let s = solve(request, shutter: shutter, iso: iso)
                guard case .custom = s.exposure else { continue }
                let off = error(custom(s), metered: shutter * Double(iso), ev: request.ev)
                XCTAssertEqual(off, 0, accuracy: 0.3, "\(preset.recipeId) at \(shutter)s ISO \(iso)")
            }
        }
    }
}
