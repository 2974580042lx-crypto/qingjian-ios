import SwiftUI

// One short line for the time of day, as the Claude app does.
struct WelcomeLine: Equatable {
    let before: String
    let marked: String
    let after: String

    static func pick(hour: Int, name: String, seed: UInt8) -> WelcomeLine {
        let options: [WelcomeLine]
        switch hour {
        case 5..<11: options = [.init(before: "早上好，", marked: name, after: ""),
                                .init(before: "早安，", marked: name, after: ""),
                                .init(before: "新的一天，", marked: "慢慢来", after: "。")]
        case 11..<17: options = [.init(before: "下午好，", marked: name, after: ""),
                                 .init(before: "午后，", marked: "喝杯茶", after: "吧。"),
                                 .init(before: "下午想", marked: "聊点什么", after: "？")]
        case 17..<23: options = [.init(before: "晚上好，", marked: name, after: ""),
                                 .init(before: "今晚想", marked: "聊点什么", after: "？"),
                                 .init(before: "忙完了吗，", marked: name, after: "？")]
        default: options = [.init(before: "夜深了，", marked: name, after: ""),
                            .init(before: "深夜", marked: "即兴", after: "时刻。"),
                            .init(before: "还没睡呀，", marked: name, after: "？")]
        }
        return options[Int(seed) % options.count]
    }
}

struct WelcomeView: View {
    let name: String
    // The page this greets: the same page keeps its line, a new page may get another.
    let page: UUID
    var projectName: String?
    // 1.46: a 无痕 chat says so under the greeting.
    var incognito = false
    var leaving = false
    var measure: (CGPoint) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let line = WelcomeLine.pick(hour: Calendar.current.component(.hour, from: timeline.date), name: name, seed: page.uuid.0)
            VStack(spacing: Space.l) {
                ThinkingMark(live: false, size: Motion.Flower.welcome)
                    .opacity(leaving ? 0 : 1).animation(nil, value: leaving)
                    .onGeometryChange(for: CGPoint.self) { proxy in
                        let frame = proxy.frame(in: .named("chat-transcript"))
                        return CGPoint(x: frame.midX, y: frame.midY)
                    } action: { measure($0) }
                VStack(spacing: Space.s) {
                    Text(line.before + line.marked + line.after)
                        .font(TypeScale.hero).foregroundStyle(Ink.ink)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityIdentifier("time-greeting")
                        .opacity(leaving ? 0 : 1)
                        .offset(y: leaving && !reduceMotion ? -Motion.Flower.greetingLift : 0)
                        .animation(reduceMotion ? Motion.fade : Motion.snappy, value: leaving)
                    if let projectName {
                        Text("在「\(projectName)」里" + (incognito ? " · 无痕，不进记忆" : ""))
                            .font(TypeScale.label).foregroundStyle(Ink.ink3)
                            .opacity(leaving ? 0 : 1)
                            .animation(Motion.fade, value: leaving)
                    } else if incognito {
                        Label("无痕，不进记忆", systemImage: "eye.slash")
                            .font(TypeScale.label).foregroundStyle(Ink.ink3)
                            .opacity(leaving ? 0 : 1)
                            .animation(Motion.fade, value: leaving)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, Space.xxl)
    }
}
