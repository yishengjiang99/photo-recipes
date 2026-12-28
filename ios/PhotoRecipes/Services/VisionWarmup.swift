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
/// The set covers every stage of the first real `refreshNow` pass
/// (build 104, 2026-12-28: the first optimize still paid 19,660 ms of
/// inference *after* a 328 ms warmup, because the old set never touched
/// optical flow or the GPU-stats Metal pipeline):
///   1. classification (`VNClassifyImageRequest`)
///   2. subject detection (face / human / animal / saliency batch)
///   3. optical flow (`VNGenerateOpticalFlowRequest`)
///   4. GPU stats (`GPUStatsEngine.analyze` — Metal device + pipeline)
/// plus the padded-face retry and the optional Core ML scorer load.
///
/// Readiness is SPLIT. The gate — what the sensor and the first AO tap
/// wait on via `waitUntilReady` — covers every stage EXCEPT optical flow.
/// Flow's first use turned out to be the volatile multi-second outlier
/// (0.2–18.5 s across 2026-12-28 sessions; build 106: warmup 18,992 ms of
/// which flow was 18,474 ms, and the first tap waited 14,330 ms at the
/// gate), so gating on it merely relocated the stall from inside the
/// first run to in front of it. Flow now warms concurrently, off the
/// gate, and the live path skips its cold request while it is pending:
/// a first tap in that window scores with motion features absent — the
/// same encoding as a pass with no frame pair — and the motion floor
/// stays inert for that run. `VisionWarmupProgress` counts the gating
/// stages only; 100% means "ready to optimize".
///
/// Warmup performs the exact requests (same factories, revisions,
/// options, orientation, pixel format, and downsample sizes) on
/// IOSurface-backed buffers, off the main thread, without blocking camera
/// startup.
enum VisionWarmup {
    private static let log = Logger(subsystem: "com.ragnus.mvp", category: "VisionWarmup")
    private static let gate = VisionWarmupGate()
    /// Gate completion: the non-flow stages `waitUntilReady` waits on.
    private static let completion = VisionWarmupCompletion()
    /// Optical-flow completion, tracked separately — flow warms in the
    /// background and never holds the gate.
    private static let flowCompletion = VisionWarmupCompletion()
    private static let stateLock = NSLock()
    private static var lastReport: Report?
    private static var firstAONoted = false
    /// The flow stage's result once it lands (guarded by `stateLock`).
    private static var flowResult: RequestResult?
    /// Whether the gate report has been built, and whether it already
    /// contains the flow result (guarded by `stateLock`). Together they
    /// decide whether flow telemetry rides the `vision_warmup` event or
    /// the later `vision_warmup_flow` event — exactly one of them.
    private static var gateReportBuilt = false
    private static var flowIncludedInGateReport = false
    private static let queue = DispatchQueue(
        label: "photo-recipes.vision-warmup", qos: .userInitiated)
    private static let flowQueue = DispatchQueue(
        label: "photo-recipes.vision-warmup.flow", qos: .userInitiated)

    /// Kept for source compatibility with the previous 256 px constant.
    /// Live classification uses `SceneVisionPipeline.classifyAndSubjectsLongSide`.
    static let bufferSize = SceneVisionPipeline.opticalFlowLongSide

    /// Number of GATING warmup stages, in run order (classification,
    /// subjects, padded face, GPU-stats/CoreML tail). Optical flow is
    /// deliberately not a progress stage: it warms off the gate, so it
    /// must not hold the percent below 100. `VisionWarmupProgress`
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
        /// True when the report was built while the background optical-
        /// flow stage was still running: its duration is then reported
        /// by the later `vision_warmup_flow` event instead.
        var flowPending: Bool = false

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
            if flowPending { props["flow_pending"] = "1" }
            for result in requests {
                props["\(result.name)_ms"] = "\(result.durationMs)"
            }
            return props
        }

        /// Copy with the background optical-flow result merged in, at its
        /// historical position in the request order. Used when flow lands
        /// after the gate report was built, so the first-AO probe still
        /// sees the full request set. A report that already carries a
        /// flow result is returned unchanged.
        func includingFlowResult(_ flow: RequestResult) -> Report {
            guard flow.name == "optical_flow",
                  !requests.contains(where: { $0.name == flow.name })
            else { return self }
            var copy = self
            copy.requests.insert(flow, at: min(2, copy.requests.count))
            copy.flowPending = false
            return copy
        }
    }

    static var isFinished: Bool { completion.isFinished }

    /// Whether the background optical-flow stage has landed (successfully
    /// or not — a failed stage still means its first-use cost is spent).
    static var isFlowReady: Bool { flowCompletion.isFinished }

    /// True while a claimed warmup's optical-flow stage is still running.
    /// The live path checks this before performing flow inline: paying
    /// the cold request inside a tap (or on the sensor's serial vision
    /// queue) is exactly the stall the split gate exists to avoid. False
    /// when warmup was never claimed — a thermal skip at launch keeps the
    /// live path's pre-warmup behavior — and once the flow stage lands.
    static var opticalFlowWarmupPending: Bool {
        opticalFlowPending(
            warmupClaimed: gate.isClaimed,
            flowFinished: flowCompletion.isFinished)
    }

    /// Pure form of `opticalFlowWarmupPending`, for tests.
    static func opticalFlowPending(warmupClaimed: Bool, flowFinished: Bool) -> Bool {
        warmupClaimed && !flowFinished
    }

    /// Call at app launch and whenever the camera becomes active. No-ops
    /// after the first successful claim and while thermal state would skip
    /// classification. Never blocks the caller.
    static func warmUpIfNeeded() {
        guard VisionWarmupPolicy.shouldWarmUp(
            thermal: ProcessInfo.processInfo.thermalState) else { return }
        guard gate.claim() else { return }
        queue.async { run() }
    }

    /// Suspend until the GATING warmup stages finish (every stage except
    /// optical flow, which warms in the background and is not waited on).
    /// Starts warmup if it has not been kicked yet. Returns immediately
    /// when thermal policy skips warmup so a hot device cannot stall
    /// sensing or Auto Optimize.
    static func waitUntilReady() async {
        warmUpIfNeeded()
        if completion.isFinished { return }
        // Thermal skip never claims the gate and never marks finished —
        // waiting here would hang sensing on a hot device.
        if !gate.isClaimed { return }
        await completion.waitUntilFinished()
    }

    /// Pure prop builder for the first-AO warmup probe. Unit-tested.
    /// `waitedMs` is the GATE wait only; `flowReady` records whether the
    /// background optical-flow stage had landed for this run — a "0" run
    /// scored with motion features absent.
    static func autoOptimizeTelemetryProps(
        finishedBefore: Bool,
        waitedMs: Int,
        warmupFinished: Bool,
        flowReady: Bool,
        report: Report?
    ) -> [String: String] {
        var props: [String: String] = [
            "finished_before_ao": finishedBefore ? "1" : "0",
            "waited_ms": "\(waitedMs)",
            "warmup_finished": warmupFinished ? "1" : "0",
            "flow_ready": flowReady ? "1" : "0",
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
            flowReady: flowCompletion.isFinished,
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
            // Flow will never run in this process: mark it landed so the
            // live path keeps its pre-warmup behavior (paying first use
            // itself) instead of skipping flow forever.
            flowCompletion.markFinished()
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

        // Optical flow warms OFF the gate, concurrently with the gating
        // sequence below: its first use is the volatile multi-second
        // stage, and waiting for it here is what stalled the first tap.
        // It is recorded whenever it lands (`recordFlowResult`).
        flowQueue.async {
            let result = perform("optical_flow", on: tiny) {
                let request = SceneVisionPipeline.makeOpticalFlowRequest(targetedCVPixelBuffer: tinyB)
                try SceneVisionPipeline.pixelBufferHandler(tiny).perform([request])
            }
            recordFlowResult(
                result,
                totalDurationMs: Int(Date().timeIntervalSince(started) * 1000))
        }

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

        results.append(perform("padded_face", on: small) {
            // Exact close-up retry path: padded CIImage + face rectangles.
            _ = PaddedFaceRetry.detect(pixelBuffer: small)
        })
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        results.append(warmGPUStats(source))
        results.append(warmCoreMLIfBundled())
        Task { @MainActor in VisionWarmupProgress.shared.advanceStage() }

        // Fold flow into the gate report if it beat the gate; otherwise
        // the report says so and `recordFlowResult` reports it separately
        // when it lands. The lock makes the hand-off exactly-once.
        var flowPending = false
        stateLock.lock()
        if let landed = flowResult {
            results.insert(landed, at: min(2, results.count))
            flowIncludedInGateReport = true
        } else {
            flowPending = true
        }
        gateReportBuilt = true
        stateLock.unlock()

        let durationMs = Int(Date().timeIntervalSince(started) * 1000)
        let report = Report(
            durationMs: durationMs,
            requests: results,
            ioSurface: ioSurface,
            classifyLongSide: max(CVPixelBufferGetWidth(small), CVPixelBufferGetHeight(small)),
            flowLongSide: max(CVPixelBufferGetWidth(tiny), CVPixelBufferGetHeight(tiny)),
            pixelFormat: "32BGRA",
            revisions: SceneVisionPipeline.revisionSummary(),
            flowPending: flowPending
        )
        log.debug("vision warmup finished in \(durationMs, privacy: .public) ms requests=\(report.warmedNames, privacy: .public)")
        finish(report: report)
        Task { @MainActor in
            Analytics.shared.track("vision_warmup", props: report.telemetryProps())
        }
    }

    /// The background optical-flow stage landed. Always records the
    /// result and releases flow waiters. Telemetry: if the gate report
    /// was already built without it, merge the result into the stored
    /// report (so the first-AO probe sees the full set) and report the
    /// stage on its own `vision_warmup_flow` event; if the gate report
    /// has not been built yet, `run()` folds the result into it instead.
    private static func recordFlowResult(_ result: RequestResult, totalDurationMs: Int) {
        var reportSeparately = false
        stateLock.lock()
        flowResult = result
        if gateReportBuilt && !flowIncludedInGateReport {
            reportSeparately = true
            if let report = lastReport {
                lastReport = report.includingFlowResult(result)
            }
        }
        stateLock.unlock()
        flowCompletion.markFinished()
        guard reportSeparately else { return }
        var props: [String: String] = [
            "optical_flow_ms": "\(result.durationMs)",
            "duration_ms": "\(totalDurationMs)",
        ]
        if !result.ok { props["failed"] = result.name }
        Task { @MainActor in
            Analytics.shared.track("vision_warmup_flow", props: props)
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
/// it reaches 100 when the GATING set is done: 100% means "ready to
/// optimize". Optical flow is not a stage here — it warms in the
/// background off the gate, so it never holds the percent down. No
/// smoothing, no estimates: a stage that takes 15 s holds the percent
/// still rather than lying.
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
