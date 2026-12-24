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

        return ColorGrade(
            hueDegrees: hue,
            saturation: saturation,
            luminosity: luminosity
        ).clamped(toAuto: true)
    }
}
