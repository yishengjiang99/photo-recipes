import Foundation

/// Versioned capture payload written into every still ProTune saves.
/// Field names match the camera / Auto Optimize types they snapshot.
struct ProTuneCaptureMetadata: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let appName = "ProTune"
    static let pngKeyword = "ProTuneMetadata"

    var schemaVersion: Int
    /// Always `"ProTune"` so a saved file is identifiable without parsing the rest.
    var app: String
    /// Duplicate provenance marker used by downstream inspectors.
    var capturedBy: String
    var appVersion: String
    var buildNumber: String
    /// `"ProTune 2.0 (50)"` — also written to TIFF/PNG Software.
    var software: String
    var capturedAt: Date
    var camera: Camera
    var optimizations: Optimizations

    struct Camera: Codable, Equatable, Sendable {
        var iso: Float
        var shutterSeconds: Double
        var exposureBiasEV: Float
        var whiteBalanceTemperature: Float?
        var whiteBalanceTint: Float?
        var whiteBalanceRedGain: Double?
        var whiteBalanceGreenGain: Double?
        var whiteBalanceBlueGain: Double?
        var zoomFactor: Double
        var lens: String
        var flashMode: String
        var exposureLocked: Bool
        var focusLocked: Bool
        var whiteBalanceLocked: Bool
        var frontCamera: Bool
    }

    struct Optimizations: Codable, Equatable, Sendable {
        var autoOptimizeRan: Bool
        var recipeId: String?
        var recipeName: String?
        /// `"json"` or `"coreml"` when Auto Optimize scored the scene.
        var scorer: String?
        var scorerConfidence: Double?
        var topFeatures: [String]
        var top2Margin: Double?
        var creativeLookId: String?
        var creativeLookIntensity: Double?
        var hsl: HSL?
        var exposureVerify: ExposureVerify?
        var scenePrompt: String?
    }

    /// Hue / saturation / luminosity grade baked into the still (`ColorGrade`).
    struct HSL: Codable, Equatable, Sendable {
        var hueDegrees: Double
        var saturation: Double
        var luminosity: Double
    }

    /// Closed-loop `ExposureVerifyLoop` summary when Auto Optimize ran it.
    struct ExposureVerify: Codable, Equatable, Sendable {
        var ran: Bool
        var converged: Bool
        var residualEV: Double?
        var iterations: Int
        var status: String
        var clamped: Bool
    }

    var isProTuneCapture: Bool {
        app == Self.appName || capturedBy == Self.appName
    }

    var descriptionText: String {
        "Taken with ProTune"
    }

    static func softwareLabel(
        version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0",
        build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    ) -> String {
        "ProTune \(version) (\(build))"
    }

    static func make(
        camera: Camera,
        optimizations: Optimizations,
        capturedAt: Date = Date(),
        version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0",
        build: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    ) -> ProTuneCaptureMetadata {
        ProTuneCaptureMetadata(
            schemaVersion: currentSchemaVersion,
            app: appName,
            capturedBy: appName,
            appVersion: version,
            buildNumber: build,
            software: softwareLabel(version: version, build: build),
            capturedAt: capturedAt,
            camera: camera,
            optimizations: optimizations
        )
    }
}

extension ProTuneCaptureMetadata.HSL {
    init(_ grade: ColorGrade) {
        hueDegrees = grade.hueDegrees
        saturation = grade.saturation
        luminosity = grade.luminosity
    }
}
