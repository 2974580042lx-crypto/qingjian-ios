import SwiftUI
import UIKit

// Laid out like the Claude app's sidebar: wordmark and search on top, Projects,
// recent conversations with "查看全部", and at the bottom your avatar (settings)
// and a new-conversation button.
@MainActor
struct HistorySidebar: View {
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var profile: ProfileStore
    let close: () -> Void
    let openSettings: () -> Void
    let openProjects: () -> Void
    let openAllChats: () -> Void
    @Namespace private var selectionSpace
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var clearedSearch = false
    @State private var searching = false
    @State private var search = ""
    @FocusState private var searchFocused: Bool
    @State private var renameID: UUID?
    @State private var renameText = ""
    @State private var deleteTarget: ChatThread?
    // Pinned projects folded open in the sidebar.
    @State private var expanded: Set<UUID> = []
    // 1.47: the sidebar is built fresh each time it opens; its rows then slide in one by one.
    @State private var appeared = false
    private static let recentLimit = 12

    private var results: [ChatThread] {
        store.browsableThreads.filter { thread in
            thread.title.localizedCaseInsensitiveContains(search) ||
                thread.messages.contains(where: { $0.content.localizedCaseInsensitiveContains(search) })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center) {
                // Crisp bold serif wordmark matching Claude iOS's compact sidebar title.
                Text("Sermo")
                    .font(TypeScale.editorialDisplay(25, weight: .regular, relativeTo: .title))
                    .foregroundStyle(Ink.ink)
                    .accessibilityAddTraits(.isHeader).accessibilityIdentifier("history-title")
                    .opacity(appeared ? 1 : 0)
                    .offset(x: appeared || reduced ? 0 : -8)
                Spacer()
                Button {
                    withMotion(Motion.snappy) { searching.toggle() }
                    if searching { searchFocused = true } else { search = ""; searchFocused = false }
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass")
                        .font(.system(size: SymbolSize.inline, weight: .regular))
                        .foregroundStyle(Ink.ink2)
                        .contentTransition(reduced ? .opacity : .symbolEffect(.replace))
                        .frame(width: 40, height: 40)
                        .modifier(SidebarGlassCircle(enabled: true))
                        .contentShape(Circle())
                }
                .buttonStyle(.glassPress)
                .accessibilityLabel(searching ? "关闭搜索" : "搜索对话")
                .accessibilityIdentifier(searching ? "关闭搜索" : "搜索对话")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, Space.l)
            if searching {
                TextField("搜索对话", text: $search).font(TypeScale.body).autocorrectionDisabled()
                    .focused($searchFocused)
                    .padding(.horizontal, 14).frame(height: 40)
                    .background(Ink.card, in: InkRounded(radius: Radius.field))
                    .overlay(InkRounded(radius: Radius.field).stroke(Ink.line, lineWidth: SurfaceStyle.rule))
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                    .transition(reduced ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if searching && !search.isEmpty {
                        if results.isEmpty { QuietEmptyState(text: "没有找到相关对话") }
                        else { groupLabel("搜索结果") }
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                            row(item).arrive(delay: Double(index) * Motion.stagger, distance: Motion.Message.actionLift,
                                             active: index < Motion.staggerLimit)
                        }
                    } else {
                        navRow("项目", symbol: "folder", identifier: "sidebar-projects") { openProjects() }
                            .modifier(SidebarCascade(index: 0, shown: appeared))
                        ForEach(Array(store.projects.filter { $0.isPinned == true }.enumerated()), id: \.element.id) { index, project in
                            projectGroup(project)
                                .modifier(SidebarCascade(index: 1 + index, shown: appeared))
                        }
                        groupLabel("最近")
                            .modifier(SidebarCascade(index: 2, shown: appeared))
                        let recent = store.recentThreads
                        if recent.isEmpty {
                            QuietEmptyState(text: "还没有对话")
                                .padding(.vertical, 10).padding(.horizontal, 10)
                        }
                        ForEach(Array(recent.prefix(Self.recentLimit).enumerated()), id: \.element.id) { index, thread in
                            row(thread)
                                .modifier(SidebarCascade(index: 3 + index, shown: appeared))
                                // Pinned, moved or deleted: the rest of the list slides to its new place.
                                .transition(.asymmetric(insertion: reduced ? .opacity : .opacity.combined(with: .move(edge: .top)),
                                                        removal: reduced ? .opacity : .offset(x: -Motion.Navigation.deletion).combined(with: .opacity)))
                        }
                        Button { openAllChats() } label: {
                            HStack(spacing: 5) {
                                Text("查看全部")
                                Image(systemName: "chevron.right").font(.system(size: SymbolSize.accessory, weight: .regular))
                            }
                            .font(TypeScale.note).foregroundStyle(Ink.ink3)
                            .padding(.vertical, 13).padding(.horizontal, 10).contentShape(Rectangle())
                        }
                        .buttonStyle(.pressFeedback).accessibilityIdentifier("sidebar-all-chats")
                    }
                }
            }
            .opacity(searchFocused && search.isEmpty && !clearedSearch ? Motion.Navigation.unfocusedContent : 1)
            .animation(Motion.fade, value: searchFocused && search.isEmpty && !clearedSearch)
            .onChange(of: searchFocused) { _, focused in if focused { clearedSearch = false } }
            .onChange(of: search) { old, new in clearedSearch = !old.isEmpty && new.isEmpty }
            .scrollDismissesKeyboard(.interactively)
            .contentMargins(.bottom, 108, for: .scrollContent)
            .contentMargins(.bottom, 108, for: .scrollIndicators)
            .overlay(alignment: .bottom) { footer }
        }
        .padding(.horizontal, Space.m).padding(.top, Space.l)
        .foregroundStyle(Ink.ink)
        .onAppear { withMotion(Motion.snappy) { appeared = true } }
        .alert("重命名对话", isPresented: Binding(get: { renameID != nil }, set: { if !$0 { renameID = nil } })) {
            TextField("对话名称", text: $renameText)
            Button("取消", role: .cancel) { renameID = nil }
            Button("保存") { if let id = renameID { store.renameThread(id, title: renameText) }; renameID = nil }
        }
        .alert("删除这个对话？", isPresented: Binding(get: { deleteTarget != nil }, set: { if !$0 { deleteTarget = nil } })) {
            Button("取消", role: .cancel) { deleteTarget = nil }
            Button("删除", role: .destructive) {
                if let thread = deleteTarget { withMotion(Motion.list) { store.deleteThread(thread.id) } }
                deleteTarget = nil
            }
        } message: { Text("同时移除这个对话关联的旧版重试记录和附带的图片。已导出的备份和用量记录不受影响。") }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Button {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                openSettings()
            } label: {
                HStack(spacing: Space.s) {
                    ProfileAvatar(image: profile.avatar, size: 38, initial: profile.name.first.map(String.init))
                    VStack(alignment: .leading, spacing: 1.5) {
                        if let balance = store.balanceText {
                            Text("余额 \(balance)")
                                .font(.system(size: 11.5, weight: .medium))
                                .monospacedDigit()
                                .contentTransition(reduced ? .opacity : .numericText())
                                .animation(Motion.snappy.motionSafe, value: balance)
                                .foregroundStyle(Ink.ink2)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        // Compact DeepSeek price band so it never truncates at 390pt width.
                        Text(Pricing.compactStatusLabel())
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(Ink.ink3)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .accessibilityIdentifier("sidebar-price-band")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pressFeedback)
            .accessibilityLabel("个人资料与设置")
            .accessibilityIdentifier("sidebar-profile")
            Spacer(minLength: 6)
            Button { store.createNewChat(); finish() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus").font(.system(size: SymbolSize.inline, weight: .regular))
                    Text("新建会话")
                }
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.claudeSecondaryPill)
            .accessibilityIdentifier("sidebar-new-chat")
        }
        .padding(.horizontal, 10)
        .padding(.top, 22)
        .padding(.bottom, 10)
        .background {
            LinearGradient(
                stops: [
                    .init(color: Ink.sheet.opacity(0), location: 0),
                    .init(color: Ink.sheet.opacity(0.92), location: 0.36),
                    .init(color: Ink.sheet, location: 0.64),
                    .init(color: Ink.sheet, location: 1)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
    }

    private func groupLabel(_ title: String) -> some View {
        Text(title).font(TypeScale.caption).foregroundStyle(Ink.ink3)
            .padding(.top, Space.roomy).padding(.bottom, Space.s).padding(.horizontal, 10)
    }

    private func navRow(_ title: String, symbol: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 13) {
                ClaudeIconBadge(systemName: symbol, color: Ink.ink, size: 18, weight: .light)
                Text(title).font(TypeScale.body)
            }
            .foregroundStyle(Ink.ink).padding(.vertical, 11.5).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.pressFeedback).accessibilityIdentifier(identifier)
    }

    // A pinned project: tap to fold its conversations out underneath, like a drawer.
    @ViewBuilder private func projectGroup(_ project: ChatProject) -> some View {
        let open = expanded.contains(project.id) && !store.isLocked(project.id)
        Button {
            Haptic.select()
            if open { withMotion(Motion.snappy) { _ = expanded.remove(project.id) }; return }
            Task {
                if await ProjectLock.open(project.id, store: store) {
                    withMotion(Motion.snappy) { _ = expanded.insert(project.id) }
                }
            }
        } label: {
            HStack(spacing: 13) {
                Image(systemName: "chevron.right")
                    .font(.system(size: SymbolSize.accessory, weight: .regular)).foregroundStyle(Ink.ink3)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .frame(width: 24)
                Text(project.name).font(TypeScale.body).lineLimit(1)
                Spacer(minLength: 8)
                if project.isLocked { Image(systemName: "lock").font(.system(size: SymbolSize.accessory, weight: .regular)).foregroundStyle(Ink.ink3) }
            }
            .foregroundStyle(Ink.ink).padding(.vertical, 11.5).padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.pressFeedback)
        .accessibilityIdentifier("sidebar-pinned-project")
        .accessibilityValue(open ? "展开" : "收起")
        if open {
            let members = store.threads(in: project.id)
            if members.isEmpty {
                QuietEmptyState(text: "还没有对话")
                    .padding(.leading, 47).padding(.vertical, Space.s)
            }
            ForEach(members) { row($0, showProject: false).padding(.leading, 18).transition(reduced ? .opacity : .opacity.combined(with: .move(edge: .top))) }
            Button { store.createThread(in: project.id); finish() } label: {
                Label("在此项目新建会话", systemImage: "plus").font(TypeScale.note).foregroundStyle(Ink.ink3)
                    .padding(.leading, 47).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.pressFeedback)
        }
    }

    private func row(_ thread: ChatThread, showProject: Bool = true) -> some View {
        let active = thread.id == store.activeThreadID
        let alsoInProject = showProject && !(searching && !search.isEmpty) && (thread.projectID.map {
            expanded.contains($0) && store.project($0)?.isPinned == true && !store.isLocked($0)
        } ?? false)
        return Button { withAnimation(reduced ? Motion.fade : Motion.pressUp) { store.select(thread.id) }; finish() } label: {
            HStack(spacing: 13) {
                Image(systemName: thread.isPinned == true ? "pin" : "message")
                    .font(.system(size: SymbolSize.inline, weight: .regular))
                    .foregroundStyle(Ink.ink)
                    .contentTransition(reduced ? .opacity : .symbolEffect(.replace))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(thread.title)
                    .font(TypeScale.body)
                    .lineLimit(1)
                    .foregroundStyle(Ink.ink)
                Spacer(minLength: 8)
                // A chat that is being written breathes Sermo's flower.
                if thread.id == store.generatingThreadID {
                    ThinkingMark(live: true, size: 13).transition(.pop)
                } else if showProject, let project = store.project(thread.projectID) {
                    Text(project.name).font(TypeScale.tiny).foregroundStyle(Ink.ink3).lineLimit(1)
                }
            }
            .padding(.vertical, 11.5)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if active {
                    if reduced || alsoInProject { RoundedRectangle(cornerRadius: Radius.card).fill(Ink.raised).transition(.opacity) }
                    else {
                        RoundedRectangle(cornerRadius: Radius.card).fill(Ink.raised)
                            .matchedGeometryEffect(id: "current-conversation", in: selectionSpace)
                    }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(SidebarRowStyle())
        .trackMotionVisibility()
        .accessibilityIdentifier("history-thread-row")
        .accessibilityAddTraits(active ? .isSelected : [])
        .contextMenu {
            Button(thread.isPinned == true ? "取消置顶" : "置顶", systemImage: "pin") {
                withMotion(Motion.list) { store.togglePinned(thread.id) }
            }
            Button("重命名", systemImage: "pencil") { renameText = thread.title; renameID = thread.id }
            Menu("移到项目", systemImage: "folder") {
                ForEach(store.projects.filter { !store.isLocked($0.id) }) { project in
                    Button(project.name) { withMotion(Motion.list) { store.moveThreads([thread.id], to: project.id) } }
                }
                if thread.projectID != nil {
                    Button("移出项目", systemImage: "tray.and.arrow.up") { withMotion(Motion.list) { store.moveThreads([thread.id], to: nil) } }
                }
            }
            Button("删除对话", systemImage: "trash", role: .destructive) { deleteTarget = thread }
                .disabled(thread.id == store.generatingThreadID)
        }
    }

    private func finish() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        searching = false; search = ""
        close()
    }
}

/// A sidebar row sliding in from the left, a beat after the one above it.
private struct SidebarCascade: ViewModifier {
    let index: Int
    let shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func body(content: Content) -> some View {
        content
            .opacity(shown || index >= Motion.staggerLimit ? 1 : 0)
            .offset(x: shown || reduceMotion || index >= Motion.staggerLimit ? 0 : -14)
            .animation(reduceMotion ? Motion.fade : Motion.staggered(index, base: Motion.snappy), value: shown)
    }
}

/// Rows in the sidebar: a soft grey wash under the finger, the row easing down a touch.
private struct SidebarRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Ink.raised.opacity(0.7) : Color.clear,
                        in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .modifier(PressAppearance(pressed: configuration.isPressed))
    }
}

// Revisions share one sidebar entry but each keeps its own conversation path.
// Resolve the live family on every update so a locked/deleted project is hidden.
@MainActor
struct ConversationVersionsSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    let threadID: UUID
    var onChoose: ((UUID) -> Void)? = nil
    @State private var expanded: Set<UUID> = []
    @State private var selectionError: String?

    private var versions: [ChatThread] { store.conversationVersions(for: threadID) }

    var body: some View {
        NavigationStack {
            contents
                .navigationTitle("旧答案与版本")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { ClaudeSheetCloseButton(label: "完成") { dismiss() } }
                }
        }
        .tint(Ink.ink)
        .presentationBackground(Ink.groupedBg)
    }

    @ViewBuilder private var contents: some View {
        if versions.isEmpty {
            ContentUnavailableView("暂时没有可查看的版本", systemImage: "lock",
                                   description: Text("对话可能已删除或项目已上锁，请返回原对话后再打开。"))
                .foregroundStyle(Ink.ink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Ink.groupedBg.ignoresSafeArea())
        } else {
            versionList
        }
    }

    private var versionList: some View {
        let current = versions
        return List {
            Section {
                Text("重新生成、修改后重发或执行 /compact 浓缩对话都会保留旧版本。点下方时间轴圆点可直接切换分支，不额外消耗模型额度。")
                    .font(TypeScale.label).foregroundStyle(Ink.ink2)
                if current.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(Array(current.enumerated()), id: \.element.id) { index, version in
                                let isCurrent = version.id == store.activeThreadID
                                let isCompacted = version.messages.first?.directive?.contains("无损浓缩") == true
                                HStack(spacing: 0) {
                                    Button {
                                        guard !isCurrent else { return }
                                        choose(version.id)
                                    } label: {
                                        VStack(spacing: Space.xs) {
                                            ZStack {
                                                Circle()
                                                    .fill(isCurrent ? Ink.seal : Ink.paper)
                                                    .frame(width: 26, height: 26)
                                                Circle()
                                                    .stroke(Ink.seal, lineWidth: isCurrent ? 2.5 : 1.2)
                                                    .frame(width: 26, height: 26)
                                                Text("\(index + 1)")
                                                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                                                    .foregroundStyle(isCurrent ? Ink.onSeal : Ink.ink)
                                            }
                                            Text(isCompacted ? "浓缩版" : "分支 \(index + 1)")
                                                .font(TypeScale.tiny)
                                                .foregroundStyle(isCurrent ? Ink.seal : Ink.ink2)
                                            Text("\(version.messages.count)条")
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(Ink.ink3)
                                        }
                                        .padding(.horizontal, Space.s)
                                        .padding(.vertical, 6)
                                    }
                                    .buttonStyle(.pressFeedback)
                                    if index < current.count - 1 {
                                        Rectangle()
                                            .fill(Ink.seal.opacity(0.35))
                                            .frame(width: 22, height: 1.5)
                                            .padding(.bottom, 22)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, Space.xs)
                    }
                }
                if current.count == 1 {
                    Text("目前只有这个版本；后续重新生成或浓缩上文时，新旧分支都会显示在这里。")
                        .font(TypeScale.tiny).foregroundStyle(Ink.ink3)
                }
                if store.isGenerating {
                    Label("回答正在生成，完成后可切换版本。", systemImage: "hourglass")
                        .font(TypeScale.label).foregroundStyle(Ink.ink3)
                }
                if let selectionError {
                    Text(selectionError).font(TypeScale.label).foregroundStyle(.red)
                }
            }.claudeCardRow()
            ForEach(Array(current.enumerated()), id: \.element.id) { index, version in
                Section {
                    versionRow(version, number: index + 1)
                }.claudeCardRow()
            }
            Section {
                Text("这里保留每个版本的整条对话路径，下面只预览最后一条回答。删除整条对话时，其关联的旧版本也会一并删除。")
                    .font(TypeScale.tiny).foregroundStyle(Ink.ink3)
            }.listRowBackground(Color.clear)
        }
        .claudeGroupedListStyle()
    }

    private func versionRow(_ version: ChatThread, number: Int) -> some View {
        let isCurrent = version.id == store.activeThreadID
        let isExpanded = expanded.contains(version.id)
        let answer = version.messages.last { $0.role == .assistant }
        return VStack(alignment: .leading, spacing: Space.m) {
            HStack(alignment: .firstTextBaseline) {
                Text("版本 \(number)").font(TypeScale.serif(18).weight(.semibold))
                Spacer()
                if isCurrent {
                    Label("当前", systemImage: "checkmark.circle.fill")
                        .font(TypeScale.label).foregroundStyle(Ink.seal)
                }
            }
            Text("\(version.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(version.messages.count) 条消息")
                .font(TypeScale.tiny).foregroundStyle(Ink.ink3)
            if let answer {
                Text("最后一条回答").font(TypeScale.tiny).foregroundStyle(Ink.ink3)
                if answer.state != .complete {
                    Text(answer.state == .streaming ? "正在生成" : (answer.state == .stopped ? "生成已停止" : "生成未完成"))
                        .font(TypeScale.tiny).foregroundStyle(Ink.ink3)
                }
                if answer.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("这条回答还没有文字内容。").font(TypeScale.label).foregroundStyle(Ink.ink3)
                } else if isExpanded {
                    Text(String(answer.content.prefix(10_000)))
                        .font(TypeScale.serif(15)).foregroundStyle(Ink.ink)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    if answer.content.count > 10_000 {
                        Text("此处预览前10,000字，切回这个版本可查看完整回答。")
                            .font(TypeScale.tiny).foregroundStyle(Ink.ink3)
                    }
                } else {
                    Text(String(answer.content.prefix(400)))
                        .font(TypeScale.serif(15)).foregroundStyle(Ink.ink2).lineLimit(3)
                }
                if !answer.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(isExpanded ? "收起预览" : "展开回答预览") {
                        if isExpanded { expanded.remove(version.id) } else { expanded.insert(version.id) }
                    }
                    .font(TypeScale.label).buttonStyle(.borderless)
                    .accessibilityIdentifier("conversation-version-preview-\(version.id)")
                }
            } else {
                Text("这个版本尚没有文字回答。")
                    .font(TypeScale.label).foregroundStyle(Ink.ink3)
            }
            Button(isCurrent ? "正在使用这个版本" : "切回这个版本继续聊") { choose(version.id) }
                .font(TypeScale.label).buttonStyle(.borderless)
                .disabled(isCurrent || store.isGenerating || !store.canPersist)
                .accessibilityIdentifier("conversation-version-select-\(version.id)")
        }
        .padding(.vertical, 6)
    }

    private func choose(_ id: UUID) {
        guard !store.isGenerating, store.canPersist, versions.contains(where: { $0.id == id }) else {
            selectionError = "当前暂时无法切换，请在回答完成或重新打开对话后再试。"
            return
        }
        selectionError = nil
        if let onChoose {
            onChoose(id)
            dismiss()
        } else if store.selectConversationVersion(id) {
            dismiss()
        } else {
            selectionError = store.errorMessage ?? "这个版本暂时无法打开，请稍后再试。"
        }
    }
}


/// The sidebar search button sits on Liquid Glass like the Claude app's; other looks keep their own fill.
private struct SidebarGlassCircle: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled {
            content.glassEffect(.regular.interactive(), in: Circle())
        } else {
            content
        }
    }
}
