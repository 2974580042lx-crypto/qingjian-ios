import SwiftUI

// One quiet line under an answer that is still coming: Sermo's flower breathing, and
// while nothing is written yet, what is happening and for how long (static monospaced seconds,
// decoupled from AppStore so ticking never redraws the entire chat history).
struct StreamActivityView: View {
    @ObservedObject var tracker: StreamProgressTracker
    let message: ChatMessage
    var foregroundWork = true
    @Environment(\.flowerMessageID) private var flowerTarget
    @Environment(\.motionLowPower) private var lowPower
    @Environment(\.motionVisible) private var motionVisible
    @Environment(\.scenePhase) private var scenePhase

    private var phase: ChatStreamPhase {
        if !message.content.isEmpty { return .answering }
        if !message.reasoning.isEmpty { return .thinking }
        return tracker.progress?.phase ?? .connecting
    }

    var body: some View {
        let currentPhase = phase
        let markLive = foregroundWork
        Group {
            if currentPhase == .connecting || currentPhase == .waiting {
                let timerActive = motionVisible && scenePhase == .active
                let interval = lowPower ? Motion.Work.lowPowerTimerInterval : Motion.Work.timerInterval
                HStack(alignment: .top, spacing: Space.s) {
                    ThinkingMark(live: markLive && timerActive && flowerTarget != message.id, size: Motion.Flower.working, phaseID: message.id)
                        .modifier(FlowerLanding(id: message.id))
                        .padding(.top, 2)
                    TimelineView(.animation(minimumInterval: interval, paused: !timerActive)) { timeline in
                        let seconds = max(0, Int(timeline.date.timeIntervalSince(message.createdAt)))
                        VStack(alignment: .leading, spacing: 7) {
                            Text("\(currentPhase.title) · \(seconds) 秒")
                                .font(TypeScale.caption)
                                .monospacedDigit()
                            if seconds >= 30 {
                                Text(currentPhase == .connecting
                                     ? "尚未收到服务器响应，可以停止，或到设置运行实际对话测试。"
                                     : "连接已建立，模型还没有开始返回内容。你可以停止后关闭思考再试。")
                                .font(TypeScale.tiny)
                            }
                        }
                    }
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
        .accessibilityElement(children: .combine)
        .accessibilityLabel(currentPhase.title)
        .accessibilityIdentifier("stream-activity")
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
            .onChange(of: live.contentCount) { _, _ in onGrow(live) }
    }
}
