import XCTest
@testable import PhotoRecipes

final class SceneSensorTests: XCTestCase {

    func testHysteresis_enterAtPointFive() {
        var h = SemanticHysteresis()
        // Below enter threshold → not active.
        XCTAssertNil(h.filter([.water: 0.49])[.water])
        // At/above 0.5 → active.
        XCTAssertEqual(h.filter([.water: 0.5])[.water], 0.5)
        XCTAssertTrue(h.active.contains(.water))
    }

    func testHysteresis_staysActiveUntilPointThreeFive() {
        var h = SemanticHysteresis()
        _ = h.filter([.water: 0.9])
        XCTAssertTrue(h.active.contains(.water))
        // Dips to 0.4 → still active (exit is 0.35).
        XCTAssertEqual(h.filter([.water: 0.4])[.water], 0.4)
        XCTAssertTrue(h.active.contains(.water))
        // At 0.34 → exits.
        XCTAssertNil(h.filter([.water: 0.34])[.water])
        XCTAssertFalse(h.active.contains(.water))
    }

    func testHysteresis_independentPerGroup() {
        var h = SemanticHysteresis()
        let out = h.filter([.water: 0.8, .person: 0.2])
        XCTAssertNotNil(out[.water])
        XCTAssertNil(out[.person])
    }

    func testHysteresis_thresholdsMatchDocumentedContract() {
        XCTAssertEqual(SemanticHysteresis.enterThreshold, 0.5)
        XCTAssertEqual(SemanticHysteresis.exitThreshold, 0.35)
    }

    func testHysteresis_risingEdgeRequiresEnterThreshold() {
        var h = SemanticHysteresis()
        XCTAssertNil(h.filter([.person: 0.49])[.person], "rising edge stays off below 0.5")
        XCTAssertEqual(h.filter([.person: 0.50])[.person], 0.50)
        XCTAssertTrue(h.active.contains(.person))
    }

    func testHysteresis_fallingEdgeHoldsUntilExitThreshold() {
        var h = SemanticHysteresis()
        _ = h.filter([.bicycleOrSport: 0.82])
        XCTAssertEqual(h.filter([.bicycleOrSport: 0.35])[.bicycleOrSport], 0.35,
                       "exit is below 0.35, so 0.35 stays active")
        XCTAssertNil(h.filter([.bicycleOrSport: 0.349])[.bicycleOrSport])
    }

    func testHysteresis_coldStartDiffersFromWarmedHold() {
        // Train/serve both observe this history dependence: the same 0.40
        // observation is off on a cold start and on after the group entered.
        var cold = SemanticHysteresis()
        XCTAssertNil(cold.filter([.water: 0.40])[.water])

        var warmed = SemanticHysteresis()
        _ = warmed.filter([.water: 0.90])
        XCTAssertEqual(warmed.filter([.water: 0.40])[.water], 0.40)
    }

    func testHysteresis_tapTimeRefreshAdvancesSharedState() {
        // Simulate 1 Hz ticks, then a >1 s tap-time refresh classification.
        // refreshNow must apply the same filter to the live instance, not a
        // fresh cold-start copy — otherwise logged vectors would disagree
        // with the next current() snapshot.
        var live = SemanticHysteresis()
        _ = live.filter([.water: 0.88])          // 1 Hz tick
        _ = live.filter([.water: 0.70])          // 1 Hz tick
        let tap = live.filter([.water: 0.40, .person: 0.72])  // refreshNow
        XCTAssertEqual(tap[.water], 0.40, "warmed water stays through the refresh")
        XCTAssertEqual(tap[.person], 0.72, "person rises through the enter threshold")

        var coldRefresh = SemanticHysteresis()
        let coldTap = coldRefresh.filter([.water: 0.40, .person: 0.72])
        XCTAssertNil(coldTap[.water], "cold-start refresh must not inherit a previous scene")
        XCTAssertEqual(coldTap[.person], 0.72)
    }

    func testHysteresis_resetRestoresColdStart() {
        var h = SemanticHysteresis()
        _ = h.filter([.water: 0.9])
        h.reset()
        XCTAssertTrue(h.active.isEmpty)
        XCTAssertNil(h.filter([.water: 0.40])[.water])
    }

    func testHysteresis_filteredGroupsAreWhatFeatureVectorReads() {
        var h = SemanticHysteresis()
        var features = SceneFeatures()
        features.semanticGroups = h.filter([.water: 0.40])
        let idx = SceneFeatures.vectorFeatureNames.firstIndex(of: "sem.water")!
        XCTAssertEqual(features.featureVector()[idx], 0, "cold start drops 0.40")

        features.semanticGroups = h.filter([.water: 0.90])
        features.semanticGroups = h.filter([.water: 0.40])
        XCTAssertEqual(features.featureVector()[idx], 0.40, accuracy: 1e-6)
    }

    func testSnapshot_ageIsInfinityWithNoData() async {
        let sensor = SceneSensor()
        let snap = await sensor.current()
        XCTAssertTrue(snap.age.isInfinite)
    }

    func testRefreshNow_withoutFrames_returnsNil() async {
        let sensor = SceneSensor()
        let metering = MeteringSample(
            exposureSeconds: 1 / 60, iso: 100, aperture: 1.8,
            exposureTargetOffset: nil, wasCustom: false,
            fieldOfViewDegrees: 70, fullFrameWidthPx: 1920
        )
        let result = await sensor.refreshNow(metering: metering, note: "")
        XCTAssertNil(result)
    }

    func testRefreshNow_withoutFrames_leavesNoStageTimings() async {
        // A failed pass must not leave timings behind: the controller reads
        // `lastRefreshStageTimings` after a failed refreshNow for the fail
        // event, and a previous pass's numbers would be misattributed.
        let sensor = SceneSensor()
        let metering = MeteringSample(
            exposureSeconds: 1 / 60, iso: 100, aperture: 1.8,
            exposureTargetOffset: nil, wasCustom: false,
            fieldOfViewDegrees: 70, fullFrameWidthPx: 1920
        )
        _ = await sensor.refreshNow(metering: metering, note: "")
        let timings = await sensor.lastRefreshStageTimings
        XCTAssertNil(timings)
    }

    func testIngestAndVisibilityLifecycle() async {
        let sensor = SceneSensor()
        await sensor.start()
        await sensor.setVisible(true)
        await sensor.setVisible(false)
        await sensor.stop()
        // No crash = lifecycle is sound.
    }

    // MARK: - A5: snapshot must postdate convergence

    func testPredatesConvergence_frameAtOrBeforeConvergedAt_isStale() {
        let convergedAt = Date()
        let stale = SceneSnapshot(
            features: SceneFeatures(), age: 0.2,
            frameAt: convergedAt.addingTimeInterval(-0.1))
        XCTAssertTrue(stale.predatesConvergence(convergedAt))
        let edge = SceneSnapshot(
            features: SceneFeatures(), age: 0.2, frameAt: convergedAt)
        XCTAssertTrue(edge.predatesConvergence(convergedAt),
                      "frameAt must be strictly later than convergence")
        let fresh = SceneSnapshot(
            features: SceneFeatures(), age: 0.2,
            frameAt: convergedAt.addingTimeInterval(0.1))
        XCTAssertFalse(fresh.predatesConvergence(convergedAt))
    }

    func testSnapshot_defaultFrameAt_forcesRefresh() {
        // frameAt defaults to the distant past — a snapshot that somehow
        // lost its timestamp is treated as stale, never trusted.
        let snap = SceneSnapshot(features: SceneFeatures(), age: 0)
        XCTAssertTrue(snap.predatesConvergence(Date()))
    }

    // MARK: - Section C: thermal cadence policy

    func testThermalCadence_nominal_fullRate() {
        let c = SceneSensor.cadence(for: .nominal)
        XCTAssertEqual(c.motionInterval, 0.2)
        XCTAssertEqual(c.slowInterval, 1.0)
        XCTAssertTrue(c.includeClassification)
    }

    func testThermalCadence_fair_keepsFullRateMotion() {
        // .fair must NOT skip motion: subject/background speed drive the
        // blur-moving-subjects and panning-sharp-subject shutter choices.
        let c = SceneSensor.cadence(for: .fair)
        XCTAssertEqual(c.motionInterval, 0.2,
                       ".fair keeps motion sensing at full rate")
        XCTAssertEqual(c.slowInterval, 1.0)
        XCTAssertTrue(c.includeClassification)
    }

    func testThermalCadence_serious_halvesRatesSkipsClassification() {
        let c = SceneSensor.cadence(for: .serious)
        XCTAssertEqual(c.motionInterval, 0.4,
                       ".serious halves the motion rate")
        XCTAssertEqual(c.slowInterval, 2.0)
        XCTAssertFalse(c.includeClassification,
                       ".serious skips Vision classification")
    }

    func testThermalCadence_critical_pausesEverything() {
        let c = SceneSensor.cadence(for: .critical)
        XCTAssertNil(c.motionInterval,
                     ".critical stops motion entirely (existing fallback)")
        XCTAssertNil(c.slowInterval,
                     ".critical stops semantics/GPU stats too")
        XCTAssertFalse(c.includeClassification)
    }

    // MARK: - Tap-time overlay + staleness

    func testOverlayLiveSignals_refreshesMotionMeteringAndPose() {
        var stale = SceneFeatures()
        stale.subjectRelativeSpeedPxPerSec = 10
        stale.sceneEV100 = nil
        stale.cameraElevationDegrees = 0
        let metering = MeteringSample(
            exposureSeconds: 1 / 60, iso: 100, aperture: 1.8,
            exposureTargetOffset: nil, wasCustom: false,
            fieldOfViewDegrees: 70, fullFrameWidthPx: 1920
        )
        let assembled = SceneSnapshotAssembler.overlayLiveSignals(
            features: stale,
            motion: MotionFeatures(
                subjectSpeedPxPerSec: 900, backgroundSpeedPxPerSec: 40,
                subjectRelativeSpeedPxPerSec: 860
            ),
            metering: metering,
            pose: (elevationDegrees: 12, handShakeRadPerSec: 0.02)
        )
        XCTAssertEqual(assembled.subjectRelativeSpeedPxPerSec, 860)
        XCTAssertEqual(assembled.sceneEV100 ?? -1, 7.603, accuracy: 0.01)
        XCTAssertEqual(assembled.cameraElevationDegrees, 12, accuracy: 0.01)
        XCTAssertEqual(assembled.handShakeRadPerSec, 0.02, accuracy: 0.0001)
    }

    func testReportedAge_movingSubjectForcesRefreshWhenLabelsAreStale() {
        var moving = SceneFeatures()
        moving.subjectRelativeSpeedPxPerSec = 800
        let stale = SceneSnapshotAssembler.reportedAge(
            slowAge: 0.55, classificationAge: 0.55, features: moving)
        XCTAssertGreaterThan(stale, SceneSnapshotAssembler.controllerRefreshAge)

        var still = SceneFeatures()
        still.subjectRelativeSpeedPxPerSec = 20
        let freshEnough = SceneSnapshotAssembler.reportedAge(
            slowAge: 0.55, classificationAge: 0.55, features: still)
        XCTAssertEqual(freshEnough, 0.55, accuracy: 1e-9)

        let recentMotion = SceneSnapshotAssembler.reportedAge(
            slowAge: 0.2, classificationAge: 0.2, features: moving)
        XCTAssertEqual(recentMotion, 0.2, accuracy: 1e-9)
    }

    func testReportedAge_infiniteWhenNoSnapshot() {
        XCTAssertTrue(SceneSnapshotAssembler.reportedAge(
            slowAge: .infinity, classificationAge: .infinity, features: SceneFeatures()
        ).isInfinite)
    }

    func testSlowSourceAge_missingClassificationIsStale() {
        let now = Date()
        var freshness = PerceptionFreshness()
        freshness.snapshotAt = now
        freshness.subjectAt = now
        freshness.gpuStatsAt = now
        XCTAssertTrue(freshness.slowSourceAge(at: now).isInfinite)

        freshness.classificationAt = now.addingTimeInterval(-0.3)
        XCTAssertEqual(freshness.slowSourceAge(at: now), 0.3, accuracy: 0.01)
    }

    func testCurrent_overlaysMeteringWithoutASlowTick() async {
        let sensor = SceneSensor()
        await sensor.updateMetering(MeteringSample(
            exposureSeconds: 1 / 60, iso: 100, aperture: 1.8,
            exposureTargetOffset: nil, wasCustom: false,
            fieldOfViewDegrees: 70, fullFrameWidthPx: 1920
        ))
        let snap = await sensor.current()
        XCTAssertTrue(snap.age.isInfinite, "no semantic snapshot yet")
        XCTAssertEqual(snap.features.sceneEV100 ?? -1, 7.603, accuracy: 0.01)
        XCTAssertNotNil(snap.freshness.meteringAt)
    }

    func testSetVisible_resetsHysteresisAfterHide() async {
        // Consecutive-frame history is broken while the camera tab is hidden.
        // The sensor itself is not driven here; this locks the lifecycle
        // contract that becoming visible again starts from a cold filter.
        let sensor = SceneSensor()
        await sensor.start()
        await sensor.setVisible(true)
        await sensor.setVisible(false)
        await sensor.setVisible(true)
        await sensor.stop()
        let snap = await sensor.current()
        XCTAssertTrue(snap.age.isInfinite)
    }
}
