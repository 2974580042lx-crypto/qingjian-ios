import Foundation
import XCTest
@testable import DeepSeekCore

final class CompatibleEndpointProtocolTests: XCTestCase {
    func testProtocolResolutionDefaultsOpenAIToResponsesAndOthersToChatCompletions() {
        var cfg = CompatibleEndpointConfig()
        XCTAssertEqual(cfg.activePreset, .openAI)
        XCTAssertEqual(cfg.resolvedWireProtocol(), .openAIResponses)

        cfg.set(CompatiblePresetConfig(baseURL: "https://api.openai.com/v1", model: "gpt-5.4", wireProtocol: .chatCompletions), for: .openAI)
        XCTAssertEqual(cfg.resolvedWireProtocol(), .chatCompletions)

        cfg.set(CompatiblePresetConfig(baseURL: "https://api.deepseek.com/v1", model: "deepseek-v4-pro"), for: .custom)
        XCTAssertEqual(cfg.resolvedWireProtocol(), .chatCompletions)
        XCTAssertTrue(cfg.isDeepSeekTarget())

        cfg.set(CompatiblePresetConfig(baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", model: "gemini-2.5-flash"), for: .gemini)
        XCTAssertEqual(cfg.resolvedWireProtocol(), .chatCompletions)
    }

    func testLegacyCompatibleConfigJSONDecodesWithSensibleDefaults() throws {
        let legacyJSON = """
        {
          "activePreset": "openai",
          "presets": {
            "openai": {
              "baseURL": "https://api.openai.com/v1",
              "model": "gpt-5.4"
            }
          },
          "toolsEnabled": true
        }
        """
        let decoded = try JSONDecoder().decode(CompatibleEndpointConfig.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.resolvedWireProtocol(), .openAIResponses)
        XCTAssertEqual(decoded.resolvedReasoningEffort(), .automatic)
        XCTAssertEqual(decoded.resolvedContextWindow(), 400_000)
        XCTAssertNil(decoded.resolvedMaxOutputTokens())
    }

    func testOpenAIResponsesRequestCarriesReasoningOutputTokensAndEncryptedInclude() throws {
        let base = ChatRequest(
            settings: AppSettings(),
            messages: [ChatMessage(role: .user, content: "分析这份材料")],
            systemPrompt: "你是严谨助手"
        ).withTools([ToolSpec(name: "read_file", description: "Read file", parameters: .object([:]))])

        let client = CompatibleEndpointClient(
            baseURL: URL(string: "https://api.openai.com/v1")!,
            model: "gpt-5.4",
            key: "test-key",
            toolsEnabled: true,
            wireProtocol: .openAIResponses,
            reasoningEffort: .high,
            maxOutputTokens: 32_768,
            preset: .openAI
        )
        let req = client.responsesRequest(from: base, includeSummary: true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "gpt-5.4")
        XCTAssertEqual(json["instructions"] as? String, "你是严谨助手")
        XCTAssertEqual(json["max_output_tokens"] as? Int, 32_768)
        XCTAssertEqual(json["include"] as? [String], ["reasoning.encrypted_content"])
        let reasoning = try XCTUnwrap(json["reasoning"] as? [String: Any])
        XCTAssertEqual(reasoning["effort"] as? String, "high")
        XCTAssertEqual(reasoning["summary"] as? String, "auto")
    }

    func testOpenAIResponsesOmitsReasoningForNonReasoningModelOnAuto() throws {
        let base = ChatRequest(
            settings: AppSettings(),
            messages: [ChatMessage(role: .user, content: "hello")]
        )
        let client = CompatibleEndpointClient(
            baseURL: URL(string: "https://api.openai.com/v1")!,
            model: "gpt-4.1",
            key: "test-key",
            wireProtocol: .openAIResponses,
            reasoningEffort: .automatic,
            preset: .openAI
        )
        let req = client.responsesRequest(from: base, includeSummary: true)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(req)) as? [String: Any])
        XCTAssertNil(json["reasoning"])
    }

    func testChatCompletionsUsesMaxCompletionTokensAndStripsDeepSeekFieldsForOpenAI() throws {
        var assistant = ChatMessage(role: .assistant, content: "结论")
        assistant.reasoning = "内部推理"
        let base = ChatRequest(
            settings: AppSettings(),
            messages: [ChatMessage(role: .user, content: "第一问"), assistant, ChatMessage(role: .user, content: "第二问")],
            includeReasoning: true
        )
        let client = CompatibleEndpointClient(
            baseURL: URL(string: "https://api.openai.com/v1")!,
            model: "gpt-5.4",
            key: "test-key",
            wireProtocol: .chatCompletions,
            reasoningEffort: .xhigh,
            maxOutputTokens: 24_000,
            preset: .openAI
        )
        let body = try client.chatCompletionsBody(from: base)
        XCTAssertNil(body["max_tokens"])
        XCTAssertEqual(body["max_completion_tokens"] as? Int, 24_000)
        XCTAssertNil(body["thinking"])
        XCTAssertEqual(body["reasoning_effort"] as? String, "xhigh")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertTrue(messages.allSatisfy { $0["reasoning_content"] == nil })
    }

    func testChatCompletionsPreservesOriginalDeepSeekFieldsForDeepSeekTarget() throws {
        var assistant = ChatMessage(role: .assistant, content: "结论")
        assistant.reasoning = "DeepSeek 思考链"
        let base = ChatRequest(
            settings: AppSettings(),
            messages: [ChatMessage(role: .user, content: "第一问"), assistant, ChatMessage(role: .user, content: "第二问")],
            includeReasoning: true
        )
        let client = CompatibleEndpointClient(
            baseURL: URL(string: "https://api.deepseek.com/v1")!,
            model: "deepseek-v4-pro",
            key: "test-key",
            wireProtocol: .chatCompletions,
            reasoningEffort: .automatic,
            preset: .custom
        )
        let body = try client.chatCompletionsBody(from: base)
        XCTAssertNotNil(body["max_tokens"])
        XCTAssertNil(body["max_completion_tokens"])
        let thinking = try XCTUnwrap(body["thinking"] as? [String: Any])
        XCTAssertEqual(thinking["type"] as? String, "enabled")
        XCTAssertEqual(body["reasoning_effort"] as? String, "high")
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertTrue(messages.contains { ($0["reasoning_content"] as? String) == "DeepSeek 思考链" })
    }

    func testCustomContextWindowScalesByteBudgetAndRespectsModelWindowInEstimate() {
        var cfg = CompatibleEndpointConfig()
        cfg.set(CompatiblePresetConfig(baseURL: "https://api.openai.com/v1", model: "gpt-5.4", contextWindow: 400_000, maxOutputTokens: 32_768), for: .openAI)
        XCTAssertGreaterThan(cfg.resolvedContextByteBudget(), ChatRequest.contextByteBudget)

        var smallCfg = CompatibleEndpointConfig()
        smallCfg.set(CompatiblePresetConfig(baseURL: "http://localhost:11434/v1", model: "qwen2.5:14b", contextWindow: 32_768, maxOutputTokens: 4_096), for: .local)
        XCTAssertLessThan(smallCfg.resolvedContextByteBudget(), ChatRequest.contextByteBudget)

        // Larger OpenAI contextByteBudget keeps more history than DeepSeek's default 512KB budget.
        var settings = AppSettings()
        settings.contextMessageLimit = 400
        let chunk = String(repeating: "文", count: 70_000) // ~210KB each
        let history = [
            ChatMessage(role: .user, content: chunk),
            ChatMessage(role: .assistant, content: chunk),
            ChatMessage(role: .user, content: chunk),
            ChatMessage(role: .assistant, content: chunk),
            ChatMessage(role: .user, content: "latest")
        ]
        let defaultReq = ChatRequest(settings: settings, messages: history)
        let expandedReq = ChatRequest(settings: settings, messages: history, contextByteBudget: cfg.resolvedContextByteBudget())
        XCTAssertGreaterThan(expandedReq.messages.count, defaultReq.messages.count)

        // estimateContextUsage respects reported modelInputWindow when available.
        var assistant = ChatMessage(role: .assistant, content: "ok")
        assistant.lastRequestUsage = TokenUsage(promptTokens: 40_000, completionTokens: 500, cachedTokens: 20_000)
        assistant.modelInputWindow = 400_000
        let stats = ChatRequest.estimateContextUsage(settings: AppSettings(), messages: [ChatMessage(role: .user, content: "hi"), assistant])
        XCTAssertEqual(stats.ratio, 0.10, accuracy: 0.001)
    }

    func testParseChatModelIDsFiltersNonChatAndPrioritizesLatestOpenAI() throws {
        let json = """
        {
          "data": [
            {"id": "text-embedding-3-large"},
            {"id": "whisper-1"},
            {"id": "gpt-4o"},
            {"id": "o3"},
            {"id": "gpt-5.4"},
            {"id": "gpt-5.2"},
            {"id": "tts-1"}
          ]
        }
        """
        let models = CompatibleEndpointClient.parseChatModelIDs(from: Data(json.utf8))
        XCTAssertEqual(models, ["gpt-5.4", "gpt-5.2", "o3", "gpt-4o"])
    }
}
