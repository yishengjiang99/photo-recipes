import SwiftUI
import PhotosUI

/// Chat editor pushed from the Edit tab. Planning uses the FinalCap backend;
/// the pixels are edited on the phone and saved as a new Photos asset.
struct FinalCapEditorView: View {
    @StateObject private var model: FinalCapPhotoEditorModel
    @Environment(\.dismiss) private var dismiss
    var onSaved: ((UIImage) -> Void)?
    var onImportPhoto: ((Data) -> Void)?

    @State private var pickerItem: PhotosPickerItem?

    init(jpeg: Data, onSaved: ((UIImage) -> Void)? = nil, onImportPhoto: ((Data) -> Void)? = nil) {
        _model = StateObject(wrappedValue: FinalCapPhotoEditorModel(jpeg: jpeg))
        self.onSaved = onSaved
        self.onImportPhoto = onImportPhoto
    }

    var body: some View {
        VStack(spacing: 0) {
            FinalCapEditorTopBar(
                title: "Edit",
                showsBack: true,
                onBack: { dismiss() },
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
            FinalCapPreviewPane(image: model.preview, isWorking: model.isWorking)
                .frame(maxHeight: 240)
            Divider().overlay(FinalCapEditorTheme.border)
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
        .background(FinalCapEditorTheme.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .onAppear { model.prepare() }
        .onChange(of: model.didSave) { _, saved in
            if saved, let image = model.preview { onSaved?(image) }
        }
        .onChange(of: pickerItem) { _, item in
            Task { await importPickedPhoto(item) }
        }
        .accessibilityIdentifier("Editor")
    }

    private func importPickedPhoto(_ item: PhotosPickerItem?) async {
        guard let item else { return }
        defer { pickerItem = nil }
        guard let raw = try? await item.loadTransferable(type: Data.self),
              let jpeg = EditorPhotoImport.jpegData(from: raw) else { return }
        onImportPhoto?(jpeg)
    }
}
