import Foundation

/// `POST /api/chat` with `execution: "client"`. The FinalCap server plans tool calls;
/// this app runs them on the photo and posts the results back until `status` is `final`.
struct FinalCapMedia: Encodable, Equatable {
    var type: String
    var width: Int?
    var height: Int?
    var duration: Double?
    var hasAudio: Bool?
}

struct FinalCapChatRequest: Encodable {
    var execution = "client"
    var messages: [FinalCapJSON]
    var media: FinalCapMedia?
    var thumbnails: [String]?
    var turnToken: String?
}

struct FinalCapToolCall: Decodable, Equatable {
    var id: String
    var name: String
    var arguments: [String: FinalCapJSON]
    var argumentsError: String?

    enum CodingKeys: String, CodingKey { case id, name, arguments, argumentsError }

    init(id: String, name: String, arguments: [String: FinalCapJSON], argumentsError: String? = nil) {
        self.id = id
        self.name = name
        self.arguments = arguments
        self.argumentsError = argumentsError
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        argumentsError = try c.decodeIfPresent(String.self, forKey: .argumentsError)
        if let object = try? c.decode([String: FinalCapJSON].self, forKey: .arguments) {
            arguments = object
        } else if let string = try? c.decode(String.self, forKey: .arguments),
                  let parsed = FinalCapJSON.parse(string)?.objectValue {
            arguments = parsed
        } else {
            arguments = [:]
        }
    }
}

struct FinalCapChatResponse: Decodable {
    var status: String
    var toolCalls: [FinalCapToolCall]
    var messages: [FinalCapJSON]?
    var finalText: String?
    var turnToken: String?
    var round: Int?
    var maxRounds: Int?

    enum CodingKeys: String, CodingKey {
        case status, toolCalls, messages, message, content, text, turnToken, round, maxRounds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(String.self, forKey: .status)
        toolCalls = try c.decodeIfPresent([FinalCapToolCall].self, forKey: .toolCalls) ?? []
        messages = try c.decodeIfPresent([FinalCapJSON].self, forKey: .messages)
        turnToken = try? c.decodeIfPresent(String.self, forKey: .turnToken)
        round = try c.decodeIfPresent(Int.self, forKey: .round)
        maxRounds = try c.decodeIfPresent(Int.self, forKey: .maxRounds)
        if let text = try? c.decode(String.self, forKey: .message) {
            finalText = text
        } else if let obj = try? c.decode(FinalCapJSON.self, forKey: .message) {
            finalText = obj.stringValue ?? obj["content"]?.stringValue
        } else {
            finalText = (try? c.decode(String.self, forKey: .content)) ?? (try? c.decode(String.self, forKey: .text))
        }
    }
}

struct FinalCapToolResult: Equatable {
    var ok: Bool
    var error: String?
    var executedOn: String
    var output: [String: FinalCapJSON]?

    static func success(output: [String: FinalCapJSON]? = nil) -> FinalCapToolResult {
        FinalCapToolResult(ok: true, error: nil, executedOn: "device", output: output)
    }

    static func failure(_ code: String) -> FinalCapToolResult {
        FinalCapToolResult(ok: false, error: code, executedOn: "device", output: nil)
    }

    var content: FinalCapJSON {
        var object: [String: FinalCapJSON] = [
            "ok": .bool(ok),
            "executedOn": .string(executedOn),
        ]
        if let error {
            object["error"] = .string(error)
            object["code"] = .string(error)
        }
        if let output { object["output"] = .object(output) }
        return .object(object)
    }

    func toolMessage(callId: String) -> FinalCapJSON {
        .object([
            "role": .string("tool"),
            "tool_call_id": .string(callId),
            "content": content,
        ])
    }
}

enum FinalCapChatWire {
    static func userMessage(_ text: String) -> FinalCapJSON {
        .object(["role": .string("user"), "content": .string(text)])
    }

    static func assistantMessage(_ text: String) -> FinalCapJSON {
        .object(["role": .string("assistant"), "content": .string(text)])
    }

    static func assistantToolCallsMessage(_ calls: [FinalCapToolCall]) -> FinalCapJSON {
        .object([
            "role": .string("assistant"),
            "content": .null,
            "tool_calls": .array(calls.map { call in
                .object([
                    "id": .string(call.id),
                    "type": .string("function"),
                    "function": .object([
                        "name": .string(call.name),
                        "arguments": .string(FinalCapJSON.object(call.arguments).jsonString()),
                    ]),
                ])
            }),
        ])
    }

    /// Next request messages: server echo (or our chain plus the tool-call turn) and one tool result per call.
    static func continuation(
        previous: [FinalCapJSON],
        response: FinalCapChatResponse,
        results: [(callId: String, result: FinalCapToolResult)]
    ) -> [FinalCapJSON] {
        var next = response.messages ?? (previous + [assistantToolCallsMessage(response.toolCalls)])
        for item in results {
            next.append(item.result.toolMessage(callId: item.callId))
        }
        return next
    }
}

struct FinalCapAuthStatus: Decodable, Equatable {
    var authenticated: Bool
    var unlimited: Bool?
    var dailyLimit: Int?
    var dailyUsed: Int?
    var dailyRemaining: Int?
    var dailyResetsAt: String?
    var user: User?

    struct User: Decodable, Equatable {
        var hasSubscription: Bool?
    }
}

struct FinalCapDeviceAuthResponse: Decodable {
    var accessToken: String
    var expiresIn: Double
}
