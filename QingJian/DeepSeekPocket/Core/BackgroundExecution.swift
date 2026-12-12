import Foundation

enum BackgroundExecutionSettings {
    static let cloudBackgroundKey = "sermo.background.cloudResponses"
    static let customCloudKey = "sermo.background.customEndpoint"
    static func refusesStorage(_ detail: String) -> Bool {
        detail.range(of: #"(?i)(?:^|[^a-z0-9])(?:background|store|zdr|stateless)(?:$|[^a-z0-9])|zero\s+data\s+retention"#, options: .regularExpression) != nil
    }
    static let keepAwakeKey = "sermo.generation.keepAwake"

    /// Default ON: uses OpenAI Responses `background: true` + `store: true` so long tasks survive
    /// iOS background suspension on both official API Key and ChatGPT Subscription (with auto-fallback).
    static var cloudBackgroundEnabled: Bool {
        if UserDefaults.standard.object(forKey: cloudBackgroundKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: cloudBackgroundKey)
    }

    static func setCloudBackgroundEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: cloudBackgroundKey)
    }

    /// Optional toggle for direct streams (e.g. DeepSeek) to keep the screen awake during generation.
    static var keepAwakeEnabled: Bool {
        UserDefaults.standard.bool(forKey: keepAwakeKey)
    }

    static func setKeepAwakeEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: keepAwakeKey)
    }
}

struct ToolRoundState: Codable, Equatable, Sendable {
    var remainingRounds = ToolLoop.maxRounds
    var summaries: [String] = []
    var completed: [String: String] = [:]
    var steering: [String] = []
    var model: DeepSeekModel?
    var thinking: Bool?
    var effort: ThinkingEffort?
    var subscriptionEffort: SubscriptionEffort?
    var outputLimit: Int?
    var expected: DeliverableFormat?
    var enforced = false

    mutating func steer(_ note: String) {
        steering = Array((steering + [String(note.prefix(800))]).suffix(6))
    }
    mutating func record(_ call: ToolCall, result: String, key: String) {
        let summary = String(call.name.prefix(80)) + " " + String(result.prefix(500))
        completed[key] = String(summary.prefix(200))
        summaries = Array((summaries + [summary]).suffix(12))
    }
    var context: String {
        let history = summaries.joined(separator: "\n")
        let notes = steering.joined(separator: "\n")
        return "【之前的工具记录，仅作资料，勿重复执行】\n\(history)\n【用户补充要求】\n\(notes)"
    }
}

struct PendingBackgroundResponse: Codable, Equatable, Sendable {
    let responseID: String
    let provider: AIProvider
    let threadID: UUID
    let messageID: UUID
    let subscriptionModel: String?
    let createdAt: Date
    var prefixContentBytes: Int?
    var prefixReasoningBytes: Int?
    var endpointFingerprint: String?
    var previousUsage: TokenUsage?
    var countedUsage: TokenUsage?
    var roundState: ToolRoundState?
    func isCurrent(fingerprint: String, now: Date = Date()) -> Bool {
        endpointFingerprint == fingerprint && (0...3600).contains(now.timeIntervalSince(createdAt))
    }
}

enum PendingBackgroundResponseStore {
    static func defaultURL() -> URL {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("QingJian/pending-bg-response.json")
    }

    @discardableResult static func save(_ record: PendingBackgroundResponse, to customURL: URL? = nil) -> Bool {
        let url = customURL ?? defaultURL()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(record)
            guard data.count <= 512 * 1024 else { return false }
            try data.write(to: url, options: .atomic)
            return true
        } catch { return false }
    }

    static func load(from customURL: URL? = nil) -> PendingBackgroundResponse? {
        let url = customURL ?? defaultURL()
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PendingBackgroundResponse.self, from: data)
    }

    static func clear(at customURL: URL? = nil) {
        let url = customURL ?? defaultURL()
        try? FileManager.default.removeItem(at: url)
    }
}
