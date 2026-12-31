import UIKit
import XCTest
@testable import PhotoRecipes

/// iOS-only everyday / night / color-look / video packs: catalog integrity,
/// core parity unchanged, PhoneTargets mapping, and Library apply published state.
@MainActor
final class ScenePresetsTests: XCTestCase {

    private let coreIds = [
        "leading-lines",
        "minimalist-photos",
        "exposure-triangle-cheatsheet",
        "sharp-and-in-focus",
        "portrait-pop",
        "sharp-front-to-back",
        "blur-moving-subjects",
        "panning-sharp-subject",
        "get-down-low",
        "hdr-brights-darks",
    ]

    private var packRecipes: [Recipe] {
        BundledPresets.everyday + BundledPresets.night + BundledPresets.colorLooks + BundledPresets.video
    }

    // MARK: - Catalog

    func testCatalog_uniqueIdsAndAllInclusion() {
        let ids = BundledPresets.all.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate recipe ids")
        XCTAssertEqual(BundledPresets.everyday.count, 5)
        XCTAssertEqual(BundledPresets.night.count, 3)
        XCTAssertEqual(BundledPresets.colorLooks.count, 3)
        XCTAssertEqual(BundledPresets.video.count, 3)
        XCTAssertEqual(ScenePresets.all.count, 19)
        XCTAssertEqual(
            Set(ScenePresets.all.map(\.recipeId)),
            Set((BundledPresets.book + packRecipes).map(\.id))
        )
        for recipe in packRecipes {
            XCTAssertTrue(BundledPresets.all.contains { $0.id == recipe.id }, recipe.id)
            XCTAssertEqual(recipe.page, 0, recipe.id)
            XCTAssertNotNil(ScenePresets.preset(recipeId: recipe.id), recipe.id)
            XCTAssertTrue(BundledPresets.isIOSOnlyLibraryRecipe(recipe.id), recipe.id)
        }
        XCTAssertEqual(BundledPresets.librarySections.map(\.id),
                       ["core", "book", "selfie", "everyday", "night", "colorLooks", "video"])
        XCTAssertEqual(BundledPresets.librarySections.flatMap(\.recipes).map(\.id), ids)
    }

    func testCatalog_coreCountAndIdsUnchanged() {
        XCTAssertEqual(BundledPresets.core.count, 10)
        XCTAssertEqual(BundledPresets.core.map(\.id), coreIds)
        XCTAssertEqual(SceneFeatures.recipeOrder, [
            "sharp-front-to-back",
            "blur-moving-subjects",
            "panning-sharp-subject",
            "get-down-low",
            "hdr-brights-darks",
            "portrait-pop",
            "sharp-and-in-focus",
            "leading-lines",
            "minimalist-photos",
            "exposure-triangle-cheatsheet",
        ])
        for id in coreIds {
            XCTAssertFalse(BundledPresets.isIOSOnlyLibraryRecipe(id), id)
            XCTAssertNil(ScenePresets.preset(recipeId: id), id)
        }
        for recipe in packRecipes {
            XCTAssertFalse(SceneFeatures.recipeOrder.contains(recipe.id), recipe.id)
            XCTAssertFalse(SceneFeatures.autoSelectCandidates.contains(recipe.id), recipe.id)
        }
    }

    func testCatalog_recipeLookupById() {
        for recipe in packRecipes {
            XCTAssertEqual(BundledPresets.recipe(id: recipe.id)?.title, recipe.title)
            XCTAssertEqual(BundledPresets.recipe(id: recipe.id)?.page, 0)
        }
        XCTAssertEqual(BundledPresets.recipe(id: "everyday-golden-hour")?.title, "Golden Hour & Sunset")
        XCTAssertEqual(BundledPresets.recipe(id: "night-light-trails")?.title, "Night Light Trails")
        XCTAssertEqual(BundledPresets.recipe(id: "look-street-bw")?.title, "High-Contrast Street B&W")
        XCTAssertEqual(BundledPresets.recipe(id: "video-cinematic")?.title, "Cinematic Video")
        XCTAssertNil(BundledPresets.recipe(id: "not-a-recipe"))
        XCTAssertEqual(BundledPresets.recipe(id: "leading-lines")?.page, 12)
    }

    func testCatalog_scenePresetsNeverPinAutoOptimize() {
        for preset in ScenePresets.all {
            XCTAssertNil(
                AutoOptimizeController.pinnedRecipeId(staged: preset.recipeId, applied: nil, aoChosen: nil),
                preset.recipeId)
            XCTAssertNil(
                AutoOptimizeController.recipePin(
                    alsoTry: preset.recipeId, staged: nil, applied: preset.recipeId, aoChosen: nil),
                preset.recipeId)
            XCTAssertTrue(AutoOptimizeController.isIOSOnlyLibraryRecipe(preset.recipeId))
        }
        XCTAssertEqual(
            AutoOptimizeController.pinnedRecipeId(staged: "portrait-pop", applied: nil, aoChosen: nil),
            "portrait-pop")
    }

    // MARK: - Mapping per pack

    func testEverydayPack_mapsCameraTargets() {
        let golden = ScenePresets.preset(recipeId: "everyday-golden-hour")!
        XCTAssertEqual(golden.pack, .everyday)
        XCTAssertEqual(golden.targets.ev, "-1.0")
        XCTAssertEqual(kelvin(golden.targets.whiteBalance), 6000)
        XCTAssertEqual(golden.lookId, "goldenHour")
        XCTAssertGreaterThan(golden.colorGrade.saturation, 1)
        XCTAssertEqual(golden.mediaMode, .photo)
        XCTAssertTrue(golden.switchToRear)

        let food = ScenePresets.preset(recipeId: "everyday-food-cafe")!
        XCTAssertEqual(food.targets.ev, "+0.3")
        assertWhiteBalanceFollowsTheRoom(food)
        XCTAssertEqual(food.lookId, "warmGlow")
        XCTAssertGreaterThan(food.colorGrade.saturation, 1)
        XCTAssertGreaterThan(food.colorGrade.luminosity, 0)

        let pets = ScenePresets.preset(recipeId: "everyday-pets-kids")!
        XCTAssertNil(pets.targets.shutter, "floor, not a locked shutter")
        XCTAssertEqual(pets.shutterFloorSeconds ?? 0, 1.0 / 250.0, accuracy: 1e-9)
        XCTAssertEqual(BundledPresets.recipe(id: pets.recipeId)?.keySetting, "1/250s+")
        XCTAssertEqual(pets.targets.focusMode, "continuous")

        let macro = ScenePresets.preset(recipeId: "everyday-macro-detail")!
        XCTAssertEqual(macro.shutterFloorSeconds ?? 0, 1.0 / 125.0, accuracy: 1e-9)
        XCTAssertNil(macro.targets.lensPosition, "locking lensPosition skips continuous AF")
        XCTAssertEqual(macro.targets.focusMode, "continuous")
        XCTAssertTrue(macro.closeFocus)

        let arch = ScenePresets.preset(recipeId: "everyday-architecture")!
        XCTAssertEqual(arch.targets.ev, "-0.3")
        assertWhiteBalanceFollowsTheRoom(arch)
        XCTAssertEqual(arch.targets.cameraDevice, "wide")
        XCTAssertTrue(arch.showGrid)
        XCTAssertEqual(arch.lookId, "crispCool")
    }

    func testNightPack_mapsCameraTargets() {
        let neon = ScenePresets.preset(recipeId: "night-neon-street")!
        XCTAssertEqual(neon.pack, .night)
        XCTAssertEqual(neon.targets.ev, "-0.7")
        XCTAssertEqual(neon.targets.lowLightBoost, true)
        XCTAssertEqual(neon.isoCap, 1600)
        XCTAssertEqual(neon.lookId, "loFiPunch")
        XCTAssertLessThan(neon.colorGrade.hueDegrees, 0)
        XCTAssertGreaterThan(neon.colorGrade.saturation, 1)

        let candle = ScenePresets.preset(recipeId: "night-candlelight")!
        XCTAssertEqual(kelvin(candle.targets.whiteBalance), 3200)
        XCTAssertEqual(candle.shutterFloorSeconds ?? 0, 1.0 / 30.0, accuracy: 1e-9)
        XCTAssertEqual(candle.isoCap, 3200)
        XCTAssertEqual(candle.lookId, "warmGlow")
        XCTAssertNil(candle.targets.shutter, "floor, not a locked shutter")

        let trails = ScenePresets.preset(recipeId: "night-light-trails")!
        XCTAssertEqual(trails.targets.shutter, "2")
        XCTAssertEqual(trails.targets.iso, "100")
        XCTAssertEqual(trails.isoCap, 200)
        XCTAssertEqual(RecipeCameraMapper.parseShutter("2") ?? 0, 2, accuracy: 1e-9)
        XCTAssertNotEqual(trails.recipeId, "blur-moving-subjects")
        XCTAssertTrue(BundledPresets.recipe(id: trails.recipeId)!.gear.contains(.tripod))
    }

    func testColorLooksPack_mapsLookAndHSL() {
        let bw = ScenePresets.preset(recipeId: "look-street-bw")!
        XCTAssertEqual(bw.pack, .colorLooks)
        XCTAssertEqual(bw.lookId, "monoInk")
        XCTAssertNil(bw.targets.shutter, "locked shutter would skip EV via ExposureApplyPolicy")
        XCTAssertEqual(bw.shutterFloorSeconds ?? 0, 1.0 / 250.0, accuracy: 1e-9)
        XCTAssertEqual(bw.targets.ev, "-0.3")
        XCTAssertEqual(bw.colorGrade.saturation, 0, "the grade removes the color, at any look intensity")

        let moody = ScenePresets.preset(recipeId: "look-moody-overcast")!
        XCTAssertEqual(moody.targets.ev, "-0.5")
        XCTAssertEqual(kelvin(moody.targets.whiteBalance), 5000)
        XCTAssertEqual(moody.lookId, "moodyFilm")
        XCTAssertLessThan(moody.colorGrade.saturation, 1)
        XCTAssertLessThan(moody.colorGrade.hueDegrees, 0)

        let film = ScenePresets.preset(recipeId: "look-warm-film")!
        XCTAssertEqual(kelvin(film.targets.whiteBalance), 6000)
        XCTAssertEqual(film.lookId, "filmGrain")
        XCTAssertGreaterThan(film.colorGrade.hueDegrees, 0)
        XCTAssertGreaterThan(film.colorGrade.saturation, 1)

        for preset in ScenePresets.colorLooks {
            XCTAssertTrue(CreativeLookCatalog.isKnown(preset.lookId ?? ""), preset.recipeId)
            XCTAssertFalse(preset.colorGrade.isIdentity, preset.recipeId)
            XCTAssertEqual(preset.colorGrade, preset.colorGrade.clamped(), preset.recipeId)
        }
    }

    func testCloseFocus_usesUltrawideOnlyWhenItFocusesCloser() {
        let wide = CloseFocusPolicy.Lens(autofocus: true, minimumFocusMM: 200)
        // Macro-capable ultrawide.
        let macro = CloseFocusPolicy.choose(ultraWide: .init(autofocus: true, minimumFocusMM: 20), wide: wide)
        XCTAssertEqual(macro.lens, .ultraWide)
        XCTAssertEqual(macro.zoom, 2)
        XCTAssertNil(macro.notice)
        // Fixed-focus ultrawide, or none: the 1× lens from further back.
        for ultraWide in [CloseFocusPolicy.Lens(autofocus: false, minimumFocusMM: nil), nil] {
            let choice = CloseFocusPolicy.choose(ultraWide: ultraWide, wide: wide)
            XCTAssertEqual(choice.lens, .wide)
            XCTAssertEqual(choice.zoom, 2)
            XCTAssertEqual(choice.notice, "Stay at least 20 cm away. 2× zoom fills the frame from there.")
        }
        // An ultrawide that focuses no closer gives nothing up close.
        XCTAssertEqual(
            CloseFocusPolicy.choose(ultraWide: .init(autofocus: true, minimumFocusMM: 250), wide: wide).lens, .wide)
        // Distance unknown: still tells the user to stay back.
        XCTAssertNotNil(CloseFocusPolicy.choose(ultraWide: nil, wide: .init(autofocus: true, minimumFocusMM: nil)).notice)
    }

    /// A lower Kelvin lock renders the same light cooler, so a "cool" recipe has to
    /// lock below overcast daylight (~6500K) by more than Moody Film warms it back.
    func testMoodyOvercast_isCoolAfterItsLook() {
        let moody = ScenePresets.preset(recipeId: "look-moody-overcast")!
        func mired(_ kelvin: Double) -> Double { 1_000_000 / kelvin }
        let whiteBalance = mired(kelvin(moody.targets.whiteBalance)!) - mired(6500)
        let look = (mired(5600) - mired(6500)) * moody.lookIntensity // Moody Film's own filter
        XCTAssertGreaterThan(whiteBalance - look, 25, "clearly cool, not neutral")

        let recipe = BundledPresets.recipe(id: moody.recipeId)!
        let copy = ([recipe.blurb, recipe.phoneTip ?? "", recipe.dials.notes ?? "", moody.applyNote ?? ""]
            + recipe.steps + recipe.tips).joined(separator: " ")
        XCTAssertFalse(copy.contains("7000K"))
        XCTAssertTrue(copy.contains("5000K"))
    }

    func testStreetBW_leavesNoColor() async throws {
        let colors: [UIColor] = [.red, .green, .blue, .yellow, .orange, UIColor(red: 0.9, green: 0.2, blue: 0.1, alpha: 1)]
        for px in try await streetBW(colors) {
            XCTAssertLessThanOrEqual(px.max()! - px.min()!, 4, "\(px)")
        }
    }

    /// Deep blacks and more contrast than plain gray, but not a frame of solid black.
    func testStreetBW_keepsDetailInShadowsAndMidtones() async throws {
        // −0.3 EV happens in the camera, before the look.
        let ramp = (0..<256).map { value -> UIColor in
            let s = Double(value) / 255
            let linear = (s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)) * pow(2, -0.3)
            return UIColor(white: linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055, alpha: 1)
        }
        let out = try await streetBW(ramp).map { $0[1] }
        let midtones = out[64...192]
        XCTAssertLessThan(midtones.filter { $0 <= 8 }.count, midtones.count / 10, "midtones turned black")
        XCTAssertLessThanOrEqual(out[40], 8, "deep blacks stay")
        XCTAssertGreaterThan(out[192] - out[90], 192 - 90, "more contrast than the scene")
        XCTAssertGreaterThan(out[224], 190, "highlights stay bright")
    }

    /// RGB of each color after the recipe's look and grade, through the still photo path.
    private func streetBW(_ colors: [UIColor]) async throws -> [[Int]] {
        let bw = ScenePresets.preset(recipeId: "look-street-bw")!
        let size = 8 // one JPEG block per color
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let bounds = CGSize(width: colors.count * size, height: size)
        let image = UIGraphicsImageRenderer(size: bounds, format: format).image { ctx in
            for (i, color) in colors.enumerated() {
                color.setFill()
                ctx.fill(CGRect(x: i * size, y: 0, width: size, height: size))
            }
        }
        let baked = await CameraSession.bakeOffMain(
            image.jpegData(compressionQuality: 1)!,
            look: CreativeLook(id: bw.lookId!, intensity: bw.lookIntensity),
            grade: bw.colorGrade)
        let cg = try XCTUnwrap(UIImage(data: baked)?.cgImage)
        var px = [UInt8](repeating: 0, count: colors.count * 4)
        let ctx = try XCTUnwrap(CGContext(
            data: &px, width: colors.count, height: 1, bitsPerComponent: 8, bytesPerRow: colors.count * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: colors.count, height: 1))
        return (0..<colors.count).map { i in (0..<3).map { Int(px[i * 4 + $0]) } }
    }

    func testVideoPack_mapsModeShutterAndWB() {
        let cine = ScenePresets.preset(recipeId: "video-cinematic")!
        XCTAssertEqual(cine.pack, .video)
        XCTAssertEqual(cine.mediaMode, .video)
        XCTAssertEqual(cine.targets.frameRate, 24)
        XCTAssertEqual(cine.targets.shutter, "1/48")
        XCTAssertEqual(
            RecipeCameraMapper.parseShutter("1/48") ?? 0,
            ScenePresetExposurePolicy.cinematicShutterSeconds(fps: 24),
            accuracy: 1e-9)
        XCTAssertTrue(cine.lockWhiteBalanceAfterAE)
        XCTAssertEqual(cine.lookId, "blockbuster")

        let concert = ScenePresets.preset(recipeId: "video-concert-stage")!
        XCTAssertEqual(concert.mediaMode, .video)
        XCTAssertEqual(concert.targets.ev, "-1.0")
        XCTAssertTrue(concert.lockWhiteBalanceAfterAE)
        XCTAssertEqual(concert.targets.frameRate, 30)

        let talk = ScenePresets.preset(recipeId: "video-talking-head")!
        XCTAssertEqual(talk.mediaMode, .video)
        XCTAssertTrue(talk.meterOnFace)
        XCTAssertTrue(talk.lockWhiteBalanceAfterAE)
        XCTAssertFalse(talk.switchToRear, "vlog stays on the current camera")
        XCTAssertEqual(talk.lookId, "warmGlow")

        for preset in ScenePresets.video {
            XCTAssertEqual(preset.mediaMode, .video, preset.recipeId)
            if case .mode(let mode) = preset.targets.whiteBalance {
                XCTAssertEqual(mode, "auto", "\(preset.recipeId) must restore AWB before lockWhiteBalanceAfterAE")
            } else {
                XCTFail("video presets restore auto WB, then hold after AE: \(preset.recipeId)")
            }
            XCTAssertTrue(preset.lockWhiteBalanceAfterAE, preset.recipeId)
        }
    }

    func testExposurePolicy_cinematicShutter() {
        XCTAssertEqual(ScenePresetExposurePolicy.cinematicShutterSeconds(fps: 24), 1.0 / 48.0, accuracy: 1e-12)
        XCTAssertEqual(ScenePresetExposurePolicy.cinematicShutterSeconds(fps: 30), 1.0 / 60.0, accuracy: 1e-12)
    }

    // MARK: - Apply published state (no capture device on CI)

    func testApply_everydayGoldenHour_writesLookHSLAndRecipe() async {
        let session = CameraSession()
        let recipe = BundledPresets.recipe(id: "everyday-golden-hour")!
        let ok = await session.apply(recipe: recipe)
        XCTAssertTrue(ok)
        XCTAssertEqual(session.appliedRecipeId, recipe.id)
        XCTAssertEqual(session.activeCreativeLook?.id, "goldenHour")
        XCTAssertEqual(session.colorGrade, ScenePresets.preset(recipeId: recipe.id)!.colorGrade)
        XCTAssertEqual(session.mediaMode, .photo)
        XCTAssertFalse(session.applyNotes.isEmpty)
    }

    func testApply_nightAndLooks_writePackState() async {
        let session = CameraSession()
        _ = await session.apply(recipe: BundledPresets.recipe(id: "night-neon-street")!)
        XCTAssertEqual(session.appliedRecipeId, "night-neon-street")
        XCTAssertEqual(session.activeCreativeLook?.id, "loFiPunch")
        XCTAssertEqual(session.colorGrade.hueDegrees, -8, accuracy: 0.01)

        _ = await session.apply(recipe: BundledPresets.recipe(id: "look-street-bw")!)
        XCTAssertEqual(session.activeCreativeLook?.id, "monoInk")
        XCTAssertEqual(session.activeCreativeLook?.intensity, 0.3)
        XCTAssertEqual(session.colorGrade.saturation, 0, accuracy: 0.001)

        _ = await session.apply(recipe: BundledPresets.recipe(id: "look-warm-film")!)
        XCTAssertEqual(session.activeCreativeLook?.id, "filmGrain")
        XCTAssertEqual(session.mediaMode, .photo)
    }

    func testApply_videoPreset_switchesMediaMode() async {
        let session = CameraSession()
        XCTAssertEqual(session.mediaMode, .photo)
        _ = await session.apply(recipe: BundledPresets.recipe(id: "video-cinematic")!)
        XCTAssertEqual(session.mediaMode, .video)
        XCTAssertEqual(session.appliedRecipeId, "video-cinematic")
        XCTAssertEqual(session.activeCreativeLook?.id, "blockbuster")

        _ = await session.apply(recipe: BundledPresets.recipe(id: "video-talking-head")!)
        XCTAssertEqual(session.mediaMode, .video)
        XCTAssertEqual(session.activeCreativeLook?.id, "warmGlow")

        _ = await session.apply(recipe: BundledPresets.recipe(id: "everyday-food-cafe")!)
        XCTAssertEqual(session.mediaMode, .photo, "photo pack returns the finder to Photo")
        XCTAssertEqual(session.activeCreativeLook?.id, "warmGlow")
    }

    func testApply_coreRecipe_stillUsesMapperPath() async {
        let session = CameraSession()
        let recipe = BundledPresets.recipe(id: "portrait-pop")!
        _ = await session.apply(recipe: recipe)
        XCTAssertEqual(session.appliedRecipeId, "portrait-pop")
        XCTAssertNil(ScenePresets.preset(recipeId: recipe.id))
        XCTAssertEqual(session.mediaMode, .photo)
    }

    /// The grade is one hue / saturation / brightness change for the whole photo, so
    /// copy must not promise a change to single colors.
    func testCopy_doesNotClaimPerColorGrading() {
        let claims = ["HSL", "golden-green", "blues and magentas", "greens/yellows", "greens and yellows",
                      "deeper blues", "orange/red"]
        for recipe in BundledPresets.book + packRecipes {
            let copy = ([recipe.blurb, recipe.whenToUse, recipe.phoneTip ?? "", recipe.dials.notes ?? "",
                         ScenePresets.preset(recipeId: recipe.id)?.applyNote ?? ""]
                + recipe.steps + recipe.tips).joined(separator: " ")
            for claim in claims {
                XCTAssertFalse(copy.localizedCaseInsensitiveContains(claim), "\(recipe.id): \(claim)")
            }
        }
    }

    // MARK: - helpers

    /// A fixed daylight Kelvin turns lamp-lit rooms orange: meter it, then hold it.
    private func assertWhiteBalanceFollowsTheRoom(
        _ preset: ScenePresets.Preset, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case .mode("auto") = preset.targets.whiteBalance else {
            return XCTFail("\(preset.recipeId) locks a fixed white balance", file: file, line: line)
        }
        XCTAssertTrue(preset.lockWhiteBalanceAfterAE, preset.recipeId, file: file, line: line)
        let recipe = BundledPresets.recipe(id: preset.recipeId)!
        let copy = ([recipe.blurb, recipe.phoneTip ?? "", recipe.dials.notes ?? "", preset.applyNote ?? ""]
            + recipe.steps + recipe.tips).joined(separator: " ")
        XCTAssertNil(copy.range(of: "[0-9]{4}K", options: .regularExpression), copy, file: file, line: line)
    }

    private func kelvin(_ wb: WhiteBalanceTarget?) -> Double? {
        if case .temperatureTint(let temperature, _) = wb { return temperature }
        return nil
    }
}
