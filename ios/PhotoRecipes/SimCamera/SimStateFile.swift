#if DEBUG && targetEnvironment(simulator)
import CoreImage
import UIKit

/// Writes `state.json` (latest) and `history.jsonl` (one line per change) for tests to assert on.
/// `app` is what the app believes, `device` is what the simulated camera was really told.
final class SimStateFile {
    var problem: String?
    var networkLeaks: [String]?
    private let folder: URL
    private let queue = DispatchQueue(label: "sim-camera.state")
    private var frames = 0
    private var optimizeRuns = 0
    private var lastOptimize: Date?
    private var revision = 0
    private var last = NSDictionary()
    private var changedAt = CACurrentMediaTime()
    private var writtenAt = 0.0
    private var stills: [String] = []

    init(folder: URL) {
        self.folder = folder
        for name in ["state.json", "history.jsonl", "control.json"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        let recipes = BundledPresets.librarySections.flatMap { pack in pack.recipes.map { ["id": $0.id, "title": $0.title, "pack": pack.id] } }
        try? JSONSerialization.data(withJSONObject: recipes).write(to: folder.appendingPathComponent("recipes.json"), options: .atomic)
    }

    /// Average of the sRGB display values, 0…1 (not of linear light, so it matches averaging the file's pixels).
    static func mean(_ image: CIImage, _ context: CIContext) -> [Double] {
        let small = image.applyingFilter("CILinearToSRGBToneCurve").applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: image.extent)])
        var px = [UInt8](repeating: 0, count: 4)
        context.render(small, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB))
        return px.prefix(3).map { (Double($0) / 255 * 1000).rounded() / 1000 }
    }

    func saveStill(_ jpeg: Data) {
        let url = folder.appendingPathComponent("still-\(stills.count + 1).jpg")
        try? jpeg.write(to: url, options: .atomic)
        stills.append(url.lastPathComponent)
    }

    @MainActor func update(camera: CameraSession, optimizer: AutoOptimizeController?, device: SimCaptureDevice?, profile: String, finderMean: [Double], commandsDone: Int, context: CIContext) {
        frames += 1
        let now = CACurrentMediaTime()
        func num(_ v: Double, _ digits: Double = 1000) -> Any { v.isFinite ? (v * digits).rounded() / digits : NSNull() }
        func opt(_ v: Any?) -> Any { v ?? NSNull() }
        if let date = optimizer?.lastRunDate, date != lastOptimize { lastOptimize = date; optimizeRuns += 1 }
        var changing: [String: Any] = [
            "profile": profile,
            "app": [
                "running": camera.isRunning, "recipeId": opt(camera.appliedRecipeId), "recipeTitle": opt(camera.appliedRecipeTitle),
                "look": opt(camera.activeCreativeLook?.id), "lookIntensity": opt(camera.activeCreativeLook.map { num(Double($0.resolvedIntensity)) }),
                "grade": ["hue": num(camera.colorGrade.hueDegrees), "saturation": num(camera.colorGrade.saturation), "luminosity": num(camera.colorGrade.luminosity)],
                "shutter": num(camera.exposureSeconds, 1e6), "iso": num(Double(camera.iso), 10), "ev": num(Double(camera.evBias)),
                "exposureLocked": camera.exposureLocked, "focusLocked": camera.focusLocked, "whiteBalanceLocked": camera.whiteBalanceLocked,
                "lens": camera.selectedLens.rawValue, "lensLabel": camera.lensLabel, "zoom": num(camera.zoomFactor), "front": camera.isFront,
                "mediaMode": camera.mediaMode.rawValue, "captureMode": camera.captureMode.rawValue, "flash": camera.flash.rawValue, "torch": camera.torchOn,
                "frameRate": opt(camera.preferredFrameRate), "grid": camera.showGrid,
                "notes": camera.applyNotes, "clamps": camera.clampMessages, "optimizeReason": opt(camera.optimizeReason), "error": opt(camera.errorMessage),
                "optimizing": optimizer?.phase.isRunning ?? false, "optimizeRuns": optimizeRuns,
            ] as [String: Any],
            "stills": stills,
            "network": ["offline": SimNetworkBlock.installed, "blocked": SimNetworkBlock.blocked, "leaks": opt(networkLeaks)] as [String: Any],
            "commandsDone": commandsDone,
            "problem": opt(problem),
        ]
        if let device {
            let v = device.state.read { $0 }
            let e = v.sensor.exposure(now), wb = SimSensor.temperatureAndTint(v.sensor.gains)
            let modes: [SimSensor.Mode: String] = [.auto: "auto", .locked: "locked", .custom: "custom"]
            changing["device"] = [
                "lens": device.deviceType.rawValue, "front": device.position == .front, "exposureMode": modes[v.sensor.mode]!,
                "shutter": num(e.shutter, 1e6), "iso": num(Double(e.iso), 10), "ev": num(Double(v.sensor.bias)),
                "stops": num(v.sensor.stops(now), 100), "meterOffset": num(Double(v.sensor.targetOffset(now)), 100), "adjusting": v.sensor.isAdjusting(now),
                "whiteBalance": v.sensor.lockedGains == nil ? "auto" : "locked", "kelvin": num(wb.kelvin, 1), "tint": num(wb.tint, 1),
                "zoom": num(v.zoom), "torch": v.torch != .off, "maxShutter": device.lens.shutterRange.upperBound, "maxISO": device.lens.isoRange.upperBound,
            ] as [String: Any]
            changing["scene"] = ["name": v.sensor.scene.name, "ev100": v.sensor.scene.ev100, "kelvin": v.sensor.scene.kelvin] as [String: Any]
        }
        let changed = !last.isEqual(to: changing)
        // Blocked background requests are changes too, but they do not mean the camera is still moving.
        if ["app", "device", "scene", "stills"].contains(where: { !((last[$0] as? NSObject)?.isEqual(changing[$0]) ?? false) }) { changedAt = now }
        if changed { last = changing as NSDictionary; revision += 1 }
        guard changed || now - writtenAt > 0.4 else { return }
        writtenAt = now

        var all = changing
        all["revision"] = revision
        all["frames"] = frames
        all["settledFor"] = num(now - changedAt)
        let rendered = camera.livePreview.image
        // `shown` is what the finder displays: the rendered look and grade when there are any, else the raw frame.
        all["finder"] = ["raw": finderMean, "rendered": rendered != nil, "shown": rendered?.cgImage.map { Self.mean(CIImage(cgImage: $0), context) } ?? finderMean] as [String: Any]
        guard let data = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) else { return }
        let folder = folder
        queue.async {
            try? data.write(to: folder.appendingPathComponent("state.json"), options: .atomic)
            guard changed else { return }
            let log = folder.appendingPathComponent("history.jsonl")
            if !FileManager.default.fileExists(atPath: log.path) { FileManager.default.createFile(atPath: log.path, contents: nil) }
            if let handle = try? FileHandle(forWritingTo: log) { handle.seekToEndOfFile(); handle.write(data + Data("\n".utf8)); try? handle.close() }
        }
    }
}
#endif
