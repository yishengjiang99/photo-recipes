import CoreVideo
import Vision
import XCTest
@testable import PhotoRecipes

final class VisionWarmupTests: XCTestCase {

    // MARK: - Thermal policy (mirrors SceneSensor.cadence classification)

    func testPolicy_nominal_warmsUp() {
        XCTAssertTrue(VisionWarmupPolicy.shouldWarmUp(thermal: .nominal))
    }

    func testPolicy_fair_warmsUp() {
        XCTAssertTrue(VisionWarmupPolicy.shouldWarmUp(thermal: .fair))
    }

    func testPolicy_serious_skips() {
        // .serious skips Vision classification in the sensor cadence —
        // warming the classifier would add heat for a stage that won't run.
        XCTAssertFalse(VisionWarmupPolicy.shouldWarmUp(thermal: .serious))
    }

    func testPolicy_critical_skips() {
        XCTAssertFalse(VisionWarmupPolicy.shouldWarmUp(thermal: .critical))
    }

    func testPolicy_matchesSensorCadenceForEveryState() {
        // The policy is derived from the cadence; pin the equivalence so a
        // future cadence change updates the warmup with it.
        for state in [ProcessInfo.ThermalState.nominal, .fair, .serious, .critical] {
            XCTAssertEqual(
                VisionWarmupPolicy.shouldWarmUp(thermal: state),
                SceneSensor.cadence(for: state).includeClassification,
                "warmup policy must track the cadence for \(state)")
        }
    }

    // MARK: - Once-only gate

    func testGate_firstClaimSucceeds() {
        let gate = VisionWarmupGate()
        XCTAssertTrue(gate.claim())
        XCTAssertTrue(gate.isClaimed)
    }

    func testGate_subsequentClaimsFail() {
        let gate = VisionWarmupGate()
        XCTAssertFalse(gate.isClaimed)
        XCTAssertTrue(gate.claim())
        XCTAssertFalse(gate.claim())
        XCTAssertFalse(gate.claim())
    }

    func testGate_concurrentClaims_exactlyOneSucceeds() {
        let gate = VisionWarmupGate()
        let counterLock = NSLock()
        var successes = 0
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            if gate.claim() {
                counterLock.lock()
                successes += 1
                counterLock.unlock()
            }
        }
        XCTAssertEqual(successes, 1, "exactly one caller may win the warmup claim")
    }

    func testGate_instancesAreIndependent() {
        // The production gate is a per-process singleton, but the type must
        // not hide global state — each instance owns its claim.
        let a = VisionWarmupGate()
        let b = VisionWarmupGate()
        XCTAssertTrue(a.claim())
        XCTAssertTrue(b.claim())
    }

    // MARK: - Request catalog matches the live extractor

    func testCatalog_listsEveryExtractorRequest() {
        XCTAssertEqual(
            SceneVisionPipeline.requestNames,
            [
                "VNClassifyImageRequest",
                "VNDetectFaceRectanglesRequest",
                "VNDetectHumanRectanglesRequest",
                "VNRecognizeAnimalsRequest",
                "VNGenerateObjectnessBasedSaliencyImageRequest",
                "VNGenerateOpticalFlowRequest",
                "VNDetectFaceRectanglesRequest.paddedCIImage",
            ]
        )
    }

    func testCatalog_pinsDefaultRevisionsAndLiveOptions() {
        let classify = SceneVisionPipeline.makeClassifyRequest()
        XCTAssertEqual(classify.revision, VNClassifyImageRequest.defaultRevision)
        XCTAssertFalse(classify.preferBackgroundProcessing)
        XCTAssertFalse(classify.usesCPUOnly)

        let face = SceneVisionPipeline.makeFaceRectanglesRequest()
        XCTAssertEqual(face.revision, VNDetectFaceRectanglesRequest.defaultRevision)

        let human = SceneVisionPipeline.makeHumanRectanglesRequest()
        XCTAssertEqual(human.revision, VNDetectHumanRectanglesRequest.defaultRevision)
        XCTAssertFalse(human.upperBodyOnly, "live path detects full bodies")

        let animal = SceneVisionPipeline.makeAnimalsRequest()
        XCTAssertEqual(animal.revision, VNRecognizeAnimalsRequest.defaultRevision)

        let saliency = SceneVisionPipeline.makeSaliencyRequest()
        XCTAssertEqual(saliency.revision, VNGenerateObjectnessBasedSaliencyImageRequest.defaultRevision)

        guard let flowTarget = SceneVisionBuffer.makeBGRA(width: 192, height: 256) else {
            return XCTFail("could not allocate optical-flow target")
        }
        let flow = SceneVisionPipeline.makeOpticalFlowRequest(targetedCVPixelBuffer: flowTarget)
        XCTAssertEqual(flow.revision, VNGenerateOpticalFlowRequest.defaultRevision)
        let fresh = VNGenerateOpticalFlowRequest(targetedCVPixelBuffer: flowTarget)
        XCTAssertEqual(flow.computationAccuracy, fresh.computationAccuracy)
    }

    func testCatalog_inputSizesMatchExtractorDownsamples() {
        XCTAssertEqual(SceneVisionPipeline.classifyAndSubjectsLongSide, 768)
        XCTAssertEqual(SceneVisionPipeline.opticalFlowLongSide, 256)
        XCTAssertEqual(SceneVisionPipeline.pixelFormat, kCVPixelFormatType_32BGRA)
        XCTAssertEqual(SceneVisionPipeline.orientation, .up)
        XCTAssertTrue(SceneVisionPipeline.handlerOptions.isEmpty)
    }

    func testWarmupBuffers_areIOSurface32BGRAAndDownsampleLikeExtractor() throws {
        let source = try XCTUnwrap(
            SceneVisionBuffer.makeBGRA(
                width: SceneVisionPipeline.warmupSourceWidth,
                height: SceneVisionPipeline.warmupSourceHeight
            )
        )
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(source), kCVPixelFormatType_32BGRA)
        XCTAssertTrue(
            SceneVisionBuffer.isIOSurfaceBacked(source),
            "camera frames are IOSurface-backed; warmup must match that backing"
        )

        let small = try XCTUnwrap(
            FrameDownsampler.downsample(
                source, maxLongSide: SceneVisionPipeline.classifyAndSubjectsLongSide)
        )
        XCTAssertEqual(
            max(CVPixelBufferGetWidth(small), CVPixelBufferGetHeight(small)),
            SceneVisionPipeline.classifyAndSubjectsLongSide
        )
        XCTAssertEqual(CVPixelBufferGetPixelFormatType(small), kCVPixelFormatType_32BGRA)

        let tiny = try XCTUnwrap(
            FrameDownsampler.downsample(
                source, maxLongSide: SceneVisionPipeline.opticalFlowLongSide)
        )
        XCTAssertEqual(
            max(CVPixelBufferGetWidth(tiny), CVPixelBufferGetHeight(tiny)),
            SceneVisionPipeline.opticalFlowLongSide
        )
    }

    // MARK: - Completion waiters

    func testCompletion_waitReturnsAfterMarkFinished() async {
        let completion = VisionWarmupCompletion()
        XCTAssertFalse(completion.isFinished)
        let waiter = Task { await completion.waitUntilFinished() }
        completion.markFinished()
        await waiter.value
        XCTAssertTrue(completion.isFinished)
        await completion.waitUntilFinished()
    }

    func testCompletion_waitIsIdempotentWhenAlreadyFinished() async {
        let completion = VisionWarmupCompletion()
        completion.markFinished()
        await completion.waitUntilFinished()
        XCTAssertTrue(completion.isFinished)
    }

    // MARK: - Telemetry

    @MainActor
    func testReportTelemetry_listsWarmedRequestsAndStayUnderPropCap() {
        let report = VisionWarmup.Report(
            durationMs: 812,
            requests: [
                .init(name: "classify", ok: true, durationMs: 400),
                .init(name: "subjects", ok: true, durationMs: 180),
                .init(name: "optical_flow", ok: true, durationMs: 150),
                .init(name: "padded_face", ok: true, durationMs: 40),
                .init(name: "gpu_stats", ok: true, durationMs: 30),
                .init(name: "coreml_scorer", ok: true, durationMs: 0),
            ],
            ioSurface: true,
            classifyLongSide: 768,
            flowLongSide: 256,
            pixelFormat: "32BGRA",
            revisions: SceneVisionPipeline.revisionSummary()
        )
        let props = report.telemetryProps()
        XCTAssertEqual(props["duration_ms"], "812")
        XCTAssertEqual(
            props["requests"],
            "classify,subjects,optical_flow,padded_face,gpu_stats,coreml_scorer"
        )
        XCTAssertEqual(props["classify_long_side"], "768")
        XCTAssertEqual(props["flow_long_side"], "256")
        XCTAssertEqual(props["iosurface"], "1")
        XCTAssertEqual(props["pixel_format"], "32BGRA")
        XCTAssertEqual(props["orientation"], "up")
        XCTAssertNil(props["failed"])
        for (key, value) in props {
            XCTAssertLessThanOrEqual(
                value.count, Analytics.maxPropChars(for: key),
                "\(key) exceeds analytics cap")
            XCTAssertNil(
                key.range(of: "email|phone|image|photo|base64|gps|token|password", options: .regularExpression),
                "\(key) would be stripped by Analytics.sanitizeProps")
        }
        let cleaned = Analytics.sanitizeProps(props)
        XCTAssertEqual(cleaned["requests"], props["requests"])
        XCTAssertEqual(cleaned["revisions"], props["revisions"])
    }

    func testReportTelemetry_recordsFailedRequestNames() {
        let report = VisionWarmup.Report(
            durationMs: 10,
            requests: [
                .init(name: "classify", ok: true, durationMs: 8),
                .init(name: "optical_flow", ok: false, durationMs: 2),
            ],
            ioSurface: true,
            classifyLongSide: 768,
            flowLongSide: 256,
            pixelFormat: "32BGRA",
            revisions: "classify=2"
        )
        XCTAssertEqual(report.telemetryProps()["failed"], "optical_flow")
        XCTAssertEqual(report.warmedNames, "classify")
    }

    func testFirstAutoOptimizeTelemetry_recordsWhetherWarmupFinishedBeforeTap() {
        let report = VisionWarmup.Report(
            durationMs: 900,
            requests: [.init(name: "classify", ok: true, durationMs: 900)],
            ioSurface: true,
            classifyLongSide: 768,
            flowLongSide: 256,
            pixelFormat: "32BGRA",
            revisions: "classify=2"
        )
        let before = VisionWarmup.autoOptimizeTelemetryProps(
            finishedBefore: true, waitedMs: 0, warmupFinished: true,
            flowReady: true, report: report)
        XCTAssertEqual(before["finished_before_ao"], "1")
        XCTAssertEqual(before["waited_ms"], "0")
        XCTAssertEqual(before["requests"], "classify")
        XCTAssertEqual(before["flow_ready"], "1")

        let raced = VisionWarmup.autoOptimizeTelemetryProps(
            finishedBefore: false, waitedMs: 640, warmupFinished: true,
            flowReady: false, report: report)
        XCTAssertEqual(raced["finished_before_ao"], "0")
        XCTAssertEqual(raced["waited_ms"], "640")
        XCTAssertEqual(raced["warmup_duration_ms"], "900")
        XCTAssertEqual(
            raced["flow_ready"], "0",
            "a first run that beat the flow stage must be identifiable")
    }

    // MARK: - Split readiness (optical flow off the gate)

    func testFlowPending_onlyWhileClaimedAndFlowUnfinished() {
        // Never claimed (thermal skip): the live path keeps its
        // pre-warmup behavior — flow is not "pending", it runs inline.
        XCTAssertFalse(VisionWarmup.opticalFlowPending(
            warmupClaimed: false, flowFinished: false))
        XCTAssertFalse(VisionWarmup.opticalFlowPending(
            warmupClaimed: false, flowFinished: true))
        // Claimed and landed (success or failure): nothing pending.
        XCTAssertFalse(VisionWarmup.opticalFlowPending(
            warmupClaimed: true, flowFinished: true))
        // Claimed and still running: the one pending case — the live
        // path must skip its cold flow request.
        XCTAssertTrue(VisionWarmup.opticalFlowPending(
            warmupClaimed: true, flowFinished: false))
    }

    func testReportTelemetry_marksFlowPendingAndOmitsFlowDuration() {
        let report = VisionWarmup.Report(
            durationMs: 480,
            requests: [
                .init(name: "classify", ok: true, durationMs: 200),
                .init(name: "subjects", ok: true, durationMs: 180),
                .init(name: "padded_face", ok: true, durationMs: 40),
                .init(name: "gpu_stats", ok: true, durationMs: 30),
                .init(name: "coreml_scorer", ok: true, durationMs: 0),
            ],
            ioSurface: true,
            classifyLongSide: 768,
            flowLongSide: 256,
            pixelFormat: "32BGRA",
            revisions: "classify=2",
            flowPending: true
        )
        let props = report.telemetryProps()
        XCTAssertEqual(props["flow_pending"], "1")
        XCTAssertNil(
            props["optical_flow_ms"],
            "a pending stage has no duration yet — it arrives on vision_warmup_flow")
        XCTAssertEqual(
            props["requests"], "classify,subjects,padded_face,gpu_stats,coreml_scorer")
    }

    func testReportTelemetry_noFlowPendingPropByDefault() {
        let report = VisionWarmup.Report(
            durationMs: 10,
            requests: [.init(name: "classify", ok: true, durationMs: 8)],
            ioSurface: true,
            classifyLongSide: 768,
            flowLongSide: 256,
            pixelFormat: "32BGRA",
            revisions: "classify=2"
        )
        XCTAssertNil(report.telemetryProps()["flow_pending"])
    }

    func testReport_includingFlowResult_mergesAtHistoricalPosition() {
        let gateReport = VisionWarmup.Report(
            durationMs: 480,
            requests: [
                .init(name: "classify", ok: true, durationMs: 200),
                .init(name: "subjects", ok: true, durationMs: 180),
                .init(name: "padded_face", ok: true, durationMs: 40),
                .init(name: "gpu_stats", ok: true, durationMs: 30),
                .init(name: "coreml_scorer", ok: true, durationMs: 0),
            ],
            ioSurface: true,
            classifyLongSide: 768,
            flowLongSide: 256,
            pixelFormat: "32BGRA",
            revisions: "classify=2",
            flowPending: true
        )
        let flow = VisionWarmup.RequestResult(
            name: "optical_flow", ok: true, durationMs: 18_474)
        let merged = gateReport.includingFlowResult(flow)
        XCTAssertEqual(
            merged.warmedNames,
            "classify,subjects,optical_flow,padded_face,gpu_stats,coreml_scorer")
        XCTAssertFalse(merged.flowPending)
        XCTAssertEqual(merged.telemetryProps()["optical_flow_ms"], "18474")
        XCTAssertNil(merged.telemetryProps()["flow_pending"])
        // Idempotent: a report already carrying flow is unchanged.
        XCTAssertEqual(merged.includingFlowResult(flow), merged)
        // A non-flow result is never merged by this path.
        let other = VisionWarmup.RequestResult(
            name: "classify", ok: true, durationMs: 1)
        XCTAssertEqual(gateReport.includingFlowResult(other), gateReport)
    }

    // MARK: - Progress accounting (percent = real stage completions)

    func testProgress_totalMatchesWarmupStageCount() {
        // The publisher is built from the warmup's own stage count; pin the
        // wiring so adding a stage without updating the UI math is caught.
        let state = WarmupProgressState(totalStages: VisionWarmup.stageCount)
        XCTAssertEqual(state.totalStages, 4)
    }

    func testProgress_initialStateIsIdle() {
        let state = WarmupProgressState(totalStages: 4)
        XCTAssertFalse(state.isWarming)
        XCTAssertFalse(state.isComplete)
        XCTAssertEqual(state.percentComplete, 0)
    }

    func testProgress_percentAdvancesPerCompletedStage() {
        var state = WarmupProgressState(totalStages: 4)
        state.begin()
        XCTAssertTrue(state.isWarming)
        XCTAssertEqual(state.percentComplete, 0)
        state.advanceStage()
        XCTAssertEqual(state.percentComplete, 25)
        state.advanceStage()
        XCTAssertEqual(state.percentComplete, 50)
        state.advanceStage()
        XCTAssertEqual(state.percentComplete, 75)
        XCTAssertTrue(state.isWarming, "still warming until the last stage lands")
        XCTAssertFalse(state.isComplete)
    }

    func testProgress_reaches100OnlyAfterAllStages() {
        var state = WarmupProgressState(totalStages: 4)
        state.begin()
        for _ in 0..<3 { state.advanceStage() }
        XCTAssertLessThan(state.percentComplete, 100)
        state.advanceStage()
        XCTAssertEqual(state.percentComplete, 100)
        XCTAssertTrue(state.isComplete)
        XCTAssertFalse(state.isWarming, "indicator hides itself at completion")
    }

    func testProgress_advanceBeyondTotalClamps() {
        var state = WarmupProgressState(totalStages: 4)
        state.begin()
        for _ in 0..<6 { state.advanceStage() }
        XCTAssertEqual(state.completedStages, 4)
        XCTAssertEqual(state.percentComplete, 100)
    }

    func testProgress_advanceBeforeBeginIsIgnored() {
        var state = WarmupProgressState(totalStages: 4)
        state.advanceStage()
        XCTAssertEqual(state.completedStages, 0)
        XCTAssertFalse(state.isWarming)
    }

    func testProgress_finishStopsWarming() {
        // Abort path (buffer allocation failed): the indicator must not
        // hang on a partial percent for the rest of the process.
        var state = WarmupProgressState(totalStages: 4)
        state.begin()
        state.advanceStage()
        state.finish()
        XCTAssertFalse(state.isWarming)
        XCTAssertTrue(state.isComplete)
        XCTAssertEqual(state.percentComplete, 100)
    }

    func testProgress_beginResetsForANewRun() {
        var state = WarmupProgressState(totalStages: 4)
        state.begin()
        state.advanceStage()
        state.advanceStage()
        state.begin()
        XCTAssertEqual(state.completedStages, 0)
        XCTAssertTrue(state.isWarming)
    }

    func testProgress_reaches100OnTheGatingSetAlone() {
        // The caption's contract after the split gate: advancing exactly
        // the gating stages (`VisionWarmup.stageCount` — optical flow is
        // not one of them) reaches 100%, i.e. "ready to optimize", even
        // while flow is still warming in the background.
        var state = WarmupProgressState(totalStages: VisionWarmup.stageCount)
        state.begin()
        for _ in 0..<VisionWarmup.stageCount { state.advanceStage() }
        XCTAssertEqual(state.percentComplete, 100)
        XCTAssertTrue(state.isComplete)
        XCTAssertFalse(state.isWarming)
    }
}
