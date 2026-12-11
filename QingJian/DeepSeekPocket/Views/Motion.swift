import SwiftUI
import UIKit

/// 1.47: every duration, spring and stagger the app moves with, in one file, so a
/// feel that is too quick or too slow is changed here once and everywhere follows.
///
/// Only opacity, offset, scale and rotation are animated (cheap on the GPU); nothing
/// blurs while it moves. With 减弱动态效果 on in iOS Settings, things fade instead of
/// travelling, and nothing loops.
enum Motion {
    static let lightweightKey = "sermo.motion.lightweight"
    @MainActor static var reduced: Bool { isLightweight || ProcessInfo.processInfo.isLowPowerModeEnabled }
    @MainActor static var isLightweight: Bool {
        UserDefaults.standard.bool(forKey: lightweightKey) || UIAccessibility.isReduceMotionEnabled
    }

    static let pressDown = Animation.spring(response: 0.16, dampingFraction: 0.94)
    static let pressUp = Animation.spring(response: 0.19, dampingFraction: 0.86)
    static let snappy = Animation.spring(response: 0.34, dampingFraction: 0.90)
    static let lively = Animation.spring(response: 0.40, dampingFraction: 0.84)
    static let gentle = Animation.spring(response: 0.42, dampingFraction: 0.94)
    static let follow = Animation.spring(response: 0.30, dampingFraction: 1)
    static let list = Animation.spring(response: 0.38, dampingFraction: 0.90)
    static let fade = Animation.spring(response: 0.30, dampingFraction: 1)
    static let quickFade = Animation.spring(response: 0.18, dampingFraction: 1)

    static let stagger = 0.024
    static let staggerLimit = 8
    static func staggered(_ index: Int, base: Animation = Motion.snappy) -> Animation? {
        guard (0..<staggerLimit).contains(index) else { return nil }
        return base.delay(Double(index) * stagger)
    }
    enum Press {
        static let control: CGFloat = 0.97, glyph: CGFloat = 0.90, glass: CGFloat = 0.92
        static let opacity = 0.78
    }
    enum Message {
        static let previewScale: CGFloat = 1.02, retryBlur: CGFloat = 4, retryLift: CGFloat = 8
        static let previewWidth: CGFloat = 280, actionLift: CGFloat = 4, tableEdge: CGFloat = 12
        static let retry = Animation.spring(response: 0.35, dampingFraction: 0.92)
        static let highlight = 0.08, tableEdgeOpacity = 0.08
        static let highlightHold: Duration = .milliseconds(800)
        static let highlightOut = Animation.spring(response: 0.40, dampingFraction: 1)
        static let copiedHold: Duration = .milliseconds(1500)
    }
    enum Composer {
        static let sendSettlement: TimeInterval = 1.5
        static let attachmentScale: CGFloat = 0.70, noticeUp: CGFloat = 8, noticeDown: CGFloat = 6
    }
    enum Navigation {
        static let deletion: CGFloat = 12, unreadLift: CGFloat = 3, dot: CGFloat = 5
        static let unfocusedContent = 0.40
    }
    enum Project {
        static let entryOffset: CGFloat = 6, highlight = 0.06
        static let markHold: Duration = .milliseconds(650)
        static let formInterval = 0.08
    }
    enum Appearance {
        static let duration = 0.30
        static let calendar = Animation.spring(response: 0.40, dampingFraction: 0.90)
    }
    enum Timestamp {
        static let start: CGFloat = 4, reveal: CGFloat = 34, limit: CGFloat = 68
    }
    enum Photo {
        static let blur: CGFloat = 8, flipDistance: CGFloat = 48, flipVelocity: CGFloat = 340
    }
    enum Voice {
        static let bars = 6
        static let width: CGFloat = 2, gap: CGFloat = 3, base: CGFloat = 3, peak: CGFloat = 18
        static let interval = 1.0 / 15
        static let level = Animation.spring(response: 0.16, dampingFraction: 1)
    }
    enum Flower {
        static let welcome: CGFloat = 30, working: CGFloat = 14, arc: CGFloat = 10, greetingLift: CGFloat = 12
        static let handoff = Animation.spring(response: 0.55, dampingFraction: 0.84)
        static let window: Duration = .milliseconds(680)
        static let turn = 360.0 / 5.6
        static let livenessRamp: Double = 0.24
        static let phaseCacheLimit = 32
    }
    enum ThreadSwap {
        static let distance: CGFloat = 8
        static let duration = 0.32
        static let damping: CGFloat = 0.90
    }
    enum Work {
        static let settle = 0.36, shimmerPeriod = 1.7
        static let timerInterval: TimeInterval = 1
        static let lowPowerTimerInterval: TimeInterval = 2
        static let check = Animation.spring(response: 0.28, dampingFraction: 0.90)
        static let failure = Animation.spring(response: 0.30, dampingFraction: 1)
        static let shake: CGFloat = 4, rise: CGFloat = 6, line: CGFloat = 2
        static let landingScale: CGFloat = 1.01
        static let confirmationHold: Duration = .milliseconds(550)
    }

    // MARK: The sidebar drawer (UIKit)

    enum Drawer {
        static let directionTravel: CGFloat = 4, axisRatio: CGFloat = 1.4
        /// How much the chat page shrinks when the drawer is fully open.
        static let pageShrink: CGFloat = 0.055
        /// How small the drawer starts before it slides into place.
        static let sidebarShrink: CGFloat = 0.035
        /// How dark the page gets at most, in light and dark appearance.
        static let dimLight: CGFloat = 0.07
        static let dimDark: CGFloat = 0.30
        static let duration: TimeInterval = 0.40
        static let damping: CGFloat = 0.86
        static let velocity: CGFloat = 0.3
    }

    // MARK: An answer being written

    enum Stream {
        /// Characters per second shown while the text keeps up with the network.
        static let baseRate: Double = 70
        /// The shown text never trails what has arrived by more than about this long.
        static let maxLag: Double = 0.55
        /// How long a character takes to go from invisible to full ink.
        static let inkIn: Double = 0.32
        /// How far a fresh character rises as it inks in, in points.
        static let rise: CGFloat = 2.5
    }
}

extension Animation {
    /// This animation, or a plain fade with 减弱动态效果 on.
    @MainActor var motionSafe: Animation? { Motion.reduced ? Motion.fade : self }
}

/// `withAnimation`, degrading to a plain fade with 减弱动态效果 on.
@MainActor
@discardableResult
func withMotion<Result>(_ animation: Animation = Motion.snappy, _ body: () throws -> Result) rethrows -> Result {
    try withAnimation(Motion.reduced ? Motion.fade : animation, body)
}

// MARK: - Transitions

/// Rises a few points as it fades in.
private struct RiseModifier: ViewModifier {
    let progress: Double
    var distance: CGFloat = 10
    var scale: CGFloat = 0.98
    var anchor: UnitPoint = .center
    func body(content: Content) -> some View {
        let p = CGFloat(progress)
        content
            .opacity(progress)
            .scaleEffect(scale + (1 - scale) * p, anchor: anchor)
            .offset(y: (1 - p) * distance)
    }
}

extension AnyTransition {
    /// Fades in rising from just below; leaves with a plain fade.
    @MainActor static var rise: AnyTransition {
        guard !Motion.reduced else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: RiseModifier(progress: 0), identity: RiseModifier(progress: 1)),
            removal: .opacity)
    }
    /// Your message leaving the composer: up from the bottom edge, from slightly small,
    /// held at its trailing corner so it reads as coming out of the input bar.
    @MainActor static var sent: AnyTransition {
        guard !Motion.reduced else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: RiseModifier(progress: 0, distance: 46, scale: 0.86, anchor: .bottomTrailing),
                                 identity: RiseModifier(progress: 1, distance: 46, scale: 0.86, anchor: .bottomTrailing)),
            removal: .opacity)
    }
    /// Grows from a little smaller, for small floating controls.
    @MainActor static var pop: AnyTransition {
        guard !Motion.reduced else { return .opacity }
        return .scale(scale: 0.8).combined(with: .opacity)
    }
    /// Grey suggestion text in the composer: the new one drifts up in as the old fades.
    @MainActor static var ghostSwap: AnyTransition {
        guard !Motion.reduced else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: RiseModifier(progress: 0, distance: 8, scale: 1, anchor: .leading),
                                 identity: RiseModifier(progress: 1, distance: 8, scale: 1, anchor: .leading)),
            removal: .opacity)
    }
    /// Comes up from the bottom, for bars above the composer.
    @MainActor static var barRise: AnyTransition {
        guard !Motion.reduced else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: RiseModifier(progress: 0, distance: Motion.Composer.noticeUp, scale: 1, anchor: .bottom),
                                 identity: RiseModifier(progress: 1, distance: Motion.Composer.noticeUp, scale: 1, anchor: .bottom)),
            removal: .modifier(active: RiseModifier(progress: 0, distance: Motion.Composer.noticeDown, scale: 1, anchor: .bottom),
                               identity: RiseModifier(progress: 1, distance: Motion.Composer.noticeDown, scale: 1, anchor: .bottom)))
    }
}

// MARK: - Arrival

/// Rises into place `delay` seconds after it appears while `active`, or after `active`
/// turns on (a finished answer is marked a moment after its controls are first drawn).
/// For small groups that should land one after another.
struct ArriveModifier: ViewModifier {
    var delay: Double = 0
    var animation: Animation = Motion.snappy
    var distance: CGFloat = 8
    var active = true
    // Once started, `shown` decides; before that, anything inactive is simply visible.
    @State private var started = false
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let visible = Motion.reduced || (started ? shown : !active)
        content
            .opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : distance)
            .onAppear { if active { start() } }
            .onChange(of: active) { _, now in if now && !started { start() } }
    }

    private func start() {
        guard !Motion.reduced else { started = true; shown = true; return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { started = true; shown = false }
        // Read now, while the view is being updated; the closure below runs after.
        let revealAnimation = reduceMotion ? Motion.fade : animation.delay(delay)
        let reveal = $shown
        // Next turn of the run loop, so the hidden state is drawn before it animates away.
        DispatchQueue.main.async {
            withAnimation(revealAnimation) { reveal.wrappedValue = true }
        }
    }
}

extension View {
    /// Rises into place `delay` seconds after it appears; does nothing when `active` is false.
    func arrive(delay: Double = 0, distance: CGFloat = 8, active: Bool = true, animation: Animation = Motion.snappy) -> some View {
        modifier(ArriveModifier(delay: delay, animation: animation, distance: distance, active: active))
    }
}

// MARK: - Working shimmer

/// A soft band of light passing across text while something is at work, the way
/// Claude writes 「正在搜索…」. Drawn as a mask over the text itself, so it costs one
/// gradient per frame and follows the text's own colour.
struct ShimmerModifier: ViewModifier {
    var active: Bool
    var period: Double = Motion.Work.shimmerPeriod
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.motionLowPower) private var lowPower
    @Environment(\.motionVisible) private var motionVisible

    @State private var epoch: Date?
    @State private var ending: Date?
    private var permitted: Bool { !Motion.isLightweight && !reduceMotion && !lowPower && scenePhase == .active && motionVisible }

    func body(content: Content) -> some View {
        content.mask {
            if permitted, let epoch {
                TimelineView(.animation(minimumInterval: 1.0 / 15)) { frame in
                    let now = frame.date
                    let elapsed = max(0, now.timeIntervalSince(epoch))
                    let coast = ending.map { min(Motion.Work.settle, max(0, now.timeIntervalSince($0))) } ?? 0
                    let strength = ending == nil ? 1 : 1 - coast / Motion.Work.settle
                    let rawTravel = ending.map { $0.timeIntervalSince(epoch) + coast - coast * coast / (2 * Motion.Work.settle) } ?? elapsed
                    let travel = max(0, rawTravel)
                    let phase = CGFloat((travel / period).truncatingRemainder(dividingBy: 1))
                    GeometryReader { proxy in
                        let w = proxy.size.width, band = max(32, w * 0.45)
                        ZStack(alignment: .leading) {
                            Color.black.opacity(1 - 0.21 * strength)
                            LinearGradient(colors: [.clear, .black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: band).offset(x: -band + (w + band) * phase)
                        }
                    }
                }
            } else { Rectangle() }
        }
        .task(id: active && permitted) {
            if active && permitted {
                let now = Date()
                if let previous = epoch, let ending {
                    let coast = min(Motion.Work.settle, max(0, now.timeIntervalSince(ending)))
                    epoch = now.addingTimeInterval(-max(0, ending.timeIntervalSince(previous) + coast - coast * coast / (2 * Motion.Work.settle)))
                } else { epoch = now }
                ending = nil
            } else {
                if permitted && epoch != nil {
                    ending = Date()
                    try? await Task.sleep(for: .seconds(Motion.Work.settle))
                    guard !Task.isCancelled else { return }
                }
                epoch = nil
                ending = nil
            }
        }
    }
}

extension View {
    /// A band of light passes across this while `active`.
    func shimmering(_ active: Bool = true) -> some View { modifier(ShimmerModifier(active: active)) }
}

extension EnvironmentValues {
    @Entry var motionLowPower = false
    @Entry var motionVisible = true
    @Entry var fileWorkDisplay: FileWorkDisplay? = nil
}

private struct ScrollVisibilityTracker: ViewModifier {
    @State private var visible: Bool
    init(initiallyVisible: Bool) { _visible = State(initialValue: initiallyVisible) }
    func body(content: Content) -> some View {
        content
            .environment(\.motionVisible, visible)
            .onScrollVisibilityChange(threshold: 0.001) { visible = $0 }
    }
}

extension View {
    /// Stops continuous clocks (flower, shimmer, live ink) whenever a scrollable row is offscreen.
    func trackMotionVisibility(initiallyVisible: Bool = true) -> some View {
        modifier(ScrollVisibilityTracker(initiallyVisible: initiallyVisible))
    }

    @ViewBuilder func zoomSource<ID: Hashable>(_ id: ID, in space: Namespace.ID?) -> some View {
        if let space { matchedTransitionSource(id: id, in: space) } else { self }
    }

    @MainActor @ViewBuilder func zoomDestination<ID: Hashable>(_ id: ID, in space: Namespace.ID?) -> some View {
        if let space {
            navigationTransition(.zoom(sourceID: id, in: space))
        } else { self }
    }
}

/// Keeps the five-petal flower's angle and breath wave continuous across phase transitions
/// of the same reply (connecting → thinking → agent steps → answering).
@MainActor
final class FlowerPhaseClock {
    struct Entry {
        var startedAt: Date
        var baseAngle: Double
        var breathOffset: Double
    }
    static let shared = FlowerPhaseClock()
    private var entries: [UUID: Entry] = [:]
    private var order: [UUID] = []

    func entry(for id: UUID, at now: Date) -> Entry {
        if let existing = entries[id] { return existing }
        let created = Entry(startedAt: now, baseAngle: 0, breathOffset: 0)
        entries[id] = created
        order.append(id)
        while order.count > Motion.Flower.phaseCacheLimit {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        return created
    }

    func rebase(_ id: UUID, angle: Double, breathOffset: Double, at now: Date) {
        if let existing = entries[id], now.timeIntervalSince(existing.startedAt) < 0.05 { return }
        if entries[id] == nil { order.append(id) }
        entries[id] = Entry(startedAt: now, baseAngle: angle, breathOffset: breathOffset)
        while order.count > Motion.Flower.phaseCacheLimit {
            let oldest = order.removeFirst()
            entries.removeValue(forKey: oldest)
        }
    }
}

enum ChatZoomSource: Hashable {
    case thinking(UUID), timeline(UUID), file(UUID), deliverable(UUID), edit(UUID)
}

extension EnvironmentValues {
    @Entry var chatZoomSpace: Namespace.ID? = nil
    @Entry var flowerMessageID: UUID? = nil
}

struct FlowerDestination: PreferenceKey {
    static var defaultValue: [UUID: Anchor<CGRect>] { [:] }
    static func reduce(value: inout [UUID: Anchor<CGRect>], nextValue: () -> [UUID: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct FlowerLanding: ViewModifier {
    let id: UUID
    @Environment(\.flowerMessageID) private var target
    func body(content: Content) -> some View {
        content.opacity(target == id ? 0 : 1)
            .anchorPreference(key: FlowerDestination.self, value: .bounds) { target == id ? [id: $0] : [:] }
    }
}

private struct FlowerTravel: AnimatableModifier {
    var fraction: CGFloat
    let origin: CGPoint
    var targetX: CGFloat
    var targetY: CGFloat
    var targetWidth: CGFloat
    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>> {
        get { AnimatablePair(fraction, AnimatablePair(targetX, AnimatablePair(targetY, targetWidth))) }
        set {
            fraction = newValue.first
            targetX = newValue.second.first
            targetY = newValue.second.second.first
            targetWidth = newValue.second.second.second
        }
    }
    func body(content: Content) -> some View {
        let p = min(1, max(0, fraction))
        let scale = 1 + (targetWidth / Motion.Flower.welcome - 1) * p
        return content.scaleEffect(scale)
            .position(x: origin.x + (targetX - origin.x) * p,
                      y: origin.y + (targetY - origin.y) * p - Motion.Flower.arc * 4 * p * (1 - p))
    }
}

struct TravelingFlower: View {
    let origin: CGPoint
    let destination: CGRect?
    let landed: () -> Void
    @State private var progress: CGFloat = 0
    @State private var target: CGRect?
    @State private var started = false
    @State private var fadingOut = false
    @State private var finished = false
    var body: some View {
        // Keep the same mark mounted from the first layout, including the frame
        // before the destination preference arrives. Its travel starts at zero.
        let endpoint = target ?? destination
        return ThinkingMark(live: false, size: Motion.Flower.welcome)
            .opacity(fadingOut ? 0 : 1)
            .modifier(FlowerTravel(fraction: progress, origin: origin,
                                   targetX: endpoint?.midX ?? origin.x,
                                   targetY: endpoint?.midY ?? origin.y,
                                   targetWidth: endpoint?.width ?? Motion.Flower.welcome))
            .allowsHitTesting(false).accessibilityHidden(true)
            .onAppear { sync(destination) }
            .onChange(of: destination) { _, next in sync(next) }
    }

    private func sync(_ next: CGRect?) {
        guard !finished else { return }
        if let next {
            if !started {
                started = true
                target = next
                withAnimation(Motion.Flower.handoff, completionCriteria: .logicallyComplete) {
                    progress = 1
                } completion: { finish() }
            } else if !fadingOut {
                withAnimation(Motion.follow) { target = next }
            }
        } else if started && !fadingOut {
            withAnimation(Motion.quickFade, completionCriteria: .logicallyComplete) {
                fadingOut = true
            } completion: { finish() }
        }
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        landed()
    }
}

struct SourceCountMotion: ViewModifier {
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content.monospacedDigit()
            .contentTransition(reduced ? .opacity : .numericText(value: Double(count)))
            .animation(reduced ? Motion.fade : Motion.snappy, value: count)
    }
}

struct StepOutcomeGlyph<Glyph: View>: View {
    let status: ToolActivity.Status
    @ViewBuilder let glyph: () -> Glyph
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ZStack {
            glyph().opacity(status == .done ? 0 : 1)
            GeometryReader { proxy in
                let size = proxy.size
                Path { path in
                    path.move(to: CGPoint(x: size.width * 0.14, y: size.height * 0.53))
                    path.addLine(to: CGPoint(x: size.width * 0.42, y: size.height * 0.76))
                    path.addLine(to: CGPoint(x: size.width * 0.88, y: size.height * 0.23))
                }
                .trim(from: 0, to: reduced || status == .done ? 1 : 0)
                .stroke(Ink.ink2, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .opacity(status == .done ? 1 : 0)
            }
        }.animation(reduced ? Motion.fade : Motion.Work.check, value: status)
    }
}

private struct StepShake: GeometryEffect {
    var phase: CGFloat
    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        let p = phase - floor(phase)
        return ProjectionTransform(CGAffineTransform(translationX: sin(p * .pi * 4) * (1 - p) * Motion.Work.shake, y: 0))
    }
}

struct StepChangeFeedback: ViewModifier {
    let status: ToolActivity.Status
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var phase: CGFloat = 0
    func body(content: Content) -> some View {
        content.modifier(StepShake(phase: reduced ? 0 : phase))
            .onChange(of: status) { before, after in
                if before == .running && after == .failed && !reduced {
                    withAnimation(Motion.Work.failure) { phase += 1 }
                }
            }
    }
}

private struct RetryExit: ViewModifier {
    let visible: Bool
    func body(content: Content) -> some View {
        content.opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : -Motion.Message.retryLift)
    }
}

extension AnyTransition {
    @MainActor static var answerRow: AnyTransition {
        Motion.reduced ? .opacity : .asymmetric(insertion: .rise, removal: .modifier(active: RetryExit(visible: false), identity: RetryExit(visible: true)))
    }
    @MainActor static var attachment: AnyTransition {
        Motion.reduced ? .opacity : .scale(scale: Motion.Composer.attachmentScale).combined(with: .opacity)
    }
}

struct MessageHitHighlight: View {
    let done: () -> Void
    @State private var visible = false
    @State private var onScreen = false
    var body: some View {
        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            .fill(Ink.seal.opacity(visible ? Motion.Message.highlight : 0))
            .onScrollVisibilityChange(threshold: 0.01) { if $0 { onScreen = true } }
            .task(id: onScreen) {
                guard onScreen else { return }
                withAnimation(Motion.fade) { visible = true }
                try? await Task.sleep(for: Motion.Message.highlightHold)
                guard !Task.isCancelled else { return }
                withAnimation(Motion.Message.highlightOut, completionCriteria: .logicallyComplete) { visible = false } completion: { done() }
            }
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}
