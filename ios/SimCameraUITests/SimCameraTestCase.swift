import UIKit
import XCTest

/// What the app and its simulated camera report (`state.json`, written by `SimStateFile`).
struct SimState: Decodable {
    struct App: Decodable {
        struct Grade: Decodable, Equatable { var hue, saturation, luminosity: Double }
        var running: Bool
        var recipeId, recipeTitle, look, optimizeReason, error: String?
        var lookIntensity, frameRate: Double?
        var grade: Grade
        var shutter, iso, ev, zoom: Double
        var exposureLocked, focusLocked, whiteBalanceLocked, front, torch, grid, optimizing: Bool
        var optimizeRuns: Int
        var lens, lensLabel, mediaMode, captureMode, flash: String
        var notes, clamps: [String]
    }
    /// What the simulated hardware was really told. `stops` is how much brighter (+) or darker (−) than a
    /// correct exposure the picture is.
    struct Device: Decodable {
        var lens, exposureMode, whiteBalance: String
        var front, adjusting, torch: Bool
        var shutter, iso, ev, stops, meterOffset, kelvin, tint, zoom, maxShutter, maxISO: Double
    }
    struct Scene: Decodable { var name: String; var ev100, kelvin: Double }
    struct Finder: Decodable { var raw, shown: [Double]; var rendered: Bool }
    struct Network: Decodable { var offline: Bool; var blocked: [String: Int]; var leaks: [String]? }
    var app: App
    var device: Device?
    var scene: Scene?
    var finder: Finder
    var network: Network
    var stills: [String]
    var frames, commandsDone: Int
    var settledFor: Double
    var problem: String?
}

struct SimRecipe: Decodable { var id, title, pack: String }

struct SimCameraError: Error, CustomStringConvertible { var description: String }

/// Base class for tests that run the app on the simulated camera. See `scripts/sim-camera/README.md`.
class SimCameraTestCase: XCTestCase {
    let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    private var commandId = 0
    private var snaps = 0
    private var savedFailure = false
    private var environment: [String: String] { ProcessInfo.processInfo.environment }

    /// This test's output folder: screenshots, stills, `state.json` and `history.jsonl`.
    private(set) lazy var folder: URL = {
        let id = name.trimmingCharacters(in: CharacterSet(charactersIn: "-[]")).replacingOccurrences(of: " ", with: ".")
        let root = environment["SIM_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
        let url = root.appendingPathComponent("tests/\(id)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    override func setUp() { super.setUp(); continueAfterFailure = false }

    override func tearDown() {
        if app.state != .notRunning { app.terminate() }
        super.tearDown()
    }

    /// Keeps a picture of the moment a test failed.
    override func record(_ issue: XCTIssue) {
        if !savedFailure { savedFailure = true; snap("failure") }
        super.record(issue)
    }

    // MARK: Launch

    /// Starts the app on the camera, past onboarding. `scene` is daylight, overcast, indoor, lamp, candle or an EV
    /// number; `profile` is pro, standard or 16e; `image` is a file path or "chart". Nil uses the command's options.
    /// The app starts like a new install unless `keepData` is true.
    func launch(scene: String? = nil, profile: String? = nil, image: String? = nil, keepData: Bool = false, arguments: [String] = []) throws {
        let image = image ?? environment["SIM_IMAGE"] ?? "chart"
        try XCTUnwrap(image == "chart" || FileManager.default.isReadableFile(atPath: image) ? image : nil, "No picture at \(image)")
        app.launchEnvironment = [
            "SIM_CAMERA": "1", "SIM_OFFLINE": "1", "SIM_CAMERA_DIR": folder.path,
            "SIM_CAMERA_SCENE": scene ?? environment["SIM_SCENE"] ?? "daylight",
            "SIM_CAMERA_PROFILE": profile ?? environment["SIM_PROFILE"] ?? "pro",
            "SIM_KEEP_DATA": keepData ? "1" : "0",
            "SIM_CAMERA_IMAGE": image,
        ]
        app.launchArguments = [
            "-hasCompletedOnboarding", "YES",
            "-autoOptimize.cloudRefineEnabled", "NO",
            // The first photo would otherwise start Auto Optimize and replace the applied recipe.
            "-autoOptimize.autoRunOptOut", "YES",
        ] + arguments
        commandId = 0
        try? FileManager.default.removeItem(at: folder.appendingPathComponent("state.json"))
        app.launch()
        try waitFor("the camera to run", timeout: 40) { $0.app.running && $0.frames > 5 && $0.settledFor > 0.5 }
    }

    // MARK: State

    var currentState: SimState? {
        (try? Data(contentsOf: folder.appendingPathComponent("state.json"))).flatMap { try? JSONDecoder().decode(SimState.self, from: $0) }
    }

    /// Polls the state until `condition` holds, answering system prompts on the way.
    @discardableResult
    func waitFor(_ what: String, timeout: TimeInterval = 15, _ condition: (SimState) -> Bool) throws -> SimState {
        let deadline = Date().addingTimeInterval(timeout)
        var nextPromptCheck = Date()
        while true {
            if let state = currentState, condition(state) { return state }
            if Date() > deadline { break }
            if Date() >= nextPromptCheck { answerSystemPrompts(); nextPromptCheck = Date().addingTimeInterval(1) }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw SimCameraError(description: "Timed out waiting for \(what). Last state: \(folder.path)/state.json")
    }

    /// Waits until nothing about the camera has changed for a moment.
    @discardableResult
    func settled(for seconds: Double = 0.8, timeout: TimeInterval = 15) throws -> SimState {
        try waitFor("the camera to settle", timeout: timeout) { $0.settledFor >= seconds && $0.device?.adjusting != true }
    }

    /// Sends camera commands through the app's own `CameraSession` calls and waits until they are done.
    /// Keys: scene, ev100, kelvin, image, applyRecipe, shutter, iso, ev, whiteBalance, lens, zoom, reset, leakCheck.
    @discardableResult
    func send(_ command: [String: Any], timeout: TimeInterval = 15) throws -> SimState {
        commandId += 1
        var command = command
        command["id"] = commandId
        try! JSONSerialization.data(withJSONObject: command).write(to: folder.appendingPathComponent("control.json"), options: .atomic)
        let id = commandId
        let state = try waitFor("command \(id)", timeout: timeout) { $0.commandsDone >= id }
        if let problem = state.problem { throw SimCameraError(description: problem) }
        return state
    }

    // MARK: Recipes

    /// Every recipe in the app under test.
    var recipes: [SimRecipe] {
        (try? Data(contentsOf: folder.appendingPathComponent("recipes.json"))).flatMap { try? JSONDecoder().decode([SimRecipe].self, from: $0) } ?? []
    }

    func recipe(_ idOrTitle: String) throws -> SimRecipe {
        try XCTUnwrap(recipes.first { $0.id == idOrTitle || $0.title == idOrTitle }, "No recipe called \(idOrTitle)")
    }

    /// Applies a recipe the way the Library's Apply button does, without walking through the screens.
    @discardableResult
    func applyRecipe(_ idOrTitle: String) throws -> SimState {
        let recipe = try recipe(idOrTitle)
        try send(["applyRecipe": recipe.id])
        try waitFor("\(recipe.title) to apply") { $0.app.recipeId == recipe.id }
        return try settled()
    }

    func openLibrary() throws {
        dismissSheets()
        if app.buttons["Shutter"].exists {
            app.buttons["More"].firstMatch.tap()
            app.buttons["Library"].firstMatch.tap()
        } else {
            app.tabBars.buttons["Library"].tap()
        }
        XCTAssertTrue(app.staticTexts["Recipe library"].waitForExistence(timeout: 5), "Library did not open")
    }

    /// Applies a recipe through the Library screens, as a person would.
    @discardableResult
    func applyFromLibrary(_ idOrTitle: String) throws -> SimState {
        let recipe = try recipe(idOrTitle)
        try openLibrary()
        app.buttons["library.pack.\(recipe.pack)"].firstMatch.tap()
        let card = app.buttons["library.recipe.\(recipe.id)"].firstMatch
        try scrollTo(card)
        card.tap()
        let apply = app.buttons["Apply to Camera"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 5), "No Apply button for \(recipe.title)")
        try scrollTo(apply)
        apply.tap()
        try waitFor("\(recipe.title) to apply") { $0.app.recipeId == recipe.id }
        return try settled()
    }

    /// Scrolls until the middle of `element` is clear of the screen edges and the tab bar.
    func scrollTo(_ element: XCUIElement) throws {
        let screen = app.windows.firstMatch.frame
        for _ in 0..<12 {
            if element.exists {
                let bottom = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY : screen.maxY
                let y = element.frame.midY
                if y > 100, y < bottom - 20 { return }
                if y <= 100 { app.swipeDown(velocity: .slow); continue }
            }
            app.swipeUp(velocity: .slow)
        }
        throw SimCameraError(description: "Could not scroll to \(element)")
    }

    // MARK: Camera

    /// Takes a photo with the shutter button and returns the finished JPEG the app saved.
    @discardableResult
    func takePhoto() throws -> URL {
        dismissSheets()
        let before = currentState?.stills.count ?? 0
        app.buttons["Shutter"].firstMatch.tap()
        try waitFor("the photo", timeout: 20) { $0.stills.count > before }
        // Long enough for the white capture flash to fade.
        let state = try settled(for: 1.2)
        return folder.appendingPathComponent(state.stills.last!)
    }

    /// Runs Auto Optimize from the camera and waits for its result.
    @discardableResult
    func runAutoOptimize() throws -> SimState {
        dismissSheets()
        let runs = currentState?.app.optimizeRuns ?? 0
        app.buttons["Auto Optimize"].firstMatch.tap()
        try waitFor("Auto Optimize to finish", timeout: 30) { $0.app.optimizeRuns > runs && !$0.app.optimizing }
        let state = try settled()
        // The first run opens the paywall a moment later.
        if app.buttons["Keep using free"].firstMatch.waitForExistence(timeout: 3) { dismissSheets() }
        return state
    }

    /// Switches between "photo" and "video".
    func switchTo(_ mode: String) throws {
        dismissSheets()
        app.buttons["camera.mediaMode.\(mode)"].firstMatch.tap()
        try waitFor("\(mode) mode") { $0.app.mediaMode == mode }
        try settled()
    }

    // MARK: Things in the way

    /// Closes the paywall and the cards that appear after a photo or Auto Optimize.
    func dismissSheets() {
        answerSystemPrompts()
        for title in ["Keep using free", "Skip", "Not now"] {
            let button = app.buttons[title].firstMatch
            if button.exists, button.isHittable { button.tap() }
        }
    }

    /// Refuses tracking and notifications, allows everything else. Refusing keeps iOS from registering for push.
    func answerSystemPrompts() {
        for _ in 0..<3 {
            let alert = springboard.alerts.firstMatch
            guard alert.exists else { return }
            let refuse = alert.label.contains("Notifications") || alert.buttons["Ask App Not to Track"].exists
            let titles = refuse ? ["Ask App Not to Track", "Don’t Allow"] : ["Allow Full Access", "Allow While Using App", "Allow", "OK"]
            guard let title = titles.first(where: { alert.buttons[$0].exists }) else { return }
            alert.buttons[title].tap()
        }
    }

    // MARK: Evidence

    /// Saves a screenshot and the camera state under the same name. The gallery shows them together.
    func snap(_ name: String) {
        snaps += 1
        let base = folder.appendingPathComponent(String(format: "%02d-%@", snaps, name.replacingOccurrences(of: "/", with: "-")))
        try? app.screenshot().pngRepresentation.write(to: base.appendingPathExtension("png"))
        try? FileManager.default.copyItem(at: folder.appendingPathComponent("state.json"), to: base.appendingPathExtension("json"))
    }

    /// Average colour of an image file, 0…1 sRGB.
    func averageColour(_ url: URL) throws -> [Double] {
        try averageColour(of: XCTUnwrap(UIImage(contentsOfFile: url.path), "Unreadable image \(url.lastPathComponent)"))
    }

    /// The part of the source picture the camera sees: its upright 3:4 middle.
    func averageColourOfScene(_ path: String) throws -> [Double] {
        let cg = try XCTUnwrap(UIImage(contentsOfFile: path)?.cgImage, "No picture at \(path)")
        let width = min(cg.width, cg.height * 3 / 4), height = width * 4 / 3
        let middle = CGRect(x: (cg.width - width) / 2, y: (cg.height - height) / 2, width: width, height: height)
        return try averageColour(of: UIImage(cgImage: XCTUnwrap(cg.cropping(to: middle))))
    }

    func averageColour(of image: UIImage) throws -> [Double] {
        let cg = try XCTUnwrap(image.cgImage)
        let width = min(cg.width, 400), height = max(1, cg.height * width / cg.width)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (0..<3).map { channel in
            Double(stride(from: channel, to: bytes.count, by: 4).reduce(0) { $0 + Int(bytes[$1]) }) / Double(width * height) / 255
        }
    }
}
