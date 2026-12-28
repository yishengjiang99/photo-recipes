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
    }

    func testGate_subsequentClaimsFail() {
        let gate = VisionWarmupGate()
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
}
