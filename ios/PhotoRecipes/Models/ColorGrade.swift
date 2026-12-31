import Foundation

/// Explicit hue / saturation / luminosity grade. Auto Optimize writes one of
/// these; the user can dial it afterwards. Identity leaves the photo unchanged.
///
/// Applied after any Creative Look on the still, and on the live finder when
/// the grade is not identity. Looks keep their own internal color chains.
struct ColorGrade: Equatable, Hashable, Codable, Sendable {
    /// Hue rotation in degrees. 0 = identity. User dial: −30…+30.
    var hueDegrees: Double
    /// Saturation multiplier. 1 = identity. User dial: 0…1.50, 0 = no color.
    var saturation: Double
    /// Luminosity as CI brightness. 0 = identity. User dial: −0.25…+0.25.
    var luminosity: Double

    static let identity = ColorGrade(hueDegrees: 0, saturation: 1, luminosity: 0)

    /// User-dial ranges (wider than Auto Optimize's conservative picks).
    static let hueRange: ClosedRange<Double> = -30...30
    static let saturationRange: ClosedRange<Double> = 0...1.50
    static let luminosityRange: ClosedRange<Double> = -0.25...0.25

    /// Auto Optimize stays inside these so a look plus grade does not stack hard.
    static let autoHueRange: ClosedRange<Double> = -8...8
    static let autoSaturationRange: ClosedRange<Double> = 0.88...1.18
    static let autoLuminosityRange: ClosedRange<Double> = -0.08...0.08

    static let identityEpsilon = 0.004

    init(hueDegrees: Double, saturation: Double, luminosity: Double) {
        self.hueDegrees = hueDegrees
        self.saturation = saturation
        self.luminosity = luminosity
    }

    var isIdentity: Bool {
        abs(hueDegrees) < Self.identityEpsilon
            && abs(saturation - 1) < Self.identityEpsilon
            && abs(luminosity) < Self.identityEpsilon
    }

    /// Hue radians for `CIHueAdjust`.
    var hueRadians: Double { hueDegrees * .pi / 180 }

    /// User-facing saturation offset from identity, −100…+50.
    var saturationPoints: Int { Int(((saturation - 1) * 100).rounded()) }

    /// User-facing luminosity offset from identity, −25…+25.
    var luminosityPoints: Int { Int((luminosity * 100).rounded()) }

    var hueLabel: String { String(format: "%+.0f°", hueDegrees) }
    var saturationLabel: String { String(format: "%+d", saturationPoints) }
    var luminosityLabel: String { String(format: "%+d", luminosityPoints) }

    /// Compact finder readout: `H +3°  S +8  L +4`.
    var finderLabel: String {
        "H \(hueLabel)  S \(saturationLabel)  L \(luminosityLabel)"
    }

    func clamped(toAuto: Bool = false) -> ColorGrade {
        let hue = toAuto ? Self.autoHueRange : Self.hueRange
        let sat = toAuto ? Self.autoSaturationRange : Self.saturationRange
        let lum = toAuto ? Self.autoLuminosityRange : Self.luminosityRange
        return ColorGrade(
            hueDegrees: min(max(hueDegrees, hue.lowerBound), hue.upperBound),
            saturation: min(max(saturation, sat.lowerBound), sat.upperBound),
            luminosity: min(max(luminosity, lum.lowerBound), lum.upperBound)
        )
    }

    /// True when any channel moved enough to count as a manual override.
    func differs(from other: ColorGrade) -> Bool {
        abs(hueDegrees - other.hueDegrees) > 0.4
            || abs(saturation - other.saturation) > 0.009
            || abs(luminosity - other.luminosity) > 0.004
    }
}
