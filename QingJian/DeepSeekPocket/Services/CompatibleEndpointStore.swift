import Foundation
import Combine

@MainActor
final class CompatibleEndpointStore: ObservableObject {
    @Published private(set) var configuration = CompatibleEndpointConfig()
    @Published private(set) var status = "未测试"
    @Published private(set) var availableModels: [String] = []
    @Published var issue: String?

    private let storageKey = "qingjian.compatible.configuration"
    private let keyPrefix = "qingjian.compatible.api-key."
    private var keyCache: [String: String] = [:]

    init() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode(CompatibleEndpointConfig.self, from: data) {
            configuration = saved
        }
    }

    func apiKey(for preset: CompatiblePresetID? = nil) -> String {
        let id = (preset ?? configuration.activePreset).rawValue
        if let cached = keyCache[id] { return cached }
        let loaded = (try? KeychainStore.read(service: keyPrefix + id)) ?? ""
        keyCache[id] = loaded
        return loaded
    }

    var activeAPIKey: String { apiKey(for: configuration.activePreset) }

    func save(
        preset: CompatiblePresetID,
        baseURL: String,
        model: String,
        key: String,
        wireProtocol: CompatibleWireProtocol? = nil,
        reasoningEffort: SubscriptionEffort? = nil,
        contextWindow: Int? = nil,
        maxOutputTokens: Int? = nil
    ) throws {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.contains("\n"), !cleanKey.contains("\r") else { throw CompatibleEndpointError.invalidKey }

        var next = configuration
        let existing = next.settings(for: preset)
        let resolvedContextWindow: Int?
        if let contextWindow {
            resolvedContextWindow = contextWindow > 0 ? contextWindow : nil
        } else {
            resolvedContextWindow = existing.contextWindow
        }
        let resolvedMaxOutput: Int?
        if let maxOutputTokens {
            resolvedMaxOutput = maxOutputTokens > 0 ? maxOutputTokens : nil
        } else {
            resolvedMaxOutput = existing.maxOutputTokens
        }
        next.set(CompatiblePresetConfig(
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            wireProtocol: wireProtocol ?? existing.wireProtocol,
            reasoningEffort: reasoningEffort ?? existing.reasoningEffort,
            contextWindow: resolvedContextWindow,
            maxOutputTokens: resolvedMaxOutput
        ), for: preset)
        _ = try next.validatedURL(for: preset)

        let data = try JSONEncoder().encode(next)
        try KeychainStore.save(cleanKey, service: keyPrefix + preset.rawValue)
        keyCache[preset.rawValue] = cleanKey
        UserDefaults.standard.set(data, forKey: storageKey)
        configuration = next
        issue = nil
        status = "已保存"
    }

    func setToolsEnabled(_ enabled: Bool) {
        var next = configuration
        next.toolsEnabled = enabled
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        configuration = next
    }

    func setReasoningEffort(_ effort: SubscriptionEffort) {
        var next = configuration
        next.setReasoningEffort(effort)
        if let data = try? JSONEncoder().encode(next) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
        configuration = next
    }

    func probe(preset: CompatiblePresetID, baseURL: String, model: String, key: String) async {
        issue = nil
        do {
            var temp = configuration
            let existing = temp.settings(for: preset)
            temp.set(CompatiblePresetConfig(
                baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
                model: model.trimmingCharacters(in: .whitespacesAndNewlines),
                wireProtocol: existing.wireProtocol,
                reasoningEffort: existing.reasoningEffort,
                contextWindow: existing.contextWindow,
                maxOutputTokens: existing.maxOutputTokens
            ), for: preset)
            let url = try temp.validatedURL(for: preset)
            let cleanModel = temp.settings(for: preset).model
            let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            let models = try await CompatibleEndpointClient(
                baseURL: url,
                model: cleanModel,
                key: cleanKey,
                preset: preset
            ).fetchModels()
            availableModels = models
            status = models.isEmpty ? "在线" : "在线（获取到 \(models.count) 个模型）"
        } catch {
            status = "连接失败"
            issue = error.localizedDescription
        }
    }

    func stream(
        _ request: ChatRequest,
        cloudBackground: Bool = false,
        onProgress: (@MainActor (ChatStreamProgress) -> Void)? = nil,
        onEvent: @escaping @MainActor (StreamEvent) -> Void
    ) async throws {
        let url = try configuration.validatedURL()
        let model = configuration.activeModel
        let key = activeAPIKey
        try await CompatibleEndpointClient(
            baseURL: url,
            model: model,
            key: key,
            toolsEnabled: configuration.allowsTools,
            wireProtocol: configuration.resolvedWireProtocol(),
            reasoningEffort: configuration.resolvedReasoningEffort(),
            maxOutputTokens: configuration.resolvedMaxOutputTokens(),
            preset: configuration.activePreset,
            cloudBackground: cloudBackground && (url.host?.lowercased() == "api.openai.com" || UserDefaults.standard.bool(forKey: BackgroundExecutionSettings.customCloudKey))
        ).stream(request, onProgress: onProgress, onEvent: onEvent)
        status = "在线"
        issue = nil
    }

    func fetchResponse(id: String) async throws -> Data {
        let url = try configuration.validatedURL()
        return try await CompatibleEndpointClient(
            baseURL: url,
            model: configuration.activeModel,
            key: activeAPIKey,
            preset: configuration.activePreset
        ).fetchResponse(id: id)
    }

    func cancelResponse(id: String) async {
        guard let url = try? configuration.validatedURL() else { return }
        await CompatibleEndpointClient(
            baseURL: url,
            model: configuration.activeModel,
            key: activeAPIKey,
            preset: configuration.activePreset
        ).cancelResponse(id: id)
    }
}
