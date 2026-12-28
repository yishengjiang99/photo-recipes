import Foundation

/// Chooses the Auto Optimize hue / saturation / luminosity grade from scene
/// signals. Pure and unit-tested — no camera types.
///
/// Looks still pick a named capture grade. This planner writes a separate,
/// modest HSL correction the user can see and dial. Faces stay near identity
/// so skin is not rotated or oversaturated.
enum ColorGradePlanner {
    static func plan(features: SceneFeatures) -> ColorGrade {
        let groups = features.semanticGroups
        let night = (groups[.nightOrLights] ?? 0) >= 0.5
        let landscape = (groups[.landscape] ?? 0) >= 0.5
        let food = (groups[.food] ?? 0) >= 0.5
        let hasFace = features.subjectKind == .face || (features.faceCount ?? 0) > 0
        let warm = Double(features.warmBias)
        let clip = Double(features.highlightClipFraction)
        let crush = Double(features.shadowCrushFraction)
        let contrast = Double(features.lumaContrast ?? 0.18)
        let ev = features.sceneEV100.map(Double.init)

        var hue = 0.0
        var saturation = 1.0
        var luminosity = 0.0

        // Hue: small cast correction. Not a white-balance replacement.
        if !hasFace {
            if warm < -0.12 {
                hue += 3 // cool cast → slight warm rotation
            } else if warm > 0.20, food || landscape {
                hue += 2
            } else if landscape, warm < 0.05, !night {
                hue -= 2
            }
        }

        // Saturation
        if hasFace {
            saturation = 1.02
        } else if food {
            saturation = 1.12
        } else if landscape {
            saturation = 1.08
        } else if night {
            saturation = 0.94
        }
        if contrast < 0.12, !hasFace {
            saturation += 0.04
        }
        if clip > 0.08 {
            saturation -= 0.03
        }

        // Luminosity (CI brightness). Exposure planner still owns shutter/ISO.
        if crush > 0.12, clip < 0.04 {
            luminosity += 0.04
        }
        if clip > 0.08 {
            luminosity -= 0.03
        }
        if let ev, ev < 5, clip < 0.05 {
            luminosity += 0.03
        }
        if hasFace {
            luminosity *= 0.5
            saturation = 1 + (saturation - 1) * 0.5
        }
        // CI brightness is additive: a positive luminosity raises the black
        // point itself, so in a dark scene the lift turns true blacks gray —
        // the washed-out, hazy look that made ProTune night shots compare
        // badly with the stock camera (Dec 25, 2026, Las Vegas Strip:
        // every night capture carried +0.03…+0.07). Fade the positive lift
        // out as the scene darkens: full at EV100 ≥ 7, gone by EV100 ≤ 5,
        // and always gone when the scene reads as night. The negative
        // (highlight-clip) correction is untouched — it protects blown
        // highlights and does not lift blacks.
        if luminosity > 0 {
            luminosity *= positiveLiftScale(night: night, ev: ev)
        }

        return ColorGrade(
            hueDegrees: hue,
            saturation: saturation,
            luminosity: luminosity
        ).clamped(toAuto: true)
    }

    /// How much of the planner's HSL move Auto Optimize actually writes.
    /// Manual HSL dials stay on the full user range; this only softens the
    /// silent grade that stacks on top of an auto-applied look.
    static let autoApplyScale = 0.5

    /// Auto Optimize grade: same planner, pulled halfway back to identity so
    /// a look + HSL stack is not heavy-handed. User dialing is unchanged.
    static func planForAutoApply(features: SceneFeatures) -> ColorGrade {
        scaledTowardIdentity(plan(features: features), scale: autoApplyScale)
            .clamped(toAuto: true)
    }

    /// Linear pull toward identity. `scale` 1 keeps the grade; 0 is identity.
    static func scaledTowardIdentity(_ grade: ColorGrade, scale: Double) -> ColorGrade {
        let s = min(max(scale, 0), 1)
        return ColorGrade(
            hueDegrees: grade.hueDegrees * s,
            saturation: 1 + (grade.saturation - 1) * s,
            luminosity: grade.luminosity * s
        )
    }

    /// How much of a positive luminosity lift survives at a given scene
    /// brightness. Unknown EV (nil) keeps the lift — the metering that feeds
    /// the planner normally supplies one, and daylight behavior is unchanged.
    static func positiveLiftScale(night: Bool, ev: Double?) -> Double {
        if night { return 0 }
        guard let ev else { return 1 }
        if ev <= 5 { return 0 }
        if ev >= 7 { return 1 }
        return (ev - 5) / 2
    }
}
