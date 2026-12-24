import Foundation

/// How the Edit tab decides what it can open. Videos never enter the photo editor.
enum EditorLaunchPolicy {
    enum LatestCapture: Equatable {
        case none
        case photo
        case video
    }

    static func latestCapture(latestIsVideo: Bool, still: Data?) -> LatestCapture {
        if latestIsVideo { return .video }
        if let still, !still.isEmpty { return .photo }
        return .none
    }

    static func canEditLatest(latestIsVideo: Bool, still: Data?) -> Bool {
        PostCaptureEditPolicy.canOpenPhotoEditor(latestCaptureIsVideo: latestIsVideo, jpeg: still)
    }
}
