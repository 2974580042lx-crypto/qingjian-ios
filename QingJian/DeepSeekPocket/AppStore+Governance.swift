import Foundation

extension AppStore {
    func visibleMemory(_ item: ProjectMemoryItem, in target: UUID?) -> Bool {
        if let target, isLocked(target) { return false }
        guard let id = item.sourceThreadID else { return true }
        return visibleSource(id, target: target)
    }

    func visibleSource(_ id: UUID, target: UUID? = nil) -> Bool {
        guard let source = threads.first(where: { $0.id == id }), !isHidden(source), source.keepsOutOfMemory != true else { return false }
        guard let id = source.projectID else { return true }
        guard let project = project(id) else { return false }
        return !project.isLocked || id == target
    }

    func globalMemoryBlock(now: Date) -> String? {
        globalMemoryStore.activePromptBlock(now: now, visible: { self.visibleSource($0) })
    }

    private func captureGovernanceSnapshot(_ action: String, origin: ChatThread, change: GovernanceUndoEntry.Change) throws {
        guard canPersist, !isPreview, SermoGovernance.isEnabled, !isHidden(origin) else { throw ToolError.disabledTool(action) }
        try governanceUndoStore.push(GovernanceUndoEntry(action: action, sourceThreadID: origin.id,
            sourceProjectID: origin.projectID, change: change))
        governanceUndoCount = governanceUndoStore.entries.count
    }

    // Compare just the fields an undo would overwrite, leaving later edits intact.
    private func undoDigest(_ entry: GovernanceUndoEntry) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        func hash<T: Encodable>(_ value: T) throws -> String { StudyCoding.hash(try encoder.encode(value)) }
        switch entry.change {
        case .settings: return try hash(settings)
        case .appearance(let previous):
            var current: [String: Data] = [:]
            for key in previous.keys {
                current[key] = try UserDefaults.standard.object(forKey: key).map {
                    try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0)
                } ?? Data()
            }
            return try hash(current)
        case .preset(let id, _): return try hash(systemPromptPresets.first { $0.id == id })
        case .manual(let id, _): return try hash(operationManual.chapters.first { $0.id == id })
        case .project(let id, let before):
            guard let current = project(id) else { throw ImportFailure("项目已不存在。") }
            if before == nil { return try hash(current) }
            switch entry.action {
            case "upsert_skill", "delete_skill": return try hash(current.skills)
            case "upsert_memory", "delete_memory":
                return try hash(GlobalMemoryPayload(items: current.currentMemoryItems, log: current.memoryLog ?? []))
            default: return try hash([current.name, current.instructions, String(describing: current.isPinned)])
            }
        case .global: return try hash(globalMemoryStore.payload)
        case .metadata(let meta): return try hash(threads.first { $0.id == meta.id }.map(ThreadGovernanceMeta.init))
        case .deleted(let chat, _): return try hash(threads.contains { $0.id == chat.id })
        }
    }

    private func changeGovernance(_ action: String, origin: ChatThread, _ change: GovernanceUndoEntry.Change,
                                  perform: () throws -> Void) throws {
        let previous = governanceUndoStore.entries
        try captureGovernanceSnapshot(action, origin: origin, change: change)
        do { try perform() }
        catch {
            try governanceUndoStore.replace(previous)
            governanceUndoCount = previous.count
            throw error
        }
        var entries = governanceUndoStore.entries
        if let last = entries.last {
            do {
                entries[entries.count - 1].expectedDigest = try undoDigest(last)
                try governanceUndoStore.replace(entries)
            } catch {
                noticeMessage = "修改已保存，但撤回校验未能保存。为保护后续编辑，此次修改不能自动撤回。"
            }
        }
    }

    private func canUndo(_ entry: GovernanceUndoEntry) -> Bool {
        if let projectID = entry.sourceProjectID, project(projectID) == nil || isLocked(projectID) { return false }
        if let source = threads.first(where: { $0.id == entry.sourceThreadID }), isHidden(source) { return false }
        switch entry.change {
        case let .project(id, _): return project(id) != nil && !isLocked(id)
        case let .metadata(meta): return threads.contains { $0.id == meta.id && !isHidden($0) }
        case let .deleted(chat, _): return !isHidden(chat) && (chat.projectID == nil || project(chat.projectID) != nil)
        default: return true
        }
    }

    private func refreshGovernanceUI() {
        StyleAppearance.shared.bump()
        InkAppearance.apply()
        refreshIdleTimerLock()
    }

    @discardableResult
    func undoLastGovernanceChange() -> Bool {
        guard canPersist, !isPreview, let entry = governanceUndoStore.entries.last, canUndo(entry) else {
            errorMessage = "暂无可撤回的修改，或相关项目尚未解锁。"
            return false
        }
        guard let expected = entry.expectedDigest, (try? undoDigest(entry)) == expected else {
            errorMessage = "相关内容后来改过或缺少校验记录，已保留当前内容。"
            return false
        }
        let oldThreads = threads, oldSettings = settings, oldProjects = projects, oldPresets = systemPromptPresets
        do {
            var needsSave = true
            switch entry.change {
            case .settings(let previous):
                settings = previous
            case .appearance(let previous):
                for (key,data) in previous where SermoGovernance.trackedDefaultsKeys.contains(key) {
                    if data.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
                    else { UserDefaults.standard.set(try PropertyListSerialization.propertyList(from: data, format: nil), forKey: key) }
                }
                needsSave = false
            case let .preset(id, preset):
                systemPromptPresets.removeAll { $0.id == id }
                if let preset { systemPromptPresets.append(preset) }
            case let .manual(id, chapter):
                var next = operationManual
                let index = next.chapters.firstIndex { $0.id == id } ?? next.chapters.count
                next.chapters.removeAll { $0.id == id }
                if let chapter { next.chapters.insert(chapter, at: index) }
                guard persistOperationManual(next) else { return false }
                operationManual = next
                needsSave = false
            case let .project(id, previous):
                guard let i = projects.firstIndex(where: { $0.id == id }) else { return false }
                if let previous {
                    switch entry.action {
                    case "upsert_skill", "delete_skill": projects[i].skills = previous.skills
                    case "upsert_memory", "delete_memory":
                        projects[i].memory = previous.memory
                        projects[i].memoryItems = previous.memoryItems
                        projects[i].memoryLog = previous.memoryLog
                        projects[i].memoryUpdatedAt = Date()
                        projects[i].memoryUserEditedAt = Date()
                    default:
                        projects[i].name = previous.name
                        projects[i].instructions = previous.instructions
                        projects[i].isPinned = previous.isPinned
                    }
                } else {
                    guard !threads.contains(where: { $0.projectID == id }), projects[i].documents.isEmpty,
                          projects[i].currentMemoryItems.isEmpty, (projects[i].skills ?? []).isEmpty,
                          !projectLibrary.hasDatabase(for: id) else { throw ImportFailure("项目已有内容，无法撤回创建。") }
                    projects.remove(at: i)
                }
            case .global(let previous):
                try globalMemoryStore.replace(previous)
                needsSave = false
            case .metadata(let meta):
                guard let i = threads.firstIndex(where: { $0.id == meta.id }) else { return false }
                threads[i].title = meta.title
                threads[i].isPinned = meta.pinned
            case let .deleted(thread, index):
                guard !threads.contains(where: { $0.id == thread.id }) else { throw ImportFailure("会话已存在。") }
                threads.insert(thread, at: min(index, threads.count))
            }
            if needsSave && !persistNow(allowShrink: true) {
                threads = oldThreads
                projects = oldProjects
                settings = oldSettings
                systemPromptPresets = oldPresets
                return false
            }
            try governanceUndoStore.pop()
            governanceUndoCount = governanceUndoStore.entries.count
            refreshGovernanceUI()
            return true
        } catch { errorMessage = error.localizedDescription; return false }
    }

    func executeGovernanceTool(_ call: ToolCall, threadID: UUID, answerID: UUID) throws -> String {
        guard let origin = threads.first(where: { $0.id == threadID }), !isHidden(origin),
              origin.messages.last?.id == answerID, !isPureRoleplay(origin),
              permissionPolicy(for: threadID) != .chatOnly, SermoGovernanceTools.names.contains(call.name),
              call.name == "app_diagnose" || SermoGovernance.isEnabled else { throw ToolError.disabledTool(call.name) }
        let args = try call.argumentObject()
        let protectedValues = [apiKey, compatible.activeAPIKey, github.savedToken ?? ""].filter { !$0.isEmpty }
        let action = args["action"] as? String ?? ""
        let invalid = ToolError.invalidArguments("参数不完整、目标不存在或暂不可访问。")
        func clean(_ text: String) -> String {
            var result = text
            for secret in protectedValues {
                result = result.replacingOccurrences(of: secret, with: "[已隐去]")
            }
            return SermoGovernanceTools.redactSecrets(in: result)
        }
        func field(_ key: String) -> String { (args[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func required(_ key: String) throws -> String {
            let value = field(key)
            guard !value.isEmpty, clean(value) == value else { throw invalid }
            return value
        }
        func change(_ entry: GovernanceUndoEntry.Change, _ body: () throws -> Void) throws {
            try changeGovernance(action, origin: origin, entry, perform: body)
        }
        let id = UUID(uuidString: field("id"))
        let success = "修改已保存，可在设置中撤回。"
        let failed = ImportFailure("修改未能保存。")
        if call.name == "app_diagnose" {
            let cfg = settings(for: origin)
            let provider = origin.messages.last?.provider ?? self.provider(for: origin)
            let model = provider == .chatGPT ? cfg.subscriptionModel : provider == .deepSeek ? cfg.model.title : modelTitle(for: provider)
            let effort = provider == .chatGPT ? cfg.selectedSubscriptionEffort.rawValue :
                (provider == .compatible ? compatible.configuration.resolvedReasoningEffort().rawValue : cfg.effort.rawValue)
            let info = Bundle.main.infoDictionary ?? [:]
            let files = (try? FileManager.default.contentsOfDirectory(atPath: workspaceRoot(for: origin.projectID).path).count) ?? 0
            return clean("""
            Sermo \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))
            服务 \(provider.rawValue) 模型 \(model) 推理 \(effort) 上下文 \(origin.messages.last?.modelInputWindow ?? 0)
            云端后台 \(BackgroundExecutionSettings.cloudBackgroundEnabled) 常亮 \(BackgroundExecutionSettings.keepAwakeEnabled)
            工作区根目录 \(files) 项，当前项目记忆 \(project(origin.projectID)?.currentMemoryItems.count ?? 0) 条
            全局记忆 \(globalMemoryStore.payload.items.filter { $0.sourceThreadID.map { visibleSource($0) } ?? true }.count) 条
            \(String((lastConnectionDiagnostic ?? "暂无连接诊断").prefix(2000)))
            """)
        }
        if call.name == "sermo_control" {
            switch action {
            case "get_state":
                let presets = systemPromptPresets.map { "\($0.id) \($0.name)" }.joined(separator: "\n")
                let chapters = operationManual.chapters.map { "\($0.id) \($0.title) \($0.isEnabled)" }.joined(separator: "\n")
                let appearance = SermoGovernance.trackedDefaultsKeys.map { "\($0)=\(UserDefaults.standard.object(forKey: $0) ?? "默认")" }.joined(separator: " ")
                return clean("\(appearance)\n思考 \(settings.thinkingEnabled) 回复建议 \(settings.shouldSuggestReplies) 路由 \(settings.routesTurns) 输出 \(settings.maxOutputTokens) 上下文 \(settings.contextMessageLimit)\n预设\n\(presets)\n手册\n\(chapters)")
            case "list_undo":
                return governanceUndoStore.entries.reversed().filter(canUndo).map { "\($0.date) \($0.action)" }.joined(separator: "\n")
            case "undo_last":
                guard undoLastGovernanceChange() else { throw failed }
                return "已撤回。"
            case "update_appearance":
                var updates: [String: Any] = [:]
                if let mode = AppearanceMode(rawValue: field("appearance")) { updates[AppearanceMode.key] = mode.rawValue }
                if let size = args["reading_size"] as? Double { updates["qingjian.reading.size"] = min(24, max(13, size)) }
                for (key, target) in [
                    ("paper", Personal.paperKey), ("accent", Personal.accentKey),
                    ("text_tone", Personal.textKey), ("spacing", Personal.spacingKey), ("margin", Personal.marginKey)
                ] {
                    let val = field(key)
                    if !val.isEmpty { updates[target] = val }
                }
                for (key, target) in [
                    ("lightweight", Motion.lightweightKey),
                    ("haptics", Haptic.enabledKey),
                    ("keep_awake", BackgroundExecutionSettings.keepAwakeKey),
                    ("cloud_background", BackgroundExecutionSettings.cloudBackgroundKey),
                    ("custom_cloud_background", BackgroundExecutionSettings.customCloudKey)
                ] {
                    if let flag = args[key] as? Bool { updates[target] = flag }
                }
                guard !updates.isEmpty else { throw invalid }
                var before: [String: Data] = [:]
                for key in updates.keys {
                    before[key] = try UserDefaults.standard.object(forKey: key).map {
                        try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0)
                    } ?? Data()
                }
                try change(.appearance(before)) {
                    for (key, value) in updates { UserDefaults.standard.set(value, forKey: key) }
                    refreshGovernanceUI()
                }
            case "update_chat_settings":
                let old = settings
                var next = old
                if let v = args["thinking"] as? Bool { next.thinkingEnabled = v }
                if let v = args["suggestions"] as? Bool { next.replySuggestionsEnabled = v }
                if let v = args["turn_router"] as? Bool { next.turnRouter = v }
                if let v = args["compaction_offer"] as? Bool { next.compactionOffer = v }
                if let v = args["max_output_tokens"] as? Int { next.maxOutputTokens = v }
                if let v = args["context_limit"] as? Int { next.contextMessageLimit = v }
                if let prov = AIProvider(rawValue: field("default_provider")) { next.provider = prov }
                if let ds = DeepSeekModel(rawValue: field("deepseek_model")) { next.model = ds }
                if let eff = ThinkingEffort(rawValue: field("effort")) { next.effort = eff }
                let subModel = field("subscription_model")
                if !subModel.isEmpty { next.subscriptionModelID = subModel }
                if let subEff = SubscriptionEffort(rawValue: field("subscription_effort")) { next.subscriptionEffort = subEff }
                if args["system_prompt"] != nil { next.systemPrompt = try required("system_prompt") }

                var prefUpdates: [String: Any] = [:]
                for (key, target) in [
                    ("cloud_background", BackgroundExecutionSettings.cloudBackgroundKey),
                    ("custom_cloud_background", BackgroundExecutionSettings.customCloudKey),
                    ("keep_awake", BackgroundExecutionSettings.keepAwakeKey),
                    ("lightweight", Motion.lightweightKey),
                    ("haptics", Haptic.enabledKey)
                ] {
                    if let flag = args[key] as? Bool { prefUpdates[target] = flag }
                }
                let settingsChanged = next.validated() != old
                guard settingsChanged || !prefUpdates.isEmpty else { throw invalid }
                if settingsChanged {
                    try change(.settings(old)) {
                        settings = next.validated()
                        guard persistNow() else { settings = old; throw failed }
                    }
                }
                if !prefUpdates.isEmpty {
                    var before: [String: Data] = [:]
                    for key in prefUpdates.keys {
                        before[key] = try UserDefaults.standard.object(forKey: key).map {
                            try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0)
                        } ?? Data()
                    }
                    try change(.appearance(before)) {
                        for (key, value) in prefUpdates { UserDefaults.standard.set(value, forKey: key) }
                        refreshGovernanceUI()
                    }
                }
            case "upsert_prompt_preset", "delete_prompt_preset":
                let old = systemPromptPresets.first { $0.id == id }
                guard old != nil || (field("id").isEmpty && action == "upsert_prompt_preset") else { throw invalid }
                let target = id ?? UUID()
                try change(.preset(target, old)) {
                    if action == "delete_prompt_preset" {
                        guard deleteSystemPromptPreset(target) else { throw failed }
                    } else {
                        let preset = SystemPromptPreset(id: target, name: try required("name"), content: try required("content"))
                        guard upsertSystemPromptPreset(preset) else { throw failed }
                    }
                }
                return success + " \(target)"
            case "upsert_manual_chapter", "toggle_manual_chapter", "delete_manual_chapter":
                let key = field("id").isEmpty ? UUID().uuidString : try required("id")
                let old = operationManual.chapters.first { $0.id == key }
                var next = operationManual
                if action == "delete_manual_chapter" {
                    guard next.deleteCustomChapter(id: key) else { throw invalid }
                } else if action == "toggle_manual_chapter" {
                    guard let v = args["enabled"] as? Bool, next.setEnabled(v, chapterID: key) else { throw invalid }
                } else {
                    var chapter = old ?? OperationManualChapter(id: key, title: "", whenToRead: "", content: "", scope: .custom,
                        isEnabled: true, version: 1, isCustom: true, isUserModified: true, updatedAt: Date())
                    chapter.title = try required("name")
                    chapter.content = try required("content")
                    chapter.whenToRead = field("hint").isEmpty ? chapter.title : try required("hint")
                    try next.saveChapter(chapter, creatingNew: old == nil)
                }
                try change(.manual(key, old)) {
                    guard persistOperationManual(next) else { throw failed }
                    operationManual = next
                }
                return success + " \(key)"
            default: throw invalid
            }
            return success
        }

        if call.name == "sermo_chats" {
            let chats = threads.filter { visibleSource($0.id, target: origin.projectID) }
            if action == "list_recent" || action == "search_chats" {
                let query = action == "search_chats" ? try required("query") : ""
                let found = chats.sorted { $0.updatedAt > $1.updatedAt }.lazy.filter { chat in
                    query.isEmpty || chat.title.localizedCaseInsensitiveContains(query) || chat.messages.contains { $0.content.localizedCaseInsensitiveContains(query) }
                }
                return clean(found.prefix(40).map { "\($0.id) \($0.title) \($0.messages.count) 条" }.joined(separator: "\n"))
            }
            guard let target = UUID(uuidString: field("thread_id")), let chat = chats.first(where: { $0.id == target }),
                  let i = threads.firstIndex(where: { $0.id == target }) else { throw invalid }
            if action == "read_chat" {
                let offset = max(0, args["offset"] as? Int ?? 0)
                if !field("message_id").isEmpty {
                    guard let mid = UUID(uuidString: field("message_id")), let message = chat.messages.first(where: { $0.id == mid }) else { throw invalid }
                    return ReaderPage.slice(clean(message.content), offset: offset, limit: min(24_000, args["limit"] as? Int ?? 24_000))
                }
                let messages = chat.messages.dropFirst(offset).prefix(12)
                let summary = messages.map { "\($0.role.rawValue) message_id=\($0.id) total_chars=\($0.content.count)\n\(String($0.content.prefix(1800)))" }
                return clean(summary.joined(separator: "\n") + "\n继续列消息 offset=\(min(offset, chat.messages.count) + messages.count)，用 message_id 和字符 offset 读取全文。")
            }
            let old = threads
            if action == "update_chat" {
                guard args["title"] != nil || args["pinned"] is Bool else { throw invalid }
                try change(.metadata(ThreadGovernanceMeta(chat))) {
                    if args["title"] != nil { threads[i].title = String(try required("title").prefix(80)) }
                    if let pinned = args["pinned"] as? Bool { threads[i].isPinned = pinned }
                    guard persistNow() else { threads = old; throw failed }
                }
            } else if action == "delete_chat" {
                guard target != threadID, target != activeThreadID, target != compactingThreadID, target != generatingThreadID,
                      target != PendingBackgroundResponseStore.load()?.threadID, chat.parentThreadID == nil,
                      !threads.contains(where: { $0.parentThreadID == target }) else { throw invalid }
                try change(.deleted(chat, i)) {
                    threads.remove(at: i)
                    guard persistNow(allowShrink: true) else { threads = old; throw failed }
                }
            } else { throw invalid }
            return success
        }

        guard call.name == "sermo_projects_and_memory" else { throw invalid }
        if action == "list_projects" {
            return clean(projects.filter { !isLocked($0.id) }.map { "\($0.id) \($0.name)" }.joined(separator: "\n"))
        }
        if action == "create_project" {
            guard projects.count < 200 else { throw invalid }
            var new = ChatProject(name: try required("name"))
            if args["instructions"] != nil { new.instructions = try required("instructions") }
            try new.validate()
            try change(.project(new.id, nil)) {
                projects.insert(new, at: 0)
                guard persistNow() else { projects.removeFirst(); throw failed }
            }
            return success + " \(new.id)"
        }
        let isMemory = ["list_memory", "trace_memory", "upsert_memory", "delete_memory"].contains(action)
        let global = isMemory && field("scope") == "global"
        let projectID = field("project_id").isEmpty ? origin.projectID : UUID(uuidString: field("project_id"))
        let target = global ? nil : project(projectID)
        guard global || (target != nil && target.map { !isLocked($0.id) } == true) else { throw invalid }
        var next = target
        if isMemory {
            guard ["global", "project"].contains(field("scope")), origin.keepsOutOfMemory != true else { throw invalid }
            let items = global ? globalMemoryStore.payload.items : target?.currentMemoryItems ?? []
            let log = global ? globalMemoryStore.payload.log : target?.memoryLog ?? []
            let destination = target?.id
            guard visibleSource(threadID, target: destination),
                  target?.isLocked != true || origin.projectID == destination else { throw invalid }
            let visible = items.filter { visibleMemory($0, in: destination) }
            if action == "list_memory" {
                return clean(visible.map { "\($0.id) \($0.text)" }.joined(separator: "\n"))
            }
            if action == "trace_memory" {
                guard let id else { throw invalid }
                let history = log.filter { change in
                    (change.before?.id == id || change.after?.id == id) && (change.threadID.map { visibleSource($0, target: destination) } ?? true) &&
                    (change.before?.sourceThreadID.map { visibleSource($0, target: destination) } ?? true) && (change.after?.sourceThreadID.map { visibleSource($0, target: destination) } ?? true)
                }
                return clean(history.map { change in
                    let item = change.after ?? change.before
                    return "\(change.kind.rawValue) \(change.at) \(item?.text ?? "") 来源 \(item?.sourceThreadID?.uuidString ?? "") \(item?.sourceQuote ?? "")"
                }.joined(separator: "\n"))
            }
            guard field("id").isEmpty || visible.contains(where: { $0.id == id }) else { throw invalid }
            let op: ProjectMemoryOp
            if action == "delete_memory" {
                guard let id else { throw invalid }
                op = .delete(id: id)
            } else {
                let value = try required("content")
                let quote = try required("source_quote")
                guard origin.messages.contains(where: { $0.role == .user && PendingDocumentCodec.extractEditableUserText($0.content).contains(quote) }) else { throw invalid }
                op = id.map { .update(id: $0, text: value, quote: quote, expires: nil) } ?? .add(text: value, quote: quote, expires: nil)
            }
            let result = ProjectMemoryBook.apply([op], to: items, threadID: threadID)
            guard !result.changes.isEmpty else { throw invalid }
            if global {
                let payload = GlobalMemoryPayload(items: result.items, log: Array((log + result.changes).suffix(ProjectMemoryChange.logLimit)))
                try change(.global(globalMemoryStore.payload)) { try globalMemoryStore.replace(payload) }
                return success
            }
            next?.recordMemory(result.items, changes: result.changes)
            next?.memoryUserEditedAt = Date()
        }
        guard var updated = next, var previous = target else { throw invalid }
        previous.documents = []
        switch action {
        case "read_project":
            let skills = (updated.skills ?? []).map { "\($0.id) \($0.name) \($0.whenToUse) \($0.body)" }.joined(separator: "\n")
            return clean("\(updated.id) \(updated.name)\n\(updated.instructions)\n\(skills)")
        case "update_project":
            if args["name"] != nil { updated.name = try required("name") }
            if args["instructions"] != nil { updated.instructions = try required("instructions") }
            if let pinned = args["pinned"] as? Bool { updated.isPinned = pinned }
        case "upsert_skill", "delete_skill":
            var skills = updated.skills ?? []
            guard field("id").isEmpty || skills.contains(where: { $0.id == id }) else { throw invalid }
            skills.removeAll { $0.id == id }
            if action == "upsert_skill" {
                let skill = ProjectSkill(id: id ?? UUID(), name: try required("name"), whenToUse: try required("hint"), body: try required("content"))
                guard skill.isValid, !skills.contains(where: { $0.name == skill.name }) else { throw invalid }
                skills.append(skill)
            } else if id == nil { throw invalid }
            updated.skills = skills
        case "upsert_memory", "delete_memory": break
        default: throw invalid
        }
        try updated.validate()
        try change(.project(previous.id, previous)) {
            guard updateProject(updated) else { throw failed }
        }
        return success
    }
}
