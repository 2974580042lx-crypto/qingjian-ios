import SwiftUI
import UIKit

// One quiet line per tool the answer used: what it did and how it went.
// Tapping a card with multi-line details (search rounds, fetched URLs, or diffs) expands it inline.
struct ToolActivityList: View {
    let items: [ToolActivity]
    let signIn: () -> Void
    @State private var expandedIDs: Set<String> = []

    private var visibleItems: [ToolActivity] {
        items.filter { item in
            !(item.kind == "manual" && item.status == .done && item.studyReport == nil && item.studyExcerpts == nil)
        }
    }

    private var doneCount: Int {
        visibleItems.filter { $0.status == .done }.count
    }

    private var isAnyRunning: Bool {
        visibleItems.contains { $0.status == .running }
    }

    var body: some View {
        if !visibleItems.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if visibleItems.count > 1 {
                    HStack(spacing: 5) {
                        Text(isAnyRunning
                             ? "正在执行工具（\(doneCount)/\(visibleItems.count)）…"
                             : "已执行 \(visibleItems.count) 项操作")
                            .font(TypeScale.tiny)
                            .foregroundStyle(Ink.ink3)
                            .monospacedDigit()
                    }
                }
                ForEach(visibleItems) { item in
                    let hasDetail = (item.detail?.isEmpty == false)
                    let isExpanded = expandedIDs.contains(item.id)
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(alignment: .center, spacing: 6) {
                            StepOutcomeGlyph(status: item.status) { icon(for: item.status) }
                                .frame(width: 13, height: 13)
                            Text(item.title)
                                .font(TypeScale.caption)
                                .foregroundStyle(item.status == .running || item.status == .failed || item.status == .needsSignIn ? Ink.seal : Ink.ink3)
                                .lineLimit(1)
                            if !isExpanded, let detail = item.detail, !detail.isEmpty, !detail.contains("\n"), detail.count <= 28 {
                                Text("· \(detail)")
                                    .font(TypeScale.tiny)
                                    .foregroundStyle(Ink.ink3.opacity(0.85))
                                    .lineLimit(1)
                            }
                            if hasDetail {
                                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                    .font(.system(size: SymbolSize.accessory, weight: .regular))
                                    .foregroundStyle(Ink.ink3.opacity(0.75))
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard hasDetail else { return }
                            withMotion(Motion.snappy) {
                                if expandedIDs.contains(item.id) {
                                    expandedIDs.remove(item.id)
                                } else {
                                    expandedIDs.insert(item.id)
                                }
                            }
                        }

                        if isExpanded, let detail = item.detail, !detail.isEmpty {
                            ToolDetailDiffView(detail: detail)
                                .padding(.leading, 10)
                                .overlay(alignment: .leading) {
                                    Rectangle()
                                        .fill(Ink.line)
                                        .frame(width: 2)
                                }
                                .padding(.leading, Space.xs)
                                .padding(.top, 2)
                        }

                        if item.status == .needsSignIn && item.kind != "github" {
                            Button("登录谷歌云盘", action: signIn)
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.seal)
                                .padding(.horizontal, 10).frame(height: 28)
                                .background(Ink.raised, in: InkCapsule())
                                .buttonStyle(.pressFeedback)
                                .padding(.top, 2)
                        }
                    }
                    .modifier(StepChangeFeedback(status: item.status))
                    .accessibilityElement(children: .combine)
                    if let report = item.studyReport {
                        DisclosureGroup("学习周报 · 第\(report.revision)版快照") {
                            Text(report.text).font(TypeScale.body).foregroundStyle(Ink.ink).textSelection(.enabled)
                            Text("生成于 \(report.createdAt.formatted(date: .abbreviated, time: .shortened))。后续记录有变化时，请在项目记忆页生成最新报告。")
                                .font(TypeScale.caption).foregroundStyle(Ink.ink3)
                        }
                        .font(TypeScale.caption).tint(Ink.ink)
                    }
                    if item.status == .done, let excerpts = item.studyExcerpts {
                        ForEach(Array(excerpts.enumerated()), id: \.offset) { _, excerpt in
                            VStack(alignment: .leading, spacing: 10) {
                                Text("资料原文 · " + excerpt.title).font(TypeScale.caption.weight(.semibold)).foregroundStyle(Ink.seal)
                                Text(excerpt.text).font(TypeScale.body).foregroundStyle(Ink.ink).textSelection(.enabled)
                                Text(excerpt.source).font(TypeScale.caption).foregroundStyle(Ink.ink3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                            .background(Ink.card, in: InkRounded(radius: Radius.card))
                            .overlay(InkRounded(radius: Radius.card).stroke(Ink.line, lineWidth: SurfaceStyle.rule))
                        }
                    }
                }
            }
            .padding(.vertical, 2)
            .accessibilityIdentifier("tool-activity")
        }
    }

    @ViewBuilder private func icon(for status: ToolActivity.Status) -> some View {
        switch status {
        case .running: LoadingPlaceholder().frame(width: SymbolSize.accessory, height: Space.xs)
        case .done: Image(systemName: "checkmark.circle").font(.system(size: SymbolSize.accessory, weight: .regular)).foregroundStyle(Ink.ink3)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").font(.system(size: SymbolSize.accessory, weight: .regular)).foregroundStyle(Ink.seal)
        case .declined: Image(systemName: "hand.raised").font(.system(size: SymbolSize.accessory, weight: .regular)).foregroundStyle(Ink.ink3)
        case .needsSignIn: Image(systemName: "person.crop.circle.badge.exclamationmark").font(.system(size: SymbolSize.accessory, weight: .regular)).foregroundStyle(Ink.seal)
        }
    }
}

/// Renders multi-line tool details or red/green diff lines in Claude Code / Nimbalyst style.
struct ToolDetailDiffView: View {
    let detail: String
    private var lines: [String] {
        detail.components(separatedBy: .newlines).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                let isAdd = line.hasPrefix("+ ") || line.hasPrefix("新增：") || line.hasPrefix("第 2 轮") || line.hasPrefix("官方深读")
                let isRemove = line.hasPrefix("- ") || line.hasPrefix("删除：") || line.hasPrefix("移除：")
                Text(line)
                    .font(.system(size: 11.5, design: (line.hasPrefix("+ ") || line.hasPrefix("- ")) ? .monospaced : .default))
                    .foregroundStyle(isAdd ? Color.green.opacity(0.9) : (isRemove ? Color.red.opacity(0.85) : Ink.ink2))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, (isAdd || isRemove) ? 6 : 0)
                    .padding(.vertical, (isAdd || isRemove) ? 2 : 0)
                    .background(
                        isAdd ? Color.green.opacity(0.10) : (isRemove ? Color.red.opacity(0.10) : Color.clear),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
            }
        }
        .textSelection(.enabled)
    }
}

/// Claude Code style inline approval card: sits above the composer so the user can freely scroll
/// the conversation to verify context before tapping Allow or Decline.
struct InlineToolApprovalCard: View {
    let approval: ToolApproval
    let answer: (Bool) -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: Space.s) {
                Image(systemName: "shield.lefthalf.filled.badge.checkmark")
                    .font(.system(size: SymbolSize.inline, weight: .regular))
                    .foregroundStyle(Ink.seal)
                Text("待你确认：\(approval.title)")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                    .lineLimit(2)
                Spacer(minLength: 4)
                if !approval.detail.isEmpty {
                    Button {
                        withMotion(Motion.snappy) { expanded.toggle() }
                    } label: {
                        Text(expanded ? "收起详情" : "查看变更")
                            .font(TypeScale.tiny)
                            .foregroundStyle(Ink.seal)
                    }
                    .buttonStyle(.pressFeedback)
                }
            }
            if !approval.detail.isEmpty {
                ScrollView {
                    ToolDetailDiffView(detail: approval.detail)
                        .padding(10)
                }
                .frame(maxHeight: expanded ? 220 : 88)
                .background(Ink.paper.opacity(0.75), in: InkRounded(radius: Radius.small))
            }
            HStack(spacing: 10) {
                Button { answer(false) } label: {
                    Text("不允许")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background(Ink.paper, in: InkCapsule())
                }
                .buttonStyle(.pressFeedback)
                .accessibilityIdentifier("tool-decline")

                Button { answer(true) } label: {
                    Text("允许执行")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Ink.onSolid)
                        .frame(maxWidth: .infinity).frame(height: 38)
                        .background(Ink.solid, in: InkCapsule())
                }
                .buttonStyle(.pressFeedback)
                .accessibilityIdentifier("tool-allow")
            }
        }
        .padding(14)
        .background(Ink.card, in: InkRounded(radius: Radius.card))
        .overlay(InkRounded(radius: Radius.card).stroke(Ink.line, lineWidth: SurfaceStyle.rule))
        .padding(.horizontal, Space.xs)
        .transition(.barRise)
    }
}

// Asks before the model changes anything in Drive. Shows exactly what would happen.
struct ToolApprovalSheet: View {
    let approval: ToolApproval
    let answer: (Bool) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text("Sermo 想要").font(TypeScale.caption).foregroundStyle(Ink.ink3)
            Text(approval.title).font(TypeScale.heavy(20, relativeTo: .title3)).foregroundStyle(Ink.ink)
            if !approval.detail.isEmpty {
                ScrollView {
                    Text(approval.detail).font(TypeScale.serif(14)).foregroundStyle(Ink.ink2)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        .padding(14)
                }
                .background(Ink.raised, in: InkRounded(radius: Radius.card))
            }
            Spacer(minLength: 0)
            HStack(spacing: Space.m) {
                Button { answer(false) } label: {
                    Text("不允许").frame(maxWidth: .infinity).frame(height: 50)
                        .background(Ink.raised, in: InkCapsule())
                }
                .accessibilityIdentifier("tool-decline")
                Button { answer(true) } label: {
                    Text("允许").foregroundStyle(Ink.onSolid).frame(maxWidth: .infinity).frame(height: 50)
                        .background(Ink.solid, in: InkCapsule())
                }
                .accessibilityIdentifier("tool-allow")
            }
            .font(TypeScale.serif(16).weight(.semibold)).foregroundStyle(Ink.ink).buttonStyle(.pressFeedback)
        }
        .padding(22)
        .background(Ink.paper)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

// The whole message as selectable text, for copying part of an answer.
struct SelectableTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @AppStorage("qingjian.reading.size") private var size = 16.0
    // Markdown marks (**, #) are dropped so what you copy is the words themselves.
    private var plain: String {
        let rendered = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
        return String(rendered.characters)
    }
    var body: some View {
        NavigationStack {
            // A real text view: SwiftUI's text selection only copies a whole block on
            // iPhone, so part of an answer could never be picked out before.
            SelectableTextView(text: plain, size: size)
                .background(Ink.paper)
                .navigationTitle("选择文字")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        ClaudeSheetCloseButton(label: "完成") { dismiss() }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("全部复制") { UIPasteboard.general.string = plain; dismiss() }
                            .fontWeight(.medium)
                    }
                }
        }
        .tint(Ink.ink)
        .presentationDragIndicator(.visible)
    }
}

/// Read-only text with the system's handles: press and drag to pick any part, then 「拷贝」.
struct SelectableTextView: UIViewRepresentable {
    let text: String
    var size: Double = 18
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 20, left: 16, bottom: 32, right: 16)
        view.alwaysBounceVertical = true
        view.dataDetectorTypes = []
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        let font: UIFont = FontLibrary.usesSystemFace
            ? UIFont.systemFont(ofSize: size)
            : (UIFont(name: FontLibrary.regularFace, size: size) ?? UIFont.systemFont(ofSize: size))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 7
        let attributed = NSAttributedString(string: text, attributes: [
            .font: UIFontMetrics(forTextStyle: .body).scaledFont(for: font),
            .foregroundColor: UIColor(Ink.ink), .paragraphStyle: paragraph
        ])
        if view.attributedText != attributed { view.attributedText = attributed }
        view.tintColor = UIColor(Ink.seal)
    }
}
