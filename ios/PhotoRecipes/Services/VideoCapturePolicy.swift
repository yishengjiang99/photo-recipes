import Foundation

/// Photo versus video on the finder. Distinct from `CameraSession.CaptureMode`,
/// which is the exposure program (Auto / P / A / S / M).
enum MediaMode: String, CaseIterable, Identifiable {
    case photo
    case video

    var id: String { rawValue }

    var label: String {
        switch self {
        case .photo: return "Photo"
        case .video: return "Video"
        }
    }
}

/// Pure rules for video mode. No AVFoundation types — unit-tested on CI.
enum VideoCapturePolicy {
    enum ShutterAction: Equatable {
        case takePhoto
        case startRecording
        case stopRecording
    }

    /// What the shutter button does for the current media mode.
    static func shutterAction(mode: MediaMode, isRecording: Bool) -> ShutterAction {
        switch mode {
        case .photo:
            return .takePhoto
        case .video:
            return isRecording ? .stopRecording : .startRecording
        }
    }

    /// Photo ↔ Video is locked while a clip is recording or being finished.
    static func canSwitchMediaMode(isRecording: Bool, isFinishing: Bool) -> Bool {
        !isRecording && !isFinishing
    }

    /// Stop is a single in-flight action. A second tap or a background stop
    /// must wait on the first, not start another `stopRecording`.
    static func canBeginStop(isRecording: Bool, movieIsRecording: Bool, isFinishing: Bool) -> Bool {
        (isRecording || movieIsRecording) && !isFinishing
    }

    /// Front/back flip mid-clip would tear down the movie connection.
    static func canFlipCamera(isRecording: Bool, isFinishing: Bool) -> Bool {
        !isRecording && !isFinishing
    }

    /// Still flash never fires on a movie. Video mode uses the torch instead.
    static func usesTorchInsteadOfFlash(_ mode: MediaMode) -> Bool {
        mode == .video
    }

    /// Movie recording is not supported on the `.photo` session preset.
    static func usesHighSessionPreset(_ mode: MediaMode) -> Bool {
        mode == .video
    }

    /// Custom shutter cannot exceed one frame. `maxFrameDuration` is the
    /// active format's slowest frame (1/fps). Non-finite inputs fall back
    /// to that cap so a bad recipe never writes an illegal duration.
    static func clampShutterForVideo(_ seconds: Double, maxFrameDuration: Double) -> Double {
        let cap = (maxFrameDuration.isFinite && maxFrameDuration > 0) ? maxFrameDuration : (1.0 / 30.0)
        guard seconds.isFinite, seconds > 0 else { return cap }
        return min(seconds, cap)
    }

    /// True when a Creative Look should be baked into the recorded file.
    /// Preview LUT stays preview-only, matching still capture.
    static func shouldBakeLook(_ look: CreativeLook?) -> Bool {
        guard let look else { return false }
        return look.resolvedIntensity > 0 && CreativeLookCatalog.isKnown(look.id)
    }

    /// `0:07`, `1:05`, `12:03` — finder recording clock.
    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    /// Hardware / session levers that already live on the capture device, so
    /// they apply to the movie the same way they apply to the live finder.
    static let carriedLevers: [String] = [
        "exposure", "iso", "shutter", "ev", "whiteBalance", "focus",
        "zoom", "lens", "torch", "lowLightBoost", "videoHDR", "frameRate",
        "creativeLook",
    ]

    /// Still-only levers. Video mode leaves them unused rather than faking them.
    static let photoOnlyLevers: [String] = [
        "flash", "bracket", "maxPhotoDimensions", "photoQualityPrioritization",
    ]

    /// Recipe / Auto Optimize notes that stay guidance in both modes.
    static let guidanceOnlyLevers: [String] = [
        "aperture", "simulatedAperture", "previewLUT",
    ]
}
