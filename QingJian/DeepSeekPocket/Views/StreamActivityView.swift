import SwiftUI

// One quiet line under an answer that is still coming: Sermo's flower breathing, and
// while nothing is written yet, what is happening (with light passing over the words)
// and for how long (the seconds roll over rather than jump).
struct StreamActivityView: View {
    @EnvironmentObject private var store: AppStore
    let message: ChatMessage
    var foregroundWork = true
    var threadID: UUID? = nil
    @Environment(\.flowerMessageID) private var flowerTarget
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.motionLowPower) private var lowPower
    @Environment(\.motionVisible) private var motionVisible
    @Environment(\.scenePhase) private var scenePhase

    private var phase: ChatStreamPhase {
        if !message.content.isEmpty { return .answering }
        if !message.reasoning.isEmpty { return .thinking }
        return store.generationProgress?.phase ?? .connecting
    }

    private var awaitingApproval: Bool {
        guard let approval = store.pendingApproval else { return false }
        return approval.threadID == (threadID ?? store.activeThreadID)
    }

    var body: some View {
        let currentPhase = phase
        let markLive = foregroundWork && !awaitingApproval && !store.isAgentPaused
        Group {
            if currentPhase == .connecting || currentPhase == .waiting {
                let timerActive = motionVisible && scenePhase == .active
                let interval = lowPower ? Motion.Work.lowPowerTimerInterval : Motion.Work.timerInterval
                TimelineView(.animation(minimumInterval: interval, paused: !timerActive)) { timeline in
                    connectingContent(at: timeline.date, phase: currentPhase, markLive: markLive && timerActive)
                }
                .transition(.opacity)
            } else if currentPhase != .thinking {
                // Words are arriving: only the flower, small, at the foot of the text.
                // (While it thinks, the thinking line above already carries the flower.)
                ThinkingMark(live: markLive, size: 12, phaseID: message.id)
                    .transition(.opacity)
            }
        }
        .foregroundStyle(Ink.ink3)
        .padding(.vertical, Space.xs)
        .animation(Motion.fade.motionSafe, value: currentPhase == .answering)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(currentPhase.title)
        .accessibilityIdentifier("stream-activity")
    }

    private func connectingContent(at date: Date, phase currentPhase: ChatStreamPhase, markLive: Bool) -> some View {
        let seconds = max(0, Int(date.timeIntervalSince(message.createdAt)))
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: Space.s) {
                ThinkingMark(live: markLive && flowerTarget != message.id, size: Motion.Flower.working, phaseID: message.id)
                    .modifier(FlowerLanding(id: message.id))
                HStack(spacing: 0) {
                    Text(currentPhase.title)
                    Text(" · ")
                    Text("\(seconds)").contentTransition(reduceMotion ? .opacity : .numericText(countsDown: false))
                    Text(" 秒")
                }
                .font(TypeScale.caption).monospacedDigit()
                .animation(reduceMotion ? Motion.fade : Motion.snappy, value: seconds)
            }
            if seconds >= 30 {
                Text(currentPhase == .connecting
                     ? "尚未收到服务器响应，可以停止，或到设置运行实际对话测试。"
                     : "连接已建立，模型还没有开始返回内容。你可以停止后关闭思考再试。")
                .font(TypeScale.tiny)
                .transition(.rise)
            }
        }
    }
}

// Shows one message with the live text laid over it, redrawing on its own.
struct LiveMessageRow<Row: View>: View {
    @ObservedObject var live: LiveStream
    let message: ChatMessage
    /// Each time a chunk arrives (the chat page feels it: 出字震动).
    var onGrow: (LiveStream) -> Void = { _ in }
    @ViewBuilder let row: (ChatMessage) -> Row
    var body: some View {
        row(live.applied(to: message))
            .onChange(of: live.content) { _, _ in onGrow(live) }
    }
}
