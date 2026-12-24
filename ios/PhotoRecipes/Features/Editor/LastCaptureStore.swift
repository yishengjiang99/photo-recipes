import Foundation

/// Last still ProTune captured, kept on disk so Edit still works after relaunch.
/// A recording marks the latest capture as video; Edit stays photo-only.
struct LastCaptureStore {
    var directory: URL

    static let shared = LastCaptureStore(directory: LastCaptureStore.defaultDirectory)

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("ProTuneLastCapture", isDirectory: true)
    }

    private var stillURL: URL { directory.appendingPathComponent("last-still.jpg") }
    private var videoFlagURL: URL { directory.appendingPathComponent("latest-is-video") }

    func saveStill(_ jpeg: Data) {
        guard !jpeg.isEmpty else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? jpeg.write(to: stillURL, options: .atomic)
        try? FileManager.default.removeItem(at: videoFlagURL)
    }

    func markLatestVideo() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data([1]).write(to: videoFlagURL, options: .atomic)
    }

    func loadStill() -> Data? {
        guard let data = try? Data(contentsOf: stillURL), !data.isEmpty else { return nil }
        return data
    }

    var latestIsVideo: Bool {
        FileManager.default.fileExists(atPath: videoFlagURL.path)
    }

    /// Latest capture can open the photo editor only when it is a still we still have.
    func editableLatestStill() -> Data? {
        PostCaptureEditPolicy.canOpenPhotoEditor(latestCaptureIsVideo: latestIsVideo, jpeg: loadStill())
            ? loadStill()
            : nil
    }
}
