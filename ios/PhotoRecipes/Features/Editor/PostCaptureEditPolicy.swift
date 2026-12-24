import Foundation

/// The post-capture chat editor opens a still. A recording's finder thumbnail is not a photo.
enum PostCaptureEditPolicy {
    static func canOpenPhotoEditor(latestCaptureIsVideo: Bool, jpeg: Data?) -> Bool {
        guard !latestCaptureIsVideo, let jpeg, !jpeg.isEmpty else { return false }
        return true
    }
}
