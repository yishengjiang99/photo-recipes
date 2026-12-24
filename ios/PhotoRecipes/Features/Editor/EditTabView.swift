import SwiftUI
import PhotosUI

/// Dedicated Edit destination. The empty FinalCap editor is the tab root;
/// choosing a photo pushes the chat editor.
struct EditTabView: View {
    @EnvironmentObject private var router: CameraRouter
    @State private var path: [EditorPush] = []
    @State private var pickerItem: PhotosPickerItem?
    @State private var importError: String?
    @State private var draft = ""
    @State private var latestStill: Data?
    @State private var latestIsVideo = false

    var body: some View {
        NavigationStack(path: $path) {
            editorHome
                .navigationDestination(for: EditorPush.self) { push in
                    FinalCapEditorView(
                        jpeg: push.jpeg,
                        onSaved: { _ in refreshLatest() },
                        onImportPhoto: { jpeg in
                            path = [EditorPush(jpeg: jpeg)]
                        }
                    )
                }
        }
        .toolbar(path.isEmpty ? .visible : .hidden, for: .tabBar)
        .onAppear {
            refreshLatest()
            consumePendingEditor()
        }
        .onChange(of: router.editorPushID) { _, _ in
            consumePendingEditor()
        }
        .onChange(of: pickerItem) { _, item in
            Task { await importPickedPhoto(item) }
        }
    }

    private var editorHome: some View {
        VStack(spacing: 0) {
            FinalCapEditorTopBar(
                title: "Edit",
                showsBack: false,
                onBack: {},
                editControlsVisible: false,
                canUndo: false,
                onUndo: {},
                importEnabled: true,
                pickerItem: $pickerItem,
                exportVisible: false,
                exportEnabled: false,
                onExport: {},
                freeRemainingText: nil
            )
            FinalCapImportPanel(
                latestPhotoAvailable: EditorLaunchPolicy.canEditLatest(latestIsVideo: latestIsVideo, still: latestStill),
                latestIsVideo: latestIsVideo,
                importError: importError,
                pickerItem: $pickerItem,
                onEditLatest: openLatest
            )
            .frame(maxHeight: 240)
            Divider().overlay(FinalCapEditorTheme.border)
            FinalCapChatPane(
                lines: [],
                isWorking: false,
                emptyCopy: "Import a photo, then describe an edit — e.g. “Make it warmer”."
            )
            FinalCapComposerBar(
                text: $draft,
                pickerItem: $pickerItem,
                importEnabled: true,
                sendEnabled: false,
                onSend: {},
                statusText: nil,
                errorText: nil
            )
        }
        .background(FinalCapEditorTheme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("EditHome")
    }

    private func refreshLatest() {
        latestStill = LastCaptureStore.shared.loadStill()
        latestIsVideo = LastCaptureStore.shared.latestIsVideo
    }

    private func openLatest() {
        guard let jpeg = LastCaptureStore.shared.editableLatestStill() else { return }
        path = [EditorPush(jpeg: jpeg)]
    }

    private func consumePendingEditor() {
        guard let jpeg = router.consumePendingEditorJPEG() else { return }
        path = [EditorPush(jpeg: jpeg)]
    }

    private func importPickedPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        defer { pickerItem = nil }
        importError = nil
        guard let raw = try? await item.loadTransferable(type: Data.self),
              let jpeg = EditorPhotoImport.jpegData(from: raw) else {
            importError = "That photo could not be opened for editing."
            return
        }
        path = [EditorPush(jpeg: jpeg)]
    }
}

struct EditorPush: Hashable {
    let id: UUID
    let jpeg: Data

    init(jpeg: Data) {
        self.id = UUID()
        self.jpeg = jpeg
    }
}
