import SwiftUI

/// Hue, saturation, and luminosity sliders. Shared by the Controls Core tab
/// and the manual dials sheet so Auto Optimize's grade is always dialable
/// in the same place as shutter / ISO / EV.
struct ColorGradeDialsView: View {
    @ObservedObject var session: CameraSession
    @ObservedObject var optimizer: AutoOptimizeController
    var canApplyDials: Bool
    var onLocked: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.space3) {
            Text("COLOR")
                .font(AppTheme.overline())
                .foregroundStyle(AppTheme.inkTertiary)
            Text("Hue, saturation, and luminosity. Auto Optimize sets these; drag to override.")
                .font(AppTheme.caption())
                .foregroundStyle(AppTheme.inkTertiary)

            gradeSlider(
                title: "HUE",
                valueLabel: session.colorGrade.hueLabel,
                value: session.colorGrade.hueDegrees,
                range: ColorGrade.hueRange,
                step: 1
            ) { session.setColorGradeChannel(hueDegrees: $0) }

            gradeSlider(
                title: "SATURATION",
                valueLabel: session.colorGrade.saturationLabel,
                value: session.colorGrade.saturation,
                range: ColorGrade.saturationRange,
                step: 0.01
            ) { session.setColorGradeChannel(saturation: $0) }

            gradeSlider(
                title: "LUMINOSITY",
                valueLabel: session.colorGrade.luminosityLabel,
                value: session.colorGrade.luminosity,
                range: ColorGrade.luminosityRange,
                step: 0.01
            ) { session.setColorGradeChannel(luminosity: $0) }
        }
        .padding(AppTheme.space3)
        .background(RoundedRectangle(cornerRadius: AppTheme.radiusMd).fill(AppTheme.surface))
        .opacity(canApplyDials ? 1 : 0.7)
    }

    private func gradeSlider(
        title: String,
        valueLabel: String,
        value: Double,
        range: ClosedRange<Double>,
        step: Double,
        set: @escaping (Double) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(AppTheme.overline())
                    .foregroundStyle(AppTheme.inkTertiary)
                Spacer()
                Text(valueLabel)
                    .font(AppTheme.monoSm())
                    .foregroundStyle(AppTheme.ink)
                if !canApplyDials {
                    Image(systemName: "lock.fill").font(.caption2).foregroundStyle(AppTheme.inkTertiary)
                }
            }
            Slider(
                value: Binding(
                    get: { value },
                    set: { newVal in
                        guard canApplyDials else { onLocked(); return }
                        set(newVal)
                        optimizer.markDirty(session: session)
                    }
                ),
                in: range,
                step: step
            )
            .tint(AppTheme.accent)
            .disabled(!canApplyDials)
            .accessibilityLabel(title.capitalized)
            .accessibilityValue(valueLabel)
        }
    }
}
