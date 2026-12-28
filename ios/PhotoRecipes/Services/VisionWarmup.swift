import Combine
import CoreVideo
import Foundation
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

    var isClaimed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return claimed
    }
}

/// Process-wide "warmup finished" flag plus async waiters. Extracted so
/// unit tests can cover the wait/finish contract without running Vision.
final class VisionWarmupCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var finished = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return finished
    }

    func markFinished() {
        lock.lock()
        finished = true
        let pending = waiters
        waiters.removeAll()
        lock.unlock()
        for waiter in pending { waiter.resume() }
    }

    func waitUntilFinished() async {
        if isFinished { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            lock.lock()
            if finished {
                lock.unlock()
                cont.resume()
            } else {
                waiters.append(cont)
                lock.unlock()
            }
        }
    }
}

/// One-time, per-process warmup of every Vision request the scene pipeline
/// runs on the first Auto Optimize tap.
///
/// Builds 100–102 warmed `VNClassifyImageRequest` plus the subject batch on
/// a malloc-backed 256×256 buffer. Production telemetry then showed
/// `vision_warmup` finishing in 137–412 ms while the first AO
/// `stage_inference_ms` still spiked to 13.9–20.6 s. That gap is a request
/// path mismatch, not thermal throttling:
/// - live classification and subjects run on a 768 px downsample of an
///   IOSurface-backed 32BGRA camera frame, not 256 px malloc memory
/// - tap-time `refreshNow` also runs `VNGenerateOpticalFlowRequest` at 256
/// - a faceless frame takes the `PaddedFaceRetry` `CIImage` handler path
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
/// Warmup now performs those exact requests (same factories, revisions,
/// options, orientation, pixel format, and downsample sizes) on
/// IOSurface-backed buffers, off the main thread, without blocking camera
/// startup. The sensor and the first AO inference wait for warmup so the
/// compile cannot land inside `stage_inference_ms`. The padded-face retry
/// and optional Core ML scorer load still run before warmup is marked
/// finished, so a first tap finds those paths warm as well.
enum VisionWarmup {
    private static let log = Logger(subsystem: "com.ragnus.mvp", category: "VisionWarmup")
    private static let gate = VisionWarmupGate()
    private static let completion = VisionWarmupCompletion()
    private static let stateLock = NSLock()
    private static var lastReport: Report?
    private static var firstAONoted = false
    private static let queue = DispatchQueue(
        label: "photo-recipes.vision-warmup", qos: .userInitiated)

    /// Kept for source compatibility with the previous 256 px constant.
    /// Live classification uses `SceneVisionPipeline.classifyAndSubjectsLongSide`.
    static let bufferSize = SceneVisionPipeline.opticalFlowLongSide

    /// Number of warmup stages, in run order. `VisionWarmupProgress`
    /// derives its percent from this count.
    static let stageCount = 4

    struct RequestResult: Equatable {
        var name: String
        var ok: Bool
        var durationMs: Int
    }

    struct Report: Equatable {
        var durationMs: Int
        var requests: [RequestResult]
        var ioSurface: Bool
        var classifyLongSide: Int
        var flowLongSide: Int
        var pixelFormat: String
        var revisions: String

        var warmedNames: String {
            requests.filter(\.ok).map(\.name).joined(separator: ",")
        }

        var failedNames: String {
            requests.filter { !$0.ok }.map(\.name).joined(separator: ",")
        }

        func telemetryProps() -> [String: String] {
            var props: [String: String] = [
                "duration_ms": "\(durationMs)",
                "requests": warmedNames,
                "classify_long_side": "\(classifyLongSide)",
                "flow_long_side": "\(flowLongSide)",
                "pixel_format": pixelFormat,
                "iosurface": ioSurface ? "1" : "0",
                "revisions": revisions,
                "orientation": "up",
            ]
            if !failedNames.isEmpty { props["failed"] = failedNames }
            for result in requests {
                props["\(result.name)_ms"] = "\(result.durationMs)"
            }
            return props
        }
    }

    static var isFinished: Bool { completion.isFinished }

    /// Call at app launch and whenever the camera becomes active. No-ops
    /// after the first successful claim and while thermal state would skip
    /// classification. Never blocks the caller.
    static func warmUpIfNeeded() {
        guard VisionWarmupPolicy.shouldWarmUp(
            thermal: ProcessInfo.processInfo.thermalState) else { return }
        guard gate.claim() else { return }
        queue.async { run() }
    }

    /// Suspend until warmup finishes. Starts warmup if it has not been
    /// kicked yet. Returns immediately when thermal policy skips warmup so
    /// a hot device cannot stall sensing or Auto Optimize.
    static func waitUntilReady() async {
        warmUpIfNeeded()
        if completion.isFinished { return }
        // Thermal skip never claims the gate and never marks finished —
        // waiting here would hang sensing on a hot device.
        if !gate.isClaimed { return }
        await completion.waitUntilFinished()
    }

    /// Pure prop builder for the first-AO warmup probe. Unit-tested.
    static func autoOptimizeTelemetryProps(
        finishedBefore: Bool,
        waitedMs: Int,
        warmupFinished: Bool,
        report: Report?
    ) -> [String: String] {
        var props: [String: String] = [
            "finished_before_ao": finishedBefore ? "1" : "0",
            "waited_ms": "\(waitedMs)",
            "warmup_finished": warmupFinished ? "1" : "0",
        ]
        if let report {
            props["warmup_duration_ms"] = "\(report.durationMs)"
            props["requests"] = report.warmedNames
            props["revisions"] = report.revisions
        }
        return props
    }

    /// First Auto Optimize inference of the process: record whether warmup
    /// had already finished, and how long the inference stage waited.
    static func firstAutoOptimizeTelemetry(finishedBefore: Bool, waitedMs: Int) -> [String: String]? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !firstAONoted else { return nil }
        firstAONoted = true
        return autoOptimizeTelemetryProps(
            finishedBefore: finishedBefore,
            waitedMs: waitedMs,
            warmupFinished: completion.isFinished,
            report: lastReport
        )
    }

    /// Test seam: last completed warmup report, if any.
    static var lastReportForTests: Report? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return lastReport
    }

    private static func run() {
        let started = Date()
        var results: [RequestResult] = []
        var ioSurface = false
        Task { @MainActor in VisionWarmupProgress.shared.begin() }

        guard let source = SceneVisionBuffer.makeBGRA(
            width: SceneVisionPipeline.warmupSourceWidth,
            height: SceneVisionPipeline.warmupSourceHeight
        ) else {
            log.error("warmup skipped: could not allocate synthetic buffer")
            Task { @MainActor in VisionWarmupProgress.shared.finish() }
            finish(report: nil)
            return
        }
        ioSurface = SceneVisionBuffer.isIOSurfaceBacked(source)

        let small = FrameDownsampler.downsample(
            source, maxLongSide: SceneVisionPipeline.classifyAndSubjectsLongSide) ?? source
        let tiny = FrameDownsampler.downsample(
            source, maxLongSide: SceneVisionPipeline.opticalFlowLongSide) ?? source
        // Second flow frame: same size, different fill, matching extract's
        // two-buffer `VNGenerateOpticalFlowRequest` shape.
        let sourceB = SceneVisionBuffer.makeBGRA(
            width: SceneVisionPipeline.warmupSourceWidth,
            height: SceneVisionPipeline.warmupSourceHeight,
            fill: 0x40
        ) ?? source
        let tinyB = FrameDownsampler.downsample(
            sourceB, maxLongSide: SceneVisionPipeline.opticalFlowLongSide) ?? tiny

        results.append(perform("classify", on: small) {
            try SceneVisionPipeline.pixelBufferHandler(small)
                .perform([SceneVisionPipeline.makeClassifyRequest()])
        })
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        results.append(perform("subjects", on: small) {
            let reqs = SceneVisionPipeline.subjectRequests()
            try SceneVisionPipeline.pixelBufferHandler(small)
                .perform([reqs.face, reqs.human, reqs.animal, reqs.saliency])
        })
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        results.append(perform("optical_flow", on: tiny) {
            let request = SceneVisionPipeline.makeOpticalFlowRequest(targetedCVPixelBuffer: tinyB)
            try SceneVisionPipeline.pixelBufferHandler(tiny).perform([request])
        })
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        results.append(perform("padded_face", on: small) {
            // Exact close-up retry path: padded CIImage + face rectangles.
            _ = PaddedFaceRetry.detect(pixelBuffer: small)
        })

        results.append(warmGPUStats(source))
        results.append(warmCoreMLIfBundled())
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        let durationMs = Int(Date().timeIntervalSince(started) * 1000)
        let report = Report(
            durationMs: durationMs,
            requests: results,
            ioSurface: ioSurface,
            classifyLongSide: max(CVPixelBufferGetWidth(small), CVPixelBufferGetHeight(small)),
            flowLongSide: max(CVPixelBufferGetWidth(tiny), CVPixelBufferGetHeight(tiny)),
            pixelFormat: "32BGRA",
            revisions: SceneVisionPipeline.revisionSummary()
        )
        log.debug("vision warmup finished in \(durationMs, privacy: .public) ms requests=\(report.warmedNames, privacy: .public)")
        finish(report: report)
        Task { @MainActor in
            Analytics.shared.track("vision_warmup", props: report.telemetryProps())
        }
    }

    private static func perform(_ name: String, on buffer: CVPixelBuffer, body: () throws -> Void) -> RequestResult {
        let started = Date()
        do {
            try body()
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            return RequestResult(name: name, ok: true, durationMs: ms)
        } catch {
            let ms = Int(Date().timeIntervalSince(started) * 1000)
            log.error("\(name, privacy: .public) warmup failed: \(error.localizedDescription, privacy: .public)")
            _ = buffer
            return RequestResult(name: name, ok: false, durationMs: ms)
        }
    }

    /// `refreshNow` awaits `GPUStatsEngine.analyze` inside the inference
    /// stage. First Metal pipeline setup belongs in warmup, not the tap.
    private static func warmGPUStats(_ buffer: CVPixelBuffer) -> RequestResult {
        let started = Date()
        let box = GPUWarmupBox()
        let sem = DispatchSemaphore(value: 0)
        Task {
            box.ok = await GPUStatsEngine.shared.analyze(buffer) != nil
            sem.signal()
        }
        sem.wait()
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        return RequestResult(name: "gpu_stats", ok: box.ok, durationMs: ms)
    }

    /// No trained recipe model ships today (`coreMLModelBundled` is false),
    /// but if one is added the first `MLModel` load must not land on tap.
    private static func warmCoreMLIfBundled() -> RequestResult {
        let started = Date()
        guard AutoOptimizeController.coreMLModelBundled() else {
            return RequestResult(name: "coreml_scorer", ok: true, durationMs: 0)
        }
        _ = CoreMLRecipeScorer()
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        return RequestResult(name: "coreml_scorer", ok: true, durationMs: ms)
    }

    private static func finish(report: Report?) {
        if let report {
            stateLock.lock()
            lastReport = report
            stateLock.unlock()
        }
        completion.markFinished()
    }
}

/// Heap box so the GPU warmup Task can publish a result across the semaphore.
private final class GPUWarmupBox: @unchecked Sendable {
    var ok = false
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
