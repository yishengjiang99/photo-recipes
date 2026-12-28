import Foundation
import Combine
import CoreVideo
import Vision
import os.log

/// Whether the Vision classifier should be warmed for a given thermal
/// state. Pure policy, derived from the sensor's own cadence so the two can
/// never drift: `SceneSensor.cadence` skips Vision classification at
/// `.serious` (halved rate, no classification) and `.critical` (sensing
/// paused), so warming the model in those states would spend heat on a
/// stage the pipeline will not run.
enum VisionWarmupPolicy {
    static func shouldWarmUp(thermal: ProcessInfo.ThermalState) -> Bool {
        SceneSensor.cadence(for: thermal).includeClassification
    }
}

/// Exactly-once claim for the warmup, safe to call from any thread.
/// A thermal skip does NOT consume the claim (the check happens before
/// `claim()`), so a launch on a hot device can still warm up on a later
/// camera activation once it has cooled.
final class VisionWarmupGate {
    private let lock = NSLock()
    private var claimed = false

    /// Returns `true` exactly once per instance; `false` forever after.
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !claimed else { return false }
        claimed = true
        return true
    }
}

/// One-time, per-process warmup of every first-use cost the scene
/// pipeline depends on, kicked off when the camera first becomes active.
///
/// Why: the first `VNClassifyImageRequest` perform in a process pays the
/// one-time Vision model load/compile — measured in production telemetry
/// (build 99, 2026-12-26) at 6,280 ms inside the first Auto Optimize run's
/// inference stage, vs 22 ms for the same stage once warm. Paying that cost
/// on a background queue at camera start, on a synthetic buffer whose
/// results are discarded, moves it out of the tap-to-applied path.
///
/// The set covers all four stages of the first real `refreshNow` pass, in
/// the order the pass runs them (build 104, 2026-12-28: the first optimize
/// still paid 19,660 ms of inference *after* a 328 ms warmup, because the
/// old set never touched optical flow or the GPU-stats Metal pipeline):
///   1. classification (`VNClassifyImageRequest`)
///   2. subject detection (face / human / animal / saliency batch)
///   3. optical flow (`VNGenerateOpticalFlowRequest`)
///   4. GPU stats (`GPUStatsEngine.analyze` — Metal device + pipeline)
/// `VisionWarmupProgress` counts these stages; 100% means every one is
/// done, so the first optimize has no first-use cost left to pay.
///
/// Fire-and-forget: runs off the main thread, never blocks the first frame
/// or the shutter, and swallows every failure (log only) — a failed warmup
/// leaves the app exactly as fast as it was before this existed.
enum VisionWarmup {
    private static let log = Logger(subsystem: "com.ragnus.mvp", category: "VisionWarmup")
    private static let gate = VisionWarmupGate()
    private static let queue = DispatchQueue(
        label: "photo-recipes.vision-warmup", qos: .userInitiated)

    /// Size of the synthetic buffer. Matches the pipeline's own "tiny"
    /// downsample (256 px long side) — large enough for every request the
    /// extractor runs, trivial to allocate. Content is irrelevant: the
    /// point is the model load, not the results.
    static let bufferSize = 256

    /// Number of warmup stages, in run order. `VisionWarmupProgress`
    /// derives its percent from this count.
    static let stageCount = 4

    /// Call whenever the camera becomes active. No-ops after the first
    /// successful claim and while thermal state would skip classification.
    static func warmUpIfNeeded() {
        guard VisionWarmupPolicy.shouldWarmUp(
            thermal: ProcessInfo.processInfo.thermalState) else { return }
        guard gate.claim() else { return }
        queue.async { run() }
    }

    private static func elapsedMs(since start: UInt64) -> Int {
        Int((DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000)
    }

    private static func run() {
        let started = Date()
        Task { @MainActor in VisionWarmupProgress.shared.begin() }
        guard let buffer = makeSyntheticBuffer() else {
            log.error("warmup skipped: could not allocate synthetic buffer")
            Task { @MainActor in VisionWarmupProgress.shared.finish() }
            return
        }
        var stageMs: [String: Int] = [:]

        // Stage 1 — classification: the measured cold cost, the exact
        // request and handler shape `SceneFeatureExtractor.extract`
        // performs.
        let classificationStart = DispatchTime.now().uptimeNanoseconds
        do {
            let request = VNClassifyImageRequest()
            try VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
                .perform([request])
        } catch {
            log.error("classification warmup failed: \(error.localizedDescription, privacy: .public)")
        }
        stageMs["classification_ms"] = elapsedMs(since: classificationStart)
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        // Stage 2 — the subject-detection batch runs in the same
        // extraction pass and shares the same first-use model-load
        // structure; warming it here costs one extra perform on a 256 px
        // buffer and keeps the whole Vision surface of the pass warm.
        // Independent do/catch, mirroring the extractor, so one failure
        // cannot mask the other.
        let subjectStart = DispatchTime.now().uptimeNanoseconds
        do {
            let handler = VNImageRequestHandler(cvPixelBuffer: buffer, orientation: .up, options: [:])
            try handler.perform([
                VNDetectFaceRectanglesRequest(),
                VNDetectHumanRectanglesRequest(),
                VNRecognizeAnimalsRequest(),
                VNGenerateObjectnessBasedSaliencyImageRequest(),
            ])
        } catch {
            log.error("subject-detection warmup failed: \(error.localizedDescription, privacy: .public)")
        }
        stageMs["subject_detection_ms"] = elapsedMs(since: subjectStart)
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        // Stage 3 — optical flow. Mirrors `SceneFeatureExtractor`'s
        // computeMotion shape exactly: the request targets the "current"
        // buffer and the handler runs on the "previous" one. Two buffers
        // (identical gray content → zero flow) pay the request's first-use
        // model/ANE setup, which the old warmup never touched.
        if let previous = makeSyntheticBuffer() {
            let flowStart = DispatchTime.now().uptimeNanoseconds
            do {
                let request = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: buffer)
                try VNImageRequestHandler(cvPixelBuffer: previous, orientation: .up, options: [:])
                    .perform([request])
            } catch {
                log.error("optical-flow warmup failed: \(error.localizedDescription, privacy: .public)")
            }
            stageMs["optical_flow_ms"] = elapsedMs(since: flowStart)
        }
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        // Stage 4 — GPU stats. `analyze` is async (the Metal path suspends
        // on the GPU completion continuation), so the warmup finishes in a
        // task; the telemetry event fires from there so `duration_ms`
        // covers the whole extended set. One analyze on the synthetic
        // buffer pays the Metal device + pipeline first-use cost.
        let stagesBeforeGPU = stageMs
        Task {
            let gpuStart = DispatchTime.now().uptimeNanoseconds
            _ = await GPUStatsEngine.shared.analyze(buffer)
            var allStageMs = stagesBeforeGPU
            allStageMs["gpu_stats_ms"] = elapsedMs(since: gpuStart)
            Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }
            finish(started: started, stageMs: allStageMs)
        }
    }

    private static func finish(started: Date, stageMs: [String: Int]) {
        let durationMs = Int(Date().timeIntervalSince(started) * 1000)
        log.debug("vision warmup finished in \(durationMs, privacy: .public) ms")
        var props: [String: String] = ["duration_ms": "\(durationMs)"]
        for (key, ms) in stageMs { props[key] = "\(ms)" }
        Task { @MainActor in
            Analytics.shared.track("vision_warmup", props: props)
        }
    }

    /// A mid-gray 32BGRA buffer. Gray rather than zeroed black so the
    /// requests see a non-degenerate image; the pixel values are never read.
    private static func makeSyntheticBuffer() -> CVPixelBuffer? {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault, bufferSize, bufferSize,
            kCVPixelFormatType_32BGRA, nil, &pixelBuffer)
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        memset(base, 0x7F, bytesPerRow * bufferSize)
        return buffer
    }
}

// MARK: - Progress

/// Pure stage accounting for the warmup. The percent is completed stages
/// over total stages — it only moves when a stage actually finishes, and
/// it can only reach 100 once every stage of the extended set (including
/// optical flow and GPU stats) is done. No smoothing, no estimates: a
/// stage that takes 15 s holds the percent still rather than lying.
struct WarmupProgressState: Equatable {
    let totalStages: Int
    private(set) var completedStages = 0
    private(set) var isWarming = false

    init(totalStages: Int) {
        self.totalStages = max(0, totalStages)
    }

    var isComplete: Bool {
        totalStages > 0 && completedStages >= totalStages
    }

    var percentComplete: Int {
        guard totalStages > 0 else { return 100 }
        return min(100, completedStages * 100 / totalStages)
    }

    mutating func begin() {
        completedStages = 0
        isWarming = true
    }

    mutating func advanceStage() {
        guard isWarming else { return }
        completedStages = min(totalStages, completedStages + 1)
        if isComplete { isWarming = false }
    }

    /// Abort path (e.g. the synthetic buffer could not be allocated):
    /// stop showing progress. The warmup gate is already claimed, so this
    /// process will not warm up — the indicator must not hang.
    mutating func finish() {
        completedStages = totalStages
        isWarming = false
    }
}

/// Published warmup progress for the camera UI (same observation pattern
/// as `AOBracketCapture`: a `@MainActor` ObservableObject singleton the
/// view observes directly). Mutated only from `VisionWarmup`, via
/// main-actor hops off the warmup queue.
@MainActor
final class VisionWarmupProgress: ObservableObject {
    static let shared = VisionWarmupProgress()

    @Published private(set) var state = WarmupProgressState(
        totalStages: VisionWarmup.stageCount)

    func begin() { state.begin() }
    func advanceStage() { state.advanceStage() }
    func finish() { state.finish() }
}
