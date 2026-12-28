import XCTest
@testable import PhotoRecipes

/// Guardrails from the Dec 21–28 external AO telemetry:
/// subtler auto-applied looks / HSL, AE timeout fallback policy,
/// skip custom exposure that would darken the preview, and
/// drop +0.00 `optimize_dial_override` noise.
@MainActor
final class AutoOptimizeGuardrailTests: XCTestCase {

    // MARK: - Auto-applied look strength

    func testAutoApplyIntensity_isMeaningfullyBelowManualDefault() {
        XCTAssertEqual(CreativeLookCatalog.defaultIntensity, 0.55)
        XCTAssertEqual(CreativeLookCatalog.autoApplyIntensity, 0.28)
        XCTAssertLessThan(
            CreativeLookCatalog.autoApplyIntensity,
            CreativeLookCatalog.defaultIntensity - 0.2)
    }

    func testForAutoApply_capsLookSuggesterIntensities() {
        var face = SceneFeatures()
        face.subjectKind = .face
        face.sceneEV100 = 10
        let suggested = LookSuggester.suggest(features: face)
        XCTAssertEqual(suggested?.look.id, "warmGlow")
        XCTAssertEqual(suggested?.look.resolvedIntensity ?? 0, 0.45, accuracy: 1e-9)

        let applied = CreativeLookCatalog.forAutoApply(suggested!.look)
        XCTAssertEqual(applied.id, "warmGlow")
        XCTAssertEqual(applied.resolvedIntensity, CreativeLookCatalog.autoApplyIntensity, accuracy: 1e-9)
        // Manual / chip intensity is unchanged on the suggestion itself.
        XCTAssertEqual(suggested?.look.resolvedIntensity ?? 0, 0.45, accuracy: 1e-9)
    }

    func testForAutoApply_neverRaisesASubtlerLook() {
        let alreadySubtle = CreativeLook(id: "coolBlue", intensity: 0.20)
        XCTAssertEqual(
            CreativeLookCatalog.forAutoApply(alreadySubtle).resolvedIntensity,
            0.20, accuracy: 1e-9)
    }

    func testManualCatalogLooks_keepDefaultIntensity() {
        XCTAssertTrue(CreativeLookCatalog.catalog.allSatisfy {
            $0.resolvedIntensity == CreativeLookCatalog.defaultIntensity
        })
    }

    // MARK: - Auto HSL strength

    func testPlanForAutoApply_isHalfwayBackToIdentity() {
        var food = SceneFeatures()
        food.semanticGroups = [.food: 0.9]
        food.sceneEV100 = 10
        let full = ColorGradePlanner.plan(features: food)
        let applied = ColorGradePlanner.planForAutoApply(features: food)
        XCTAssertGreaterThan(full.saturation, 1.05)
        XCTAssertEqual(
            applied.saturation,
            1 + (full.saturation - 1) * ColorGradePlanner.autoApplyScale,
            accuracy: 1e-9)
        XCTAssertEqual(applied.hueDegrees, full.hueDegrees * ColorGradePlanner.autoApplyScale, accuracy: 1e-9)
        XCTAssertEqual(applied.luminosity, full.luminosity * ColorGradePlanner.autoApplyScale, accuracy: 1e-9)
        XCTAssertLessThan(abs(applied.saturation - 1), abs(full.saturation - 1))
    }

    func testPlanForAutoApply_faceStaysNearIdentity() {
        var face = SceneFeatures()
        face.subjectKind = .face
        face.faceCount = 1
        let applied = ColorGradePlanner.planForAutoApply(features: face)
        XCTAssertEqual(applied.hueDegrees, 0, accuracy: 0.01)
        XCTAssertLessThan(abs(applied.saturation - 1), 0.03)
        XCTAssertLessThan(abs(applied.luminosity), 0.03)
    }

    // MARK: - AE convergence policy

    func testAEConvergence_timeoutIsLongerThanBuild91NearMisses() {
        // Build 91 timeouts landed at 615–652 ms, just past the old 600 ms cap.
        XCTAssertGreaterThan(AEConvergencePolicy.timeoutNanoseconds, 652_000_000)
        XCTAssertEqual(AEConvergencePolicy.convergedOffsetEV, 0.15)
    }

    func testAEConvergence_slowButCloseTimeoutIsNotAFallback() {
        XCTAssertFalse(AEConvergencePolicy.shouldRecordFallback(timedOut: false, offset: -1.2))
        XCTAssertFalse(AEConvergencePolicy.shouldRecordFallback(timedOut: true, offset: 0.20))
        XCTAssertFalse(AEConvergencePolicy.shouldRecordFallback(timedOut: true, offset: -0.34))
        XCTAssertTrue(AEConvergencePolicy.shouldRecordFallback(timedOut: true, offset: -0.80))
        XCTAssertTrue(AEConvergencePolicy.shouldRecordFallback(timedOut: true, offset: nil))
    }

    func testAEConvergence_untrustworthyTimeoutBlocksCustomExposure() {
        XCTAssertTrue(AEConvergencePolicy.meterIsTrustworthy(timedOut: false, offset: -3.9))
        XCTAssertTrue(AEConvergencePolicy.meterIsTrustworthy(timedOut: true, offset: -0.40))
        XCTAssertFalse(AEConvergencePolicy.meterIsTrustworthy(timedOut: true, offset: -0.80))
        XCTAssertFalse(AEConvergencePolicy.meterIsTrustworthy(timedOut: true, offset: -3.94))
        XCTAssertFalse(AEConvergencePolicy.meterIsTrustworthy(timedOut: true, offset: nil))
    }

    // MARK: - Never write a near-black custom exposure

    func testSkipCustom_whenPlanWouldTripDarkeningGuard() {
        // Telemetry shape: darkened_stops ≈ −3.94, near_black.
        var targets = PhoneTargets()
        targets.exposureDurationSec = 1.0 / 120
        targets.iso = "50"
        let reason = AutoOptimizeController.customExposureSkipReason(
            targets: targets,
            eAuto: (1.0 / 30) * 200,
            targetEV: 0,
            aeTimedOut: false,
            aeOffset: 0)
        XCTAssertEqual(reason, "Custom exposure would come out too dark — kept auto exposure")
        XCTAssertTrue(ExposureSafetyGuard.customExposureWouldTripGuard(
            shutterSeconds: 1.0 / 120, iso: 50, eAuto: (1.0 / 30) * 200, targetEV: 0))
    }

    func testSkipCustom_whenAETimeoutLeftMeterFarOff() {
        var targets = PhoneTargets()
        targets.exposureDurationSec = 1.0 / 60
        targets.iso = "100"
        let reason = AutoOptimizeController.customExposureSkipReason(
            targets: targets,
            eAuto: (1.0 / 60) * 100,
            targetEV: 0,
            aeTimedOut: true,
            aeOffset: -3.94)
        XCTAssertEqual(reason, "Light meter still settling — kept auto exposure")
    }

    func testKeepCustom_whenPlanMatchesAutoAndMeterConverged() {
        var targets = PhoneTargets()
        targets.exposureDurationSec = 1.0 / 60
        targets.iso = "100"
        XCTAssertNil(AutoOptimizeController.customExposureSkipReason(
            targets: targets,
            eAuto: (1.0 / 60) * 100,
            targetEV: 0,
            aeTimedOut: false,
            aeOffset: 0.05))
        XCTAssertFalse(ExposureSafetyGuard.customExposureWouldTripGuard(
            shutterSeconds: 1.0 / 60, iso: 100, eAuto: (1.0 / 60) * 100, targetEV: 0))
    }

    func testSkipCustom_hdrWithoutCustomWriteIsUntouched() {
        XCTAssertNil(AutoOptimizeController.customExposureSkipReason(
            targets: PhoneTargets(),
            eAuto: 10,
            targetEV: 0,
            aeTimedOut: true,
            aeOffset: -4))
    }

    func testStrippingCustomExposure_clearsShutterAndISO() {
        var targets = PhoneTargets()
        targets.exposureDurationSec = 1.0 / 60
        targets.shutter = "1/60"
        targets.iso = "200"
        targets.ev = "+0.3"
        let stripped = ExposureSafetyGuard.strippingCustomExposure(targets)
        XCTAssertNil(stripped.exposureDurationSec)
        XCTAssertNil(stripped.shutter)
        XCTAssertNil(stripped.iso)
        XCTAssertEqual(stripped.ev, "+0.3")
    }

    // MARK: - Zero-delta dial override noise

    func testNoOpDialOverride_allZeroDeltas() {
        let dials = AutoOptimizeController.AppliedDials(
            shutterSec: 1.0 / 60, iso: 100, ev: 0, wbKelvin: 5600, recipeId: "portrait-pop")
        XCTAssertTrue(AutoOptimizeController.isNoOpDialOverride(
            applied: dials, current: dials, inAutoExposure: true))
    }

    func testNoOpDialOverride_realExposureMissIsKept() {
        let applied = AutoOptimizeController.AppliedDials(
            shutterSec: 1.0 / 60, iso: 100, ev: 0, wbKelvin: 5600, recipeId: "hdr-brights-darks")
        var current = applied
        // Telemetry misses: −5.96 stops shutter, −1202 K WB.
        current.shutterSec = (1.0 / 60) * pow(2.0, -5.96)
        current.wbKelvin = 5600 - 1202
        XCTAssertFalse(AutoOptimizeController.isNoOpDialOverride(
            applied: applied, current: current, inAutoExposure: false))
    }

    func testOverrideLabel_skipsZeroDeltaSliderTouch() {
        let controller = AutoOptimizeController()
        let session = CameraSession()
        controller.seedCurrentRunForTests(
            runId: "run-noop",
            appliedDials: AutoOptimizeController.AppliedDials(
                shutterSec: session.exposureSeconds,
                iso: session.iso,
                ev: session.evBias,
                wbKelvin: session.currentWhiteBalanceKelvin(),
                recipeId: ""))
        var captured: [[String: String]] = []
        controller.overrideLabelSink = { captured.append($0) }
        controller.markDirty(session: session)
        controller.recordPendingOverrideLabel()
        XCTAssertTrue(captured.isEmpty, "a +0.00 slider touch must not emit optimize_dial_override")

        // A later real override on the same run still labels.
        session.exposureSeconds = 1.0 / 30
        session.iso = 200
        controller.markDirty(session: session)
        controller.recordPendingOverrideLabel()
        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured[0]["run_id"], "run-noop")
        XCTAssertEqual(captured[0]["shutter_delta_stops"], "+1.00")
    }
}
