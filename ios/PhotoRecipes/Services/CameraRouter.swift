import Foundation
import SwiftUI

@MainActor
final class CameraRouter: ObservableObject {
    enum Tab: Hashable { case camera, edit, library, ask, settings }

    @Published var selectedTab: Tab = .camera
    /// JPEG waiting for the Edit tab to push. Cleared when the tab consumes it.
    @Published var pendingEditorJPEG: Data?
    /// Bumped whenever a photo should open in the pushed editor.
    @Published var editorPushID = UUID()
    @Published var stagedRecipeId: String?
    @Published var stagedRecipeTitle: String?
    @Published var pendingApply = false
    /// Optional dial overlay from Recommend JSON (same applyPhoneTargets as AO).
    @Published var stagedPhoneTargets: PhoneTargets?
    /// When true, Camera tab should kick off Auto Optimize (deep link / push).
    @Published var pendingAutoOptimize = false
    /// Push / deep link asked for the Pro sheet (MainTabView presents it via EntitlementsStore).
    @Published var pendingPaywall = false
    /// Library recipe shown in the inner-display detail pane. Survives fold/unfold.
    @Published var librarySelectedRecipeId: String?

    func openCamera(staging recipe: Recipe, apply: Bool = true, phoneTargets: PhoneTargets? = nil) {
        stagedRecipeId = recipe.id
        stagedRecipeTitle = recipe.title
        stagedPhoneTargets = phoneTargets
        pendingApply = apply
        selectedTab = .camera
    }

    /// Deep link / push: switch to Camera and stage Auto Optimize.
    func openAutoOptimize() {
        pendingAutoOptimize = true
        selectedTab = .camera
    }

    /// Deep link / push: camera without auto-starting Optimize (looks, selfie features).
    func openCamera() {
        selectedTab = .camera
    }

    /// Deep link / push: Library (photo recipes).
    func openLibrary() {
        selectedTab = .library
    }

    /// Opens the Edit tab without pushing a photo (import or latest capture).
    func openEditTab() {
        selectedTab = .edit
    }

    /// Pushes the photo editor for this still. Used after capture and from the Edit tab.
    func openPhotoEditor(jpeg: Data) {
        pendingEditorJPEG = jpeg
        editorPushID = UUID()
        selectedTab = .edit
    }

    func consumePendingEditorJPEG() -> Data? {
        let jpeg = pendingEditorJPEG
        pendingEditorJPEG = nil
        return jpeg
    }

    /// Deep link / push: Pro sheet. Never auto-purchases; user decides on the sheet.
    func openPaywall() {
        pendingPaywall = true
    }

    func clearStaging() {
        stagedRecipeId = nil
        stagedRecipeTitle = nil
        stagedPhoneTargets = nil
        pendingApply = false
    }

    func consumePendingAutoOptimize() -> Bool {
        guard pendingAutoOptimize else { return false }
        pendingAutoOptimize = false
        return true
    }
}
