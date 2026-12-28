import SwiftUI
import PhotosUI

/// Chat editor pushed from the Edit tab. Planning uses the FinalCap backend;
/// the pixels are edited on the phone and saved as a new Photos asset.
struct FinalCapEditorView: View {
    @ObservedObject private var model: FinalCapPhotoEditorModel
    @EnvironmentObject private var editorSession: EditorSessionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    var onSaved: ((UIImage) -> Void)?
    var onImportPhoto: ((Data) -> Void)?
    var onBack: (() -> Void)?

    @State private var pickerItem: PhotosPickerItem?

    init(
        jpeg: Data,
        onSaved: ((UIImage) -> Void)? = nil,
        onImportPhoto: ((Data) -> Void)? = nil,
        onBack: (() -> Void)? = nil,
        model: FinalCapPhotoEditorModel? = nil
    ) {
        _model = ObservedObject(wrappedValue: model ?? FinalCapPhotoEditorModel(jpeg: jpeg))
        self.onSaved = onSaved
        self.onImportPhoto = onImportPhoto
        self.onBack = onBack
    }

    var body: some View {
        VStack(spacing: 0) {
            FinalCapEditorTopBar(
                title: "Edit",
                showsBack: true,
                onBack: { if let onBack { onBack() } else { dismiss() } },
                editControlsVisible: true,
                canUndo: model.canUndo && !model.isWorking,
                onUndo: { model.undo() },
                importEnabled: !model.isWorking,
                pickerItem: $pickerItem,
                exportVisible: true,
                exportEnabled: !model.isWorking && model.preview != nil,
                onExport: { Task { await model.save() } },
                freeRemainingText: model.quotaText
            )
            if DuoLayoutPolicy.usesInnerSplit(horizontalSizeClass: horizontalSizeClass) {
                HStack(spacing: 0) {
                    FinalCapPreviewPane(image: model.preview, isWorking: model.isWorking)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider().overlay(FinalCapEditorTheme.border)
                    editorTools
                        .frame(minWidth: 280, idealWidth: 340, maxWidth: 400)
                }
                .accessibilityIdentifier("duo.edit.editorSplit")
            } else {
                FinalCapPreviewPane(image: model.preview, isWorking: model.isWorking)
                    .frame(maxHeight: 240)
                Divider().overlay(FinalCapEditorTheme.border)
                editorTools
            }
        }
        .background(FinalCapEditorTheme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear {
            if editorSession.pathJPEG == nil {
                editorSession.open(jpeg: model.sourceData)
            }
            model.prepare()
        }
        .onChange(of: model.didSave) { _, saved in
            if saved, let image = model.preview { onSaved?(image) }
        }
        .onChange(of: pickerItem) { _, item in
            Task { await importPickedPhoto(item) }
        }
        .accessibilityIdentifier("Editor")
    }

    private var editorTools: some View {
        VStack(spacing: 0) {
            FinalCapChatPane(
                lines: model.lines,
                isWorking: model.isWorking,
                emptyCopy: "Describe an edit — e.g. “Make it warmer”."
            )
            FinalCapSampleChips(chips: model.chips, enabled: !model.isWorking) { chip in
                model.sendChip(chip)
            }
            FinalCapComposerBar(
                text: $model.draft,
                pickerItem: $pickerItem,
                importEnabled: !model.isWorking,
                sendEnabled: !model.isWorking,
                onSend: { model.sendDraft() },
                statusText: model.statusText,
                errorText: model.errorText
            )
        }
    }

    private func importPickedPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        defer { pickerItem = nil }
        guard let raw = try? await item.loadTransferable(type: Data.self),
              let jpeg = EditorPhotoImport.jpegData(from: raw) else { return }
        onImportPhoto?(jpeg)
    }
}
