import Foundation
import CryptoKit
import JWTKit

// Ported from 研习 (StudyDesk). Signing in uses OpenAI's own "Sign in with ChatGPT"
// flow; answers come from the Responses endpoint and count against the plan, not money.
enum AIProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case deepSeek, chatGPT, colab, compatible
    var id: String { rawValue }
    var title: String {
        switch self {
        case .deepSeek: return "DeepSeek"
        case .chatGPT: return "ChatGPT 订阅"
        case .colab: return "Colab"
        case .compatible: return "其他模型"
        }
    }
}

enum SubscriptionEffort: String, Codable, CaseIterable, Identifiable, Sendable {
    case automatic, none, minimal, low, medium, high, xhigh, max
    var id: String { rawValue }
    /// Compact label for the composer pill beside the model name.
    var title: String {
        switch self {
        case .automatic: return "Auto"
        case .none: return "None"
        case .minimal: return "Min"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "XHigh"
        case .max: return "Max"
        }
    }
    /// Clear bilingual description matching Codex reasoning tiers.
    var menuLabel: String {
        switch self {
        case .automatic: return "自动 · 模型默认 (Auto)"
        case .none: return "不思考 · 最快 (None)"
        case .minimal: return "极轻 · Minimal"
        case .low: return "低 · 轻快 (Low)"
        case .medium: return "中 · 均衡 (Medium)"
        case .high: return "高 · 深入 (High)"
        case .xhigh: return "超高 · 深度推理 (XHigh)"
        case .max: return "极限 · Max"
        }
    }
    static let defaultCodexTiers: [SubscriptionEffort] = [.none, .minimal, .low, .medium, .high, .xhigh]
}

struct SubscriptionModel: Codable, Equatable, Identifiable, Sendable {
    static let fallbackSlug = "gpt-5.6-sol"
    let slug: String
    let displayName: String
    let supportedReasoningLevels: [SubscriptionEffort]?
    let defaultReasoningLevel: SubscriptionEffort?
    var contextWindow: Int? = nil
    var id: String { slug }

    init(slug: String, displayName: String, supportedReasoningLevels: [SubscriptionEffort]? = nil, defaultReasoningLevel: SubscriptionEffort? = nil) {
        self.slug = slug
        self.displayName = displayName
        self.supportedReasoningLevels = supportedReasoningLevels
        self.defaultReasoningLevel = defaultReasoningLevel
    }

    /// Ordered reasoning tiers available for this model, always beginning with `.automatic`.
    var availableEfforts: [SubscriptionEffort] {
        if let levels = supportedReasoningLevels, !levels.isEmpty {
            let ordered = SubscriptionEffort.allCases.filter { $0 != .automatic && levels.contains($0) }
            return [.automatic] + ordered
        }
        return [.automatic] + SubscriptionEffort.defaultCodexTiers
    }

    static func catalog(_ data: Data) throws -> [Self] {
        struct LevelEntry: Decodable {
            let value: String
            init(from decoder: Decoder) throws {
                if let single = try? decoder.singleValueContainer(), let s = try? single.decode(String.self) {
                    value = s
                    return
                }
                let container = try decoder.container(keyedBy: CodingKeys.self)
                value = (try? container.decode(String.self, forKey: .effort))
                    ?? (try? container.decode(String.self, forKey: .level))
                    ?? (try? container.decode(String.self, forKey: .id))
                    ?? ""
            }
            private enum CodingKeys: String, CodingKey { case effort, level, id }
        }
        struct Entry: Decodable {
            let slug: String
            let context_window: Int?
            let display_name: String
            let visibility: String?
            let supported_reasoning_levels: [LevelEntry]?
            let reasoning_levels: [LevelEntry]?
            let default_reasoning_level: String?
        }
        struct Catalog: Decodable { let models: [Entry] }
        let entries = try JSONDecoder().decode(Catalog.self, from: data).models
        var seen = Set<String>()
        return entries.filter { $0.visibility == "list" && seen.insert($0.slug).inserted }
            .filter { !$0.slug.isEmpty && $0.slug.count <= 200 && !$0.display_name.isEmpty }
            .map { entry in
                let rawLevels = entry.supported_reasoning_levels ?? entry.reasoning_levels
                let parsedLevels: [SubscriptionEffort]? = rawLevels.flatMap { list in
                    let mapped = list.compactMap { SubscriptionEffort(rawValue: $0.value.lowercased()) }
                    return mapped.isEmpty ? nil : mapped
                }
                let defaultLevel = entry.default_reasoning_level.flatMap { SubscriptionEffort(rawValue: $0.lowercased()) }
                var model = Self(slug: entry.slug, displayName: entry.display_name, supportedReasoningLevels: parsedLevels, defaultReasoningLevel: defaultLevel)
                model.contextWindow = entry.context_window.flatMap { $0 > 0 ? $0 : nil }
                return model
            }
    }
}

enum SubscriptionError: LocalizedError, Equatable {
    case notConnected, planPermission, creditsNotConfirmed, modelUnavailable
    case invalidCallback, invalidIdentity, identityUnavailable, incomplete, malformed, cancelled, timeout, storage(Int)
    case service(String, Int)
    var errorDescription: String? {
        switch self {
        case .notConnected: return "请先在设置里登录 ChatGPT。"
        case .planPermission: return "账号已登录，但尚未允许 Sermo 使用 ChatGPT 套餐。请重新授权。"
        case .creditsNotConfirmed: return "请先在设置里确认已关闭额外 credits 使用。"
        case .modelUnavailable: return "当前账号没有返回这个模型，请刷新列表后重新选择。"
        case .invalidCallback: return "登录结果与本次请求不匹配，请重新登录。"
        case .invalidIdentity: return "无法验证登录身份，请重新登录。"
        case .identityUnavailable: return "暂时无法核验 OpenAI 身份，已保留连接信息，请稍后重试。"
        case .incomplete: return "回答尚未完成时连接中断，收到的内容已保留。"
        case .malformed: return "订阅服务返回了无法解析的数据，收到的内容已保留。"
        case .cancelled: return "已取消登录。"
        case .timeout: return "登录等待已超时，请重新开始。"
        case .storage(let code): return "手机钥匙串暂不可用（\(code)），请确认签名正常并解锁后重试。"
        case .service(let code, let status):
            switch code {
            case "subscription_sharing_usage_limit_exceeded", "insufficient_quota": return "ChatGPT 订阅可用额度已用完。请查看用量或等待额度恢复。"
            case "subscription_sharing_usage_unavailable": return "当前暂不能使用 ChatGPT 订阅额度，请查看套餐用量与授权设置。"
            case "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused": return "ChatGPT 登录已失效，请重新登录。"
            case "access_denied": return "本次授权未完成，你可以重新登录。"
            case "model_not_found", "model_not_supported": return "当前订阅暂不支持这个模型，请刷新模型列表。"
            default:
                if status == 401 { return "ChatGPT 登录已失效，请重新登录。" }
                if status == 429 { return "ChatGPT 请求暂时受限，请查看用量并稍后重试。" }
                if status == 400, !code.isEmpty, code != "unknown" {
                    return "ChatGPT 请求未完成（HTTP 400：\(SermoGovernanceTools.redactSecrets(in: String(code.prefix(240))))），请稍后重试。"
                }
                return "ChatGPT 请求未完成（HTTP \(status)），请稍后重试。"
            }
        }
    }
    var requiresSignIn: Bool {
        if case .service(let code, let status) = self {
            return status == 401 || ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains(code)
        }
        return self == .invalidIdentity
    }
    static func response(_ data: Data, status: Int) -> Self {
        let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = root?["error"] as? [String: Any]
        let code = (error?["code"] as? String) ?? (error?["type"] as? String) ?? (root?["error"] as? String) ?? "unknown"
        if status == 400 {
            let message = (error?["message"] as? String)
                ?? (root?["message"] as? String)
                ?? (root?["detail"] as? String)
                ?? ((root?["detail"] as? [String: Any])?["message"] as? String)
                ?? String(data: data.prefix(512), encoding: .utf8)
            let detail = [code, error?["param"] as? String, message].compactMap { $0 }.joined(separator: " ")
            if BackgroundExecutionSettings.refusesStorage(detail) { return .service("background_unsupported", status) }
            let lower = detail.lowercased()
            if lower.contains("summary") || lower.contains("summaries") || lower.contains("verified") || lower.contains("organization") {
                return .service("summary_unsupported", status)
            }
            if let message {
                let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    let combined = (code == "unknown" || clean.lowercased().contains(code.lowercased())) ? clean : "\(code) - \(clean)"
                    return .service(SermoGovernanceTools.redactSecrets(in: String(combined.prefix(240))), status)
                }
            }
        }
        return .service(code, status)
    }
}

struct SubscriptionTransaction: Sendable {
    let state: String
    let nonce: String
    let verifier: String
    let redirectURI: String
    var challenge: String { Data(SHA256.hash(data: Data(verifier.utf8))).base64URL }
    func authorizationURL(endpoint: URL, hostID: String, clientID: String?, idTokenHint: String?, reconsent: Bool = false) -> URL {
        var values = ["client_id": clientID ?? "dynamic_agent_client", "response_type": "code", "redirect_uri": redirectURI,
                      "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
                      "resource": "https://api.openai.com/v1", "state": state, "nonce": nonce,
                      "code_challenge_method": "S256", "code_challenge": challenge, "ext_agent_host_id": hostID]
        if clientID == nil { values["agent_name_hint"] = "Sermo" }
        else if let hint = idTokenHint { values["id_token_hint"] = hint }
        if reconsent { values["prompt"] = "consent" }
        var url = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        url.queryItems = values.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return url.url!
    }
    func validateCallback(_ url: URL, savedClientID: String?) throws -> (code: String, clientID: String) {
        guard let expected = URLComponents(string: redirectURI), let actual = URLComponents(url: url, resolvingAgainstBaseURL: false),
              actual.scheme == expected.scheme, actual.host == expected.host, actual.port == expected.port,
              actual.path == expected.path, actual.user == nil, actual.password == nil, actual.fragment == nil else { throw SubscriptionError.invalidCallback }
        let query = actual.queryItems ?? []
        func single(_ key: String) throws -> String? {
            let entries = query.filter { $0.name == key }
            guard entries.count <= 1 else { throw SubscriptionError.invalidCallback }
            return entries.first?.value
        }
        guard try single("state") == state else { throw SubscriptionError.invalidCallback }
        if let error = try single("error") { throw SubscriptionError.service(error, 400) }
        guard let code = try single("code"), !code.isEmpty, code.count < 16000,
              let client = try single("client_id") ?? savedClientID,
              client != "dynamic_agent_client", client.range(of: "^[A-Za-z0-9_-]{1,200}$", options: .regularExpression) != nil,
              savedClientID == nil || savedClientID == client else { throw SubscriptionError.invalidCallback }
        return (code, client)
    }
}

extension Data {
    var base64URL: String { base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    init?(base64URL: String) {
        let s = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: s + String(repeating: "=", count: (4 - s.count % 4) % 4))
    }
}

struct SubscriptionIdentity: Equatable, Sendable { let subject: String; let email: String?; let name: String? }

enum SubscriptionJWT {
    struct Audience: Codable {
        let values: [String]
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let single = try? c.decode(String.self) { values = [single] } else { values = try c.decode([String].self) }
        }
        func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(values) }
    }
    struct Claims: JWTPayload {
        let iss: String; let sub: String; let aud: Audience; let exp: Double; let iat: Double
        let nonce: String?; let azp: String?; let nbf: Double?; let email: String?; let name: String?
        func verify(using signer: JWTSigner) throws {
            guard iss == "https://auth.openai.com", !sub.isEmpty else { throw SubscriptionError.invalidIdentity }
        }
    }
    static func verify(_ token: String, jwks: Data, clientID: String, nonce: String?, expectedSubject: String? = nil, now: Date = Date()) throws -> SubscriptionIdentity {
        guard token.utf8.count < 128000, jwks.count < 512000 else { throw SubscriptionError.invalidIdentity }
        let pieces = token.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3, let headerData = Data(base64URL: String(pieces[0])),
              let header = try JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              header["alg"] as? String == "RS256", header["crit"] == nil,
              let kid = header["kid"] as? String, !kid.isEmpty,
              let keys = (try JSONSerialization.jsonObject(with: jwks) as? [String: Any])?["keys"] as? [[String: Any]] else { throw SubscriptionError.invalidIdentity }
        let matching = keys.filter { key in
            key["kid"] as? String == kid && key["kty"] as? String == "RSA"
                && (key["alg"] == nil || key["alg"] as? String == "RS256")
                && (key["use"] == nil || key["use"] as? String == "sig")
                && (key["key_ops"] == nil || (key["key_ops"] as? [String])?.contains("verify") == true)
        }
        guard matching.count == 1 else { throw SubscriptionError.identityUnavailable }
        let signers = JWTSigners()
        try signers.use(jwksJSON: String(decoding: JSONSerialization.data(withJSONObject: ["keys": matching]), as: UTF8.self))
        let claims: Claims
        do { claims = try signers.verify(token, as: Claims.self) } catch { throw SubscriptionError.invalidIdentity }
        let seconds = now.timeIntervalSince1970
        guard claims.exp.isFinite, claims.iat.isFinite, claims.exp > seconds - 5, claims.iat <= seconds + 5,
              claims.nbf == nil || claims.nbf! <= seconds + 5, claims.aud.values.contains(clientID),
              claims.azp == nil || claims.azp == clientID,
              claims.aud.values.count <= 1 || claims.azp == clientID,
              nonce == nil || claims.nonce == nonce,
              expectedSubject == nil || claims.sub == expectedSubject else { throw SubscriptionError.invalidIdentity }
        return .init(subject: claims.sub, email: claims.email, name: claims.name)
    }
}

// One Responses input item. Pictures travel as input_image blocks, not the chat-completions shape.
struct ResponsesInput: Encodable, Equatable, Sendable {
    let role: String
    let content: String
    let images: [String]
    var raw: JSONValue?
    init(_ message: APIMessage) { role = message.role; content = message.content; images = message.images }
    private enum CodingKeys: String, CodingKey { case role, content }
    private struct Block: Encodable {
        let type: String
        var text: String?
        var image_url: String?
    }
    func encode(to encoder: Encoder) throws {
        if let raw { try raw.encode(to: encoder); return }
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(role, forKey: .role)
        guard !images.isEmpty, role == "user" else { try c.encode(content, forKey: .content); return }
        try c.encode([Block(type: "input_text", text: content)] + images.map { Block(type: "input_image", image_url: $0) }, forKey: .content)
    }
    static func items(_ message: APIMessage) -> [Self] {
        func item(_ value: JSONValue) -> Self { var input = Self(message); input.raw = value; return input }
        if message.role == "tool", let id = message.toolCallID {
            return [item(.object(["type": .string("function_call_output"), "call_id": .string(id), "output": .string(message.content)]))]
        }
        var result = message.subscriptionItems.map(item)
        if let calls = message.toolCalls, !calls.isEmpty {
            if !message.content.isEmpty { result.append(Self(message)) }
            result += calls.map { call in
                var obj: [String: JSONValue] = [
                    "type": .string("function_call"),
                    "call_id": .string(call.id),
                    "name": .string(call.name),
                    "arguments": .string(call.arguments)
                ]
                if call.name.hasPrefix("study_") {
                    obj["namespace"] = .string("study")
                }
                return item(.object(obj))
            }
        } else { result.append(Self(message)) }
        return result
    }
}

struct SubscriptionRequest: Encodable, Sendable {
    let model: String
    let instructions: String
    let input: [ResponsesInput]
    let store: Bool
    let stream = true
    let background: Bool?
    let include: [String]?
    let reasoning: Reasoning?
    let tools: [ToolEntry]?
    let tool_choice: String?
    enum ToolEntry: Encodable, Sendable {
        case namespace(Namespace)
        case function(Function)
        case builtIn(String)
        func encode(to encoder: Encoder) throws {
            switch self {
            case .namespace(let ns):
                try ns.encode(to: encoder)
            case .function(let fn):
                try fn.encode(to: encoder)
            case .builtIn(let typeName):
                var container = encoder.container(keyedBy: CodingKeys.self)
                try container.encode(typeName, forKey: .type)
            }
        }
        private enum CodingKeys: String, CodingKey { case type }
    }
    struct Namespace: Encodable, Sendable {
        let type = "namespace"
        let name = "study"
        let description = "Tools for this study project."
        let tools: [Function]
    }
    struct Function: Encodable, Sendable {
        let type = "function"
        let name: String
        let description: String
        let parameters: JSONValue
        let strict = false
    }
    struct Reasoning: Encodable, Sendable {
        let effort: String?
        // "auto" asks for a readable summary of the thinking, shown in the thinking panel.
        let summary: String?
    }
    init(request: ChatRequest, model: String, effort: SubscriptionEffort = .automatic, summary: Bool = false,
         nativeWebSearch: Bool = false, nativeImageGeneration: Bool = false, cloudBackground: Bool = false,
         includeEncryptedReasoning: Bool = true) {
        self.model = model
        self.store = cloudBackground
        self.background = cloudBackground ? true : nil
        instructions = request.messages.filter { $0.role == "system" }.map(\.content).joined(separator: "\n\n")
        let builtInput = request.messages.filter { $0.role == "user" || $0.role == "assistant" || $0.role == "tool" }.flatMap(ResponsesInput.items)
        input = builtInput
        var entries: [ToolEntry] = []
        if let specs = request.tools, !specs.isEmpty {
            let studySpecs = specs.filter { $0.name.hasPrefix("study_") }
            let generalSpecs = specs.filter { !$0.name.hasPrefix("study_") }
            if !studySpecs.isEmpty {
                entries.append(.namespace(Namespace(tools: studySpecs.map {
                    Function(name: $0.name, description: $0.description, parameters: $0.parameters)
                })))
            }
            for spec in generalSpecs {
                entries.append(.function(Function(name: spec.name, description: spec.description, parameters: spec.parameters)))
            }
        }
        if nativeWebSearch {
            entries.append(.builtIn("web_search"))
        }
        if nativeImageGeneration {
            entries.append(.builtIn("image_generation"))
        }
        let builtTools = entries.isEmpty ? nil : entries
        tools = builtTools
        tool_choice = request.toolChoice
        let level = effort == .automatic ? nil : effort.rawValue
        let builtReasoning = level == nil && !summary ? nil : Reasoning(effort: level, summary: summary ? "auto" : nil)
        reasoning = builtReasoning
        let hasOpaqueReasoningInInput = builtInput.contains { item in
            if case .object(let dict) = item.raw, case .string("reasoning") = dict["type"] {
                return true
            }
            return false
        }
        if includeEncryptedReasoning && (hasOpaqueReasoningInInput || (builtReasoning != nil && builtTools != nil)) {
            include = ["reasoning.encrypted_content"]
        } else {
            include = nil
        }
    }
}

struct ResponsesStreamDecoder {
    private var lineBytes = Data()
    private var dataLines: [String] = []
    private var eventBytes = 0
    private var afterCR = false
    private var firstLine = true
    private(set) var completed = false
    private var functionIndices: Set<Int> = []
    private var streamedArgumentIndices: Set<Int> = []
    private var pendingInitialArguments: [Int: String] = [:]
    // Allow large base64 image_generation_call payloads (up to 24 MiB) without triggering malformed-stream errors.
    private static let maxEventBytes = 24 * 1024 * 1024

    mutating func consume(_ byte: UInt8) throws -> StreamEvent? {
        if afterCR { afterCR = false; if byte == 10 { return nil } }
        if byte == 13 || byte == 10 {
            afterCR = byte == 13
            guard var line = String(data: lineBytes, encoding: .utf8) else { throw SubscriptionError.malformed }
            lineBytes.removeAll(keepingCapacity: true)
            if firstLine { firstLine = false; if line.hasPrefix("\u{FEFF}") { line.removeFirst() } }
            if line.isEmpty { return try flush() }
            if line.hasPrefix("data:") {
                var value = String(line.dropFirst(5)); if value.hasPrefix(" ") { value.removeFirst() }
                eventBytes += value.utf8.count
                guard eventBytes <= Self.maxEventBytes else { throw SubscriptionError.malformed }
                dataLines.append(value)
            }
        } else {
            lineBytes.append(byte)
            guard lineBytes.count <= Self.maxEventBytes else { throw SubscriptionError.malformed }
        }
        return nil
    }
    mutating func finish() throws -> StreamEvent? {
        if !lineBytes.isEmpty { _ = try consume(10) }
        return try flush()
    }
    private mutating func flush() throws -> StreamEvent? {
        guard !dataLines.isEmpty else { return nil }
        let data = Data(dataLines.joined(separator: "\n").utf8)
        dataLines.removeAll(keepingCapacity: true); eventBytes = 0
        if data == Data("[DONE]".utf8) { return nil }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let type = object["type"] as? String else { throw SubscriptionError.malformed }
        switch type {
        case "response.created", "response.in_progress":
            if let response = object["response"] as? [String: Any],
               let id = response["id"] as? String, !id.isEmpty, response["background"] as? Bool != false {
                return StreamEvent(remoteResponseID: id)
            }
            return nil
        case "response.output_item.added":
            guard let item = object["item"] as? [String: Any], let itemType = item["type"] as? String else { return nil }
            if itemType == "function_call" {
                let ns = item["namespace"] as? String
                guard let index = object["output_index"] as? Int, let id = item["call_id"] as? String,
                      let name = item["name"] as? String, (ns == nil || ns == "" || ns == "study"),
                      !functionIndices.contains(index) else { throw SubscriptionError.malformed }
                functionIndices.insert(index)
                let initialArgs = item["arguments"] as? String ?? ""
                if !initialArgs.isEmpty {
                    pendingInitialArguments[index] = initialArgs
                    return StreamEvent(toolCalls: [.init(index: index, id: id, name: name, arguments: nil)])
                }
                return StreamEvent(toolCalls: [.init(index: index, id: id, name: name, arguments: "")])
            }
            if itemType == "web_search_call" {
                let id = (item["id"] as? String) ?? "openai-web-\(object["output_index"] as? Int ?? 0)"
                return StreamEvent(toolActivity: ToolActivity(id: id, title: "正在通过 ChatGPT 原生联网搜索…", status: .running, detail: nil, kind: "web"))
            }
            if itemType == "image_generation_call" {
                let id = (item["id"] as? String) ?? "openai-img-\(object["output_index"] as? Int ?? 0)"
                return StreamEvent(toolActivity: ToolActivity(id: id, title: "正在通过 ChatGPT 生成图片…", status: .running, detail: nil, kind: "image"))
            }
            return nil
        case "response.web_search_call.in_progress", "response.web_search_call.searching":
            let id = (object["item_id"] as? String) ?? "openai-web-\(object["output_index"] as? Int ?? 0)"
            return StreamEvent(toolActivity: ToolActivity(id: id, title: "正在通过 ChatGPT 原生联网搜索…", status: .running, detail: nil, kind: "web"))
        case "response.web_search_call.completed":
            let id = (object["item_id"] as? String) ?? "openai-web-\(object["output_index"] as? Int ?? 0)"
            return StreamEvent(toolActivity: ToolActivity(id: id, title: "ChatGPT 原生联网搜索完成", status: .done, detail: nil, kind: "web"))
        case "response.image_generation_call.in_progress", "response.image_generation_call.generating":
            let id = (object["item_id"] as? String) ?? "openai-img-\(object["output_index"] as? Int ?? 0)"
            return StreamEvent(toolActivity: ToolActivity(id: id, title: "正在绘制图片…", status: .running, detail: nil, kind: "image"))
        case "response.image_generation_call.completed":
            let id = (object["item_id"] as? String) ?? "openai-img-\(object["output_index"] as? Int ?? 0)"
            return StreamEvent(toolActivity: ToolActivity(id: id, title: "图片已生成（临时预览，可点击存相册）", status: .done, detail: nil, kind: "image"))
        case "response.output_text.annotation.added":
            guard let ann = object["annotation"] as? [String: Any],
                  let source = Self.parseCitation(ann) else { return nil }
            return StreamEvent(webSources: [source])
        case "response.function_call_arguments.delta":
            guard let index = object["output_index"] as? Int, functionIndices.contains(index), let delta = object["delta"] as? String else { throw SubscriptionError.malformed }
            streamedArgumentIndices.insert(index)
            pendingInitialArguments.removeValue(forKey: index)
            return StreamEvent(toolCalls: [.init(index: index, arguments: delta)])
        case "response.function_call_arguments.done":
            guard let index = object["output_index"] as? Int, functionIndices.contains(index) else { return nil }
            guard !streamedArgumentIndices.contains(index) else { return nil }
            if let fullArgs = object["arguments"] as? String, !fullArgs.isEmpty {
                streamedArgumentIndices.insert(index)
                pendingInitialArguments.removeValue(forKey: index)
                return StreamEvent(toolCalls: [.init(index: index, arguments: fullArgs)])
            }
            return nil
        case "response.output_item.done":
            guard let item = object["item"] as? [String: Any], let itemType = item["type"] as? String else { return nil }
            if itemType == "function_call", let index = object["output_index"] as? Int {
                let doneArgs = (item["arguments"] as? String) ?? ""
                if !functionIndices.contains(index) {
                    // Some OpenAI Responses servers emit a complete function_call directly in output_item.done
                    let ns = item["namespace"] as? String
                    guard let id = item["call_id"] as? String,
                          let name = item["name"] as? String,
                          (ns == nil || ns == "" || ns == "study") else { return nil }
                    functionIndices.insert(index)
                    if !doneArgs.isEmpty { streamedArgumentIndices.insert(index) }
                    return StreamEvent(toolCalls: [.init(index: index, id: id, name: name, arguments: doneArgs)])
                }
                if !streamedArgumentIndices.contains(index) {
                    let resolved = !doneArgs.isEmpty ? doneArgs : (pendingInitialArguments.removeValue(forKey: index) ?? "")
                    pendingInitialArguments.removeValue(forKey: index)
                    if !resolved.isEmpty {
                        streamedArgumentIndices.insert(index)
                        return StreamEvent(toolCalls: [.init(index: index, arguments: resolved)])
                    }
                } else {
                    pendingInitialArguments.removeValue(forKey: index)
                }
                return nil
            }
            if itemType == "reasoning" {
                let value = try JSONDecoder().decode(JSONValue.self, from: JSONSerialization.data(withJSONObject: item))
                return StreamEvent(subscriptionItems: [value])
            }
            if itemType == "web_search_call" {
                let id = (item["id"] as? String) ?? "openai-web-\(object["output_index"] as? Int ?? 0)"
                let action = item["action"] as? [String: Any]
                let query = (action?["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (query.map { !$0.isEmpty } == true) ? "ChatGPT 联网搜索：\(query!)" : "ChatGPT 原生联网搜索完成"
                var sources: [WebSource] = []
                if let rawSources = action?["sources"] as? [[String: Any]] {
                    for entry in rawSources {
                        if let src = Self.parseCitation(entry) { sources.append(src) }
                    }
                }
                return StreamEvent(webSources: sources, toolActivity: ToolActivity(id: id, title: title, status: .done, detail: nil, kind: "web"))
            }
            if itemType == "image_generation_call" {
                let id = (item["id"] as? String) ?? "openai-img-\(object["output_index"] as? Int ?? 0)"
                let b64 = (item["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let images = b64.isEmpty ? [] : [b64]
                let status: ToolActivity.Status = images.isEmpty ? .failed : .done
                let title = images.isEmpty ? "未能获取生成的图片" : "图片已生成（临时预览，可点击存相册）"
                return StreamEvent(toolActivity: ToolActivity(id: id, title: title, status: status, detail: nil, kind: "image"), generatedImageBase64: images)
            }
            if itemType == "message" {
                var sources: [WebSource] = []
                if let parts = item["content"] as? [[String: Any]] {
                    for part in parts {
                        if let anns = part["annotations"] as? [[String: Any]] {
                            for ann in anns {
                                if let src = Self.parseCitation(ann) { sources.append(src) }
                            }
                        }
                    }
                }
                return sources.isEmpty ? nil : StreamEvent(webSources: sources)
            }
            return nil
        case "response.output_text.delta": return StreamEvent(content: object["delta"] as? String ?? "")
        case "response.reasoning_summary_text.delta": return StreamEvent(reasoning: object["delta"] as? String ?? "")
        // Each summary part is its own paragraph in the thinking panel.
        case "response.reasoning_summary_part.added":
            return (object["summary_index"] as? Int ?? 0) > 0 ? StreamEvent(reasoning: "\n\n") : nil
        case "response.failed", "error":
            let failure = (object["response"] as? [String: Any]) ?? object
            throw SubscriptionError.response(try JSONSerialization.data(withJSONObject: failure), status: 200)
        case "response.incomplete": throw SubscriptionError.incomplete
        case "response.completed":
            let response = object["response"] as? [String: Any]
            guard response?["status"] as? String == "completed" else { throw SubscriptionError.incomplete }
            var usage: TokenUsage?
            if let u = response?["usage"] as? [String: Any], let input = u["input_tokens"] as? Int, let output = u["output_tokens"] as? Int {
                let details = u["input_tokens_details"] as? [String: Any]
                let cached = details?["cached_tokens"] as? Int
                usage = TokenUsage(promptTokens: input, completionTokens: output, cachedTokens: cached)
            }
            let leftoverToolDeltas = pendingInitialArguments.keys.sorted().compactMap { idx -> ToolCallDelta? in
                guard let args = pendingInitialArguments[idx], !args.isEmpty else { return nil }
                return ToolCallDelta(index: idx, arguments: args)
            }
            pendingInitialArguments.removeAll()
            completed = true
            return StreamEvent(usage: usage, finishReason: "stop", isDone: true, toolCalls: leftoverToolDeltas)
        default: return nil
        }
    }

    private static func parseCitation(_ object: [String: Any]) -> WebSource? {
        if let type = object["type"] as? String, type != "url_citation", type != "url" { return nil }
        guard let rawURL = object["url"] as? String, rawURL.count <= 4096,
              let url = URL(string: rawURL), let host = url.host, !host.isEmpty,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        let title = ((object["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? host
        let snippet = ((object["snippet"] as? String) ?? (object["description"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return WebSource(title: String(title.prefix(200)), url: rawURL, snippet: String(snippet.prefix(500)))
    }

    struct ParsedCompletedResponse: Equatable, Sendable {
        let status: String
        let events: [StreamEvent]
        let errorMessage: String?
    }

    /// Parses a full JSON payload returned by `GET /v1/responses/{id}` for background recovery.
    static func parseCompletedResponse(_ data: Data) throws -> ParsedCompletedResponse {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SubscriptionError.malformed
        }
        let status = (root["status"] as? String ?? "unknown").lowercased()
        if status == "failed" {
            let errObj = root["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return ParsedCompletedResponse(status: status, events: [], errorMessage: msg?.isEmpty == false ? msg : "云端后台任务执行失败。")
        }
        if status == "cancelled" {
            return ParsedCompletedResponse(status: status, events: [], errorMessage: "云端后台任务已取消。")
        }
        guard ["completed", "incomplete", "in_progress", "queued"].contains(status) else {
            return ParsedCompletedResponse(status: status, events: [], errorMessage: nil)
        }

        var events: [StreamEvent] = []
        var toolIndex = 0
        var hasMessageText = false

        for (outIdx, item) in (root["output"] as? [[String: Any]] ?? []).enumerated() {
            let itemType = item["type"] as? String ?? ""
            switch itemType {
            case "reasoning":
                if let itemData = try? JSONSerialization.data(withJSONObject: item),
                   let value = try? JSONDecoder().decode(JSONValue.self, from: itemData) {
                    events.append(StreamEvent(subscriptionItems: [value]))
                }
                if let summaryParts = item["summary"] as? [[String: Any]] {
                    let texts = summaryParts.compactMap { ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if !texts.isEmpty {
                        events.append(StreamEvent(reasoning: texts.joined(separator: "\n\n")))
                    }
                }
            case "message":
                var messageText = ""
                var sources: [WebSource] = []
                for part in item["content"] as? [[String: Any]] ?? [] {
                    if let text = part["text"] as? String, !text.isEmpty {
                        messageText += text
                    }
                    for ann in part["annotations"] as? [[String: Any]] ?? [] {
                        if let src = parseCitation(ann) { sources.append(src) }
                    }
                }
                if !messageText.isEmpty || !sources.isEmpty {
                    if !messageText.isEmpty { hasMessageText = true }
                    events.append(StreamEvent(content: messageText, webSources: sources))
                }
            case "function_call":
                let ns = item["namespace"] as? String
                if let id = item["call_id"] as? String,
                   let name = item["name"] as? String,
                   (ns == nil || ns == "" || ns == "study") {
                    let args = item["arguments"] as? String ?? ""
                    events.append(StreamEvent(toolCalls: [.init(index: toolIndex, id: id, name: name, arguments: args)]))
                    toolIndex += 1
                }
            case "web_search_call":
                let id = (item["id"] as? String) ?? "openai-web-\(outIdx)"
                let action = item["action"] as? [String: Any]
                let query = (action?["query"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = (query.map { !$0.isEmpty } == true) ? "ChatGPT 联网搜索：\(query!)" : "ChatGPT 原生联网搜索完成"
                var sources: [WebSource] = []
                for entry in action?["sources"] as? [[String: Any]] ?? [] {
                    if let src = parseCitation(entry) { sources.append(src) }
                }
                events.append(StreamEvent(webSources: sources, toolActivity: ToolActivity(id: id, title: title, status: .done, detail: nil, kind: "web")))
            case "image_generation_call":
                let id = (item["id"] as? String) ?? "openai-img-\(outIdx)"
                let b64 = (item["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let images = b64.isEmpty ? [] : [b64]
                let actStatus: ToolActivity.Status = images.isEmpty ? .failed : .done
                let title = images.isEmpty ? "未能获取生成的图片" : "图片已生成（临时预览，可点击存相册）"
                events.append(StreamEvent(toolActivity: ToolActivity(id: id, title: title, status: actStatus, detail: nil, kind: "image"), generatedImageBase64: images))
            default:
                break
            }
        }

        if !hasMessageText, let fallbackText = root["output_text"] as? String, !fallbackText.isEmpty {
            events.append(StreamEvent(content: fallbackText))
        }

        var usage: TokenUsage?
        if let u = root["usage"] as? [String: Any],
           let input = u["input_tokens"] as? Int,
           let output = u["output_tokens"] as? Int {
            let details = u["input_tokens_details"] as? [String: Any]
            let cached = details?["cached_tokens"] as? Int
            usage = TokenUsage(promptTokens: input, completionTokens: output, cachedTokens: cached)
        }
        if status == "completed" || status == "incomplete" {
            events.append(StreamEvent(usage: usage, finishReason: status == "incomplete" ? "length" : "stop", isDone: true))
        }
        return ParsedCompletedResponse(status: status, events: events, errorMessage: nil)
    }
}
