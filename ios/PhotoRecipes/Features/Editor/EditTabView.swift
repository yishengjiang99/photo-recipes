import SwiftUI
import PhotosUI

/// Dedicated Edit destination. The empty FinalCap editor is the tab root;
/// choosing a photo pushes the chat editor. The open photo lives on
/// `EditorSessionStore` so folding iPhone Duo does not drop the edit.
struct EditTabView: View {
    @EnvironmentObject private var router: CameraRouter
    @EnvironmentObject private var editorSession: EditorSessionStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var pickerItem: PhotosPickerItem?
    @State private var importError: String?
    @State private var draft = ""
    @State private var latestStill: Data?
    @State private var latestIsVideo = false

    var body: some View {
        NavigationStack {
            Group {
                if let jpeg = editorSession.pathJPEG, let model = editorSession.existingModel(for: jpeg) {
                    FinalCapEditorView(
                        jpeg: jpeg,
                        onSaved: { _ in refreshLatest() },
                        onImportPhoto: { jpeg in
                            editorSession.open(jpeg: jpeg)
                        },
                        onBack: { editorSession.close() },
                        model: model
                    )
                } else {
                    editorHome
                }
            }
        }
        .toolbar(editorSession.pathJPEG == nil ? .visible : .hidden, for: .tabBar)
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
        Group {
            if DuoLayoutPolicy.usesInnerSplit(horizontalSizeClass: horizontalSizeClass) {
                HStack(spacing: 0) {
                    FinalCapImportPanel(
                        latestPhotoAvailable: EditorLaunchPolicy.canEditLatest(latestIsVideo: latestIsVideo, still: latestStill),
                        latestIsVideo: latestIsVideo,
                        importError: importError,
                        pickerItem: $pickerItem,
                        onEditLatest: openLatest
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider().overlay(FinalCapEditorTheme.border)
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
                    .frame(maxWidth: .infinity)
                }
                .accessibilityIdentifier("duo.edit.split")
            } else {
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
            }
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
        editorSession.open(jpeg: jpeg)
    }

    private func consumePendingEditor() {
        guard let jpeg = router.consumePendingEditorJPEG() else { return }
        editorSession.open(jpeg: jpeg)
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
        editorSession.open(jpeg: jpeg)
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
