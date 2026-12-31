import XCTest
@testable import PhotoRecipes

/// When a recipe's exposure is solved again after the light changed (`RecipeExposureWatch`).
final class RecipeExposureWatchTests: XCTestCase {
    private typealias Request = RecipeExposureSolver.Request
    private typealias Reading = RecipeExposureWatch.Reading

    private let panning = Request(shutterSeconds: 1.0 / 30)
    private let pets = Request(shutterFloorSeconds: 1.0 / 250)
    private let trails = Request(shutterSeconds: 1, isoCap: 200, isTripod: true)

    /// A fixed exposure, with the meter `stops` from where it wants to be.
    private func fixed(_ stops: Float) -> Reading {
        Reading(isCustom: true, shutterSeconds: 1.0 / 30, iso: 100, targetOffset: stops)
    }

    private func auto(_ denominator: Double, iso: Float = 50, bias: Float = 0) -> Reading {
        Reading(isCustom: false, shutterSeconds: 1 / denominator, iso: iso, bias: bias)
    }

    /// Solved at 0 s with the first settled reading taken at 5 s.
    private func watch(_ request: Request, reference: Reading, bias: Float = 0) -> RecipeExposureWatch {
        var w = RecipeExposureWatch(request: request)
        w.didSolve(solution(custom: reference.isCustom), bias: bias, at: 0)
        XCTAssertFalse(w.shouldSolve(reference, at: 5))
        return w
    }

    private func solution(custom: Bool, expectedOffset: Double = 0) -> RecipeExposureSolver.Solution {
        .init(exposure: custom ? .custom(shutterSeconds: 1.0 / 30, iso: 100) : .auto(ev: 0),
              expectedOffset: expectedOffset)
    }

    /// Feeds the same reading four times a second. Returns the seconds until a solve is due.
    private func secondsUntilDue(
        _ w: inout RecipeExposureWatch, _ reading: Reading, from start: Double = 10, for seconds: Double = 20
    ) -> Double? {
        stride(from: 0, through: seconds, by: 0.25).first { w.shouldSolve(reading, at: start + $0) }
    }

    // MARK: - Fixed exposure

    func testDarkerOrBrighterLight_solvesAgainOnceItLasts() {
        for stops: Float in [-7, -0.8, 0.8, 7] {
            var w = watch(panning, reference: fixed(0))
            XCTAssertEqual(secondsUntilDue(&w, fixed(stops)), 1.5, "\(stops)")
        }
    }

    func testSmallChange_isLeftAlone() {
        for stops: Float in [-0.6, 0, 0.6] {
            var w = watch(panning, reference: fixed(0))
            XCTAssertNil(secondsUntilDue(&w, fixed(stops)), "\(stops)")
        }
    }

    /// A recipe may sit off the meter on purpose, or because the phone can do no more.
    func testChangeCountsFromTheOffsetAfterTheSolve() {
        var w = RecipeExposureWatch(request: panning)
        w.didSolve(solution(custom: true, expectedOffset: -4), bias: 0, at: 0)
        XCTAssertFalse(w.shouldSolve(fixed(-4.2), at: 5))
        XCTAssertNil(secondsUntilDue(&w, fixed(-4.2)))
        XCTAssertEqual(secondsUntilDue(&w, fixed(-3), from: 40), 1.5)
    }

    func testShortFlash_doesNotSolve() {
        var w = watch(panning, reference: fixed(0))
        for second in 0..<30 {
            XCTAssertFalse(w.shouldSolve(fixed(5), at: 10 + Double(second)))
            XCTAssertFalse(w.shouldSolve(fixed(0.1), at: 10.5 + Double(second)))
        }
    }

    func testTripodRecipe_waitsForPassingHeadlights() {
        var w = watch(trails, reference: fixed(0))
        XCTAssertNil(secondsUntilDue(&w, fixed(2), from: 10, for: 3.5))
        XCTAssertFalse(w.shouldSolve(fixed(0), at: 14))
        XCTAssertEqual(secondsUntilDue(&w, fixed(2), from: 20), 4)
    }

    func testLightFromOneSideToTheOther_startsTheWaitAgain() {
        var w = watch(panning, reference: fixed(0))
        XCTAssertNil(secondsUntilDue(&w, fixed(3), from: 10, for: 1.25))
        XCTAssertEqual(secondsUntilDue(&w, fixed(-3), from: 11.5), 1.5)
    }

    /// Hysteresis: a change that started keeps counting while it hovers just under the threshold.
    func testWobbleAroundTheThreshold_stillSolves() {
        var w = watch(panning, reference: fixed(0))
        XCTAssertFalse(w.shouldSolve(fixed(-0.8), at: 10))
        XCTAssertFalse(w.shouldSolve(fixed(-0.5), at: 10.5))
        XCTAssertTrue(w.shouldSolve(fixed(-0.8), at: 11.5))
    }

    // MARK: - Auto exposure

    func testAutoCrossingTheShutterFloor_solves() {
        var w = watch(pets, reference: auto(2000))
        XCTAssertNil(secondsUntilDue(&w, auto(255)), "still faster than 1/250s")
        XCTAssertEqual(secondsUntilDue(&w, auto(60, iso: 400), from: 40), 1.5)
    }

    func testAutoCrossingTheISOCap_solves() {
        var w = watch(Request(ev: -0.7, isoCap: 1600), reference: auto(60, iso: 800, bias: -0.7), bias: -0.7)
        XCTAssertNil(secondsUntilDue(&w, auto(60, iso: 1700, bias: -0.7)), "within 10%")
        XCTAssertEqual(secondsUntilDue(&w, auto(60, iso: 2400, bias: -0.7), from: 40), 1.5)
    }

    /// EV can move the shutter where the solver expected it to move ISO. Solving again gives the
    /// same answer, so wait for the light to change.
    func testAutoPastARuleSinceTheSolve_doesNotLoop() {
        var w = watch(Request(isoCap: 1600), reference: auto(60, iso: 1900))
        XCTAssertNil(secondsUntilDue(&w, auto(60, iso: 1950)))
        XCTAssertEqual(secondsUntilDue(&w, auto(60, iso: 3400), from: 40), 1.5)
    }

    func testAutoWithinTheRules_followsTheLightByItself() {
        var w = watch(pets, reference: auto(300))
        XCTAssertNil(secondsUntilDue(&w, auto(8000)))
    }

    // MARK: - After a solve

    func testReadingsWhileTheSolveSettles_areIgnored() {
        var w = RecipeExposureWatch(request: trails)
        w.didSolve(.init(exposure: .custom(shutterSeconds: 1, iso: 100)), bias: 0, at: 0)
        XCTAssertFalse(w.shouldSolve(fixed(-7), at: 2.4), "a 1s shutter needs two frames")
    }

    /// The phone was raised while the recipe was metering.
    func testLightChangedDuringTheSolve_solvesAtOnceButNotForever() {
        var w = RecipeExposureWatch(request: panning)
        var solves = 0
        for i in 0..<10 {
            w.didSolve(solution(custom: true), bias: 0, at: Double(i) * 10)
            if w.shouldSolve(fixed(-3), at: Double(i) * 10 + 5) { solves += 1 } else { break }
        }
        XCTAssertEqual(solves, 3)
        XCTAssertNil(secondsUntilDue(&w, fixed(-3), from: 200))
    }

    func testCameraBackOnPlainAuto_solves() {
        var restarted = watch(panning, reference: fixed(0))
        XCTAssertTrue(restarted.shouldSolve(auto(60), at: 10))
        var lostEV = watch(Request(ev: -0.3, shutterFloorSeconds: 1.0 / 250), reference: auto(900, bias: -0.3), bias: -0.3)
        XCTAssertTrue(lostEV.shouldSolve(auto(900), at: 10))
    }

    func testCameraThatNeverTakesTheExposure_isNotSolvedForever() {
        var w = RecipeExposureWatch(request: panning)
        for i in 0..<3 {
            w.didSolve(solution(custom: true), bias: 0, at: Double(i) * 10)
            XCTAssertTrue(w.shouldSolve(auto(60), at: Double(i) * 10 + 5))
        }
        w.didSolve(solution(custom: true), bias: 0, at: 30)
        XCTAssertNil(secondsUntilDue(&w, auto(60), from: 35))
    }

    func testNewLensOrFormat_solvesAtOnce() {
        var w = watch(panning, reference: fixed(0))
        w.invalidate()
        XCTAssertTrue(w.shouldSolve(fixed(0), at: 5.25))
    }

    func testPhotoOrVideo_startsTheWaitAgain() {
        var w = watch(panning, reference: fixed(0))
        XCTAssertNil(secondsUntilDue(&w, fixed(-7), from: 10, for: 1.25))
        w.interrupt()
        XCTAssertEqual(secondsUntilDue(&w, fixed(-7), from: 60), 1.5)
    }

    // MARK: - Finder message

    func testNotice_showsOncePerKind() {
        var w = RecipeExposureWatch(request: panning)
        XCTAssertFalse(w.shouldShow(nil))
        XCTAssertTrue(w.shouldShow(.brightLight))
        XCTAssertTrue(w.shouldShow(.lowLight))
        XCTAssertFalse(w.shouldShow(.brightLight))
        XCTAssertFalse(w.shouldShow(.lowLight))
    }

    // MARK: - With the solver

    /// Whatever the solver leaves in auto exposure must not count as a broken rule.
    func testSolverAutoAnswer_neverAsksForAnotherSolve() {
        let limits = ExposurePlanner.DeviceLimits(
            minShutterSeconds: 1.0 / 8000, maxShutterSeconds: 1, minISO: 50, maxISO: 6400)
        for preset in ScenePresets.all {
            guard let request = preset.exposureRequest else { continue }
            for power in stride(from: -8.0, through: 8, by: 0.1) {
                let product = pow(2, power)
                let shutter = min(1.0 / 60, product / 50)
                let iso = Float(min(6400, product / shutter))
                let s = RecipeExposureSolver.solve(
                    request, metered: .init(shutterSeconds: shutter, iso: iso), limits: limits)
                guard case .auto(let ev) = s.exposure else { continue }
                var w = RecipeExposureWatch(request: request)
                w.didSolve(s, bias: Float(ev), at: 0)
                let settled = Reading(isCustom: false, shutterSeconds: shutter, iso: iso * Float(pow(2, ev)), bias: Float(ev))
                XCTAssertNil(secondsUntilDue(&w, settled), "\(preset.recipeId) 2^\(power)")
            }
        }
    }

    func testSolver_reportsTheOffsetTheMeterShouldRead() {
        let limits = ExposurePlanner.DeviceLimits(
            minShutterSeconds: 1.0 / 8000, maxShutterSeconds: 1, minISO: 50, maxISO: 6400)
        let street = RecipeExposureSolver.solve(
            .init(ev: -0.3, shutterFloorSeconds: 1.0 / 250), metered: .init(shutterSeconds: 1.0 / 60, iso: 400), limits: limits)
        XCTAssertEqual(street.expectedOffset, -0.3, accuracy: 0.05)
        XCTAssertNil(street.noticeKind)
        let dark = RecipeExposureSolver.solve(
            .init(shutterFloorSeconds: 1.0 / 250), metered: .init(shutterSeconds: 1.0 / 60, iso: 6400, targetOffset: -3), limits: limits)
        XCTAssertEqual(dark.expectedOffset, -1, accuracy: 0.05, "3 stops short, 1/15s gives back 2")
        XCTAssertEqual(dark.noticeKind, .tooDark)
    }
}
