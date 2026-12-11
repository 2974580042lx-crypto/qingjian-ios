import Foundation

enum BackgroundExecutionSettings {
    static let cloudBackgroundKey = "sermo.background.cloudResponses"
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
            try JSONEncoder().encode(record).write(to: url, options: .atomic)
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
