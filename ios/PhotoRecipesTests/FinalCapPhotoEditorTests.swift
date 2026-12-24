import UIKit
import XCTest
@testable import PhotoRecipes

final class FinalCapPhotoEditorTests: XCTestCase {
    func testPhotoEditorOpensOnlyForAStill() {
        let jpeg = Data([0xFF, 0xD8, 0xFF])
        XCTAssertTrue(PostCaptureEditPolicy.canOpenPhotoEditor(latestCaptureIsVideo: false, jpeg: jpeg))
        XCTAssertFalse(PostCaptureEditPolicy.canOpenPhotoEditor(latestCaptureIsVideo: true, jpeg: jpeg))
        XCTAssertFalse(PostCaptureEditPolicy.canOpenPhotoEditor(latestCaptureIsVideo: false, jpeg: nil))
        XCTAssertFalse(PostCaptureEditPolicy.canOpenPhotoEditor(latestCaptureIsVideo: true, jpeg: nil))
    }

    func testCompatibilityUserAgentPinsPhotoAllowlistBuild() {
        XCTAssertEqual(FinalCapEditorConfig.userAgent, "FinalCap-iOS/42")
        XCTAssertEqual(FinalCapEditorConfig.defaultBaseURL.absoluteString, "https://grepawk.com")
    }

    func testChatRequestEncodesClientExecution() throws {
        let request = FinalCapChatRequest(
            messages: [FinalCapChatWire.userMessage("Make it warmer")],
            media: FinalCapMedia(type: "image", width: 4032, height: 3024, duration: 0, hasAudio: false),
            thumbnails: nil,
            turnToken: nil
        )
        let data = try JSONEncoder().encode(request)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["execution"] as? String, "client")
        let media = try XCTUnwrap(object["media"] as? [String: Any])
        XCTAssertEqual(media["type"] as? String, "image")
        XCTAssertEqual(media["width"] as? Int, 4032)
    }

    func testDecodesToolCallsAndFinalResponses() throws {
        let toolJSON = """
        {"status":"tool_calls","toolCalls":[{"id":"call_1","name":"apply_color_filter","arguments":{"filter":"warm"}}],"turnToken":"v1.token","messages":[{"role":"user","content":"warm"}]}
        """.data(using: .utf8)!
        let tools = try JSONDecoder().decode(FinalCapChatResponse.self, from: toolJSON)
        XCTAssertEqual(tools.status, "tool_calls")
        XCTAssertEqual(tools.toolCalls.first?.name, "apply_color_filter")
        XCTAssertEqual(tools.toolCalls.first?.arguments["filter"]?.stringValue, "warm")
        XCTAssertEqual(tools.turnToken, "v1.token")

        let finalJSON = """
        {"status":"final","message":"Warmed the photo."}
        """.data(using: .utf8)!
        let final = try JSONDecoder().decode(FinalCapChatResponse.self, from: finalJSON)
        XCTAssertEqual(final.finalText, "Warmed the photo.")
    }

    func testToolArgumentsAcceptJSONString() throws {
        let json = """
        {"id":"c","name":"adjust_brightness","arguments":"{\\"brightness\\":0.2}"}
        """.data(using: .utf8)!
        let call = try JSONDecoder().decode(FinalCapToolCall.self, from: json)
        XCTAssertEqual(call.arguments["brightness"]?.doubleValue, 0.2)
    }

    func testContinuationAppendsToolResults() {
        let response = try! JSONDecoder().decode(FinalCapChatResponse.self, from: Data("""
        {"status":"tool_calls","toolCalls":[{"id":"call_1","name":"adjust_hue","arguments":{"degrees":10}}]}
        """.utf8))
        let next = FinalCapChatWire.continuation(
            previous: [FinalCapChatWire.userMessage("shift hue")],
            response: response,
            results: [("call_1", .success(output: ["width": .number(100)]))]
        )
        XCTAssertEqual(next.count, 3)
        XCTAssertEqual(next.last?["role"]?.stringValue, "tool")
        XCTAssertEqual(next.last?["tool_call_id"]?.stringValue, "call_1")
        let content = next.last?["content"]
        XCTAssertEqual(content?["ok"], .bool(true))
        XCTAssertEqual(content?["executedOn"]?.stringValue, "device")
    }

    func testCropOutsideCanvasIsRejected() {
        let canvas = FinalCapCanvas(width: 100, height: 80)
        let result = FinalCapPhotoTools.plan(
            tool: "crop_video",
            arguments: ["x": .number(10), "y": .number(10), "width": .number(200), "height": .number(20)],
            canvas: canvas
        )
        guard case .failure(.invalidArguments) = result else {
            return XCTFail("expected invalid crop, got \(result)")
        }
    }

    func testColorFilterAliasesAndBrightnessBounds() {
        let canvas = FinalCapCanvas(width: 100, height: 100)
        let bw = FinalCapPhotoTools.plan(
            tool: "apply_color_filter",
            arguments: ["filter": .string("bw")],
            canvas: canvas
        )
        guard case .success(.apply(.colorFilter(let filter, let intensity))) = bw else {
            return XCTFail("expected black and white")
        }
        XCTAssertEqual(filter, "black_and_white")
        XCTAssertEqual(intensity, 1)

        let bright = FinalCapPhotoTools.plan(
            tool: "adjust_brightness",
            arguments: ["brightness": .number(1.5)],
            canvas: canvas
        )
        guard case .failure(.invalidArguments) = bright else {
            return XCTFail("brightness above 1 should be rejected")
        }
    }

    func testSquarePresetKeepsLongEdge() {
        let canvas = FinalCapCanvas(width: 4000, height: 3000)
        let scaled = FinalCapPhotoTools.scaledPreset((1080, 1080), to: canvas)
        XCTAssertEqual(scaled.0, 4000)
        XCTAssertEqual(scaled.1, 4000)
    }

    func testVideoToolsAreRejectedForAPhoto() {
        let result = FinalCapPhotoTools.plan(tool: "trim_video", arguments: [:], canvas: FinalCapCanvas(width: 10, height: 10))
        guard case .failure(.unsupportedForPhoto) = result else {
            return XCTFail("trim should be unsupported for a photo")
        }
        let unknown = FinalCapPhotoTools.plan(tool: "reframe_video", arguments: [:], canvas: FinalCapCanvas(width: 10, height: 10))
        guard case .failure(.unsupportedOnDevice) = unknown else {
            return XCTFail("tools outside the pinned allowlist should be unsupported on device")
        }
    }

    func testWarmFilterMatrixAtFullIntensity() {
        let matrix = FinalCapPhotoRenderer.matrix(for: "warm", intensity: 1)
        XCTAssertEqual(matrix, [1.15, 0, 0, 0, 1.0, 0, 0, 0, 0.85])
    }

    func testPhotoChipsIncludeSquareOnlyWhenNotSquare() {
        let landscape = FinalCapPhotoChips.chips(width: 4000, height: 3000).map(\.label)
        XCTAssertTrue(landscape.contains("Vertical 9:16"))
        XCTAssertTrue(landscape.contains("Square 1:1"))
        XCTAssertTrue(landscape.contains("Warmer look"))
        let square = FinalCapPhotoChips.chips(width: 1000, height: 1000).map(\.label)
        XCTAssertFalse(square.contains("Square 1:1"))
        XCTAssertFalse(square.contains("Vertical 9:16"))
    }

    func testDailyLimitMapsToEditorError() {
        let body = Data(#"{"error":"Daily free inference limit reached","code":"daily_limit_reached"}"#.utf8)
        XCTAssertThrowsError(try FinalCapEditorClient.throwIfNeeded(status: 429, data: body)) { error in
            guard case FinalCapEditorError.dailyLimit(let message) = error else {
                return XCTFail("expected daily limit, got \(error)")
            }
            XCTAssertTrue(message.contains("Daily free inference limit reached"))
        }
    }

    func testRendererCropChangesPixelSize() throws {
        let jpeg = try XCTUnwrap(Self.solidJPEG(width: 40, height: 20))
        let source = try FinalCapPhotoRenderer.sourceImage(from: jpeg)
        let image = FinalCapPhotoRenderer.render(
            source: source,
            ops: [.crop(x: 0, y: 0, width: 10, height: 8)]
        )
        XCTAssertEqual(Int(image.extent.width.rounded()), 10)
        XCTAssertEqual(Int(image.extent.height.rounded()), 8)
    }

    @MainActor
    func testExecuteAppliesCropAndReportsSize() throws {
        let jpeg = try XCTUnwrap(Self.solidJPEG(width: 40, height: 20))
        let model = FinalCapPhotoEditorModel(jpeg: jpeg, client: FinalCapEditorClient(transport: FailingTransport()))
        model.prepare()
        let result = model.execute(FinalCapToolCall(
            id: "c1",
            name: "crop_video",
            arguments: ["x": .number(0), "y": .number(0), "width": .number(10), "height": .number(8)]
        ))
        XCTAssertTrue(result.ok)
        XCTAssertEqual(model.canvas.width, 10)
        XCTAssertEqual(model.canvas.height, 8)
        XCTAssertTrue(model.canUndo)
        model.undo()
        XCTAssertEqual(model.canvas.width, 40)
    }

    func testDeviceAuthAndChatSendBearerAndUserAgent() async throws {
        let transport = RecordingTransport()
        let client = FinalCapEditorClient(
            baseURL: URL(string: "https://grepawk.com")!,
            transport: transport,
            installID: { "550e8400-e29b-41d4-a716-446655440000" }
        )
        _ = try await client.sendChat(FinalCapChatRequest(
            messages: [FinalCapChatWire.userMessage("brighten")],
            media: FinalCapMedia(type: "image", width: 10, height: 10),
            thumbnails: nil,
            turnToken: nil
        ))
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertEqual(transport.requests[0].url?.path, "/api/auth/mobile/device")
        let authBody = try XCTUnwrap(transport.requests[0].httpBody)
        let authObject = try XCTUnwrap(JSONSerialization.jsonObject(with: authBody) as? [String: String])
        XCTAssertEqual(authObject["deviceInstallId"], "550e8400-e29b-41d4-a716-446655440000")
        XCTAssertEqual(transport.requests[1].url?.path, "/api/chat")
        XCTAssertEqual(transport.requests[1].value(forHTTPHeaderField: "User-Agent"), "FinalCap-iOS/42")
        XCTAssertEqual(transport.requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
    }

    private static func solidJPEG(width: Int, height: Int) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return image.jpegData(compressionQuality: 0.9)
    }
}

private final class RecordingTransport: FinalCapTransport, @unchecked Sendable {
    var requests: [URLRequest] = []

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let path = request.url?.path ?? ""
        let body: Data
        if path.hasSuffix("/api/auth/mobile/device") {
            body = Data(#"{"accessToken":"test-token","expiresIn":7776000000}"#.utf8)
        } else {
            body = Data(#"{"status":"final","message":"Done."}"#.utf8)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}

private struct FailingTransport: FinalCapTransport {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        throw FinalCapEditorError.transport("offline")
    }
}
