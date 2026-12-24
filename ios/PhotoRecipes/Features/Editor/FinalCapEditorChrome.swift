import SwiftUI
import PhotosUI

/// FinalCap-style top bar: leading title, Undo, Import, Export.
struct FinalCapEditorTopBar: View {
    var title: String
    var showsBack: Bool
    var onBack: () -> Void
    var editControlsVisible: Bool
    var canUndo: Bool
    var onUndo: () -> Void
    var importEnabled: Bool
    @Binding var pickerItem: PhotosPickerItem?
    var exportVisible: Bool
    var exportEnabled: Bool
    var onExport: () -> Void
    var freeRemainingText: String?

    var body: some View {
        HStack(spacing: 8) {
            if showsBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 28, height: 34)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(FinalCapEditorTheme.textPrimary)
                .accessibilityLabel("Back")
            }

            Text(title)
                .font(.headline)
                .foregroundStyle(FinalCapEditorTheme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 0)

            if editControlsVisible {
                Button(action: onUndo) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 28, height: 34)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(canUndo ? FinalCapEditorTheme.textPrimary : FinalCapEditorTheme.textSecondary.opacity(0.5))
                .disabled(!canUndo)
                .accessibilityLabel("Undo")
            }

            PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                Text("Import")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .disabled(!importEnabled)
            .foregroundStyle(FinalCapEditorTheme.textPrimary)
            .accessibilityLabel("Import")
            .accessibilityHint("Choose a photo from Photos")

            if exportVisible {
                Button(action: onExport) {
                    Text("Export")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .foregroundStyle(FinalCapEditorTheme.accent)
                .disabled(!exportEnabled)
                .accessibilityLabel("Export")
            }

            if let freeRemainingText {
                Text(freeRemainingText)
                    .font(.caption2)
                    .foregroundStyle(FinalCapEditorTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 44)
        .background(FinalCapEditorTheme.surface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(FinalCapEditorTheme.border).frame(height: 1)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// Empty editor: FinalCap import panel in place of the preview.
struct FinalCapImportPanel: View {
    var latestPhotoAvailable: Bool
    var latestIsVideo: Bool
    var importError: String?
    @Binding var pickerItem: PhotosPickerItem?
    var onEditLatest: () -> Void

    var body: some View {
        ZStack {
            FinalCapEditorTheme.surface
            VStack(spacing: 14) {
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 36))
                    .foregroundStyle(FinalCapEditorTheme.accent)
                Text("Import a photo to start editing")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(FinalCapEditorTheme.textPrimary)
                if latestIsVideo {
                    Text("The latest capture is a video. Choose a photo to edit.")
                        .font(.footnote)
                        .foregroundStyle(FinalCapEditorTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                if let importError {
                    Text(importError)
                        .font(.footnote)
                        .foregroundStyle(FinalCapEditorTheme.danger)
                        .multilineTextAlignment(.center)
                }
                if latestPhotoAvailable {
                    Button(action: onEditLatest) {
                        Label("Edit latest photo", systemImage: "photo")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(FinalCapEditorTheme.accent)
                            .clipShape(Capsule())
                    }
                    .accessibilityIdentifier("EditLatestPhoto")
                }
                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    Label("Choose from Photos", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(latestPhotoAvailable ? FinalCapEditorTheme.textPrimary : .black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(latestPhotoAvailable ? FinalCapEditorTheme.surfaceElevated : FinalCapEditorTheme.accent)
                        .clipShape(Capsule())
                }
                .accessibilityIdentifier("ImportFromPhotos")
            }
            .padding(16)
        }
        .accessibilityIdentifier("ImportPanel")
    }
}

struct FinalCapPreviewPane: View {
    var image: UIImage?
    var isWorking: Bool

    var body: some View {
        ZStack {
            FinalCapEditorTheme.surface
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .accessibilityIdentifier("PhotoPreview")
            } else {
                ProgressView().tint(FinalCapEditorTheme.accent)
            }
            if isWorking {
                Color.black.opacity(0.35)
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(FinalCapEditorTheme.accent)
                        .scaleEffect(1.2)
                    Text("Editing…")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(FinalCapEditorTheme.textPrimary)
                }
                .padding(16)
                .background(FinalCapEditorTheme.surfaceElevated.opacity(0.9))
                .clipShape(RoundedRectangle(cornerRadius: FinalCapEditorTheme.cornerRadius))
            }
        }
        .accessibilityIdentifier("Preview")
    }
}

struct FinalCapChatPane: View {
    var lines: [FinalCapChatLine]
    var isWorking: Bool
    var emptyCopy: String

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if lines.isEmpty {
                        Text(emptyCopy)
                            .font(.footnote)
                            .foregroundStyle(FinalCapEditorTheme.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 24)
                    }
                    ForEach(lines) { line in
                        bubble(line)
                            .id(line.id)
                    }
                    if isWorking {
                        HStack(spacing: 8) {
                            ProgressView().tint(FinalCapEditorTheme.accent)
                            Text("Editing…")
                                .font(.footnote)
                                .foregroundStyle(FinalCapEditorTheme.textSecondary)
                        }
                        .padding(.leading, 4)
                    }
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: lines.count) { _, _ in
                if let last = lines.last {
                    withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
        .background(FinalCapEditorTheme.background)
        .accessibilityIdentifier("Chat")
    }

    private func bubble(_ line: FinalCapChatLine) -> some View {
        HStack {
            if line.role == "user" { Spacer(minLength: 40) }
            Text(line.text)
                .font(.body)
                .foregroundStyle(FinalCapEditorTheme.textPrimary)
                .padding(12)
                .background(line.role == "user" ? FinalCapEditorTheme.accent.opacity(0.25) : FinalCapEditorTheme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: FinalCapEditorTheme.cornerRadius))
            if line.role != "user" { Spacer(minLength: 40) }
        }
    }
}

struct FinalCapSampleChips: View {
    var chips: [FinalCapPhotoChips.Chip]
    var enabled: Bool
    var onSelect: (FinalCapPhotoChips.Chip) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(chips) { chip in
                    Button {
                        onSelect(chip)
                    } label: {
                        Text(chip.label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(FinalCapEditorTheme.textPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(FinalCapEditorTheme.surfaceElevated)
                            .clipShape(Capsule())
                            .overlay(Capsule().stroke(FinalCapEditorTheme.border, lineWidth: 1))
                    }
                    .disabled(!enabled)
                    .accessibilityLabel(chip.label)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FinalCapEditorTheme.surface)
        .accessibilityIdentifier("SampleChips")
    }
}

struct FinalCapComposerBar: View {
    @Binding var text: String
    @Binding var pickerItem: PhotosPickerItem?
    var importEnabled: Bool
    var sendEnabled: Bool
    var onSend: () -> Void
    var statusText: String?
    var errorText: String?

    @FocusState private var fieldFocused: Bool

    private var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(FinalCapEditorTheme.danger)
            } else if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(FinalCapEditorTheme.textSecondary)
            }
            HStack(alignment: .bottom, spacing: 10) {
                PhotosPicker(selection: $pickerItem, matching: .images, photoLibrary: .shared()) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(FinalCapEditorTheme.accent)
                }
                .disabled(!importEnabled)
                .opacity(importEnabled ? 1 : 0.35)
                .accessibilityLabel("Import")
                .accessibilityHint("Choose a photo from Photos")

                TextField("Describe an edit…", text: $text, axis: .vertical)
                    .lineLimit(1...5)
                    .padding(10)
                    .background(FinalCapEditorTheme.surfaceElevated)
                    .clipShape(RoundedRectangle(cornerRadius: FinalCapEditorTheme.cornerRadius))
                    .foregroundStyle(FinalCapEditorTheme.textPrimary)
                    .focused($fieldFocused)
                    .disabled(!sendEnabled)
                    .accessibilityIdentifier("ComposerField")

                Button {
                    fieldFocused = false
                    onSend()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(hasText && sendEnabled ? FinalCapEditorTheme.accent : FinalCapEditorTheme.textSecondary)
                }
                .disabled(!hasText || !sendEnabled)
                .accessibilityLabel("Send")
                .accessibilityIdentifier("ComposerSend")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(FinalCapEditorTheme.surface)
        .overlay(alignment: .top) {
            Rectangle().fill(FinalCapEditorTheme.border).frame(height: 1)
        }
        .accessibilityIdentifier("Composer")
    }
}
