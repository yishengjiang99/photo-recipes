import XCTest

/// Proves the harness itself: frames reach the finder, settings change the picture, stills match, nothing leaves the Mac.
final class SmokeTests: SimCameraTestCase {
    func testFinderShowsFrames() throws {
        try launch(scene: "daylight")
        let first = try settled()
        XCTAssertEqual(first.device?.exposureMode, "auto")
        XCTAssertEqual(first.device?.stops ?? 9, 0, accuracy: 0.1, "Auto exposure should be correct in daylight")
        try waitFor("more frames") { $0.frames > first.frames + 5 }
        // The screenshot, not only the state: the picture must really be on screen.
        let screen = try averageColour(of: app.screenshot().image)
        XCTAssertGreaterThan(screen.reduce(0, +) / 3, 0.08, "The camera screen is black")
        snap("finder")
    }

    /// The numbers the recipe tests rely on.
    func testSettingsChangeThePicture() throws {
        try launch(scene: "indoor", image: "chart")
        let auto = try settled()
        XCTAssertEqual(auto.device?.shutter ?? 0, 1.0 / 60, accuracy: 0.001)

        let fast = try send(["shutter": 1.0 / 500])
        XCTAssertEqual(fast.device?.exposureMode, "custom")
        let dark = try settled()
        XCTAssertEqual(dark.device?.stops ?? 0, -3.06, accuracy: 0.1, "1/60 to 1/500 at the same ISO is 3 stops darker")
        XCTAssertLessThan(dark.finder.raw[1], auto.finder.raw[1] * 0.5)
        snap("fast-shutter-no-iso")

        try send(["ev": 2])
        XCTAssertEqual(try settled().device?.stops ?? 0, -3.06, accuracy: 0.1, "EV does nothing once exposure is custom")

        try send(["iso": (auto.device?.iso ?? 0) * 500 / 60])
        XCTAssertEqual(try settled().device?.stops ?? 9, 0, accuracy: 0.1, "Raising ISO makes up for the shutter")

        try send(["reset": true, "scene": "lamp", "whiteBalance": "6000"])
        let warm = try settled()
        XCTAssertEqual(warm.device?.kelvin ?? 0, 6000, accuracy: 50)
        XCTAssertGreaterThan(warm.finder.raw[0] - warm.finder.raw[2], auto.finder.raw[0] - auto.finder.raw[2] + 0.1, "A 6000K lock looks orange under a lamp")
        snap("6000K-under-lamp")

        try send(["reset": true, "scene": "daylight", "shutter": 1.0])
        XCTAssertGreaterThan(try settled().finder.raw.min() ?? 0, 0.97, "One second in daylight is white")
        snap("one-second-daylight")
    }

    func testApplyRecipeFromLibrary() throws {
        try launch(scene: "daylight")
        let before = try settled()
        let after = try applyFromLibrary("Warm Film Daylight")
        XCTAssertEqual(after.app.recipeTitle, "Warm Film Daylight")
        XCTAssertNotNil(after.app.look)
        XCTAssertNotEqual(after.finder.shown, before.finder.shown, "The finder should show the look")
        snap("warm-film")
    }

    func testStillMatchesPreview() throws {
        try launch(scene: "daylight")
        try applyRecipe("Warm Film Daylight")
        let state = try waitFor("the rendered preview") { $0.finder.rendered }
        let still = try takePhoto()
        snap("after-photo")
        for (preview, saved) in zip(state.finder.shown, try averageColour(still)) {
            XCTAssertEqual(preview, saved, accuracy: 0.03, "Preview \(state.finder.shown) and photo differ")
        }
    }

    /// With no recipe, the finder and the photo show the source picture. With `--source live` that is the webcam.
    func testFinderAndPhotoShowTheSource() throws {
        let source = try XCTUnwrap(ProcessInfo.processInfo.environment["SIM_IMAGE"], "Run this through scripts/sim-camera")
        try XCTSkipIf(source == "chart", "The chart is drawn by the app")
        try launch(scene: "daylight")
        let expected = try averageColourOfScene(source)
        let finder = try settled().finder.raw
        let photo = try averageColour(try takePhoto())
        snap("source")
        // A person moving in front of a webcam changes the average a little between the three.
        for i in 0..<3 {
            XCTAssertEqual(finder[i], expected[i], accuracy: 0.06, "Finder \(finder), source \(expected)")
            XCTAssertEqual(photo[i], expected[i], accuracy: 0.06, "Photo \(photo), source \(expected)")
        }
    }

    /// The webcam writes over one file, so the finder must follow a file that changes.
    func testFinderFollowsAChangingPicture() throws {
        let picture = folder.appendingPathComponent("live.jpg")
        func paint(_ colour: UIColor) throws {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400)).image { colour.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 300, height: 400)) }
            try XCTUnwrap(image.jpegData(compressionQuality: 0.9)).write(to: picture, options: .atomic)
        }
        try paint(UIColor(red: 0.6, green: 0.2, blue: 0.2, alpha: 1))
        try launch(image: picture.path)
        try waitFor("a red finder") { $0.finder.raw[0] > 0.5 && $0.finder.raw[2] < 0.3 }
        try paint(UIColor(red: 0.2, green: 0.2, blue: 0.6, alpha: 1))
        try waitFor("a blue finder") { $0.finder.raw[2] > 0.5 && $0.finder.raw[0] < 0.3 }
    }

    func testAutoOptimize() throws {
        try launch(scene: "indoor")
        let after = try runAutoOptimize()
        XCTAssertNotNil(after.app.recipeId)
        XCTAssertEqual(after.device?.stops ?? 9, 0, accuracy: 1, "Auto Optimize should keep the exposure close to correct")
        snap("optimized")
    }

    /// A phone without an ultrawide lens, and a photo-to-video switch.
    func testOneLensPhoneAndVideo() throws {
        try launch(profile: "16e")
        try send(["lens": "ultraWide"])
        XCTAssertEqual(try settled().device?.lens, "AVCaptureDeviceTypeBuiltInWideAngleCamera")
        try switchTo("video")
        XCTAssertTrue(app.buttons["Start recording"].exists)
        try switchTo("photo")
    }

    /// Macro asks for each lens by type and compares how close they focus. Only the pro phone's ultrawide focuses.
    func testCloseUpsUseTheLensThatFocusesClosest() throws {
        for (profile, lens) in [("pro", "UltraWide"), ("standard", "WideAngle"), ("16e", "WideAngle")] {
            try launch(profile: profile)
            try applyRecipe("everyday-macro-detail")
            let state = try settled()
            XCTAssertEqual(state.device?.lens, "AVCaptureDeviceTypeBuiltIn\(lens)Camera", profile)
            XCTAssertEqual(state.device?.zoom, 2, profile)
            snap("macro-\(profile)")
        }
    }

    /// The runner starts a small web server on this Mac and counts what reaches it.
    func testOfflineHolds() throws {
        let canary = try XCTUnwrap(ProcessInfo.processInfo.environment["SIM_CANARY"], "Run this through scripts/sim-camera")
        // The test process is not blocked, so this proves the server answers.
        let answered = expectation(description: "canary answers the test runner")
        URLSession.shared.dataTask(with: URL(string: canary + "/from-test")!) { data, _, _ in if data != nil { answered.fulfill() } }.resume()
        wait(for: [answered], timeout: 10)

        try launch()
        let state = try send(["leakCheck": canary + "/from-app"], timeout: 40)
        XCTAssertTrue(state.network.offline)
        XCTAssertEqual(state.network.leaks, [], "Requests that got out")
        XCTAssertGreaterThan(state.network.blocked["127.0.0.1"] ?? 0, 5)
    }
}
