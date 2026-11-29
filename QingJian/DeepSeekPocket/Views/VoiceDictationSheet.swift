import SwiftUI
import UIKit

/// Compact Claude-style voice dictation & 313/Politics oral-drill ("口述抽背") sheet.
@MainActor
struct VoiceDictationSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @StateObject private var controller = VoiceDictationController()
    @State private var mode: VoiceInputMode
    @State private var hasAutoStarted = false
    @FocusState private var editingTranscript: Bool
    private var liveInkActive: Bool {
        controller.isListening && scenePhase == .active && !editingTranscript &&
            controller.transcript.count <= 80 && !controller.transcript.contains("\n")
    }
    private var showsLiveInk: Bool {
        liveInkActive && !controller.transcript.isEmpty
    }

    let activeProject: ChatProject?
    let onInsertDraft: (String) -> Void
    let onSendDirectly: (String) -> Void

    init(
        activeProject: ChatProject?,
        onInsertDraft: @escaping (String) -> Void,
        onSendDirectly: @escaping (String) -> Void
    ) {
        self.activeProject = activeProject
        self.onInsertDraft = onInsertDraft
        self.onSendDirectly = onSendDirectly
        _mode = State(initialValue: OralDrillPromptBuilder.defaultMode(for: activeProject))
    }

    private var cleanTranscript: String {
        controller.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Picker("模式", selection: $mode.selectionFeedback()) {
                    ForEach(VoiceInputMode.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 18)
                .padding(.top, 6)

                if mode == .oralDrill {
                    HStack(spacing: 6) {
                        Image(systemName: "graduationcap")
                            .font(.system(size: SymbolSize.accessory, weight: .regular))
                            .foregroundStyle(Ink.seal)
                        Text(oralDrillBannerText)
                            .font(TypeScale.tiny)
                            .foregroundStyle(Ink.ink2)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, Space.s)
                    .background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    .padding(.horizontal, 18)
                }

                // Editable live transcript area so minor homophones can be fixed in one tap
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $controller.transcript)
                        .focused($editingTranscript)
                        .font(TypeScale.body)
                        .foregroundStyle(showsLiveInk ? Color.clear : Ink.ink)
                        .scrollContentBackground(.hidden)
                        .padding(10)
                    if liveInkActive {
                        DictatedSuffix(text: controller.transcript)
                            .font(TypeScale.body).foregroundStyle(Ink.ink)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .multilineTextAlignment(.leading)
                            .padding(.horizontal, 15).padding(.vertical, 18)
                            .opacity(controller.transcript.isEmpty ? 0 : 1)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    if controller.transcript.isEmpty {
                        Text(mode == .oralDrill
                             ? "对着手机直接口述背诵答案（例如：两税法背景、内容与影响），说完点「发给 Sermo 判分」…"
                             : "对着手机说话，识别后的文字会实时出现在这里，也可以手动微调…")
                            .font(TypeScale.note)
                            .foregroundStyle(Ink.ink3)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 18)
                            .allowsHitTesting(false)
                    }
                }
                .frame(minHeight: 118, maxHeight: 180)
                .background(Color.adaptive(light: 0xF6F6F5, dark: 0x202020), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                .padding(.horizontal, 18)

                if let error = controller.errorMessage {
                    VStack(spacing: Space.s) {
                        Text(error)
                            .font(TypeScale.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                        if controller.authState == .microphoneDenied || controller.authState == .speechDenied {
                            Button("前往系统设置开启权限") {
                                if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(settingsURL)
                                }
                            }
                            .font(TypeScale.ui(13.5, weight: .medium))
                            .foregroundStyle(Ink.seal)
                        }
                    }
                    .padding(.horizontal, 18)
                } else {
                    Text(controller.statusMessage)
                        .font(TypeScale.caption)
                        .foregroundStyle(controller.isListening ? Ink.seal : Ink.ink3)
                }

                // Calm mic toggle button with live audio level halo
                Button {
                    Haptic.tap()
                    if controller.isListening {
                        controller.stopListening()
                        controller.statusMessage = cleanTranscript.isEmpty ? "点击话筒重新开始说话" : "已暂停收音，可编辑或发送"
                    } else {
                        Task {
                            await controller.startListening(beforeStart: { store.speech.stop() })
                        }
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(controller.isListening ? Ink.seal : Ink.solid)
                            .frame(width: 62, height: 62)
                        if controller.isListening && scenePhase == .active {
                            VoiceWaveform(meter: controller.meter).foregroundStyle(Ink.onSeal)
                                .transition(.opacity)
                        } else if controller.isListening {
                            Image(systemName: "stop.fill").foregroundStyle(Ink.onSeal)
                        } else {
                            Image(systemName: "mic.fill").font(.system(size: 24, weight: .regular))
                                .foregroundStyle(Ink.onSolid)
                                .transition(.opacity)
                        }
                    }
                    .animation(Motion.fade, value: controller.isListening)
                    .frame(width: 92, height: 84)
                    .contentShape(Circle())
                }
                .buttonStyle(.pressFeedback)
                .accessibilityLabel(controller.isListening ? "停止语音收音" : "开始语音收音")

                // Bottom action row
                HStack(spacing: 10) {
                    Button {
                        Haptic.tap()
                        controller.clear()
                    } label: {
                        Text("重说")
                            .font(TypeScale.ui(14.5, weight: .medium))
                            .foregroundStyle(Ink.ink2)
                            .frame(height: 44)
                            .padding(.horizontal, Space.l)
                            .background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    }
                    .buttonStyle(.pressFeedback)
                    .disabled(cleanTranscript.isEmpty)

                    Button {
                        Haptic.tap()
                        controller.stopListening()
                        let payload = preparedText
                        dismiss()
                        onInsertDraft(payload)
                    } label: {
                        Text("填入输入框")
                            .font(TypeScale.ui(14.5, weight: .medium))
                            .foregroundStyle(Ink.ink)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(Ink.raised, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    }
                    .buttonStyle(.pressFeedback)
                    .disabled(cleanTranscript.isEmpty)

                    Button {
                        Haptic.tap()
                        controller.stopListening()
                        let payload = preparedText
                        dismiss()
                        onSendDirectly(payload)
                    } label: {
                        Text(mode.sendButtonTitle)
                            .font(TypeScale.ui(14.5, weight: .medium))
                            .foregroundStyle(Ink.onSeal)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(cleanTranscript.isEmpty ? Ink.line : Ink.seal, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                    }
                    .buttonStyle(.pressFeedback)
                    .disabled(cleanTranscript.isEmpty || !store.canChat)
                }
                .padding(.horizontal, 18)
                .padding(.bottom, Space.m)
            }
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(mode == .oralDrill ? "口述抽背" : "语音输入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ClaudeSheetCloseButton(label: "关闭") {
                        controller.stopListening()
                        dismiss()
                    }
                }
            }
        }
        .tint(Ink.ink)
        .presentationDetents([.fraction(0.56), .large])
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !hasAutoStarted else { return }
            hasAutoStarted = true
            Task {
                await controller.startListening(beforeStart: { store.speech.stop() })
            }
        }
        .onDisappear {
            controller.stopListening()
        }
    }

    private var preparedText: String {
        switch mode {
        case .dictation:
            return cleanTranscript
        case .oralDrill:
            return OralDrillPromptBuilder.buildOralDrillSubmission(spoken: cleanTranscript, project: activeProject)
        }
    }

    private var oralDrillBannerText: String {
        switch activeProject?.studySubject {
        case .history:
            return "已自动匹配 313 历史学考研采分点批改，口述完一键判分与纠偏。"
        case .politics:
            return "已自动匹配考研政治采分点批改，口述完一键核对原理与关键词。"
        case .english:
            return "已进入英语口述复述/翻译核对模式。"
        case nil:
            return "口述抽背模式：发送后 Sermo 会按采分点批改遗漏并给出考场表述。"
        }
    }
}

private struct VoiceWaveform: View {
    @ObservedObject var meter: DictationMeter
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        HStack(spacing: Motion.Voice.gap) {
            ForEach(meter.levels.indices, id: \.self) { i in
                let level = CGFloat(min(1, max(0, meter.levels[i])))
                let height = Motion.Voice.base + (Motion.Voice.peak - Motion.Voice.base) * level
                Capsule().frame(width: Motion.Voice.width, height: Motion.Voice.peak)
                    .scaleEffect(y: reduced ? 1 : height / Motion.Voice.peak)
                    .opacity(reduced ? 0.35 + Double(level) * 0.65 : 1)
            }
        }.animation(Motion.Voice.level, value: meter.levels).accessibilityHidden(true)
    }
}

private struct DictatedSuffix: View {
    let text: String
    @State private var prefixCount = 0
    @State private var progress = 1.0
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Text(verbatim: text)
            .textRenderer(DictationRenderer(prefixCount: prefixCount, progress: progress, stagger: reduced ? 0 : Motion.stagger))
            .onChange(of: text, initial: true) { old, new in
                prefixCount = old == new ? new.count : new.commonPrefix(with: old).count
                var immediate = Transaction()
                immediate.disablesAnimations = true
                withTransaction(immediate) { progress = prefixCount >= new.count ? 1 : 0 }
            }
            .task(id: text) {
                await Task.yield()
                guard !Task.isCancelled, progress < 1 else { return }
                withAnimation(Motion.quickFade) { progress = 1 }
            }
    }
}

private struct DictationRenderer: TextRenderer {
    let prefixCount: Int
    var progress: Double
    let stagger: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var index = 0
        for line in layout {
            for run in line {
                for glyph in run {
                    var ink = context
                    if index >= prefixCount {
                        let lag = min(0.35, Double(index - prefixCount) * stagger)
                        ink.opacity = min(1, max(0, (progress - lag) / (1 - lag)))
                    }
                    ink.draw(glyph)
                    index += 1
                }
            }
        }
    }
}
