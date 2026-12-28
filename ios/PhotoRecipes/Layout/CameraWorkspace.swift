import Combine
import SwiftUI
import UIKit

/// Camera, Auto Optimize, and finder chrome that must survive iPhone Duo
/// folding and unfolding. Owned by `AppModel` so a display change cannot
/// recreate the capture session or drop the last shot.
@MainActor
final class CameraWorkspace: ObservableObject {
    let session = CameraSession()
    let optimizer = AutoOptimizeController()
    let voice = VoiceCaptureController()
    let horizon = HorizonMonitor()

    @Published var sceneNote = ""
    @Published var sceneFromViewfinder = false
    @Published var finderMediaMode: MediaMode = .photo
    @Published var lastCaptureImage: UIImage?
    @Published var lastCaptureJPEG: Data?
    @Published var lastCaptureIsVideo = false
    @Published var showControlsDrawer = false
    @Published var drawerTab: ControlsSheet.Tab = .core
    @Published var inspectorTab: DuoInspectorTab = .recipes

    private var bags = Set<AnyCancellable>()

    init() {
        session.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bags)
        optimizer.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bags)
        voice.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bags)
        horizon.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &bags)
        session.$mediaMode
            .receive(on: RunLoop.main)
            .sink { [weak self] mode in
                self?.finderMediaMode = mode
            }
            .store(in: &bags)
    }
}

enum DuoInspectorTab: String, CaseIterable, Identifiable {
    case recipes = "Recipes"
    case controls = "Controls"
    case looks = "Looks"
    var id: String { rawValue }
}

/// Edit-tab session that survives a fold. The JPEG and the in-progress editor
/// model stay put when the inner and outer displays swap.
@MainActor
final class EditorSessionStore: ObservableObject {
    @Published var pathJPEG: Data?
    @Published var draft = ""
    private(set) var model: FinalCapPhotoEditorModel?

    func open(jpeg: Data) {
        if pathJPEG == jpeg, model != nil { return }
        pathJPEG = jpeg
        model = FinalCapPhotoEditorModel(jpeg: jpeg)
        draft = ""
    }

    func close() {
        pathJPEG = nil
        model = nil
        draft = ""
    }

    func existingModel(for jpeg: Data) -> FinalCapPhotoEditorModel? {
        guard pathJPEG == jpeg else { return nil }
        return model
    }
}
