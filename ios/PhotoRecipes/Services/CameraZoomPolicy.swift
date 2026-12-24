import Foundation

/// Pinch-to-zoom math and finder readout rules for the live camera.
///
/// CameraSession is final and needs a capture device, so the clamp / pinch
/// scale / badge / tap-suppression rules live here and are unit-tested.
/// The live finder applies `factor(start:magnification:min:max:)` on every
/// pinch change; recipe zoom, the 1×/2×/3× chips, lens switches and Reset
/// camera keep writing through `CameraSession.setZoomFactor`.
enum CameraZoomPolicy {
    /// Ignore a tap-to-focus that lands as the fingers lift off a pinch.
    static let focusTapSuppression: TimeInterval = 0.25
    /// Hide the finder zoom pill at 1× unless a pinch is in progress.
    static let readoutEpsilon: Double = 0.05
    /// Treat a pinch as a manual override only when zoom actually moved.
    static let dirtyEpsilon: Double = 0.01

    /// Clamp a requested zoom into the device's available range.
    /// Non-finite or non-positive requests fall back to `min`.
    static func clamp(_ factor: Double, min minZ: Double, max maxZ: Double) -> Double {
        let lo = (minZ.isFinite && minZ > 0) ? minZ : 1
        let hi = (maxZ.isFinite && maxZ >= lo) ? maxZ : lo
        guard factor.isFinite, factor > 0 else { return lo }
        return Swift.min(Swift.max(factor, lo), hi)
    }

    /// Zoom after a pinch: start × magnification, then clamp.
    /// A non-finite or non-positive magnification leaves `start` unchanged
    /// (still clamped to the current device range).
    static func factor(start: Double, magnification: Double, min minZ: Double, max maxZ: Double) -> Double {
        let mag = (magnification.isFinite && magnification > 0) ? magnification : 1
        let base = (start.isFinite && start > 0) ? start : 1
        return clamp(base * mag, min: minZ, max: maxZ)
    }

    /// Finder / controls readout, matching `CameraSession.setZoomFactor`.
    static func label(_ factor: Double) -> String {
        let z = (factor.isFinite && factor > 0) ? factor : 1
        return String(format: "%.1f×", z)
    }

    /// Show the on-finder zoom pill while pinching, or whenever zoom is not 1×.
    static func showsReadout(zoom: Double, isPinching: Bool) -> Bool {
        if isPinching { return true }
        guard zoom.isFinite else { return false }
        return abs(zoom - 1) > readoutEpsilon
    }

    /// True when a completed pinch moved zoom enough to count as a manual override.
    static func didChangeZoom(from start: Double, to end: Double) -> Bool {
        guard start.isFinite, end.isFinite else { return false }
        return abs(end - start) > dirtyEpsilon
    }

    /// Drop the tap-to-focus that often fires when a pinch ends.
    static func shouldSuppressFocusTap(now: Date, until: Date?) -> Bool {
        guard let until else { return false }
        return now < until
    }
}
