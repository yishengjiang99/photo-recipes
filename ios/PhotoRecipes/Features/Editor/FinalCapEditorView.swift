import SwiftUI

/// Chat editor for the photo just captured in ProTune. Planning uses the FinalCap backend;
/// the pixels are edited on the phone and saved as a new Photos asset.
struct FinalCapEditorView: View {
    @StateObject private var model: FinalCapPhotoEditorModel
    @Environment(\.dismiss) private var dismiss
    var onSaved: ((UIImage) -> Void)?

    init(jpeg: Data, onSaved: ((UIImage) -> Void)? = nil) {
        _model = StateObject(wrappedValue: FinalCapPhotoEditorModel(jpeg: jpeg))
        self.onSaved = onSaved
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            preview
            transcript
            chips
            composer
        }
        .background(AppTheme.bg.ignoresSafeArea())
        .onAppear { model.prepare() }
        .onChange(of: model.didSave) { _, saved in
            if saved, let image = model.preview { onSaved?(image) }
        }
    }

    private var topBar: some View {
        HStack {
            Button("Close") { dismiss() }
                .foregroundStyle(AppTheme.ink)
            Spacer()
            VStack(spacing: 2) {
                Text("Edit photo")
                    .font(AppTheme.bodySmMedium())
                    .foregroundStyle(AppTheme.ink)
                if let quota = model.quotaText {
                    Text(quota)
                        .font(AppTheme.caption())
                        .foregroundStyle(AppTheme.inkTertiary)
                }
            }
            Spacer()
            Button("Undo") { model.undo() }
                .disabled(!model.canUndo || model.isWorking)
                .foregroundStyle(model.canUndo ? AppTheme.ink : AppTheme.inkTertiary)
        }
        .padding(.horizontal, AppTheme.space4)
        .padding(.vertical, AppTheme.space3)
    }

    private var preview: some View {
        Group {
            if let image = model.preview {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Color.black
            }
        }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: 320)
        .background(Color.black)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: AppTheme.space2) {
                    if model.lines.isEmpty {
                        Text("Describe the edit. The photo stays on this iPhone; FinalCap plans the steps.")
                            .font(AppTheme.bodySm())
                            .foregroundStyle(AppTheme.inkSecondary)
                            .padding(.top, AppTheme.space3)
                    }
                    ForEach(model.lines) { line in
                        Text(line.text)
                            .font(AppTheme.bodySm())
                            .foregroundStyle(line.role == "user" ? AppTheme.ink : AppTheme.inkSecondary)
                            .frame(maxWidth: .infinity, alignment: line.role == "user" ? .trailing : .leading)
                            .id(line.id)
                    }
                }
                .padding(.horizontal, AppTheme.space4)
            }
            .onChange(of: model.lines.count) { _, _ in
                if let last = model.lines.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: AppTheme.space2) {
                ForEach(model.chips) { chip in
                    Button(chip.label) { model.sendChip(chip) }
                        .font(AppTheme.caption())
                        .foregroundStyle(AppTheme.ink)
                        .padding(.horizontal, 12)
                        .frame(height: AppTheme.chipHeight)
                        .background(Capsule().fill(AppTheme.surface2))
                        .disabled(model.isWorking)
                }
            }
            .padding(.horizontal, AppTheme.space4)
            .padding(.vertical, AppTheme.space2)
        }
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: AppTheme.space2) {
            if let error = model.errorText {
                Text(error)
                    .font(AppTheme.caption())
                    .foregroundStyle(AppTheme.danger)
            } else if let status = model.statusText {
                Text(status)
                    .font(AppTheme.caption())
                    .foregroundStyle(AppTheme.inkSecondary)
            }
            HStack(spacing: AppTheme.space2) {
                TextField("Make it warmer, crop to square…", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .foregroundStyle(AppTheme.ink)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: AppTheme.radiusSm).fill(AppTheme.surface))
                    .disabled(model.isWorking)
                Button("Send") { model.sendDraft() }
                    .disabled(model.isWorking || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .foregroundStyle(AppTheme.accent)
            }
            Button {
                Task { await model.save() }
            } label: {
                Text(model.isWorking ? "Working…" : "Save to Photos")
                    .font(AppTheme.bodySmMedium())
                    .foregroundStyle(AppTheme.accentOnAccent)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(Capsule().fill(AppTheme.accent))
            }
            .disabled(model.isWorking || model.preview == nil)
            .buttonStyle(.plain)
        }
        .padding(AppTheme.space4)
    }
}
