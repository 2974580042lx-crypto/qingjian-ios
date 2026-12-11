import SwiftUI

/// Compact "Other Models (OpenAI-Compatible)" drawer inside Settings -> Models & Services.
struct CompatibleEndpointSettingsView: View {
    @ObservedObject var compatible: CompatibleEndpointStore
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPreset: CompatiblePresetID = .openAI
    @State private var baseURL = ""
    @State private var model = ""
    @State private var apiKey = ""
    @State private var wireProtocol: CompatibleWireProtocol = .automatic
    @State private var reasoningEffort: SubscriptionEffort = .automatic
    @State private var contextWindow = 0
    @State private var maxOutputTokens = 0
    @State private var probing = false
    @State private var notice: String?

    private var autoContextLabel: String {
        if let inferred = CompatibleEndpointConfig.inferredContextWindow(for: model, preset: selectedPreset) {
            return "自动（当前识别 \(CompatibleEndpointConfig.formatTokenLimit(inferred, autoLabel: ""))）"
        }
        return "自动（默认预算）"
    }

    private var effectiveProtocolLabel: String {
        var preview = compatible.configuration
        preview.set(CompatiblePresetConfig(
            baseURL: baseURL,
            model: model,
            wireProtocol: wireProtocol,
            reasoningEffort: reasoningEffort,
            contextWindow: contextWindow > 0 ? contextWindow : nil,
            maxOutputTokens: maxOutputTokens > 0 ? maxOutputTokens : nil
        ), for: selectedPreset)
        return preview.resolvedWireProtocol(for: selectedPreset).shortLabel
    }

    var body: some View {
        Form {
            Group {
            Section {
                Picker("服务预设", selection: $selectedPreset.selectionFeedback()) {
                    ForEach(CompatiblePresetID.allCases) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
                .onChange(of: selectedPreset) { _, preset in
                    loadPreset(preset)
                }
            } header: {
                Text("选择模型服务")
            } footer: {
                Text("支持 OpenAI 官方 Key、Claude、Gemini 兼容接口及局域网 Ollama / LM Studio，各自的 API Key 分开保存在钥匙串。")
            }

            Section("连接参数") {
                TextField("Base URL", text: $baseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("模型名称（如 gpt-5.4）", text: $model)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !compatible.availableModels.isEmpty {
                    Picker("从可用模型选择", selection: Binding(
                        get: { compatible.availableModels.contains(model) ? model : "" },
                        set: { picked in
                            if !picked.isEmpty { model = picked }
                        }
                    ).selectionFeedback()) {
                        Text("手动输入 / 保持当前").tag("")
                        ForEach(compatible.availableModels, id: \.self) { id in
                            Text(id).tag(id)
                        }
                    }
                }
                SecureField(selectedPreset.keyPlaceholder, text: $apiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Toggle("允许调用工具（云盘 / GitHub / 联网）", isOn: Binding(
                    get: { compatible.configuration.allowsTools },
                    set: { compatible.setToolsEnabled($0) }
                ).selectionFeedback())
            }

            Section {
                Picker("接口协议", selection: $wireProtocol.selectionFeedback()) {
                    ForEach(CompatibleWireProtocol.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("思考档位", selection: $reasoningEffort.selectionFeedback()) {
                    ForEach([SubscriptionEffort.automatic, .none, .minimal, .low, .medium, .high, .xhigh]) { level in
                        Text(level.menuLabel).tag(level)
                    }
                }
            } header: {
                Text("协议与思考")
            } footer: {
                Text("当前生效协议：\(effectiveProtocolLabel)。OpenAI 官方 Key 默认走最新 Responses API，原生支持思考档位、推理摘要与最新模型；若接第三方中转站不支持 /responses，可切回 Chat Completions 兼容模式。")
            }

            Section {
                Picker("上下文窗口", selection: $contextWindow.selectionFeedback()) {
                    ForEach(CompatibleEndpointConfig.contextWindowOptions, id: \.self) { value in
                        Text(CompatibleEndpointConfig.formatTokenLimit(value, autoLabel: autoContextLabel)).tag(value)
                    }
                }
                Picker("每次输出上限", selection: $maxOutputTokens.selectionFeedback()) {
                    ForEach(CompatibleEndpointConfig.maxOutputTokenOptions, id: \.self) { value in
                        Text(CompatibleEndpointConfig.formatTokenLimit(value, autoLabel: "跟随默认")).tag(value)
                    }
                }
            } header: {
                Text("上下文长度与输出")
            } footer: {
                Text("按所选模型的上下文窗口自动控制携带历史长度与状态栏占比显示，避免误用 DeepSeek 的默认上限或超窗报错。")
            }

            Section {
                HStack {
                    Text("状态")
                    Spacer()
                    Text(probing ? "测试中…" : compatible.status)
                        .foregroundStyle(.secondary)
                }
                Button {
                    Task {
                        probing = true
                        await compatible.probe(preset: selectedPreset, baseURL: baseURL, model: model, key: apiKey)
                        probing = false
                    }
                } label: {
                    Label("测试连接并拉取模型", systemImage: "antenna.radiowaves.left.and.right")
                }
                .disabled(probing)
            }

            if let issue = compatible.issue {
                Section {
                    Text(issue).font(.footnote).foregroundStyle(.red)
                }
            }
            if let notice {
                Section {
                    Text(notice).font(.footnote).foregroundStyle(.green)
                }
            }
            }.claudeCardRow()
        }
        .claudeGroupedFormStyle()
        .navigationTitle("其他模型（兼容端点）")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("保存") {
                    do {
                        try compatible.save(
                            preset: selectedPreset,
                            baseURL: baseURL,
                            model: model,
                            key: apiKey,
                            wireProtocol: wireProtocol,
                            reasoningEffort: reasoningEffort,
                            contextWindow: contextWindow,
                            maxOutputTokens: maxOutputTokens
                        )
                        notice = "已保存「\(selectedPreset.title)」（\(effectiveProtocolLabel) · 思考 \(reasoningEffort.title)），可在聊天底部切换「其他模型」使用。"
                    } catch {
                        compatible.issue = error.localizedDescription
                    }
                }
                .fontWeight(.semibold)
            }
        }
        .onAppear {
            selectedPreset = compatible.configuration.activePreset
            loadPreset(selectedPreset)
        }
    }

    private func loadPreset(_ preset: CompatiblePresetID) {
        let cfg = compatible.configuration.settings(for: preset)
        baseURL = cfg.baseURL
        model = cfg.model
        apiKey = compatible.apiKey(for: preset)
        wireProtocol = cfg.wireProtocol ?? .automatic
        reasoningEffort = cfg.reasoningEffort ?? .automatic
        contextWindow = cfg.contextWindow ?? 0
        maxOutputTokens = cfg.maxOutputTokens ?? 0
        compatible.issue = nil
        notice = nil
    }
}
