import Foundation

/// Wire protocol for "Other Models (Compatible Endpoint)".
/// Official OpenAI keys default to OpenAI's latest Responses API (`/responses`),
/// while third-party / local providers default to Chat Completions (`/chat/completions`).
enum CompatibleWireProtocol: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic = "auto"
    case openAIResponses = "responses"
    case chatCompletions = "chat_completions"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "自动（OpenAI 用最新 Responses）"
        case .openAIResponses: return "OpenAI 最新（Responses API）"
        case .chatCompletions: return "兼容模式（Chat Completions）"
        }
    }

    var shortLabel: String {
        switch self {
        case .automatic: return "自动"
        case .openAIResponses: return "Responses API"
        case .chatCompletions: return "Chat Completions"
        }
    }
}

/// Presets for the "Other Models (OpenAI-Compatible)" settings drawer.
enum CompatiblePresetID: String, Codable, CaseIterable, Identifiable, Sendable {
    case openAI = "openai"
    case anthropic = "anthropic"
    case gemini = "gemini"
    case local = "local"
    case custom = "custom"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic (Claude)"
        case .gemini: return "Google Gemini"
        case .local: return "局域网 / 本地模型"
        case .custom: return "自定义兼容端点"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAI: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta/openai"
        case .local: return "http://localhost:11434/v1"
        case .custom: return ""
        }
    }

    var defaultModel: String {
        switch self {
        case .openAI: return "gpt-5.4"
        case .anthropic: return "claude-sonnet-4-20250514"
        case .gemini: return "gemini-2.5-flash"
        case .local: return "qwen2.5:14b"
        case .custom: return ""
        }
    }

    var keyPlaceholder: String {
        switch self {
        case .openAI: return "sk-..."
        case .anthropic: return "sk-ant-..."
        case .gemini: return "AIza..."
        case .local: return "本地服务一般可留空"
        case .custom: return "Bearer API Key（可选）"
        }
    }
}

struct CompatiblePresetConfig: Codable, Equatable, Sendable {
    var baseURL: String
    var model: String
    var wireProtocol: CompatibleWireProtocol? = nil
    var reasoningEffort: SubscriptionEffort? = nil
    var contextWindow: Int? = nil
    var maxOutputTokens: Int? = nil
}

enum CompatibleEndpointError: LocalizedError, Equatable {
    case configuration(String)
    case invalidKey
    case unauthorized
    case rateLimited
    case http(Int)
    case response
    case offline

    var errorDescription: String? {
        switch self {
        case .configuration(let msg): return msg
        case .invalidKey: return "API Key 包含换行或无效字符，请重新粘贴。"
        case .unauthorized: return "API Key 未通过验证（HTTP 401/403），请检查密钥与端点权限。"
        case .rateLimited: return "兼容接口请求受限（HTTP 429），请稍后重试。"
        case .http(let status): return "兼容接口返回错误（HTTP \(status)），请检查地址与模型名称。"
        case .response: return "兼容接口返回了无法识别的数据格式，请检查接口协议与模型名称。"
        case .offline: return "兼容接口连接中断或未响应，请检查网络与接口地址。"
        }
    }

    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw Self.response }
        switch http.statusCode {
        case 200...299: return
        case 401, 403: throw Self.unauthorized
        case 429: throw Self.rateLimited
        default: throw Self.http(http.statusCode)
        }
    }
}

struct CompatibleEndpointConfig: Codable, Equatable, Sendable {
    static let contextWindowOptions: [Int] = [0, 32_768, 65_536, 128_000, 200_000, 272_000, 400_000, 1_000_000]
    static let maxOutputTokenOptions: [Int] = [0, 4_096, 8_192, 16_384, 32_768, 65_536, 128_000]

    var activePreset: CompatiblePresetID = .openAI
    var presets: [String: CompatiblePresetConfig] = [:]
    var toolsEnabled: Bool? = true

    var allowsTools: Bool { toolsEnabled != false }

    func settings(for preset: CompatiblePresetID) -> CompatiblePresetConfig {
        presets[preset.rawValue] ?? CompatiblePresetConfig(baseURL: preset.defaultBaseURL, model: preset.defaultModel)
    }

    mutating func set(_ config: CompatiblePresetConfig, for preset: CompatiblePresetID) {
        presets[preset.rawValue] = config
        activePreset = preset
    }

    mutating func setReasoningEffort(_ effort: SubscriptionEffort, for preset: CompatiblePresetID? = nil) {
        let target = preset ?? activePreset
        var cfg = settings(for: target)
        cfg.reasoningEffort = effort
        presets[target.rawValue] = cfg
    }

    var activeSettings: CompatiblePresetConfig { settings(for: activePreset) }
    var activeModel: String { activeSettings.model.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func formatTokenLimit(_ value: Int, autoLabel: String) -> String {
        guard value > 0 else { return autoLabel }
        if value >= 1_000_000, value % 1_000_000 == 0 {
            return "\(value / 1_000_000)M tokens"
        }
        if value % 1_024 == 0 {
            return "\(value / 1_024)K tokens"
        }
        if value % 1_000 == 0 {
            return "\(value / 1_000)K tokens"
        }
        return "\(value.formatted()) tokens"
    }

    static func isOpenAIHost(_ baseURL: String) -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URLComponents(string: trimmed)?.host?.lowercased() else { return false }
        return host == "api.openai.com" || host.hasSuffix(".openai.com")
    }

    static func isDeepSeekTarget(model: String, baseURL: String) -> Bool {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if m.contains("deepseek") { return true }
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let host = URLComponents(string: trimmed)?.host?.lowercased(), host.contains("deepseek") {
            return true
        }
        return false
    }

    static func supportsOpenAIReasoning(model: String) -> Bool {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !m.isEmpty else { return false }
        if m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") { return true }
        if m.hasPrefix("gpt-5") || m.hasPrefix("gpt-6") { return true }
        if m.contains("codex") || m.contains("reasoner") { return true }
        return false
    }

    static func supportsOpenAINoneEffort(model: String) -> Bool {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return m.hasPrefix("gpt-5") || m.hasPrefix("gpt-6")
    }

    static func inferredContextWindow(for model: String, preset: CompatiblePresetID) -> Int? {
        let m = model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if m.contains("deepseek") {
            return (m.contains("v4") || m.contains("flash")) ? 1_000_000 : 128_000
        }
        if m.hasPrefix("gpt-6") || m.hasPrefix("gpt-5") { return 400_000 }
        if m.hasPrefix("gpt-4.1") { return 1_000_000 }
        if m.hasPrefix("gpt-4o") || m.hasPrefix("gpt-4-turbo") { return 128_000 }
        if m.hasPrefix("o1") || m.hasPrefix("o3") || m.hasPrefix("o4") { return 200_000 }
        if m.hasPrefix("claude") { return 200_000 }
        if m.hasPrefix("gemini") { return 1_000_000 }
        if preset == .openAI { return 400_000 }
        return nil
    }

    func isDeepSeekTarget(for preset: CompatiblePresetID? = nil) -> Bool {
        let cfg = settings(for: preset ?? activePreset)
        return Self.isDeepSeekTarget(model: cfg.model, baseURL: cfg.baseURL)
    }

    func resolvedWireProtocol(for preset: CompatiblePresetID? = nil) -> CompatibleWireProtocol {
        let target = preset ?? activePreset
        let cfg = settings(for: target)
        switch cfg.wireProtocol ?? .automatic {
        case .openAIResponses:
            return .openAIResponses
        case .chatCompletions:
            return .chatCompletions
        case .automatic:
            if Self.isDeepSeekTarget(model: cfg.model, baseURL: cfg.baseURL) {
                return .chatCompletions
            }
            if target == .openAI || Self.isOpenAIHost(cfg.baseURL) {
                return .openAIResponses
            }
            return .chatCompletions
        }
    }

    func resolvedReasoningEffort(for preset: CompatiblePresetID? = nil) -> SubscriptionEffort {
        settings(for: preset ?? activePreset).reasoningEffort ?? .automatic
    }

    func resolvedContextWindow(for preset: CompatiblePresetID? = nil) -> Int? {
        let target = preset ?? activePreset
        let cfg = settings(for: target)
        if let explicit = cfg.contextWindow, explicit > 0 {
            return min(max(explicit, 4_096), 2_000_000)
        }
        return Self.inferredContextWindow(for: cfg.model, preset: target)
    }

    func resolvedMaxOutputTokens(for preset: CompatiblePresetID? = nil) -> Int? {
        let cfg = settings(for: preset ?? activePreset)
        guard let explicit = cfg.maxOutputTokens, explicit > 0 else { return nil }
        return min(max(explicit, 1_024), 128_000)
    }

    /// Computes a safe UTF-8 byte budget for ChatRequest history trimming based on the model's context window.
    func resolvedContextByteBudget(for preset: CompatiblePresetID? = nil) -> Int {
        guard let window = resolvedContextWindow(for: preset) else {
            return ChatRequest.contextByteBudget
        }
        let outputReserve = resolvedMaxOutputTokens(for: preset) ?? 16_384
        let inputTokens = max(4_096, window - min(outputReserve, window / 2))
        // ~3 UTF-8 bytes per token (matching RequestUsageTrace & Chinese-heavy chats), bounded for mobile RAM.
        return min(max(inputTokens * 3, 32_768), 2_400_000)
    }

    func validatedURL(for preset: CompatiblePresetID? = nil) throws -> URL {
        let target = settings(for: preset ?? activePreset)
        let address = target.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let modelName = target.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !modelName.isEmpty else {
            throw CompatibleEndpointError.configuration("请填写模型名称。")
        }
        guard let parts = URLComponents(string: address),
              let scheme = parts.scheme?.lowercased(),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              let url = parts.url else {
            throw CompatibleEndpointError.configuration("请填写有效的 Base URL（如 https://api.openai.com/v1）。")
        }
        if scheme == "https" {
            return url
        }
        if scheme == "http" && Self.isLocalHost(host) {
            return url
        }
        throw CompatibleEndpointError.configuration("远程接口请使用 HTTPS；HTTP 仅限 localhost 或局域网地址。")
    }

    static func isLocalHost(_ host: String) -> Bool {
        if host == "localhost" || host == "127.0.0.1" || host.hasSuffix(".local") { return true }
        if host.hasPrefix("192.168.") || host.hasPrefix("10.") { return true }
        if host.hasPrefix("172.") {
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) { return true }
        }
        return false
    }
}

/// Official OpenAI Responses API (`/v1/responses`) request payload for API-key endpoints.
struct CompatibleResponsesRequest: Encodable, Sendable {
    let model: String
    let instructions: String?
    let input: [ResponsesInput]
    let store: Bool
    let stream = true
    let background: Bool?
    let max_output_tokens: Int?
    let include: [String]?
    let reasoning: SubscriptionRequest.Reasoning?
    let tools: [SubscriptionRequest.ToolEntry]?
    let tool_choice: String?

    init(
        request: ChatRequest,
        model: String,
        effort: SubscriptionEffort = .automatic,
        includeSummary: Bool = true,
        maxOutputTokens: Int? = nil,
        toolsEnabled: Bool = true,
        cloudBackground: Bool = false,
        includeEncryptedReasoning: Bool = true
    ) {
        self.model = model
        self.store = cloudBackground
        self.background = cloudBackground ? true : nil
        let joinedInstructions = request.messages
            .filter { $0.role == "system" }
            .map(\.content)
            .joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        instructions = joinedInstructions.isEmpty ? nil : joinedInstructions

        let builtInput = request.messages
            .filter { $0.role == "user" || $0.role == "assistant" || $0.role == "tool" }
            .flatMap(ResponsesInput.items)
        input = builtInput

        let resolvedOutput = maxOutputTokens ?? request.maxTokens
        max_output_tokens = min(max(resolvedOutput, 1_024), 128_000)

        var entries: [SubscriptionRequest.ToolEntry] = []
        if toolsEnabled, let specs = request.tools, !specs.isEmpty {
            let studySpecs = specs.filter { $0.name.hasPrefix("study_") }
            let generalSpecs = specs.filter { !$0.name.hasPrefix("study_") }
            if !studySpecs.isEmpty {
                entries.append(.namespace(SubscriptionRequest.Namespace(tools: studySpecs.map {
                    SubscriptionRequest.Function(name: $0.name, description: $0.description, parameters: $0.parameters)
                })))
            }
            for spec in generalSpecs {
                entries.append(.function(SubscriptionRequest.Function(name: spec.name, description: spec.description, parameters: spec.parameters)))
            }
        }
        let builtTools = entries.isEmpty ? nil : entries
        tools = builtTools
        tool_choice = builtTools == nil ? nil : request.toolChoice

        let isReasoningModel = CompatibleEndpointConfig.supportsOpenAIReasoning(model: model)
        let builtReasoning: SubscriptionRequest.Reasoning? = {
            switch effort {
            case .automatic:
                guard isReasoningModel, includeSummary else { return nil }
                return SubscriptionRequest.Reasoning(effort: nil, summary: "auto")
            case .none:
                guard CompatibleEndpointConfig.supportsOpenAINoneEffort(model: model) else { return nil }
                return SubscriptionRequest.Reasoning(effort: "none", summary: nil)
            case .minimal, .low, .medium, .high, .xhigh, .max:
                return SubscriptionRequest.Reasoning(effort: effort.rawValue, summary: includeSummary ? "auto" : nil)
            }
        }()
        reasoning = builtReasoning

        let hasOpaqueReasoningInInput = builtInput.contains { item in
            if case .object(let dict) = item.raw, case .string("reasoning") = dict["type"] {
                return true
            }
            return false
        }
        if includeEncryptedReasoning && (hasOpaqueReasoningInInput || (isReasoningModel && builtTools != nil && effort != .none)) {
            include = ["reasoning.encrypted_content"]
        } else {
            include = nil
        }
    }
}

/// OpenAI Responses API & OpenAI-compatible Chat Completions SSE client.
final class CompatibleEndpointClient: @unchecked Sendable {
    private let baseURL: URL
    private let model: String
    private let key: String
    private let toolsEnabled: Bool
    private let wireProtocol: CompatibleWireProtocol
    private let reasoningEffort: SubscriptionEffort
    private let maxOutputTokens: Int?
    private let preset: CompatiblePresetID
    private let cloudBackground: Bool
    private let sessionConfiguration: (@Sendable () -> URLSessionConfiguration)?

    init(
        baseURL: URL,
        model: String,
        key: String,
        toolsEnabled: Bool = true,
        wireProtocol: CompatibleWireProtocol = .chatCompletions,
        reasoningEffort: SubscriptionEffort = .automatic,
        maxOutputTokens: Int? = nil,
        preset: CompatiblePresetID = .custom,
        cloudBackground: Bool = false,
        sessionConfiguration: (@Sendable () -> URLSessionConfiguration)? = nil
    ) {
        self.baseURL = baseURL
        self.model = model
        self.key = key
        self.toolsEnabled = toolsEnabled
        self.wireProtocol = wireProtocol
        self.reasoningEffort = reasoningEffort
        self.maxOutputTokens = maxOutputTokens
        self.preset = preset
        self.cloudBackground = cloudBackground
        self.sessionConfiguration = sessionConfiguration
    }

    private func session() -> URLSession {
        let config = sessionConfiguration?() ?? URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 3600
        config.urlCache = nil
        config.httpCookieStorage = nil
        return URLSession(configuration: config, delegate: CompatibleRedirectDelegate(), delegateQueue: nil)
    }

    private func request(_ url: URL, bodyData: Data? = nil) throws -> URLRequest {
        guard !key.contains("\n"), !key.contains("\r") else { throw CompatibleEndpointError.invalidKey }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 300)
        if !key.isEmpty {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            if url.host?.lowercased() == "api.anthropic.com" {
                req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            }
        }
        if let bodyData {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = bodyData
        }
        return req
    }

    private func request(_ url: URL, body: [String: Any]) throws -> URLRequest {
        let data = try JSONSerialization.data(withJSONObject: body)
        return try request(url, bodyData: data)
    }

    func probe() async throws {
        let url = baseURL.appendingPathComponent("models")
        let session = session()
        defer { session.invalidateAndCancel() }
        let (_, response) = try await session.data(for: request(url))
        try CompatibleEndpointError.validate(response)
    }

    func fetchModels() async throws -> [String] {
        let url = baseURL.appendingPathComponent("models")
        let session = session()
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request(url))
        try CompatibleEndpointError.validate(response)
        return Self.parseChatModelIDs(from: data)
    }

    static func parseChatModelIDs(from data: Data) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else { return [] }
        let excludedFragments = [
            "embedding", "whisper", "tts", "dall-e", "moderation",
            "realtime", "transcribe", "babbage", "davinci", "sora", "audio", "search-preview"
        ]
        var seen = Set<String>()
        let ids = entries.compactMap { entry -> String? in
            guard let id = entry["id"] as? String else { return nil }
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 200 else { return nil }
            let lower = trimmed.lowercased()
            guard !excludedFragments.contains(where: { lower.contains($0) }) else { return nil }
            return seen.insert(trimmed).inserted ? trimmed : nil
        }
        func rank(_ id: String) -> Int {
            let l = id.lowercased()
            if l.hasPrefix("gpt-6") { return 0 }
            if l.hasPrefix("gpt-5") { return 1 }
            if l.hasPrefix("o4") || l.hasPrefix("o3") { return 2 }
            if l.hasPrefix("gpt-4.1") { return 3 }
            if l.hasPrefix("gpt-4o") { return 4 }
            if l.hasPrefix("o1") { return 5 }
            if l.hasPrefix("claude") { return 6 }
            if l.hasPrefix("gemini") { return 7 }
            if l.hasPrefix("deepseek") { return 8 }
            return 9
        }
        return ids.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            return ra != rb ? ra < rb : a > b
        }
    }

    func effectiveWireProtocol() -> CompatibleWireProtocol {
        switch wireProtocol {
        case .openAIResponses: return .openAIResponses
        case .chatCompletions: return .chatCompletions
        case .automatic:
            if CompatibleEndpointConfig.isDeepSeekTarget(model: model, baseURL: baseURL.absoluteString) {
                return .chatCompletions
            }
            if preset == .openAI || CompatibleEndpointConfig.isOpenAIHost(baseURL.absoluteString) {
                return .openAIResponses
            }
            return .chatCompletions
        }
    }

    func responsesRequest(from chatRequest: ChatRequest, includeSummary: Bool = true, cloudBackground: Bool? = nil, includeEncryptedReasoning: Bool = true) -> CompatibleResponsesRequest {
        CompatibleResponsesRequest(
            request: chatRequest,
            model: model,
            effort: reasoningEffort,
            includeSummary: includeSummary,
            maxOutputTokens: maxOutputTokens,
            toolsEnabled: toolsEnabled,
            cloudBackground: cloudBackground ?? self.cloudBackground,
            includeEncryptedReasoning: includeEncryptedReasoning
        )
    }

    func fetchResponse(id: String) async throws -> Data {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { throw CompatibleEndpointError.response }
        let url = baseURL.appendingPathComponent("responses").appendingPathComponent(cleanID)
        let session = session()
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request(url))
        try CompatibleEndpointError.validate(response)
        return data
    }

    func cancelResponse(id: String) async {
        let cleanID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        let url = baseURL.appendingPathComponent("responses").appendingPathComponent(cleanID).appendingPathComponent("cancel")
        let session = session()
        defer { session.invalidateAndCancel() }
        guard var req = try? request(url) else { return }
        req.httpMethod = "POST"
        _ = try? await session.data(for: req)
    }

    func chatCompletionsBody(from chatRequest: ChatRequest) throws -> [String: Any] {
        guard var body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(chatRequest)) as? [String: Any] else {
            throw CompatibleEndpointError.response
        }
        body["model"] = model
        let isDeepSeek = CompatibleEndpointConfig.isDeepSeekTarget(model: model, baseURL: baseURL.absoluteString)
        let isOpenAIReasoning = !isDeepSeek && CompatibleEndpointConfig.supportsOpenAIReasoning(model: model)
        let resolvedOutput = min(max(maxOutputTokens ?? chatRequest.maxTokens, 1_024), 128_000)

        if isOpenAIReasoning {
            body.removeValue(forKey: "max_tokens")
            body["max_completion_tokens"] = resolvedOutput
        } else {
            body["max_tokens"] = resolvedOutput
        }

        if isDeepSeek {
            switch reasoningEffort {
            case .automatic:
                break
            case .none:
                body["thinking"] = ["type": "disabled"]
                body.removeValue(forKey: "reasoning_effort")
            case .minimal, .low:
                body["thinking"] = ["type": "enabled"]
                body["reasoning_effort"] = "low"
            case .medium, .high:
                body["thinking"] = ["type": "enabled"]
                body["reasoning_effort"] = "high"
            case .xhigh, .max:
                body["thinking"] = ["type": "enabled"]
                body["reasoning_effort"] = "max"
            }
        } else {
            body.removeValue(forKey: "thinking")
            if var messages = body["messages"] as? [[String: Any]] {
                for idx in messages.indices {
                    messages[idx].removeValue(forKey: "reasoning_content")
                }
                body["messages"] = messages
            }
            switch reasoningEffort {
            case .automatic:
                body.removeValue(forKey: "reasoning_effort")
            case .none:
                if CompatibleEndpointConfig.supportsOpenAINoneEffort(model: model) {
                    body["reasoning_effort"] = "none"
                } else {
                    body.removeValue(forKey: "reasoning_effort")
                }
            case .minimal, .low, .medium, .high, .xhigh, .max:
                body["reasoning_effort"] = reasoningEffort.rawValue
            }
        }

        if !toolsEnabled {
            body.removeValue(forKey: "tools")
            body.removeValue(forKey: "tool_choice")
        }
        return body
    }

    func stream(
        _ chatRequest: ChatRequest,
        onProgress: (@MainActor (ChatStreamProgress) -> Void)? = nil,
        onEvent: @escaping @MainActor (StreamEvent) -> Void
    ) async throws {
        if effectiveWireProtocol() == .openAIResponses {
            try await streamResponses(chatRequest, includeSummary: true, cloudBackground: cloudBackground, includeEncryptedReasoning: true, onProgress: onProgress, onEvent: onEvent)
        } else {
            try await streamChatCompletions(chatRequest, onProgress: onProgress, onEvent: onEvent)
        }
    }

    private func streamResponses(
        _ chatRequest: ChatRequest,
        includeSummary: Bool,
        cloudBackground: Bool,
        includeEncryptedReasoning: Bool,
        onProgress: (@MainActor (ChatStreamProgress) -> Void)?,
        onEvent: @escaping @MainActor (StreamEvent) -> Void
    ) async throws {
        let url = baseURL.appendingPathComponent("responses")
        let payload = responsesRequest(from: chatRequest, includeSummary: includeSummary, cloudBackground: cloudBackground, includeEncryptedReasoning: includeEncryptedReasoning)
        let encoded = try JSONEncoder().encode(payload)
        var req = try request(url, bodyData: encoded)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let session = session()
        defer { session.invalidateAndCancel() }

        let started = ProcessInfo.processInfo.systemUptime
        var lastTick = started
        var progress = ChatStreamProgress(phase: .connecting, elapsedSeconds: 0, receivedBytes: 0, httpStatus: nil)
        await onProgress?(progress)

        let (bytes, response) = try await session.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var errorText = ""
            for try await line in bytes.lines {
                errorText += line
                if errorText.count > 1024 { break }
            }
            // If endpoint rejects background/store mode, transparently fall back to foreground stream.
            if http.statusCode == 400 && cloudBackground {
                try await streamResponses(chatRequest, includeSummary: includeSummary, cloudBackground: false, includeEncryptedReasoning: includeEncryptedReasoning, onProgress: onProgress, onEvent: onEvent)
                return
            }
            // Some unverified OpenAI API orgs or models reject reasoning.summary="auto" with HTTP 400; retry cleanly without summary.
            if http.statusCode == 400 && includeSummary && payload.reasoning?.summary != nil {
                try await streamResponses(chatRequest, includeSummary: false, cloudBackground: cloudBackground, includeEncryptedReasoning: includeEncryptedReasoning, onProgress: onProgress, onEvent: onEvent)
                return
            }
            // If endpoint rejects encrypted reasoning include, retry once without include.
            if http.statusCode == 400 && includeEncryptedReasoning && payload.include != nil {
                try await streamResponses(chatRequest, includeSummary: includeSummary, cloudBackground: cloudBackground, includeEncryptedReasoning: false, onProgress: onProgress, onEvent: onEvent)
                return
            }
            if !errorText.isEmpty {
                throw CompatibleEndpointError.configuration("OpenAI / 兼容接口返回 HTTP \(http.statusCode)：\(SermoGovernanceTools.redactSecrets(in: Self.extractErrorMessage(errorText)))")
            }
            try CompatibleEndpointError.validate(response)
        }
        try CompatibleEndpointError.validate(response)

        let deliver = RequestUsageTrace.observing(req.httpBody, onEvent)
        progress.httpStatus = (response as? HTTPURLResponse)?.statusCode
        progress.phase = .waiting
        await onProgress?(progress)

        var decoder = ResponsesStreamDecoder()
        do {
            for try await byte in bytes {
                try Task.checkCancellation()
                progress.receivedBytes += 1
                let now = ProcessInfo.processInfo.systemUptime
                if now - lastTick >= 1 {
                    progress.elapsedSeconds = Int(now - started)
                    await onProgress?(progress)
                    lastTick = now
                }
                guard let event = try decoder.consume(byte) else { continue }
                let previousPhase = progress.phase
                if !event.content.isEmpty { progress.phase = .answering }
                else if !event.reasoning.isEmpty && progress.phase != .answering { progress.phase = .thinking }
                if progress.phase != previousPhase {
                    progress.elapsedSeconds = Int(ProcessInfo.processInfo.systemUptime - started)
                    await onProgress?(progress)
                }
                if event.remoteResponseID == nil || cloudBackground { await deliver(event) }
            }
            if let trailing = try decoder.finish() {
                if trailing.remoteResponseID == nil || cloudBackground { await deliver(trailing) }
            }
        } catch let error as SubscriptionError {
            throw Self.mapResponsesError(error)
        }
        try Task.checkCancellation()
        guard decoder.completed else { throw CompatibleEndpointError.offline }
        progress.phase = .complete
        progress.elapsedSeconds = Int(ProcessInfo.processInfo.systemUptime - started)
        await onProgress?(progress)
    }

    private func streamChatCompletions(
        _ chatRequest: ChatRequest,
        onProgress: (@MainActor (ChatStreamProgress) -> Void)?,
        onEvent: @escaping @MainActor (StreamEvent) -> Void
    ) async throws {
        let url = baseURL.appendingPathComponent("chat/completions")
        let body = try chatCompletionsBody(from: chatRequest)

        var req = try request(url, body: body)
        let deliver = RequestUsageTrace.observing(req.httpBody, onEvent)
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let session = session()
        defer { session.invalidateAndCancel() }

        let started = ProcessInfo.processInfo.systemUptime
        var lastTick = started
        var progress = ChatStreamProgress(phase: .connecting, elapsedSeconds: 0, receivedBytes: 0, httpStatus: nil)
        await onProgress?(progress)

        let (bytes, response) = try await session.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            var errorText = ""
            for try await line in bytes.lines {
                errorText += line
                if errorText.count > 1024 { break }
            }
            if !errorText.isEmpty {
                throw CompatibleEndpointError.configuration("兼容接口返回 HTTP \(http.statusCode)：\(SermoGovernanceTools.redactSecrets(in: Self.extractErrorMessage(errorText)))")
            }
            try CompatibleEndpointError.validate(response)
        }
        try CompatibleEndpointError.validate(response)

        progress.httpStatus = (response as? HTTPURLResponse)?.statusCode
        progress.phase = .waiting
        await onProgress?(progress)

        var decoder = SSEByteDecoder()
        var parser = ColabThoughtParser()
        var done = false, finished = false
        for try await byte in bytes {
            try Task.checkCancellation()
            progress.receivedBytes += 1
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastTick >= 1 {
                progress.elapsedSeconds = Int(now - started)
                await onProgress?(progress)
                lastTick = now
            }
            guard let raw = try decoder.consume(byte: byte) else { continue }
            let event = parser.consume(raw, finish: raw.isDone || raw.finishReason != nil)
            let previousPhase = progress.phase
            if !event.content.isEmpty { progress.phase = .answering }
            else if !event.reasoning.isEmpty && progress.phase != .answering { progress.phase = .thinking }
            if progress.phase != previousPhase {
                progress.elapsedSeconds = Int(ProcessInfo.processInfo.systemUptime - started)
                await onProgress?(progress)
            }
            await deliver(event)
            finished = finished || raw.finishReason != nil
            if raw.isDone { done = true; break }
        }
        if !done, let trailing = try decoder.finish() {
            await deliver(parser.consume(trailing, finish: true))
            done = trailing.isDone
            finished = finished || trailing.finishReason != nil
        }
        try Task.checkCancellation()
        guard done || finished else { throw CompatibleEndpointError.offline }
        await deliver(parser.consume(StreamEvent(), finish: true))
        progress.phase = .complete
        progress.elapsedSeconds = Int(ProcessInfo.processInfo.systemUptime - started)
        await onProgress?(progress)
    }

    private static func extractErrorMessage(_ raw: String) -> String {
        if let data = raw.data(using: .utf8),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = root["error"] as? [String: Any],
           let msg = err["message"] as? String,
           !msg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(msg.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220))
        }
        return String(raw.prefix(200))
    }

    private static func mapResponsesError(_ error: SubscriptionError) -> CompatibleEndpointError {
        switch error {
        case .service(let code, let status):
            if status == 401 || status == 403 { return .unauthorized }
            if status == 429 { return .rateLimited }
            return .configuration("OpenAI / 兼容接口返回错误（\(code)），请检查模型名称、上下文与权限。")
        case .incomplete:
            return .offline
        case .malformed:
            return .response
        default:
            return .configuration(error.localizedDescription)
        }
    }
}

private final class CompatibleRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let orig = task.originalRequest?.url
        let sameOrigin = request.url?.scheme?.lowercased() == orig?.scheme?.lowercased()
            && request.url?.host?.lowercased() == orig?.host?.lowercased()
        completionHandler(sameOrigin ? request : nil)
    }
}
