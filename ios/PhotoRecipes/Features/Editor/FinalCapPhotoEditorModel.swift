import CoreImage
import Foundation
import UIKit

struct FinalCapChatLine: Identifiable, Equatable {
    let id = UUID()
    var role: String
    var text: String
}

/// Photo suggestion chips from FinalCap's on-device photo set.
enum FinalCapPhotoChips {
    struct Chip: Equatable, Identifiable {
        var id: String
        var label: String
        var prompt: String
    }

    static func chips(width: Int, height: Int) -> [Chip] {
        var items: [Chip] = []
        if width > height {
            items.append(Chip(id: "p-vertical", label: "Vertical 9:16", prompt: "Make the photo vertical (9:16)."))
        }
        items.append(Chip(id: "p-brighten", label: "Brighten", prompt: "Make the photo a little brighter."))
        items.append(Chip(id: "p-bw", label: "Black and white", prompt: "Make the photo black and white."))
        items.append(Chip(id: "p-vivid", label: "More vivid", prompt: "Make the colors a little more vivid."))
        items.append(Chip(id: "p-warm", label: "Warmer look", prompt: "Give the photo warmer tones."))
        items.append(Chip(id: "p-text", label: "Add text", prompt: "Add text to the photo. Ask me what it should say first."))
        if width > 0, height > 0, width != height {
            items.append(Chip(id: "p-square", label: "Square 1:1", prompt: "Make the photo square (1:1) for Instagram."))
        }
        return items
    }
}

@MainActor
final class FinalCapPhotoEditorModel: ObservableObject {
    @Published var preview: UIImage?
    @Published var lines: [FinalCapChatLine] = []
    @Published var draft = ""
    @Published var isWorking = false
    @Published var statusText: String?
    @Published var errorText: String?
    @Published var quotaText: String?
    @Published var didSave = false

    let sourceData: Data
    private let client: FinalCapEditorClient
    private var source: CIImage?
    private var startCanvas = FinalCapCanvas(width: 0, height: 0)
    private(set) var ops: [FinalCapPhotoOp] = []
    private var history: [FinalCapJSON] = []

    var canvas: FinalCapCanvas {
        FinalCapPhotoRenderer.canvas(after: ops, start: startCanvas)
    }

    var chips: [FinalCapPhotoChips.Chip] {
        FinalCapPhotoChips.chips(width: canvas.width, height: canvas.height)
    }

    var canUndo: Bool { !ops.isEmpty }

    init(jpeg: Data, client: FinalCapEditorClient = FinalCapEditorClient()) {
        self.sourceData = jpeg
        self.client = client
    }

    func prepare() {
        do {
            let image = try FinalCapPhotoRenderer.sourceImage(from: sourceData)
            source = image
            startCanvas = FinalCapCanvas(
                width: Int(image.extent.width.rounded()),
                height: Int(image.extent.height.rounded())
            )
            refreshPreview()
        } catch {
            errorText = "This photo could not be opened for editing."
        }
        Task { await refreshQuota() }
    }

    func undo() {
        guard !ops.isEmpty else { return }
        ops.removeLast()
        refreshPreview()
    }

    func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWorking else { return }
        draft = ""
        Task { await runTurn(text) }
    }

    func sendChip(_ chip: FinalCapPhotoChips.Chip) {
        guard !isWorking else { return }
        Task { await runTurn(chip.prompt) }
    }

    func save() async {
        guard let source else { return }
        isWorking = true
        errorText = nil
        defer { isWorking = false }
        do {
            let format = FinalCapPhotoRenderer.outputFormat(in: ops)
            var data = try FinalCapPhotoRenderer.exportData(source: source, ops: ops, format: format)
            if let metadata = ProTunePhotoMetadata.read(from: sourceData) {
                data = ProTunePhotoMetadata.embedGracefully(into: data, metadata: metadata)
            }
            try await PhotoLibrarySaver.savePhoto(data)
            didSave = true
            statusText = "Saved to Photos"
            Analytics.shared.track("finalcap_edit_save", props: [
                "edits": String(ops.count),
                "format": format,
            ])
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func runTurn(_ text: String) async {
        guard let source else { return }
        isWorking = true
        errorText = nil
        statusText = "Editing…"
        lines.append(FinalCapChatLine(role: "user", text: text))
        Analytics.shared.track("finalcap_edit_turn", props: ["source": "chat"])
        defer {
            isWorking = false
            if statusText == "Editing…" { statusText = nil }
        }

        var messages = history + [FinalCapChatWire.userMessage(text)]
        let media = FinalCapMedia(
            type: "image",
            width: canvas.width,
            height: canvas.height,
            duration: 0,
            hasAudio: false
        )
        let thumbnail = FinalCapPhotoRenderer.chatThumbnail(source: source, ops: ops)
        var turnToken: String?

        do {
            for _ in 0..<FinalCapEditorConfig.maxToolRounds {
                let request = FinalCapChatRequest(
                    messages: messages,
                    media: media,
                    thumbnails: thumbnail.map { [$0] },
                    turnToken: turnToken
                )
                let response = try await client.sendChat(request)
                turnToken = response.turnToken
                if response.status == "tool_calls" {
                    var results: [(callId: String, result: FinalCapToolResult)] = []
                    for call in response.toolCalls {
                        results.append((call.id, execute(call)))
                    }
                    refreshPreview()
                    messages = FinalCapChatWire.continuation(previous: messages, response: response, results: results)
                    continue
                }
                let reply = response.finalText?.trimmingCharacters(in: .whitespacesAndNewlines)
                let shown = (reply?.isEmpty == false) ? reply! : "Done."
                lines.append(FinalCapChatLine(role: "assistant", text: shown))
                history = messages + [FinalCapChatWire.assistantMessage(shown)]
                await refreshQuota()
                return
            }
            throw FinalCapEditorError.roundsExceeded
        } catch {
            errorText = error.localizedDescription
            lines.append(FinalCapChatLine(role: "assistant", text: error.localizedDescription))
        }
    }

    /// Runs one planned tool against the current photo. Unknown tools are reported back
    /// so the model can choose a photo tool this editor can run.
    func execute(_ call: FinalCapToolCall) -> FinalCapToolResult {
        if call.argumentsError != nil {
            return .failure("invalid_arguments")
        }
        switch FinalCapPhotoTools.plan(tool: call.name, arguments: call.arguments, canvas: canvas) {
        case .failure(let error):
            return .failure(error.code)
        case .success(.query(let name)):
            if name == "get_video_dimensions" {
                return .success(output: [
                    "width": .number(Double(canvas.width)),
                    "height": .number(Double(canvas.height)),
                ])
            }
            return .success(output: [
                "formats": .array(FinalCapPhotoTools.photoTools.sorted().map { .string($0) }),
            ])
        case .success(.apply(let op)):
            ops.append(op)
            let next = canvas
            return .success(output: [
                "width": .number(Double(next.width)),
                "height": .number(Double(next.height)),
            ])
        }
    }

    private func refreshPreview() {
        guard let source else { return }
        preview = try? FinalCapPhotoRenderer.previewImage(source: source, ops: ops)
    }

    private func refreshQuota() async {
        do {
            let status = try await client.authStatus()
            if status.unlimited == true || status.user?.hasSubscription == true {
                quotaText = nil
            } else if let remaining = status.dailyRemaining {
                quotaText = "\(remaining) free edit\(remaining == 1 ? "" : "s") left today"
            }
        } catch {
            // Quota is informational. A failed status check does not block editing.
        }
    }
}
