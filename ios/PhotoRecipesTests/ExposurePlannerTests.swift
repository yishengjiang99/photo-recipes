import XCTest
@testable import PhotoRecipes

/// Phase 1: the closed-loop exposure planner.
///
/// The planner is anchored to the metered exposure product `E_auto` from a
/// converged AE state — never to the tone-mapped probe brightness. These
/// tests pin that: the same scene tonality at different light levels must
/// produce different exposures.
final class ExposurePlannerTests: XCTestCase {

    private var limits: ExposurePlanner.DeviceLimits!
    private var motion: ExposurePlanner.MotionContext!

    override func setUp() {
        super.setUp()
        limits = ExposurePlanner.DeviceLimits(
            minShutterSeconds: 1.0 / 8000,
            maxShutterSeconds: 1,
            minISO: 50,
            maxISO: 3200
        )
        motion = ExposurePlanner.MotionContext(
            handShakeRadPerSec: 0.01,
            frameWidthPx: 4032,
            fieldOfViewDegrees: 70
        )
    }

    // MARK: - 1d(a): dim indoor vs bright outdoor, same brightness01

    func testDimIndoorVsBrightOutdoor_sameTonality_differentISO() {
        // System AE already normalized both probes toward mid-gray
        // (brightness01 ~0.45 in both) — the light level lives in E_auto.
        // Dim indoor: AE converged at 1/30 s × ISO 1600.
        let dim = ExposurePlanner.plan(
            eAuto: (1.0 / 30) * 1600, targetEV: 0,
            priority: .auto(shutterCapSeconds: 1.0 / 60),
            motion: motion, limits: limits)
        // Bright outdoor: AE converged at 1/2000 s × ISO 50.
        let bright = ExposurePlanner.plan(
            eAuto: (1.0 / 2000) * 50, targetEV: 0,
            priority: .auto(shutterCapSeconds: 1.0 / 60),
            motion: motion, limits: limits)

        XCTAssertGreaterThan(
            dim.iso, bright.iso,
            "same tonality, different light — ISO must follow E_auto")
        XCTAssertEqual(dim.iso, 3200, accuracy: 1)
        XCTAssertEqual(bright.iso, 50, accuracy: 1)
        // Both conserve the metered product (dim hits the max-ISO clamp but
        // still lands exactly on E_target here).
        XCTAssertEqual(
            dim.shutterSeconds * Double(dim.iso), (1.0 / 30) * 1600, accuracy: 0.01)
        XCTAssertEqual(
            bright.shutterSeconds * Double(bright.iso), (1.0 / 2000) * 50, accuracy: 1e-6)
        XCTAssertFalse(dim.clamped)
        XCTAssertFalse(bright.clamped)
    }

    // MARK: - 1d(b): shutter-priority conservation

    func testShutterPriority_conservesExposureProduct() {
        // eAuto chosen so the solved ISO stays inside [minISO, maxISO]
        // (no clamping) — conservation only holds on the unclamped path.
        let eAuto = 2.0
        let targetEV = 0.3
        let plan = ExposurePlanner.plan(
            eAuto: eAuto, targetEV: targetEV,
            priority: .shutter(seconds: 1.0 / 30),
            motion: motion, limits: limits)
        let eTarget = eAuto * pow(2, targetEV)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 30, accuracy: 1e-9)
        XCTAssertEqual(
            plan.shutterSeconds * Double(plan.iso), eTarget,
            accuracy: eTarget * 0.01, "shutter × ISO must equal E_target within 1%")
        XCTAssertFalse(plan.clamped)
    }

    // MARK: - 1d(c): clamping residual reporting

    func testClamping_reportsResidualEV() {
        // A 20 s "trails"-style target against a 1/3 s device max shutter.
        var shortLimits = limits!
        shortLimits.maxShutterSeconds = 1.0 / 3
        // E_target is 3 stops beyond what max shutter × max ISO can deliver.
        let eAuto = (1.0 / 3) * 3200 * 8
        let plan = ExposurePlanner.plan(
            eAuto: eAuto, targetEV: 0,
            priority: .shutter(seconds: 20),
            motion: motion, limits: shortLimits)

        XCTAssertTrue(plan.clamped)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 3, accuracy: 1e-9)
        XCTAssertEqual(plan.iso, 3200)
        // New sign convention: + = brighter than target, so an unreachable
        // 3-stop underexposure is −3.0.
        XCTAssertEqual(plan.residualEV, -3.0, accuracy: 0.01)
        XCTAssertEqual(plan.clampMessages.count, 1)
        XCTAssertEqual(
            plan.clampMessages[0],
            "Max shutter 1/3s on this lens — 3.0 stops short; tripod + Night mode recommended.")
    }

    func testShutterPriority_overexposedAtMinISO_shutterYields() {
        // Fixed 1/2 s shutter in a scene that needs 1/5 s at ISO 50: ISO
        // bottoms out, so the creative shutter yields to correct exposure
        // instead of shipping a ~1.3-stop overexposed frame.
        let plan = ExposurePlanner.plan(
            eAuto: 10, targetEV: 0,
            priority: .shutter(seconds: 1.0 / 2),
            motion: motion, limits: limits)
        XCTAssertEqual(plan.iso, 50)
        XCTAssertEqual(plan.shutterSeconds, 0.2, accuracy: 1e-9)
        XCTAssertEqual(plan.residualEV, 0, accuracy: 0.05)
        XCTAssertEqual(plan.yieldedFromShutterSeconds ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertTrue(
            plan.clampMessages.contains(where: { $0.contains("Bright light") }),
            "got: \(plan.clampMessages)")
    }

    func testShutterPriority_daylightPan_yieldsFromOneThirtieth() {
        // Direct sun: AE meters ~1/4000 s at ISO 50. A 1/30 s pan would be
        // ~7 stops over — the plan must come back correctly exposed.
        let eAuto = (1.0 / 4000) * 50
        let plan = ExposurePlanner.plan(
            eAuto: eAuto, targetEV: 0,
            priority: .shutter(seconds: 1.0 / 30),
            motion: motion, limits: limits)
        XCTAssertEqual(plan.iso, 50)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 4000, accuracy: 1e-9)
        XCTAssertEqual(plan.residualEV, 0, accuracy: 0.05)
        XCTAssertNotNil(plan.yieldedFromShutterSeconds)
    }

    func testClamping_overexposedEvenAtFastestShutter() {
        // Brighter than min ISO at the fastest shutter allows: the shutter
        // yields as far as it can and the residual is still reported.
        let plan = ExposurePlanner.plan(
            eAuto: 0.001, targetEV: 0,
            priority: .shutter(seconds: 1.0 / 2),
            motion: motion, limits: limits)
        XCTAssertTrue(plan.clamped)
        XCTAssertEqual(plan.iso, 50)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 8000, accuracy: 1e-12)
        XCTAssertGreaterThan(plan.residualEV, 0)
        XCTAssertTrue(
            plan.clampMessages.contains(where: { $0.contains("Overexposed") }),
            "got: \(plan.clampMessages)")
    }

    func testShutterPriority_underexposedNeverLengthens() {
        // Dark scene at max ISO: the creative shutter is kept and the
        // residual is reported (no yield in this direction).
        let plan = ExposurePlanner.plan(
            eAuto: 1000, targetEV: 0,
            priority: .shutter(seconds: 1.0 / 30),
            motion: motion, limits: limits)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 30, accuracy: 1e-12)
        XCTAssertEqual(plan.iso, 3200)
        XCTAssertLessThan(plan.residualEV, 0)
        XCTAssertNil(plan.yieldedFromShutterSeconds)
    }

    // MARK: - 1d(d): face +0.7 EV

    func testFaceEVOffset_scalesExposureByTwoToThePointSeven() {
        let base = ExposurePlanner.plan(
            eAuto: 1.0, targetEV: 0,
            priority: .shutter(seconds: 1.0 / 60),
            motion: motion, limits: limits)
        let face = ExposurePlanner.plan(
            eAuto: 1.0, targetEV: 0.7,
            priority: .shutter(seconds: 1.0 / 60),
            motion: motion, limits: limits)
        let baseE = base.shutterSeconds * Double(base.iso)
        let faceE = face.shutterSeconds * Double(face.iso)
        XCTAssertEqual(
            faceE, baseE * pow(2, 0.7), accuracy: baseE * 1e-6,
            "+0.7 EV must multiply the exposure product by 2^0.7")
        XCTAssertEqual(face.targetEV, 0.7, accuracy: 1e-12)
    }

    // MARK: - 1d(e): motion limit shortens the shutter

    func testMotionLimit_shortensShutter() {
        var still = motion!
        still.handShakeRadPerSec = 0.001
        var shaky = motion!
        shaky.handShakeRadPerSec = 0.5

        // eAuto chosen so neither plan hits the ISO rails (conservation
        // only holds on the unclamped path).
        let pStill = ExposurePlanner.plan(
            eAuto: 0.5, targetEV: 0, priority: .auto(),
            motion: still, limits: limits)
        let pShaky = ExposurePlanner.plan(
            eAuto: 0.5, targetEV: 0, priority: .auto(),
            motion: shaky, limits: limits)

        XCTAssertLessThan(
            pShaky.shutterSeconds, pStill.shutterSeconds,
            "gyro motion must shorten the .auto shutter")
        // Both still conserve E_target (ISO absorbs the difference).
        XCTAssertEqual(
            pShaky.shutterSeconds * Double(pShaky.iso), 0.5, accuracy: 0.01)
        XCTAssertEqual(
            pStill.shutterSeconds * Double(pStill.iso), 0.5, accuracy: 0.01)
    }

    // MARK: - limit helpers

    func testHandheldLimit_oneOverTwoF() {
        // 70° (horizontal) FOV → f_35 ≈ 25.7 mm → 1/(2f) ≈ 1/51 s.
        let hl = ExposurePlanner.handheldLimitSeconds(fieldOfViewDegrees: 70)
        XCTAssertEqual(hl, 1.0 / 51.4, accuracy: 0.002)
    }

    func testMotionLimit_blurBudgetOverOmegaFocalPx() {
        // Default 1.5 px budget / (0.01 rad/s × 2879 px) ≈ 0.0521 s at
        // 4032 px / 70°. The default matches SettingsSolver's tShake/tMotion
        // budget so the planner cannot silently re-tighten a recipe cap.
        let ml = ExposurePlanner.motionLimitSeconds(
            handShakeRadPerSec: 0.01, frameWidthPx: 4032, fieldOfViewDegrees: 70)
        XCTAssertEqual(ml, 0.0521, accuracy: 0.002)
    }

    func testAutoPlan_gyroLimit_usesSolverBlurBudget() {
        // Standing on the Strip at night: gyro 0.1 rad/s, recipe cap 1/30 s.
        // With the aligned 1.5 px budget the gyro limit is ~1/192 s, so the
        // plan runs a longer shutter and ~0.6 EV less ISO than the old 1.0 px
        // budget (~1/288 s) allowed for the same metered product.
        let nightMotion = ExposurePlanner.MotionContext(
            handShakeRadPerSec: 0.1,
            frameWidthPx: 4032,
            fieldOfViewDegrees: 70)
        let eAuto = (1.0 / 300) * 2555.0 // ≈ what system AE metered
        let plan = ExposurePlanner.plan(
            eAuto: eAuto, targetEV: 0,
            priority: .auto(shutterCapSeconds: 1.0 / 30),
            motion: nightMotion, limits: limits)
        XCTAssertEqual(plan.shutterSeconds, 1.5 / (0.1 * 2879), accuracy: 0.001)
        XCTAssertLessThan(plan.iso, 2000)
        XCTAssertEqual(
            plan.shutterSeconds * Double(plan.iso), eAuto, accuracy: 0.05)
    }

    // MARK: - .auto dark-scene yield (Dec 25 2026 night telemetry)

    func testAuto_nightShortfallOverOneStop_lengthensPastCapToReachTarget() {
        // Tonight's failure shape (Las Vegas, build 97/98): the metered
        // product 19.01 needs ~1/188 s at the format's ISO 3584 ceiling,
        // but handshake 0.284 rad/s caps the shutter at ~1/545 s. The old
        // split wrote the plan anyway — 1/545 s × 3584, ~1.5 stops under
        // target (telemetry: plan_residual_ev −0.6…−2.2, verify initial
        // error matching, guard reverted). The cap now yields.
        var nightLimits = limits!
        nightLimits.maxISO = 3584
        let nightMotion = ExposurePlanner.MotionContext(
            handShakeRadPerSec: 0.284,
            frameWidthPx: 4032,
            fieldOfViewDegrees: 70)
        let plan = ExposurePlanner.plan(
            eAuto: 19.01, targetEV: 0,
            priority: .auto(),
            motion: nightMotion, limits: nightLimits)
        // The shutter lengthens to exactly E_target / maxISO — the least
        // cap exceedance that exposes correctly.
        XCTAssertEqual(plan.shutterSeconds, 19.01 / 3584, accuracy: 1e-4)
        XCTAssertEqual(plan.iso, 3584, accuracy: 1)
        XCTAssertEqual(plan.residualEV, 0, accuracy: 0.02)
        XCTAssertFalse(plan.clamped)
        // The reported cap is still the motion cap (verify / bracket
        // semantics unchanged) — the planned shutter now exceeds it.
        let gyroCap = ExposurePlanner.motionLimitSeconds(
            handShakeRadPerSec: 0.284, frameWidthPx: 4032, fieldOfViewDegrees: 70)
        XCTAssertEqual(plan.shutterCapSeconds ?? -1, gyroCap, accuracy: 1e-4)
        XCTAssertGreaterThan(plan.shutterSeconds, plan.shutterCapSeconds ?? 0)
        XCTAssertTrue(
            plan.clampMessages.contains { $0.contains("lengthened the shutter") },
            "got: \(plan.clampMessages)")
    }

    func testAuto_smallShortfall_staysAtMotionCap() {
        // A ≤ 0.3 EV shortfall is within tolerance: the cap holds and the
        // residual is reported, exactly as before the yield existed.
        // Gyro cap at 0.1 rad/s ≈ 0.00521 s; E chosen so cap × maxISO
        // lands 0.2 EV under target.
        let cap = ExposurePlanner.motionLimitSeconds(
            handShakeRadPerSec: 0.1, frameWidthPx: 4032, fieldOfViewDegrees: 70)
        let eAuto = cap * 3200 * pow(2.0, 0.2)
        let plan = ExposurePlanner.plan(
            eAuto: eAuto, targetEV: 0,
            priority: .auto(),
            motion: ExposurePlanner.MotionContext(
                handShakeRadPerSec: 0.1, frameWidthPx: 4032, fieldOfViewDegrees: 70),
            limits: limits)
        XCTAssertEqual(plan.shutterSeconds, cap, accuracy: 1e-4)
        XCTAssertEqual(plan.iso, 3200, accuracy: 1)
        XCTAssertEqual(plan.residualEV, -0.2, accuracy: 0.02)
        XCTAssertFalse(
            plan.clampMessages.contains { $0.contains("lengthened") },
            "got: \(plan.clampMessages)")
    }

    func testAuto_shortfallBeyondDeviceMaxShutter_reportsResidual() {
        // Even the yield cannot reach: the device max shutter binds. The
        // plan lengthens to the device max and reports the rest truthfully.
        var cappedLimits = limits!
        cappedLimits.maxISO = 3584
        cappedLimits.maxShutterSeconds = 1.0 / 300
        let plan = ExposurePlanner.plan(
            eAuto: 19.01, targetEV: 0,
            priority: .auto(),
            motion: ExposurePlanner.MotionContext(
                handShakeRadPerSec: 0.284, frameWidthPx: 4032, fieldOfViewDegrees: 70),
            limits: cappedLimits)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 300, accuracy: 1e-9)
        XCTAssertEqual(plan.iso, 3584, accuracy: 1)
        XCTAssertEqual(plan.residualEV, -0.67, accuracy: 0.02)
        XCTAssertTrue(plan.clamped)
        XCTAssertTrue(
            plan.clampMessages.contains { $0.contains("Max shutter") },
            "got: \(plan.clampMessages)")
        XCTAssertFalse(
            plan.clampMessages.contains { $0.contains("lengthened") },
            "got: \(plan.clampMessages)")
    }

    // MARK: - .auto subject-motion floor (Dec 26 2026, build 101 sample 15)

    func testAuto_subjectMotionFloor_boundsYieldAndCap() {
        // A subject crossing the frame at 300 px/s: the floor is
        // 1.5/300 = 1/200 s. The dark target (E = 32) wants 1/100 s at
        // max ISO — without the floor the shake yield would lengthen to
        // exactly that and smear the subject; with it, the shutter stops
        // at the floor, ISO stays maxed, and the −1 EV residual stands.
        let floorMotion = ExposurePlanner.MotionContext(
            handShakeRadPerSec: 0.01, frameWidthPx: 4032, fieldOfViewDegrees: 70,
            subjectRelativeSpeedPxPerSec: 300)
        let plan = ExposurePlanner.plan(
            eAuto: 32, targetEV: 0,
            priority: .auto(),
            motion: floorMotion, limits: limits)
        XCTAssertEqual(plan.shutterSeconds, 1.5 / 300, accuracy: 1e-4)
        XCTAssertEqual(plan.iso, 3200, accuracy: 1)
        XCTAssertEqual(plan.residualEV, -1.0, accuracy: 0.02)
        XCTAssertEqual(plan.motionFloorCapSeconds ?? -1, 1.5 / 300, accuracy: 1e-4)
        XCTAssertTrue(
            plan.clampMessages.contains { $0.contains("Moving subject") },
            "got: \(plan.clampMessages)")
        XCTAssertFalse(
            plan.clampMessages.contains { $0.contains("lengthened the shutter past the shake-safe") },
            "got: \(plan.clampMessages)")
    }

    func testAuto_slowDrift_belowFloorThreshold_floorInert() {
        // 40 px/s is drift, not motion (≤ 50 px/s threshold): the same
        // scene plans exactly as it did before the floor existed — the
        // handheld limit binds, ISO floats, no floor is recorded.
        let driftMotion = ExposurePlanner.MotionContext(
            handShakeRadPerSec: 0.01, frameWidthPx: 4032, fieldOfViewDegrees: 70,
            subjectRelativeSpeedPxPerSec: 40)
        let plan = ExposurePlanner.plan(
            eAuto: 32, targetEV: 0,
            priority: .auto(),
            motion: driftMotion, limits: limits)
        let handheld = ExposurePlanner.handheldLimitSeconds(fieldOfViewDegrees: 70)
        XCTAssertEqual(plan.shutterSeconds, handheld, accuracy: 1e-4)
        XCTAssertEqual(plan.residualEV, 0, accuracy: 0.02)
        XCTAssertNil(plan.motionFloorCapSeconds)
    }

    func testAuto_tripodSteady_darkShortfall_capStillBounds() {
        // Tripod + dark: the cap is the recipe's subject-motion objective
        // (freeze at 1/125 s), not a shake limit — it does not yield even
        // when cap × maxISO falls ~2 stops short. The residual is reported
        // truthfully instead of smearing the subject the recipe exists to
        // freeze.
        var tripod = motion!
        tripod.isTripodSteady = true
        let plan = ExposurePlanner.plan(
            eAuto: 100, targetEV: 0,
            priority: .auto(shutterCapSeconds: 1.0 / 125),
            motion: tripod, limits: limits)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 125, accuracy: 1e-9)
        XCTAssertEqual(plan.iso, 3200, accuracy: 1)
        XCTAssertEqual(plan.residualEV, -1.97, accuracy: 0.02)
        XCTAssertFalse(
            plan.clampMessages.contains { $0.contains("lengthened") },
            "got: \(plan.clampMessages)")
    }

    // MARK: - priorities

    func testIsoPriority_pinsISO_solvesShutter() {
        let plan = ExposurePlanner.plan(
            eAuto: 2.0, targetEV: 0,
            priority: .iso(value: 100),
            motion: motion, limits: limits)
        XCTAssertEqual(plan.iso, 100)
        XCTAssertEqual(plan.shutterSeconds, 0.02, accuracy: 1e-9)
        XCTAssertFalse(plan.clamped)
    }

    func testSystemAuto_writesNoCustomExposure() {
        let plan = ExposurePlanner.plan(
            eAuto: 2.0, targetEV: 0.3,
            priority: .systemAuto,
            motion: motion, limits: limits)
        XCTAssertFalse(plan.useCustomExposure)
        XCTAssertFalse(plan.clamped)
        XCTAssertTrue(plan.clampMessages.isEmpty)
    }

    // MARK: - A2: the recipe cap can only shorten the shutter

    func testAuto_recipeCap_cannotLengthenBeyondDerivedLimits() {
        // The solver passes its own motion objective (min(tShake, tMotion))
        // as the cap — but a cap LONGER than the derived handheld/motion
        // limits must not lengthen the shutter (that was the A2 bug).
        // handShake 0.01, 70° FOV, 4032 px → derived cap = 1/(2f) ≈ 1/51 s.
        let plan = ExposurePlanner.plan(
            eAuto: 13.333, targetEV: 0,
            priority: .auto(shutterCapSeconds: 0.052),
            motion: motion, limits: limits)
        let handheld = ExposurePlanner.handheldLimitSeconds(fieldOfViewDegrees: 70)
        XCTAssertLessThanOrEqual(plan.shutterSeconds, handheld + 1e-9)
        XCTAssertEqual(plan.shutterSeconds, handheld, accuracy: 0.002)
        XCTAssertEqual(plan.shutterCapSeconds ?? -1, handheld, accuracy: 0.002)
        XCTAssertEqual(plan.shutterSeconds * Double(plan.iso), 13.333, accuracy: 0.01)
    }

    func testAuto_recipeCap_canShortenShutter() {
        // A cap shorter than the derived limits is honored.
        let plan = ExposurePlanner.plan(
            eAuto: 13.333, targetEV: 0,
            priority: .auto(shutterCapSeconds: 1.0 / 125),
            motion: motion, limits: limits)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 125, accuracy: 1e-9)
        XCTAssertEqual(plan.shutterCapSeconds ?? -1, 1.0 / 125, accuracy: 1e-9)
        XCTAssertEqual(plan.shutterSeconds * Double(plan.iso), 13.333, accuracy: 0.01)
    }

    func testAuto_nilGyro_usesTypicalHandheldShake() {
        // Unavailable gyro (0) must not balloon the cap to many seconds —
        // it is treated as 0.03 rad/s typical handheld, and the shutter stays
        // within the 1/(2f) limit.
        var noGyro = motion!
        noGyro.handShakeRadPerSec = 0
        let plan = ExposurePlanner.plan(
            eAuto: 13.333, targetEV: 0,
            priority: .auto(),
            motion: noGyro, limits: limits)
        let handheld = ExposurePlanner.handheldLimitSeconds(fieldOfViewDegrees: 70)
        XCTAssertLessThanOrEqual(plan.shutterSeconds, handheld + 1e-9)
        // 0.03 rad/s at 4032 px / 70° with the 1.5 px budget →
        // 1.5/(0.03 × 2879 px) ≈ 0.0174 s.
        XCTAssertEqual(plan.shutterSeconds, 0.0174, accuracy: 0.001)
        XCTAssertEqual(plan.shutterCapSeconds ?? -1, 0.0174, accuracy: 0.001)
    }

    func testAuto_tripodSteady_allowsLongShutter() {
        // Tripod-steady drops the shake-derived limits: the shutter may run
        // to the device max (1 s here), with a truthful clamp message.
        var tripod = motion!
        tripod.isTripodSteady = true
        let plan = ExposurePlanner.plan(
            eAuto: 100, targetEV: 0,
            priority: .auto(),
            motion: tripod, limits: limits)
        XCTAssertEqual(plan.shutterSeconds, 1.0, accuracy: 1e-9)
        XCTAssertEqual(plan.shutterCapSeconds ?? -1, 1.0, accuracy: 1e-9)
        XCTAssertTrue(
            plan.clampMessages.contains("Tripod detected — long shutter"),
            "got: \(plan.clampMessages)")
    }

    func testAuto_tripodSteady_recipeCapStillBounds() {
        // On a tripod the recipe's own motion objective still applies — e.g.
        // freezing subject motion at 1/125 s.
        var tripod = motion!
        tripod.isTripodSteady = true
        let plan = ExposurePlanner.plan(
            eAuto: 100, targetEV: 0,
            priority: .auto(shutterCapSeconds: 1.0 / 125),
            motion: tripod, limits: limits)
        XCTAssertEqual(plan.shutterSeconds, 1.0 / 125, accuracy: 1e-9)
    }

    func testShutterCapSeconds_nilForNonAutoPriorities() {
        let shutterPlan = ExposurePlanner.plan(
            eAuto: 2.0, targetEV: 0,
            priority: .shutter(seconds: 1.0 / 30),
            motion: motion, limits: limits)
        XCTAssertNil(shutterPlan.shutterCapSeconds)
        let isoPlan = ExposurePlanner.plan(
            eAuto: 2.0, targetEV: 0,
            priority: .iso(value: 100),
            motion: motion, limits: limits)
        XCTAssertNil(isoPlan.shutterCapSeconds)
        let autoPlan = ExposurePlanner.plan(
            eAuto: 2.0, targetEV: 0,
            priority: .systemAuto,
            motion: motion, limits: limits)
        XCTAssertNil(autoPlan.shutterCapSeconds)
    }

    // MARK: - solver integration (targetEV composition + Phase 4 hook)

    private func solverCaps() -> DeviceCapabilities {
        DeviceCapabilities(
            supportsCustomExposure: true,
            supportsExposureTargetBias: true,
            supportsWhiteBalanceLock: true,
            supportsFocusLock: true,
            minExposureSeconds: 1.0 / 8000,
            maxExposureSeconds: 1,
            minISO: 50,
            maxISO: 3200,
            minEV: -2,
            maxEV: 2,
            deviceTypeName: "wide")
    }

    private func solverFeatures() -> SceneFeatures {
        var f = SceneFeatures()
        f.meteredExposureSeconds = 1.0 / 60
        f.meteredISO = 800
        f.sceneEV100 = 4.6
        f.handShakeRadPerSec = 0.01
        return f
    }

    func testSolver_learnedEVOffset_feedsPlanner() {
        // Phase 4 hook: a learned +0.5 EV must flow into the plan and the UI.
        let base = SettingsSolver.solve(
            recipeId: "sharp-front-to-back", features: solverFeatures(),
            capabilities: solverCaps(),
            context: SettingsSolver.SolveContext(
                frameWidthPx: 1150, fieldOfViewDegrees: 70, currentWBGains: nil))
        let learned = SettingsSolver.solve(
            recipeId: "sharp-front-to-back", features: solverFeatures(),
            capabilities: solverCaps(),
            context: SettingsSolver.SolveContext(
                frameWidthPx: 1150, fieldOfViewDegrees: 70, currentWBGains: nil),
            learnedEVOffset: 0.5)

        XCTAssertEqual(base.targetEV ?? -1, 0, accuracy: 1e-9)
        XCTAssertEqual(learned.targetEV ?? -1, 0.5, accuracy: 1e-9)
        XCTAssertEqual(learned.phoneTargets.ev, "+0.5")
        let baseISO = Float(base.phoneTargets.iso ?? "") ?? -1
        let learnedISO = Float(learned.phoneTargets.iso ?? "") ?? -1
        // Same shutter (motion cap unchanged) → ISO scales by 2^0.5.
        XCTAssertEqual(
            learned.phoneTargets.exposureDurationSec ?? -1,
            base.phoneTargets.exposureDurationSec ?? -2, accuracy: 1e-9)
        XCTAssertEqual(Double(learnedISO) / Double(baseISO), pow(2, 0.5), accuracy: 0.01)
    }

    func testSolver_forceSystemAutoExposure_stripsCustomExposure() {
        // Thermal .critical: rules still pick the recipe, but no custom
        // shutter/ISO is written — system auto stays in charge.
        let sol = SettingsSolver.solve(
            recipeId: "portrait-pop", features: solverFeatures(),
            capabilities: solverCaps(),
            context: SettingsSolver.SolveContext(
                frameWidthPx: 1150, fieldOfViewDegrees: 70, currentWBGains: nil),
            forceSystemAutoExposure: true)
        XCTAssertNil(sol.phoneTargets.exposureDurationSec)
        XCTAssertNil(sol.phoneTargets.iso)
        XCTAssertNil(sol.targetEV)
        XCTAssertTrue(
            sol.clampMessages.contains(where: { $0.contains("system auto") }),
            "got: \(sol.clampMessages)")
        // Non-exposure targets (focus, zoom) still apply.
        XCTAssertEqual(sol.phoneTargets.zoom, 2.0)
    }
}
