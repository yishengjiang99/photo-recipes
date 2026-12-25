import Foundation

/// Formats camera-finder readouts so unchanged dials stay off the screen.
/// Auto Optimize used to append Hue / Saturation / Luminosity even when a
/// channel was still identity, which printed no-ops such as Saturation +0 → +0.
enum CameraFinderReadout {
    /// True when the printed before and after values are the same reading.
    static func isNoOp(before: String, after: String) -> Bool {
        normalized(before) == normalized(after)
    }

    /// Drops lines whose value did not change. Real changes stay in order.
    static func meaningfulDiffs(_ diffs: [AutoOptimizeController.DiffLine]) -> [AutoOptimizeController.DiffLine] {
        diffs.filter { !isNoOp(before: $0.before, after: $0.after) }
    }

    /// HSL rows for the finder burst, before/after chip, and Teach sheet.
    /// A channel is listed only when it moved off identity.
    static func colorGradeDiffs(_ grade: ColorGrade) -> [AutoOptimizeController.DiffLine] {
        let rows: [(String, String, String)] = [
            ("Hue", ColorGrade.identity.hueLabel, grade.hueLabel),
            ("Saturation", ColorGrade.identity.saturationLabel, grade.saturationLabel),
            ("Luminosity", ColorGrade.identity.luminosityLabel, grade.luminosityLabel),
        ]
        return rows.compactMap { label, before, after in
            guard !isNoOp(before: before, after: after) else { return nil }
            return .init(label: label, before: before, after: after, clamped: false, tier: .core)
        }
    }

    /// Compact HSL chip. Identity channels are omitted. Nil when the grade is identity.
    static func compactHSLLabel(_ grade: ColorGrade) -> String? {
        var parts: [String] = []
        if !isNoOp(before: ColorGrade.identity.hueLabel, after: grade.hueLabel) {
            parts.append("H \(grade.hueLabel)")
        }
        if !isNoOp(before: ColorGrade.identity.saturationLabel, after: grade.saturationLabel) {
            parts.append("S \(grade.saturationLabel)")
        }
        if !isNoOp(before: ColorGrade.identity.luminosityLabel, after: grade.luminosityLabel) {
            parts.append("L \(grade.luminosityLabel)")
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "  ")
    }

    /// Treats "+0", "0", and "+0°" as the same zero reading so a no-op cannot
    /// sneak through because one side omitted the sign.
    private static func normalized(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let unsigned = trimmed.hasPrefix("+") ? String(trimmed.dropFirst()) : trimmed
        if unsigned == "0" || unsigned == "0°" || unsigned == "0.0" { return "0" }
        return trimmed
    }
}
