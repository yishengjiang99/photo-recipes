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
}
