import XCTest
@testable import PhotoRecipes

/// Later book pages (42, 46, 48, 52, 54): library catalog, overlap with
/// existing recipes, and the camera targets Apply writes.
@MainActor
final class BookRecipesTests: XCTestCase {

    private let bookIds = [
        "panorama-fit-all",
        "smooth-water-reflections",
        "motion-blur-water",
        "capture-lightning",
        "shoot-sunset",
    ]

    func testBookRecipes_pagesLibraryAndCoreParity() {
        XCTAssertEqual(BundledPresets.core.count, 10)
        XCTAssertEqual(BundledPresets.book.map(\.id), bookIds)
        XCTAssertEqual(BundledPresets.book.map(\.page), [42, 46, 48, 52, 54])
        XCTAssertEqual(BundledPresets.recipe(id: "get-down-low")?.page, 40)
        XCTAssertFalse(BundledPresets.book.contains { $0.id == "get-down-low" })
        XCTAssertEqual(BundledPresets.librarySections.first { $0.id == "book" }?.recipes.map(\.id), bookIds)
        XCTAssertEqual(BundledPresets.librarySections.first?.title, "Book basics",
                       "the section holds ten recipes, so it is not called 30 Recipes")

        for recipe in BundledPresets.book {
            XCTAssertEqual(BundledPresets.recipe(id: recipe.id)?.title, recipe.title)
            XCTAssertTrue(BundledPresets.isIOSOnlyLibraryRecipe(recipe.id), recipe.id)
            XCTAssertFalse(SceneFeatures.recipeOrder.contains(recipe.id), recipe.id)
            XCTAssertFalse(SceneFeatures.autoSelectCandidates.contains(recipe.id), recipe.id)
            XCTAssertNotNil(ScenePresets.preset(recipeId: recipe.id), recipe.id)
            XCTAssertEqual(ScenePresets.pack(for: recipe.id), .book)
            XCTAssertFalse(recipe.steps.isEmpty, recipe.id)
            XCTAssertFalse(recipe.blurb.isEmpty, recipe.id)
        }
    }

    func testBookRecipes_doNotClaimStitchOrLivePhotoCapture() {
        let panorama = BundledPresets.recipe(id: "panorama-fit-all")!
        let panoramaText = ([panorama.blurb, panorama.phoneTip ?? ""] + panorama.steps + panorama.tips).joined(separator: " ")
        XCTAssertTrue(panoramaText.localizedCaseInsensitiveContains("does not stitch"))
        XCTAssertEqual(panorama.steps.count, 2, "page 42 ends after the two photographed steps")

        let water = BundledPresets.recipe(id: "motion-blur-water")!
        let waterText = ([water.phoneTip ?? ""] + water.tips).joined(separator: " ")
        XCTAssertTrue(waterText.localizedCaseInsensitiveContains("does not record Live Photos"))

        let low = BundledPresets.recipe(id: "get-down-low")!
        XCTAssertTrue(low.steps.contains { $0.localizedCaseInsensitiveContains("knee-height") })
        XCTAssertEqual(low.steps.count, 2, "page 40 ends after the two photographed steps")
    }

    func testLightning_requiresShelteredLocation() {
        let recipe = BundledPresets.recipe(id: "capture-lightning")!
        let text = ([recipe.whenToUse, recipe.phoneTip ?? ""] + recipe.steps + recipe.tips).joined(separator: " ")
        XCTAssertTrue(text.localizedCaseInsensitiveContains("safe sheltered location"))
        XCTAssertEqual(ScenePresets.preset(recipeId: recipe.id)?.targets.shutter, "5")
    }

    func testSunset_staysDistinctFromGoldenHour() {
        let book = BundledPresets.recipe(id: "shoot-sunset")!
        let golden = BundledPresets.recipe(id: "everyday-golden-hour")!
        XCTAssertNotEqual(book.id, golden.id)
        XCTAssertEqual(book.page, 54)
        XCTAssertEqual(golden.page, 0)
        XCTAssertEqual(book.dials.aperture, "f/8")
        XCTAssertEqual(book.dials.shutter, "1/8s start")
        XCTAssertNil(ScenePresets.preset(recipeId: book.id)?.targets.whiteBalance)
        XCTAssertEqual(ScenePresets.preset(recipeId: golden.id)?.targets.ev, "-1.0")
        XCTAssertEqual(ScenePresets.preset(recipeId: book.id)?.targets.ev, "-1.0")
        XCTAssertNil(ScenePresets.preset(recipeId: book.id)?.targets.shutter, "1/8s is a starting point, not a lock")
    }

    func testBookPresets_mapCameraTargets() {
        let panorama = ScenePresets.preset(recipeId: "panorama-fit-all")!
        XCTAssertEqual(panorama.targets.cameraDevice, "ultrawide")
        XCTAssertEqual(panorama.targets.focusMode, "locked")
        XCTAssertTrue(panorama.lockCurrentExposure)
        XCTAssertNil(panorama.targets.shutter)

        let reflections = ScenePresets.preset(recipeId: "smooth-water-reflections")!
        XCTAssertEqual(reflections.targets.shutter, "3")
        XCTAssertEqual(reflections.targets.iso, "100")
        XCTAssertEqual(RecipeCameraMapper.parseShutter("3") ?? 0, 3, accuracy: 1e-9)
        XCTAssertTrue(BundledPresets.recipe(id: reflections.recipeId)!.gear.contains(.tripod))

        let blur = ScenePresets.preset(recipeId: "motion-blur-water")!
        XCTAssertEqual(blur.targets.shutter, "1/4")
        XCTAssertEqual(RecipeCameraMapper.parseShutter("1/4") ?? 0, 0.25, accuracy: 1e-9)
        XCTAssertNotEqual(blur.recipeId, "blur-moving-subjects")
        XCTAssertNotEqual(blur.recipeId, "night-light-trails")

        let lightning = ScenePresets.preset(recipeId: "capture-lightning")!
        XCTAssertEqual(lightning.targets.shutter, "5")
        XCTAssertEqual(RecipeCameraMapper.parseShutter("5") ?? 0, 5, accuracy: 1e-9)

        let sunset = ScenePresets.preset(recipeId: "shoot-sunset")!
        XCTAssertEqual(sunset.targets.ev, "-1.0")
        XCTAssertNil(sunset.lookId)
    }

    func testLongBookShutters_clampToFormatMaximum() {
        let limits = ExposurePlanner.DeviceLimits(
            minShutterSeconds: 1.0 / 8000,
            maxShutterSeconds: 1,
            minISO: 50,
            maxISO: 1600
        )
        let lightning = ExposureClamp.clamp(durationSeconds: 5, iso: 100, limits: limits)
        XCTAssertEqual(lightning.durationSeconds, 1, accuracy: 1e-9)
        XCTAssertTrue(lightning.clamped)

        let reflections = ExposureClamp.clamp(durationSeconds: 3, iso: 100, limits: limits)
        XCTAssertEqual(reflections.durationSeconds, 1, accuracy: 1e-9)

        let blur = ExposureClamp.clamp(durationSeconds: 0.25, iso: 100, limits: limits)
        XCTAssertEqual(blur.durationSeconds, 0.25, accuracy: 1e-9)
        XCTAssertFalse(blur.clamped)
    }

    /// Copy and cards never promise a shutter the phone does not have.
    func testLongShutterRecipes_showThePhonesRealLimit() {
        for id in ["smooth-water-reflections", "capture-lightning", "night-light-trails"] {
            let recipe = BundledPresets.recipe(id: id)!
            XCTAssertEqual(recipe.dials.shutterText(limit: nil), "Longest available", id)
            XCTAssertEqual(recipe.dials.shutterText(limit: 1), "Up to 1.0s", id)
            let promised = [recipe.blurb, recipe.phoneTip ?? "", ScenePresets.preset(recipeId: id)?.applyNote ?? ""]
                .joined(separator: " ")
            XCTAssertNil(promised.range(of: "[2-9] ?s(econds)?\\b", options: .regularExpression), promised)
        }
        XCTAssertEqual(BundledPresets.recipe(id: "motion-blur-water")!.dials.shutterText(limit: 1), "1/4s")
    }

    func testLongestShutter_isRememberedOnceTheCameraReportsIt() {
        let defaults = UserDefaults(suiteName: "LongestShutterTests")!
        defaults.removePersistentDomain(forName: "LongestShutterTests")
        XCTAssertNil(LongestShutter.known(in: defaults))
        LongestShutter.record(.nan, in: defaults)
        XCTAssertNil(LongestShutter.known(in: defaults))
        LongestShutter.record(1, in: defaults)
        XCTAssertEqual(LongestShutter.known(in: defaults), 1)
    }

    func testParseEV_readsAnyMinusAndLeavesBracketsAtZero() {
        let cases: [(String, Float?)] = [
            ("−2 / 0 / +2 EV", 0), ("-2/0/+2", 0), ("±2 EV", 0), ("0 / ±1 / ±2", 0), ("-1 / +1 EV", 0),
            ("−1 EV if highlights clip", -1), ("−0.7 to −1.3 EV", -0.7), ("–0.5 EV", -0.5),
            ("+0.3 EV", 0.3), ("-1.0", -1), ("0", 0), ("as needed", nil),
        ]
        for (raw, ev) in cases {
            XCTAssertEqual(RecipeCameraMapper.parseEV(raw), ev, raw)
        }
    }

    /// Every EV on a card, in the recipe and in its variants, means what the card shows.
    func testEVDials_parseToTheValueOnTheCard() {
        var values: [String: Float] = [:]
        for recipe in BundledPresets.all {
            for dials in [recipe.dials] + (recipe.subVariants ?? []).map(\.dials) {
                guard let raw = dials.evBracket else { continue }
                values[raw] = RecipeCameraMapper.parseEV(raw)
            }
        }
        XCTAssertEqual(values, [
            "−2 / 0 / +2 EV": 0, "−1 EV if highlights clip": -1, "−0.7 to −1.3 EV": -0.7,
            "+0.3 EV": 0.3, "−0.3 EV": -0.3, "−0.7 to −1.0 EV": -0.7, "−0.5 EV": -0.5, "−1.0 EV": -1,
        ])
        var phone = DeviceCapabilities.unknown
        phone.supportsExposureTargetBias = true
        (phone.minEV, phone.maxEV) = (-8, 8)
        let hdr = RecipeCameraMapper.map(dials: BundledPresets.hdrBrightsDarks.dials, capabilities: phone)
        XCTAssertEqual(hdr.evCompensation, 0)
    }

    func testApply_bookRecipes_publishRecipeAndNotes() async {
        let session = CameraSession()
        for id in bookIds {
            let recipe = BundledPresets.recipe(id: id)!
            let ok = await session.apply(recipe: recipe)
            XCTAssertTrue(ok, id)
            XCTAssertEqual(session.appliedRecipeId, id)
            XCTAssertEqual(session.mediaMode, .photo)
            XCTAssertFalse(session.applyNotes.isEmpty, id)
            XCTAssertNil(ScenePresets.preset(recipeId: id)?.lookId, id)
        }

        _ = await session.apply(recipe: BundledPresets.recipe(id: "capture-lightning")!)
        XCTAssertTrue(session.applyNotes.contains { $0.localizedCaseInsensitiveContains("safe sheltered location") })

        _ = await session.apply(recipe: BundledPresets.recipe(id: "panorama-fit-all")!)
        XCTAssertTrue(session.applyNotes.contains { $0.localizedCaseInsensitiveContains("does not stitch") })
    }

    func testChromeTitles_bookRecipes() {
        XCTAssertEqual(BundledPresets.recipe(id: "panorama-fit-all")?.chromeTitle, "Panorama")
        XCTAssertEqual(BundledPresets.recipe(id: "smooth-water-reflections")?.chromeTitle, "Smooth Water")
        XCTAssertEqual(BundledPresets.recipe(id: "motion-blur-water")?.chromeTitle, "Water Blur")
        XCTAssertEqual(BundledPresets.recipe(id: "capture-lightning")?.chromeTitle, "Lightning")
        XCTAssertEqual(BundledPresets.recipe(id: "shoot-sunset")?.chromeTitle, "Sunset")
    }
}
