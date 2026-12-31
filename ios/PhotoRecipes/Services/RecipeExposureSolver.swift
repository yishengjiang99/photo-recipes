import Foundation

/// Turns a recipe's exposure rules (shutter, slowest shutter, ISO cap, EV) into the shutter
/// and ISO to write, at the brightness the meter asks for. A faster shutter raises
/// ISO and an ISO cap lengthens the shutter. When the light cannot support the
/// rules, correct exposure wins and the notice says what changed.
///
/// Pure: `CameraSession.applyRecipeExposure` meters and writes. The shutter × ISO
/// split itself is `ExposurePlanner`'s.
enum RecipeExposureSolver {

    struct Request: Equatable {
        /// Exposure offset in stops. Solved into shutter × ISO, because the phone
        /// ignores its EV dial once shutter and ISO are set.
        var ev: Double = 0
        /// Shutter the recipe is built around (180° video, a pan, a water blur).
        /// Always written, faster only when the light would overexpose it.
        var shutterSeconds: Double?
        /// Slowest shutter the recipe wants, in seconds.
        var shutterFloorSeconds: Double?
        var isoCap: Float?
        /// Long exposure on a tripod. In the dark the shutter lengthens as far as the
        /// phone allows, and ISO stays under the cap so moving lights do not blow out.
        var isTripod = false
    }

    /// What continuous auto exposure settled on at 0 EV.
    struct Metered: Equatable {
        var shutterSeconds: Double
        var iso: Float
        /// `exposureTargetOffset`: − means auto exposure is still darker than its target.
        var targetOffset: Float = 0
    }

    enum Exposure: Equatable {
        /// Auto exposure already follows the rules: leave it on so it keeps adapting.
        case auto(ev: Double)
        case custom(shutterSeconds: Double, iso: Float)
    }

    enum NoticeKind: Hashable { case brightLight, lowLight, tooDark }

    struct Solution: Equatable {
        var exposure: Exposure
        /// Stops from auto once the solution is written, + is brighter.
        var expectedOffset: Double = 0
        /// What was written, for the apply notes.
        var note: String?
        /// Set when the light forced a change to the recipe. Shown on the finder.
        var notice: String?
        var noticeKind: NoticeKind?
    }

    /// Slowest shutter for a braced, stabilised phone. The solver never goes slower,
    /// unless auto exposure itself did.
    static let handheldLimitSeconds = 1.0 / 15
    /// Rules within 5% of what auto exposure chose count as met.
    private static let slack = 1.05

    static func solve(
        _ request: Request,
        metered: Metered,
        limits: ExposurePlanner.DeviceLimits
    ) -> Solution {
        let eAuto = ExposurePlanner.compensatedEAuto(
            product: metered.shutterSeconds * Double(metered.iso),
            exposureTargetOffset: metered.targetOffset)
        guard eAuto.isFinite, eAuto > 0 else { return Solution(exposure: .auto(ev: request.ev)) }
        let target = eAuto * pow(2, request.ev)
        let floor = request.shutterFloorSeconds ?? .infinity
        let cap = request.isoCap ?? .infinity
        // The creative shutter if there is one, else auto's own, no slower than the floor.
        let start = request.shutterSeconds ?? min(metered.shutterSeconds, floor)

        // EV mostly moves the ISO auto exposure picks.
        let autoISO = Double(metered.iso) * pow(2, request.ev)
        guard request.shutterSeconds != nil
            || metered.shutterSeconds > floor * slack || autoISO > Double(cap) * slack else {
            return Solution(exposure: .auto(ev: request.ev))
        }

        var capped = limits
        capped.maxISO = min(limits.maxISO, max(cap, limits.minISO))
        func plan(_ shutter: Double, _ limits: ExposurePlanner.DeviceLimits) -> ExposurePlanner.Plan {
            ExposurePlanner.plan(
                eAuto: eAuto, targetEV: request.ev, priority: .shutter(seconds: shutter),
                motion: .init(handShakeRadPerSec: 0, frameWidthPx: 4032, fieldOfViewDegrees: 70),
                limits: limits)
        }
        func isDark(_ p: ExposurePlanner.Plan) -> Bool { p.residualEV < -0.05 }

        let handheld = max(handheldLimitSeconds, metered.shutterSeconds)
        var p = plan(start, capped)
        // At the ISO cap: lengthen the shutter, up to the recipe's floor or the handheld limit.
        if isDark(p) {
            let needed = target / Double(capped.maxISO)
            let slowest = request.isTripod
                ? limits.maxShutterSeconds
                : request.shutterFloorSeconds ?? request.shutterSeconds ?? handheld
            p = plan(max(p.shutterSeconds, min(needed, slowest)), capped)
        }
        // Still dark: ISO past the cap, then the shutter past the floor.
        if isDark(p), !request.isTripod { p = plan(p.shutterSeconds, limits) }
        if isDark(p), !request.isTripod {
            p = plan(max(p.shutterSeconds, min(target / Double(limits.maxISO), handheld)), limits)
        }

        let fromAuto = request.ev + p.residualEV
        let notice = notice(request, plan: p)
        return Solution(
            exposure: .custom(shutterSeconds: p.shutterSeconds, iso: p.iso),
            expectedOffset: fromAuto,
            note: "Exposure set to \(shutterText(p.shutterSeconds)), ISO \(RecipeCameraMapper.formatISO(p.iso)), "
                + (abs(fromAuto) < 0.1 ? "as bright as auto." : String(format: "%+.1f EV from auto.", fromAuto)),
            notice: notice?.text,
            noticeKind: notice?.kind)
    }

    private static func notice(
        _ request: Request, plan p: ExposurePlanner.Plan
    ) -> (kind: NoticeKind, text: String)? {
        if request.isTripod {
            // A dark sky is normal here; only a shutter cut short needs saying.
            return p.yieldedFromShutterSeconds.map {
                (.brightLight, "Too bright for a \(shutterText($0)) shutter: using \(shutterText(p.shutterSeconds)). Use an ND filter or wait for darker light.")
            }
        }
        if p.residualEV < -ExposurePlanner.underexposureYieldToleranceEV {
            return (.tooDark, "Too dark for this camera: the photo will be about "
                + String(format: "%.0f", max(1, -p.residualEV)) + " stops dark. Add light.")
        }
        if let wanted = request.shutterSeconds, p.yieldedFromShutterSeconds != nil {
            return (.brightLight, "Bright light: shutter \(shutterText(p.shutterSeconds)) instead of \(shutterText(wanted)). An ND filter or shade keeps the effect.")
        }
        if let wanted = request.shutterSeconds ?? request.shutterFloorSeconds, p.shutterSeconds > wanted * slack {
            return (.lowLight, "Low light: shutter \(shutterText(p.shutterSeconds)) instead of \(shutterText(wanted)) to keep the photo bright.")
        }
        if let cap = request.isoCap, Double(p.iso) > Double(cap) * slack {
            return (.lowLight, "Low light: ISO \(RecipeCameraMapper.formatISO(p.iso)) instead of \(RecipeCameraMapper.formatISO(cap)) to keep the photo bright.")
        }
        return nil
    }

    private static func shutterText(_ seconds: Double) -> String {
        RecipeCameraMapper.formatShutter(seconds)
    }
}
