import CoreMedia
import Foundation

/// Test seam for the closed-loop exposure verify (A1).
///
/// Production (`CameraSession`) issues real `setExposureModeCustom` writes;
/// tests inject a fake device. The seam models the four steps the loop needs:
/// issue-write → await sync → settle → read offset.
@MainActor
protocol ExposureWriteClock: AnyObject {
    /// Issues a custom-exposure write. Returns the completion handler's
    /// syncTime, or `.invalid` when the write couldn't be issued.
    func issueWrite(durationSeconds: Double, iso: Float) async -> CMTime
    /// Waits for the meter to reflect a write. Production waits
    /// `2 × max(activeVideoMaxFrameDuration, exposureDuration)`, ≤ 1.2 s.
    func settleAfterWrite(exposureDurationSeconds: Double) async
    /// Meter reading (`exposureTargetOffset`) while custom exposure is held;
    /// nil when it isn't (nothing to verify).
    func readExposureOffset() -> Float?
    /// The currently programmed exposure — the base for correction math.
    func currentExposure() -> (shutterSeconds: Double, iso: Float)
    /// Device limits, for clamping corrections.
    var isoRange: ClosedRange<Float> { get }
    var shutterRange: ClosedRange<Double> { get }
}

/// Closed-loop exposure verify + correct, in testable form (A1/A6).
///
/// The loop behind `CameraSession.verifyExposure`, extracted so unit tests can
/// drive it with a fake `ExposureWriteClock`. Invariants the tests pin:
/// one write per iteration, every read happens after the matching write's
/// sync, and the loop converges without overshooting.
@MainActor
enum ExposureVerifyLoop {

    struct Result {
        /// Final `offset − targetEV`, in stops.
        var residualEV: Double
        /// Correction writes issued.
        var iterations: Int
        /// True when a device limit (or the priority policy) clamped a correction.
        var clamped: Bool
        /// Error measured before any correction, in stops.
        var initialError: Double
        /// False when custom exposure wasn't held — nothing was verified.
        var verified: Bool
        /// Correction writes that changed ISO (a write may also move shutter).
        var isoCorrections: Int = 0
        /// Correction writes that changed shutter.
        var shutterCorrections: Int = 0

        /// Closed-loop outcome for telemetry: `converged`, `clamped`,
        /// `residual`, or `unverified`. Distinguishes an exposure miss from a
        /// later recipe override.
        var convergenceStatus: String {
            ExposureVerifyLoop.convergenceStatus(
                verified: verified, residualEV: residualEV, clamped: clamped, ran: true)
        }
    }

    /// Deadband the loop treats as settled, in stops. Matches the `|error| >
    /// convergenceToleranceEV` correction threshold in `run`. Tightened from
    /// 0.3 to 0.15 EV at the user's word (Dec 25, 2026): a build-97 capture
    /// had passed as "converged" with a +0.293 EV residual and no correction.
    static let convergenceToleranceEV = 0.15

    /// Structured verify outcome. `ran` is false when Pass 1 never entered the
    /// loop (coach-only, system auto, thermal fallback). `reverted` is true
    /// when the darkening guard discarded the custom exposure after verify.
    nonisolated static func convergenceStatus(
        verified: Bool,
        residualEV: Double,
        clamped: Bool,
        ran: Bool,
        reverted: Bool = false
    ) -> String {
        if reverted { return "reverted" }
        if !ran { return "skipped" }
        if !verified { return "unverified" }
        if abs(residualEV) <= convergenceToleranceEV { return "converged" }
        if clamped { return "clamped" }
        return "residual"
    }

    /// Additive verify props for the `run_id` success / override events.
    /// Empty residual fields when the loop did not run.
    nonisolated static func telemetryProps(
        residualEV: Double?,
        iterations: Int,
        isoCorrections: Int,
        shutterCorrections: Int,
        clamped: Bool,
        initialError: Double?,
        verified: Bool,
        ran: Bool,
        reverted: Bool = false
    ) -> [String: String] {
        let status = convergenceStatus(
            verified: verified,
            residualEV: residualEV ?? 0,
            clamped: clamped,
            ran: ran,
            reverted: reverted)
        let converged = status == "converged"
        return [
            "verify_status": status,
            "verify_converged": converged ? "1" : "0",
            "verify_iso_n": ran ? "\(isoCorrections)" : "",
            "verify_shutter_n": ran ? "\(shutterCorrections)" : "",
            "verify_clamped": ran ? (clamped ? "1" : "0") : "",
            "verify_initial_error": {
                guard ran, let initialError else { return "" }
                return String(format: "%.2f", initialError)
            }(),
            "verify_iterations": "\(iterations)",
            "verify_residual_ev": residualEV.map { String(format: "%.2f", $0) } ?? "",
        ]
    }

    /// The full exposure a correction step writes.
    struct Correction {
        var shutterSeconds: Double
        var iso: Float
        var clamped: Bool
    }

    /// Runs the verify loop against `clock`.
    ///
    /// - Parameters:
    ///   - targetEV: composed exposure offset the plan targets, in stops.
    ///   - priority: recipe priority for the correction policy (A6).
    ///   - shutterCapSeconds: longest shutter the loop may move to under
    ///     `.auto` priority; nil = device limits only.
    ///   - maxIterations: maximum correction writes.
    static func run(
        targetEV: Double,
        priority: ExposurePlanner.Priority?,
        shutterCapSeconds: Double?,
        maxIterations: Int = 2,
        clock: ExposureWriteClock
    ) async -> Result {
        // The write that preceded verify (applyPhoneTargets awaited it, and
        // verifyExposure awaited any in-flight write); the meter still lags
        // ~2 frames after the sync time, so settle before the first read.
        let start = clock.currentExposure()
        await clock.settleAfterWrite(exposureDurationSeconds: start.shutterSeconds)

        var iterations = 0
        var isoCorrections = 0
        var shutterCorrections = 0
        var clamped = false
        var error = readStableError(targetEV: targetEV, clock: clock)
        let initialError = error ?? 0
        while let e = error, abs(e) > convergenceToleranceEV, iterations < maxIterations, !Task.isCancelled {
            // Never darken a frame the meter already reads as near-black.
            // `error = offset − targetEV`, so a large negative residual with
            // a positive "overexposed" sign is the wrong-way case; a
            // negative error still brightens. Implied offset uses the
            // already-read error so the fake clock is not consumed twice.
            let impliedOffset = e + targetEV
            if e > 0, impliedOffset <= ExposureSafetyGuard.nearBlackOffset {
                break
            }
            let current = clock.currentExposure()
            let target = correctionTarget(
                error: e, priority: priority, shutterCapSeconds: shutterCapSeconds,
                currentShutterSeconds: current.shutterSeconds, currentISO: current.iso,
                isoRange: clock.isoRange, shutterRange: clock.shutterRange)
            // No progress possible (already at the limits/policy edge) —
            // don't burn another write on an identical one.
            let shutterMoved = abs(target.shutterSeconds - current.shutterSeconds) > 1e-9
            let isoMoved = abs(Double(target.iso - current.iso)) > 1e-6
            guard shutterMoved || isoMoved else {
                clamped = true
                break
            }
            _ = await clock.issueWrite(durationSeconds: target.shutterSeconds, iso: target.iso)
            clamped = target.clamped || clamped
            iterations += 1
            if isoMoved { isoCorrections += 1 }
            if shutterMoved { shutterCorrections += 1 }
            await clock.settleAfterWrite(exposureDurationSeconds: target.shutterSeconds)
            error = readStableError(targetEV: targetEV, clock: clock)
        }
        return Result(
            residualEV: error ?? 0, iterations: iterations,
            clamped: clamped, initialError: initialError,
            verified: error != nil,
            isoCorrections: isoCorrections,
            shutterCorrections: shutterCorrections)
    }

    /// Underexposed (`error < 0`) → the shutter may only lengthen; overexposed
    /// → it may only shorten. Pure — unit-tested.
    nonisolated static func neverAgainstError(_ shutter: Double, current: Double, error: Double) -> Double {
        if error < 0 { return max(shutter, current) }
        if error > 0 { return min(shutter, current) }
        return shutter
    }

    /// Meter read with a stability gate: two consecutive readings must agree
    /// within 0.1 EV before the read is accepted; on disagreement the latest
    /// reading wins (the meter is still converging — the loop re-checks after
    /// the next settle anyway).
    private static func readStableError(targetEV: Double, clock: ExposureWriteClock) -> Double? {
        guard let first = clock.readExposureOffset() else { return nil }
        guard let second = clock.readExposureOffset() else { return Double(first) - targetEV }
        if abs(Double(second - first)) <= 0.1 {
            return (Double(first) + Double(second)) / 2 - targetEV
        }
        return Double(second) - targetEV
    }

    /// One correction step for `error` (`offset − targetEV`, in stops).
    ///
    /// A6 policy:
    /// - `.shutter`: the shutter is the recipe's creative objective — ISO
    ///   first. Asymmetric when ISO clamps: overexposed at min ISO → the
    ///   shutter shortens (correct exposure is a hard constraint; a phone has
    ///   no ND); underexposed at max ISO → the shutter is never lengthened
    ///   and the residual is reported (`clamped`).
    /// - `.auto`: ISO first; when ISO clamps the shutter may move but never
    ///   beyond `shutterCapSeconds` (the recipe's motion cap; nil = device
    ///   limits, i.e. the historical behavior).
    /// - `.iso` / nil: historical ISO-first-then-shutter — when ISO clamps,
    ///   move the shutter within device limits to hold the exposure product.
    ///   Documented choice: with no creative shutter objective to protect,
    ///   holding the exposure via shutter beats leaving a residual.
    /// - `.systemAuto`: never write (verify only runs on custom exposure);
    ///   report clamped.
    ///
    /// Sign convention (A7-resolved): positive `exposureTargetOffset` means
    /// overexposed — brighter than target — so `error > 0` calls for less
    /// exposure and `factor = 2^(−error)` is correct as written. Do not flip
    /// the sign here.
    static func correctionTarget(
        error: Double,
        priority: ExposurePlanner.Priority?,
        shutterCapSeconds: Double?,
        currentShutterSeconds: Double,
        currentISO: Float,
        isoRange: ClosedRange<Float>,
        shutterRange: ClosedRange<Double>
    ) -> Correction {
        // A7-resolved: positive offset = overexposed, so 2^(−error) is correct.
        let factor = pow(2.0, -error)
        let wantISO = currentISO * Float(factor)
        let clampedISO = min(max(wantISO, isoRange.lowerBound), isoRange.upperBound)
        let isoClamped = clampedISO != wantISO

        switch priority {
        case .shutter:
            // Overexposed with ISO hitting its floor: exposure wins over the
            // creative shutter — shorten it just enough to make up what ISO
            // couldn't. Never lengthen it (underexposure stays a residual).
            if error > 0, isoClamped {
                let wantProduct = currentShutterSeconds * Double(currentISO) * factor
                let wantShutter = wantProduct / Double(clampedISO)
                let finalShutter = max(wantShutter, shutterRange.lowerBound)
                return Correction(
                    shutterSeconds: finalShutter, iso: clampedISO,
                    clamped: finalShutter != wantShutter)
            }
            return Correction(
                shutterSeconds: currentShutterSeconds, iso: clampedISO,
                clamped: isoClamped)
        case .auto:
            guard isoClamped else {
                return Correction(
                    shutterSeconds: currentShutterSeconds, iso: clampedISO,
                    clamped: false)
            }
            let cap = min(shutterCapSeconds ?? .infinity, shutterRange.upperBound)
            let wantShutter = currentShutterSeconds * factor
            var finalShutter = min(max(min(wantShutter, cap), shutterRange.lowerBound), shutterRange.upperBound)
            // P0: a correction never moves exposure the wrong way. Underexposed
            // with the motion cap below the current shutter used to SHORTEN the
            // shutter (min(want, cap)) — each "brighten" step made the frame darker.
            finalShutter = Self.neverAgainstError(finalShutter, current: currentShutterSeconds, error: error)
            return Correction(
                shutterSeconds: finalShutter, iso: clampedISO,
                clamped: finalShutter != wantShutter)
        case .iso, nil:
            guard isoClamped else {
                return Correction(
                    shutterSeconds: currentShutterSeconds, iso: clampedISO,
                    clamped: false)
            }
            let wantShutter = currentShutterSeconds * factor
            let finalShutter = Self.neverAgainstError(
                min(max(wantShutter, shutterRange.lowerBound), shutterRange.upperBound),
                current: currentShutterSeconds, error: error)
            return Correction(
                shutterSeconds: finalShutter, iso: clampedISO,
                clamped: finalShutter != wantShutter)
        case .systemAuto:
            return Correction(
                shutterSeconds: currentShutterSeconds, iso: currentISO,
                clamped: true)
        }
    }
}
