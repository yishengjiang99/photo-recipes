import SwiftUI

/// Inner-display inspector beside the live finder: recipes, manual controls,
/// and Creative Looks. The shutter row stays on the preview so Photo/Video
/// remains left of the shutter and the finder stays uncrowded.
struct DuoCameraInspector: View {
    @ObservedObject var session: CameraSession
    @ObservedObject var optimizer: AutoOptimizeController
    @ObservedObject var workspace: CameraWorkspace
    @EnvironmentObject private var entitlements: EntitlementsStore
    @Binding var lookIntensity: Double
    var onPickRecipe: (Recipe) -> Void
    var onLookApplied: ((CreativeLook) -> Void)?
    var onOptimize: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            tabBar
            Divider().overlay(AppTheme.border)
            ScrollView {
                tabBody
                    .padding(AppTheme.space4)
            }
        }
        .background(AppTheme.bgElevated)
        .accessibilityIdentifier("duo.camera.inspector")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("On this shot")
                .font(AppTheme.overline())
                .foregroundStyle(AppTheme.inkTertiary)
            Text(session.appliedRecipeTitle ?? optimizer.chosenRecipeTitle ?? "Live camera")
                .font(AppTheme.bodyMedium())
                .foregroundStyle(AppTheme.ink)
                .lineLimit(2)
            if let hsl = CameraFinderReadout.compactHSLLabel(session.colorGrade) {
                Text(hsl)
                    .font(AppTheme.monoSm())
                    .foregroundStyle(AppTheme.inkSecondary)
            }
            Button(action: onOptimize) {
                Label(optimizer.phase.isRunning ? "Working…" : "Auto Optimize", systemImage: "sparkles")
                    .font(AppTheme.bodySmMedium())
                    .foregroundStyle(AppTheme.accentOnAccent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(AppTheme.accent))
            }
            .buttonStyle(.plain)
            .disabled(optimizer.phase.isRunning)
            .accessibilityLabel("Auto Optimize")
        }
        .padding(AppTheme.space4)
    }

    private var tabBar: some View {
        HStack(spacing: 6) {
            ForEach(DuoInspectorTab.allCases) { tab in
                Button {
                    workspace.inspectorTab = tab
                } label: {
                    Text(tab.rawValue)
                        .font(AppTheme.caption().weight(.semibold))
                        .foregroundStyle(workspace.inspectorTab == tab ? AppTheme.accentOnAccent : AppTheme.inkSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            Capsule().fill(workspace.inspectorTab == tab ? AppTheme.accent : AppTheme.surface)
                        )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(workspace.inspectorTab == tab ? .isSelected : [])
            }
        }
        .padding(.horizontal, AppTheme.space4)
        .padding(.bottom, AppTheme.space3)
    }

    @ViewBuilder
    private var tabBody: some View {
        switch workspace.inspectorTab {
        case .recipes:
            recipeList
        case .controls:
            ControlsPanelView(
                session: session,
                optimizer: optimizer,
                tab: .core,
                lookIntensity: $lookIntensity,
                onLookApplied: onLookApplied
            )
        case .looks:
            ControlsPanelView(
                session: session,
                optimizer: optimizer,
                tab: .looks,
                lookIntensity: $lookIntensity,
                onLookApplied: onLookApplied
            )
        }
    }

    private var recipeList: some View {
        VStack(alignment: .leading, spacing: AppTheme.space4) {
            ForEach(BundledPresets.librarySections) { section in
                VStack(alignment: .leading, spacing: AppTheme.space2) {
                    Text(section.title.uppercased())
                        .font(AppTheme.overline())
                        .foregroundStyle(AppTheme.inkTertiary)
                    ForEach(section.recipes) { recipe in
                        Button {
                            onPickRecipe(recipe)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(recipe.title)
                                        .font(AppTheme.bodySmMedium())
                                        .foregroundStyle(AppTheme.ink)
                                        .multilineTextAlignment(.leading)
                                    Text(recipe.keySetting)
                                        .font(AppTheme.monoSm())
                                        .foregroundStyle(AppTheme.inkSecondary)
                                }
                                Spacer(minLength: 8)
                                if session.appliedRecipeId == recipe.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.radiusSm, style: .continuous)
                                    .fill(AppTheme.surface)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
