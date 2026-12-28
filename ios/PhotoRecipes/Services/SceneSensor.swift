import Foundation
import CoreGraphics
import CoreImage
import CoreVideo
import CoreMedia
import UIKit
import os.log

/// Per-source timestamps for the multi-rate perception pipeline. Ages are
/// derived at read time so diagnostics stay cheap (no extra Vision work).
struct PerceptionFreshness: Equatable {
    var motionAt: Date?
    var classificationAt: Date?
    var subjectAt: Date?
    var gpuStatsAt: Date?
    var meteringAt: Date?
    var poseAt: Date?
    /// Last 1 Hz (or tap-time refresh) semantic/GPU snapshot.
    var snapshotAt: Date?

    func age(of timestamp: Date?, at now: Date) -> TimeInterval {
        guard let timestamp else { return .infinity }
        return now.timeIntervalSince(timestamp)
    }

    /// Oldest of the ~1 Hz sources that feed recipe scoring. Motion, metering
    /// and pose are overlaid live at tap, so they do not drive this age.
    /// Missing classification is treated as infinitely stale so a thermal
    /// `.serious` session that never classified still refreshes on tap.
    /// Missing GPU timestamps fall back to the snapshot (probe-JPEG path
    /// uses the CPU histogram).
    func slowSourceAge(at now: Date) -> TimeInterval {
        guard snapshotAt != nil else { return .infinity }
        let classification = age(of: classificationAt, at: now)
        let subject = subjectAt == nil ? age(of: snapshotAt, at: now) : age(of: subjectAt, at: now)
        let gpu = gpuStatsAt == nil ? age(of: snapshotAt, at: now) : age(of: gpuStatsAt, at: now)
        return max(classification, subject, gpu, age(of: snapshotAt, at: now))
    }
}

/// What the sensor hands to Auto Optimize on tap.
struct SceneSnapshot {
    var features: SceneFeatures
    /// Seconds since the oldest ~1 Hz scoring source was updated. The
    /// controller refreshes when this exceeds 1 s. Motion / metering / pose
    /// are overlaid live, so they are not part of this age.
    var age: TimeInterval
    /// When the snapshot's frame was analyzed. The controller requires this
    /// to postdate AE convergence — frames exposed under a previous run's
    /// custom exposure would anchor `E_auto` to the wrong light level.
    /// Defaults to the distant past (conservative: forces a refresh).
    var frameAt: Date = .distantPast
    /// Per-source timestamps for diagnostics and tests.
    var freshness: PerceptionFreshness = PerceptionFreshness()

    /// True when this snapshot's frame predates AE convergence — the caller
    /// should `refreshNow` instead of scoring from it.
    func predatesConvergence(_ convergedAt: Date) -> Bool {
        frameAt <= convergedAt
    }
}

/// Pure tap-time assembly: overlay live 5 Hz / metering / pose signals and
/// decide the age Auto Optimize uses for its >1 s refresh gate.
enum SceneSnapshotAssembler {
    /// Matches `AutoOptimizeController` / CameraView (`age > 1.0`).
    static let controllerRefreshAge: TimeInterval = 1.0
    /// Moving subjects change labels faster than the 1 Hz classifier. When
    /// semantic age exceeds this, report age above the controller gate so
    /// tap-time `refreshNow` runs without raising the idle Vision rate.
    static let movingSubjectSemanticAge: TimeInterval = 0.4
    /// Same threshold `SceneChipText` uses for "moving subject".
    static let movingSubjectSpeedPxPerSec: Float = 250

    static func overlayLiveSignals(
        features: SceneFeatures,
        motion: MotionFeatures?,
        metering: MeteringSample?,
        pose: (elevationDegrees: Double, handShakeRadPerSec: Double)?
    ) -> SceneFeatures {
        var out = features
        if let motion { out.applyMotion(motion) }
        if let metering { out.applyMetering(metering) }
        if let pose {
            out.applyPose(
                elevationDegrees: pose.elevationDegrees,
                handShakeRadPerSec: pose.handShakeRadPerSec
            )
        }
        return out
    }

    static func isMovingSubject(_ features: SceneFeatures) -> Bool {
        features.subjectRelativeSpeedPxPerSec > movingSubjectSpeedPxPerSec
            || features.subjectSpeedPxPerSec > movingSubjectSpeedPxPerSec
            || features.isCameraPanning
    }

    /// Age reported to Auto Optimize. Inflated above 1 s when a moving
    /// subject is paired with semantic labels older than 0.4 s, so the
    /// existing tap-time refresh picks up a fresh classification without
    /// running Vision faster in the idle loop.
    static func reportedAge(
        slowAge: TimeInterval,
        classificationAge: TimeInterval,
        features: SceneFeatures
    ) -> TimeInterval {
        if slowAge.isInfinite { return slowAge }
        if isMovingSubject(features), classificationAge > movingSubjectSemanticAge {
            return max(slowAge, controllerRefreshAge + 0.01)
        }
        return slowAge
    }
}

/// Hysteresis for semantic groups so labels don't flicker frame to frame:
/// a group becomes active at confidence ≥ 0.5 and stays active until it
/// drops below 0.35.
///
/// Train/serve contract: logged `feature_vector` rows and live scoring both
/// read `semanticGroups` *after* this filter. The filter is frame-history
/// dependent — a 0.40 observation is off on a cold start and on after the
/// group has already entered — so every scoring path (1 Hz tick, tap-time
/// `refreshNow`, probe fallback) must share one instance, and that instance
/// must reset when consecutive-frame history is broken.
struct SemanticHysteresis {
    static let enterThreshold: Float = 0.5
    static let exitThreshold: Float = 0.35

    private(set) var active = Set<SemanticGroup>()

    mutating func reset() {
        active.removeAll()
    }

    mutating func filter(_ groups: [SemanticGroup: Float]) -> [SemanticGroup: Float] {
        var out: [SemanticGroup: Float] = [:]
        for group in SemanticGroup.allCases {
            let conf = groups[group] ?? 0
            let wasActive = active.contains(group)
            let isActive = wasActive ? conf >= Self.exitThreshold : conf >= Self.enterThreshold
            if isActive {
                active.insert(group)
                out[group] = conf
            } else {
                active.remove(group)
            }
        }
        return out
    }
}

/// Per-stage wall times of one `SceneSensor.refreshNow` pass — the
/// breakdown of Auto Optimize's inference stage. Assembled from the
/// extractor's `SceneExtractionTimingSink` plus the GPU-stats analyze the
/// sensor times itself. A nil stage did not run in that pass (probe
/// fallback has no GPU stats; a first frame has no optical-flow pair).
struct InferenceStageTimings: Equatable, Sendable {
    var classificationMs: Int?
    var subjectDetectionMs: Int?
    var opticalFlowMs: Int?
    var gpuStatsMs: Int?

    init(
        classificationMs: Int? = nil,
        subjectDetectionMs: Int? = nil,
        opticalFlowMs: Int? = nil,
        gpuStatsMs: Int? = nil
    ) {
        self.classificationMs = classificationMs
        self.subjectDetectionMs = subjectDetectionMs
        self.opticalFlowMs = opticalFlowMs
        self.gpuStatsMs = gpuStatsMs
    }

    init(sink: SceneExtractionTimingSink, gpuStatsMs: Int?) {
        self.init(
            classificationMs: sink.classificationMs,
            subjectDetectionMs: sink.subjectDetectionMs,
            opticalFlowMs: sink.opticalFlowMs,
            gpuStatsMs: gpuStatsMs)
    }
}

/// Continuous on-device scene sensing, fed by the camera's video data output
/// delegate. No network, no pixels leave the device.
///
/// Cadences:
/// - every frame: stash the latest pixel buffer + timestamp (cheap).
/// - ~5 Hz: optical flow on the newest frame pair; exponential moving average
///   of the motion features. `current()` overlays this EMA so tap-time
///   scoring is not frozen at the last 1 Hz merge.
/// - ~1 Hz: classification, subject detection, saliency, histogram; EMAs with
///   hysteresis on semantic groups (enter at 0.5, exit at 0.35) so labels
///   don't flicker.
///
/// Behavior:
/// - Pauses when the camera tab isn't visible (`setVisible`).
/// - Thermal policy (`cadence(for:)`): `.fair` keeps motion sensing at FULL
///   rate (subject/background speed drive the blur-moving-subjects and
///   panning-sharp-subject shutter choices); `.serious` halves both rates
///   and skips Vision classification (motion + GPU stats keep running);
///   `.critical` pauses everything until the device cools — AO falls back
///   to rules + system auto.
/// - Vision runs on a dedicated serial queue at `.userInitiated`; the capture
///   queue is never blocked.
actor SceneSensor {
    static let shared = SceneSensor()

    private let log = Logger(subsystem: "com.ragnus.mvp", category: "SceneSensor")
    /// Dedicated serial Vision queue — never the capture queue.
    private let visionQueue = DispatchQueue(label: "photo-recipes.scene-sensor.vision", qos: .userInitiated)

    private var latest: (buffer: CVPixelBuffer, timestamp: CMTime)?
    private var previousForFlow: (buffer: CVPixelBuffer, timestamp: CMTime)?
    private var motionEMA = MotionFeatures(subjectSpeedPxPerSec: 0, backgroundSpeedPxPerSec: 0, subjectRelativeSpeedPxPerSec: 0)
    private var motionEMAReady = false
    private var slowFeatures: SceneFeatures?
    private var slowFeaturesAt: Date?
    private var subjectBoxForFlow: NormalizedBox?

    private var metering: MeteringSample?
    private var meteringAt: Date?
    private var pose: (elevationDegrees: Double, handShakeRadPerSec: Double) = (0, 0)
    private var poseAt: Date?
    private var motionAt: Date?
    private var classificationAt: Date?
    private var subjectAt: Date?
    private var gpuStatsAt: Date?

    private var hysteresis = SemanticHysteresis()
    /// Stage timings of the most recent `refreshNow` pass (nil until the
    /// first one, and reset at the start of every pass so a failed refresh
    /// never leaves a previous pass's timings behind to be misattributed).
    private(set) var lastRefreshStageTimings: InferenceStageTimings?
    private var running = false
    private var visible = false
    private var loopTask: Task<Void, Never>?
    private var lastMotionRun = Date.distantPast
    private var lastSlowRun = Date.distantPast
    /// Async probe-JPEG provider (wired by the camera view) for the
    /// no-video-frames fallback in `refreshNow`.
    private var probeProvider: (() async throws -> Data)?

    /// Wire the probe-frame source once (e.g. `session.captureProbeFrame`).
    func setProbeProvider(_ provider: @escaping () async throws -> Data) {
        probeProvider = provider
    }

    // MARK: - Ingest (called from the video delegate via CameraSession.frameConsumer)

    /// Stash the newest frame. Cheap — just retains the buffer.
    func ingestFrame(_ buffer: CVPixelBuffer, at timestamp: CMTime) {
        latest = (buffer, timestamp)
    }

    // MARK: - Context (pushed by the controller; used by the 1 Hz pass)

    func updateMetering(_ sample: MeteringSample) {
        metering = sample
        meteringAt = Date()
    }

    func updatePose(elevationDegrees: Double, handShakeRadPerSec: Double) {
        pose = (elevationDegrees, handShakeRadPerSec)
        poseAt = Date()
    }

    // MARK: - Lifecycle

    func setVisible(_ visible: Bool) {
        let wasVisible = self.visible
        self.visible = visible
        if visible {
            // Consecutive-frame hysteresis is invalid after a pause: the
            // viewfinder may now point at a different scene.
            if !wasVisible { hysteresis.reset() }
            ensureLoop()
        } else {
            stopLoop()
        }
    }

    func start() {
        running = true
        ensureLoop()
    }

    func stop() {
        running = false
        stopLoop()
        resetPerceptionState()
        latest = nil
        previousForFlow = nil
    }

    /// Cold-start the multi-rate state so the next session's first
    /// classification is not filtered with a previous scene's active set.
    private func resetPerceptionState() {
        hysteresis.reset()
        lastRefreshStageTimings = nil
        slowFeatures = nil
        slowFeaturesAt = nil
        motionEMA = MotionFeatures(subjectSpeedPxPerSec: 0, backgroundSpeedPxPerSec: 0, subjectRelativeSpeedPxPerSec: 0)
        motionEMAReady = false
        subjectBoxForFlow = nil
        lastMotionRun = .distantPast
        lastSlowRun = .distantPast
        motionAt = nil
        classificationAt = nil
        subjectAt = nil
        gpuStatsAt = nil
        metering = nil
        meteringAt = nil
        pose = (0, 0)
        poseAt = nil
    }

    private func ensureLoop() {
        guard running, visible, loopTask == nil else { return }
        loopTask = Task { [weak self] in
            await self?.loop()
        }
    }

    private func stopLoop() {
        loopTask?.cancel()
        loopTask = nil
    }

    // MARK: - Cadence loop

    private func loop() async {
        while running, visible, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 200_000_000) // 5 Hz tick
            await tick()
        }
    }

    /// Thermal policy for the sensing cadence. `.fair` keeps motion sensing
    /// at FULL rate (subject/background speed drive the blur-moving-subjects
    /// and panning-sharp-subject shutter choices — skipping motion at .fair
    /// made those recipes fall back to "No subject motion measured").
    /// `.serious` halves both rates and skips Vision classification;
    /// `.critical` pauses sensing entirely until the device cools. A pure
    /// function of the thermal state so the rate decision is unit-testable.
    struct ThermalCadence {
        /// Seconds between motion ticks, or nil to skip motion entirely.
        var motionInterval: TimeInterval?
        /// Seconds between semantic/GPU-stats ticks, or nil to skip.
        var slowInterval: TimeInterval?
        /// Whether the slow tick runs Vision classification.
        var includeClassification: Bool
    }

    static func cadence(for thermal: ProcessInfo.ThermalState) -> ThermalCadence {
        switch thermal {
        case .critical:
            // Paused until the device cools; AO falls back to rules + system auto.
            return ThermalCadence(motionInterval: nil, slowInterval: nil, includeClassification: false)
        case .serious:
            // Halve the analysis rate AND skip Vision classification (don't
            // just pause) — motion + GPU stats keep running at half rate.
            return ThermalCadence(motionInterval: 0.4, slowInterval: 2.0, includeClassification: false)
        default:
            // .nominal, .fair, and future states: full rate.
            return ThermalCadence(motionInterval: 0.2, slowInterval: 1.0, includeClassification: true)
        }
    }

    private func tick() async {
        guard let latest else { return }
        let cadence = Self.cadence(for: ProcessInfo.processInfo.thermalState)
        let now = Date()

        // Compile Vision on the warmup queue before the first live perform
        // so a 1 Hz tick cannot race the tap and pay model load itself.
        await VisionWarmup.waitUntilReady()

        // ~5 Hz motion ticks (skipped entirely at .critical).
        if let motionInterval = cadence.motionInterval,
           now.timeIntervalSince(lastMotionRun) >= motionInterval {
            lastMotionRun = now
            runMotionTick(latest: latest)
        }
        // ~1 Hz semantics + GPU stats.
        if let slowInterval = cadence.slowInterval,
           now.timeIntervalSince(lastSlowRun) >= slowInterval {
            lastSlowRun = now
            await runSlowTick(latest: latest, includeClassification: cadence.includeClassification)
        }
    }

    private func runMotionTick(latest: (buffer: CVPixelBuffer, timestamp: CMTime)) {
        defer { previousForFlow = latest }
        // While the warmup's background flow stage is pending, the tick
        // must not pay flow's first use on this serial vision queue — a
        // multi-second perform here would stall a tap-time `refreshNow`
        // queued behind it. The pair still advances (defer) so the
        // first post-warm tick measures a fresh interval.
        guard !VisionWarmup.opticalFlowWarmupPending else { return }
        guard let prev = previousForFlow else { return } // first tick seeds the pair
        let box = subjectBoxForFlow
        let metering = metering
        let motion = visionQueue.sync {
            SceneFeatureExtractor.extractMotion(
                previousPixelBuffer: prev.buffer,
                previousTimestamp: prev.timestamp,
                pixelBuffer: latest.buffer,
                timestamp: latest.timestamp,
                subjectBox: box,
                fullFrameWidthPx: metering?.fullFrameWidthPx
            )
        }
        guard let motion else { return }
        blendMotionEMA(motion)
        motionAt = Date()
    }

    /// 5 Hz EMA (alpha 0.4). Shared by the motion tick and tap-time refresh
    /// so both scoring paths see the same smoothed motion statistics.
    private func blendMotionEMA(_ motion: MotionFeatures) {
        if !motionEMAReady {
            motionEMA = motion
            motionEMAReady = true
            return
        }
        motionEMA = MotionFeatures(
            subjectSpeedPxPerSec: lerp(motionEMA.subjectSpeedPxPerSec, motion.subjectSpeedPxPerSec, 0.4),
            backgroundSpeedPxPerSec: lerp(motionEMA.backgroundSpeedPxPerSec, motion.backgroundSpeedPxPerSec, 0.4),
            subjectRelativeSpeedPxPerSec: lerp(motionEMA.subjectRelativeSpeedPxPerSec, motion.subjectRelativeSpeedPxPerSec, 0.4),
            directionX: motion.directionX,
            directionY: motion.directionY
        )
    }

    private func mergeMotionEMA(into features: inout SceneFeatures) {
        guard motionEMAReady else { return }
        features.applyMotion(motionEMA)
    }

    private func runSlowTick(latest: (buffer: CVPixelBuffer, timestamp: CMTime), includeClassification: Bool = true) async {
        let metering = metering
        let pose = pose
        // GPU stats are async (Metal completion arrives via continuation) —
        // computed outside the vision queue so the actor's executor and the
        // vision queue are never blocked.
        let stats = await GPUStatsEngine.shared.analyze(latest.buffer)
        // Full pass without flow (the 5 Hz tick owns motion); then merge.
        // GPU stats run at this same ~1 Hz cadence — never per video frame.
        var features = visionQueue.sync {
            SceneFeatureExtractor.extract(
                pixelBuffer: latest.buffer,
                previousPixelBuffer: nil,
                previousTimestamp: nil,
                timestamp: latest.timestamp,
                metering: metering ?? MeteringSample(
                    exposureSeconds: nil, iso: nil, aperture: nil,
                    exposureTargetOffset: nil, wasCustom: false,
                    fieldOfViewDegrees: nil, fullFrameWidthPx: nil
                ),
                pose: pose,
                note: "",
                gpuStats: stats,
                includeClassification: includeClassification
            )
        }
        applySemanticStabilization(&features, includeClassification: includeClassification)
        // Merge the motion EMA (the authoritative motion signal).
        mergeMotionEMA(into: &features)
        subjectBoxForFlow = features.subjectBox
        let now = Date()
        slowFeatures = features
        slowFeaturesAt = now
        subjectAt = now
        gpuStatsAt = stats != nil ? now : gpuStatsAt
        if includeClassification { classificationAt = now }
    }

    /// Single hysteresis entry point for the 1 Hz tick, tap-time refresh, and
    /// probe fallback. Training vectors and live scoring both consume the
    /// filtered `semanticGroups`.
    private func applySemanticStabilization(_ features: inout SceneFeatures, includeClassification: Bool) {
        if includeClassification {
            features.semanticGroups = hysteresis.filter(features.semanticGroups)
        } else if let prev = slowFeatures {
            // Thermal .serious: classification skipped — reuse the last labels
            // and groups so the UI doesn't flicker to empty. Do not advance
            // hysteresis: there is no new observation.
            features.semanticGroups = prev.semanticGroups
            features.sceneLabels = prev.sceneLabels
        }
    }

    private func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float {
        a + (b - a) * t
    }

    // MARK: - Read

    /// Current snapshot for Auto Optimize. Overlays the 5 Hz motion EMA and
    /// the latest metering/pose, then reports the oldest ~1 Hz source age.
    /// The controller stamps pose + intent and refreshes synchronously when
    /// `age` exceeds 1 s.
    func current() -> SceneSnapshot {
        let now = Date()
        let assembled = SceneSnapshotAssembler.overlayLiveSignals(
            features: slowFeatures ?? SceneFeatures(),
            motion: motionEMAReady ? motionEMA : nil,
            metering: metering,
            pose: poseAt == nil ? nil : pose
        )
        let freshness = currentFreshness()
        let slowAge: TimeInterval = {
            guard slowFeatures != nil else { return .infinity }
            return freshness.slowSourceAge(at: now)
        }()
        let age = SceneSnapshotAssembler.reportedAge(
            slowAge: slowAge,
            classificationAge: freshness.age(of: classificationAt, at: now),
            features: assembled
        )
        return SceneSnapshot(
            features: assembled,
            age: age,
            frameAt: slowFeaturesAt ?? .distantPast,
            freshness: freshness
        )
    }

    /// Per-source timestamps for diagnostics. Safe to call from tests.
    func currentFreshness() -> PerceptionFreshness {
        PerceptionFreshness(
            motionAt: motionAt,
            classificationAt: classificationAt,
            subjectAt: subjectAt,
            gpuStatsAt: gpuStatsAt,
            meteringAt: meteringAt,
            poseAt: poseAt,
            snapshotAt: slowFeaturesAt
        )
    }

    /// One full pass over the newest frame (classification, subjects, flow,
    /// GPU stats). Used on AO tap when the snapshot is older than 1 s — still
    /// within the tap-to-applied latency budget. Falls back to a probe JPEG
    /// (CPU feature path) when no video frames have arrived.
    func refreshNow(metering: MeteringSample, note: String) async -> SceneFeatures? {
        self.metering = metering
        meteringAt = Date()
        lastRefreshStageTimings = nil
        let pose = pose
        await VisionWarmup.waitUntilReady()
        if let latest {
            let prev = previousForFlow
            let gpuStart = DispatchTime.now().uptimeNanoseconds
            let stats = await GPUStatsEngine.shared.analyze(latest.buffer)
            let gpuStatsMs = Int(
                (DispatchTime.now().uptimeNanoseconds &- gpuStart) / 1_000_000)
            let timingSink = SceneExtractionTimingSink()
            var features = visionQueue.sync {
                SceneFeatureExtractor.extract(
                    pixelBuffer: latest.buffer,
                    previousPixelBuffer: prev?.buffer,
                    previousTimestamp: prev?.timestamp,
                    timestamp: latest.timestamp,
                    metering: metering,
                    pose: pose,
                    note: note,
                    gpuStats: stats,
                    includeClassification: true,
                    // While the warmup's flow stage is pending, the pass
                    // runs without motion rather than paying flow's
                    // first use inside the tap's inference stage.
                    includeOpticalFlow: !VisionWarmup.opticalFlowWarmupPending,
                    timingSink: timingSink
                )
            }
            lastRefreshStageTimings = InferenceStageTimings(
                sink: timingSink, gpuStatsMs: gpuStatsMs)
            applySemanticStabilization(&features, includeClassification: true)
            // Fold the fresh flow sample into the same EMA the 5 Hz tick
            // uses, then score from that EMA so train/serve motion stats
            // match the no-refresh path.
            if let prev {
                let dt = CMTimeGetSeconds(latest.timestamp) - CMTimeGetSeconds(prev.timestamp)
                // Match SceneFeatureExtractor's usable flow window so a
                // paused pair does not blend a zero reading into the EMA.
                // `opticalFlowMs != nil` is the "flow actually ran" proof:
                // a flow-skipped pass carries default (zero) motion
                // fields, and blending those would fake a still reading.
                if dt >= 0.05, dt <= 0.5, timingSink.opticalFlowMs != nil {
                    blendMotionEMA(
                        MotionFeatures(
                            subjectSpeedPxPerSec: features.subjectSpeedPxPerSec,
                            backgroundSpeedPxPerSec: features.backgroundSpeedPxPerSec,
                            subjectRelativeSpeedPxPerSec: features.subjectRelativeSpeedPxPerSec,
                            directionX: features.motionDirectionX,
                            directionY: features.motionDirectionY
                        )
                    )
                    motionAt = Date()
                }
            }
            mergeMotionEMA(into: &features)
            features.applyMetering(metering)
            features.applyPose(elevationDegrees: pose.elevationDegrees, handShakeRadPerSec: pose.handShakeRadPerSec)
            subjectBoxForFlow = features.subjectBox
            let now = Date()
            slowFeatures = features
            slowFeaturesAt = now
            lastSlowRun = now
            classificationAt = now
            subjectAt = now
            gpuStatsAt = stats != nil ? now : gpuStatsAt
            return features
        }
        // Probe-JPEG fallback: no video frames (interrupted session, lens
        // switch). CPU histogram path — gpuStatsFresh stays false.
        guard let provider = probeProvider else {
            log.error("refreshNow with no frames — camera not streaming")
            return nil
        }
        guard let data = try? await provider(),
              let buffer = ProbeFrameDecoder.pixelBuffer(fromJPEG: data)
        else {
            log.error("refreshNow probe fallback failed")
            return nil
        }
        let probeTimingSink = SceneExtractionTimingSink()
        var features = visionQueue.sync {
            SceneFeatureExtractor.extract(
                pixelBuffer: buffer,
                previousPixelBuffer: nil,
                previousTimestamp: nil,
                timestamp: CMTime(value: 0, timescale: 1),
                metering: metering,
                pose: pose,
                note: note,
                gpuStats: nil,
                includeClassification: true,
                timingSink: probeTimingSink
            )
        }
        // Probe path: no GPU-stats analyze ran — gpuStatsMs stays nil.
        lastRefreshStageTimings = InferenceStageTimings(
            sink: probeTimingSink, gpuStatsMs: nil)
        applySemanticStabilization(&features, includeClassification: true)
        mergeMotionEMA(into: &features)
        features.applyMetering(metering)
        features.applyPose(elevationDegrees: pose.elevationDegrees, handShakeRadPerSec: pose.handShakeRadPerSec)
        let now = Date()
        slowFeatures = features
        slowFeaturesAt = now
        lastSlowRun = now
        classificationAt = now
        subjectAt = now
        return features
    }

    /// Latest frame as a small JPEG for the Pass 2 cloud refine (manual path
    /// only — Pass 1 never sends pixels anywhere).
    func latestJPEG(maxLongSide: CGFloat = 768, quality: CGFloat = 0.6) -> Data? {
        guard let latest else { return nil }
        return visionQueue.sync {
            let ciImage = CIImage(cvPixelBuffer: latest.buffer)
            let extent = ciImage.extent
            let longest = max(extent.width, extent.height)
            let scaled: CIImage
            if longest > maxLongSide {
                let s = maxLongSide / longest
                scaled = ciImage.transformed(by: CGAffineTransform(scaleX: s, y: s))
            } else {
                scaled = ciImage
            }
            let context = CIContext()
            guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
            return UIImage(cgImage: cgImage).jpegData(compressionQuality: quality)
        }
    }
}
