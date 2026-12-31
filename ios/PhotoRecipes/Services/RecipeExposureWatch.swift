import Foundation

/// Decides when a recipe's exposure has to be solved again because the light changed.
///
/// A solved shutter and ISO are fixed numbers, so the photo turns dark or white when the
/// light changes, and auto exposure can drift past the recipe's slowest shutter or ISO cap.
/// Only a change that lasts counts: a lightning flash or passing headlights do not.
///
/// Pure: `CameraSession` reads the camera, skips readings while something else uses the
/// exposure, and solves with `RecipeExposureSolver`.
struct RecipeExposureWatch: Equatable {
    /// What the camera reports now.
    struct Reading: Equatable {
        var isCustom: Bool
        var shutterSeconds: Double
        var iso: Float
        var bias: Float = 0
        /// `exposureTargetOffset`: + means brighter than the meter asks for.
        var targetOffset: Float = 0
    }

    /// Light has to change this much before it counts …
    static let changeStops = 0.7
    /// … and come back this close for the change to be over.
    static let restStops = 0.4
    static let holdSeconds: TimeInterval = 1.5
    /// Long exposures are for lightning and traffic, where light comes and goes.
    static let tripodHoldSeconds: TimeInterval = 4
    /// Auto exposure may pass a rule by 10%. The solver acts from 5%, so solving always helps.
    private static let ruleSlack = 1.1
    /// Right after a solve the meter should read what the solver aimed for, within this.
    private static let expectedStops = 1.0
    /// Solves in a row that may miss `expectedStops` before the reading is accepted.
    private static let maxMisses = 3

    let request: RecipeExposureSolver.Request
    /// The recipe wants low-light boost whenever exposure is automatic.
    var lowLightBoost = false
    /// The solver's line in the apply notes, replaced by the next solve.
    var note: String?
    private var shownNotices: Set<RecipeExposureSolver.NoticeKind> = []

    private struct Solved: Equatable {
        var isCustom: Bool
        var bias: Float
        var expectedOffset: Double
        var settledAt: TimeInterval
    }
    /// Nil before the first solve, and after a lens or format change.
    private var solved: Solved?
    /// The first settled reading after the solve. Later readings are compared with it.
    private var reference: Reading?
    private var changedSince: TimeInterval?
    private var changeIsBrighter = false
    private var misses = 0

    init(request: RecipeExposureSolver.Request, lowLightBoost: Bool = false) {
        self.request = request
        self.lowLightBoost = lowLightBoost
    }

    /// The solve was written at `time`. `bias` is the EV the camera accepted.
    mutating func didSolve(_ solution: RecipeExposureSolver.Solution, bias: Float, at time: TimeInterval) {
        switch solution.exposure {
        case .auto:
            solved = Solved(isCustom: false, bias: bias, expectedOffset: 0, settledAt: time + 1)
        case .custom(let shutterSeconds, _):
            // The meter needs about two frames, and a frame lasts as long as the shutter.
            solved = Solved(isCustom: true, bias: bias, expectedOffset: solution.expectedOffset,
                            settledAt: time + 0.5 + 2 * shutterSeconds)
        }
        reference = nil
        changedSince = nil
    }

    /// The lens or format changed under the recipe: solve for the new one.
    mutating func invalidate() { solved = nil }

    /// Something else used the exposure (a photo, a video, Auto Optimize): a change has to
    /// last again from here.
    mutating func interrupt() { changedSince = nil }

    mutating func shouldSolve(_ now: Reading, at time: TimeInterval) -> Bool {
        guard let solved else { return true }
        guard time >= solved.settledAt else { return false }
        // A camera restart or a cancelled Auto Optimize puts exposure back on plain auto.
        let isAsWritten = now.isCustom == solved.isCustom && (now.isCustom || abs(now.bias - solved.bias) < 0.05)
        guard let reference else {
            // The light changed during the solve, for example while raising the phone.
            let missed = !isAsWritten
                || (now.isCustom && abs(Double(now.targetOffset) - solved.expectedOffset) > Self.expectedStops)
            if missed, misses < Self.maxMisses {
                misses += 1
                return true
            }
            misses = 0
            reference = now
            // Not solving again would not help: go by what the camera does.
            self.solved?.isCustom = now.isCustom
            self.solved?.bias = now.bias
            return false
        }
        guard isAsWritten else { return true }

        let change = Self.lightChange(from: reference, to: now)
        let isDue: Bool
        if now.isCustom {
            isDue = abs(change) >= (changedSince == nil ? Self.changeStops : Self.restStops)
        } else {
            isDue = breaksRules(now) && (!breaksRules(reference) || abs(change) >= Self.changeStops)
        }
        guard isDue else {
            changedSince = nil
            return false
        }
        if changedSince == nil || changeIsBrighter != (change > 0) {
            changedSince = time
            changeIsBrighter = change > 0
        }
        return time - (changedSince ?? time) >= (request.isTripod ? Self.tripodHoldSeconds : Self.holdSeconds)
    }

    /// True the first time a kind of notice comes up for this recipe.
    mutating func shouldShow(_ kind: RecipeExposureSolver.NoticeKind?) -> Bool {
        kind.map { shownNotices.insert($0).inserted } ?? false
    }

    /// Stops of light gained (+) or lost (−). A fixed exposure shows it on the meter; auto
    /// exposure shows it in the shutter and ISO it picks.
    private static func lightChange(from old: Reading, to new: Reading) -> Double {
        if new.isCustom { return Double(new.targetOffset - old.targetOffset) }
        let ratio = (old.shutterSeconds * Double(old.iso)) / (new.shutterSeconds * Double(new.iso))
        return ratio.isFinite && ratio > 0 ? log2(ratio) : 0
    }

    private func breaksRules(_ r: Reading) -> Bool {
        request.shutterSeconds != nil
            || r.shutterSeconds > (request.shutterFloorSeconds ?? .infinity) * Self.ruleSlack
            || Double(r.iso) > Double(request.isoCap ?? .infinity) * Self.ruleSlack
    }
}
