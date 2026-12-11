import Foundation
import Combine
import UIKit

@MainActor
final class AppStore: ObservableObject {
    @Published var threads: [ChatThread] = []
    @Published var activeThreadID: UUID?
    @Published var settings = AppSettings()
    @Published private(set) var apiKey = ""
    @Published var generatingThreadID: UUID?
    let fileWork = FileWorkDisplay()
    let progressTracker = StreamProgressTracker()
    var generationProgress: ChatStreamProgress? {
        get { progressTracker.progress }
        set { progressTracker.progress = newValue }
    }
    var lastConnectionDiagnostic: String? {
        get { progressTracker.lastDiagnostic }
        set { progressTracker.lastDiagnostic = newValue }
    }
    private var lastDraftCheckpoint = Date.distantPast
    @Published var errorMessage: String?
    @Published var noticeMessage: String?
    @Published var webSearchEnabled = false
    @Published var imageGenerationEnabled = false
    @Published private(set) var generatedImages: [UUID: [URL]] = [:]
    @Published private(set) var webRoutingRevision = 0
    @Published private(set) var searchingThreadID: UUID?
    @Published private(set) var canPersist = true
    private var persistence: AppPersistence?
    var generationTask: Task<Void, Never>?
    var activeRemoteResponse: PendingBackgroundResponse?
    var toolRoundState = ToolRoundState()

    private func checkpointTools(for answerID: UUID) throws {
        guard var pending = activeRemoteResponse, pending.messageID == answerID else { return }
        pending.roundState = toolRoundState
        guard PendingBackgroundResponseStore.save(pending) else { throw ImportFailure("无法保存工具进度，已暂停。") }
        activeRemoteResponse = pending
    }
    var backgroundRecoveryTask: Task<Void, Never>?
    var activeFileJobKeepsAwakeCount = 0
    let governanceUndoStore = GovernanceUndoStore()
    let globalMemoryStore = GlobalMemoryStore()
    @Published var governanceUndoCount = 0
    var pendingRenderedPageImages: [String] = []
    private var roundPrefixBytes = (content: 0, reasoning: 0)
    private var explicitStopRequested = false
    var countedUsageBeforeContinuation: TokenUsage?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var lastSave = Date.distantPast
    private var draftSaveTask: Task<Void, Never>?
    private var translationTask: Task<Void, Never>?
    private var suggestionTask: Task<Void, Never>?
    private var suggestionRequestID: UUID?
    @Published private(set) var suggestingThreadID: UUID?
    @Published private(set) var suggestingMessageID: UUID?
    @Published private(set) var suggestionIssue: (threadID: UUID, messageID: UUID, text: String)?
    // Streamed text waits here between screen updates; see receive(_:threadID:messageID:).
    private var pendingContent = ""
    private var pendingReasoning = ""
    private var studyOutputGuard = StudyOutputGuard()
    private var pendingTarget: (threadID: UUID, messageID: UUID)?
    private var flushTask: Task<Void, Never>?
    // The answer being written lives here, so only the bubble showing it redraws at
    // screen speed. `threads` gets a copy about once a second and the final text at the end.
    let live = LiveStream()
    @Published private(set) var translatingThreadID: UUID?
    @Published private(set) var translatingMessageID: UUID?
    @Published private(set) var translationIssue: (threadID: UUID, messageID: UUID, text: String)?
    @Published var projects: [ChatProject] = []
    @Published var systemPromptPresets: [SystemPromptPreset] = []
    @Published var operationManual: OperationManualBook = .defaultBook()
    private var manualStore: OperationManualStore?
    @Published private(set) var usage = UsageLedger()
    // Locked projects opened with Face ID in this session; cleared when the app leaves the foreground.
    @Published private(set) var unlockedProjectIDs: Set<UUID> = []
    @Published private(set) var balanceText: String?
    private var balanceCheckedAt = Date.distantPast
    let isPreview: Bool
    let subscription = SubscriptionStore()
    let speech = OpenAISpeech()
    let colab = ColabStore()
    let compatible = CompatibleEndpointStore()
    @Published var incomingChatFileURL: URL?
    @Published var incomingChatImageURL: URL?
    @Published var incomingChatPrefillText: String?
    @Published var pendingShareIntake: ShareIntakeItem?
    private var queuedShareIntakes: [ShareIntakeItem] = []
    private let shareInboxQueue = ShareInboxQueue()
    private var colabObserver: AnyCancellable?
    private var compatibleObserver: AnyCancellable?
    let agentRunStore = AgentRunStore()
    let sessionAgentPrefs = SessionAgentPreferencesStore()
    let projectLibrary = ProjectLibraryStore()
    let deliverables = ProjectDeliverableStore()
    /// 1.48: files downloaded or made by the file tools, shown as cards under their answers.
    let savedFileLedger = SavedFileLedger()
    let sandboxVerifier = SandboxedJSAndWebVerifier()
    private let visionCache = VisionDescriptionCache()
    @Published private(set) var agentRunRevision = 0
    @Published private(set) var workspaceRevision = 0
    @Published private(set) var isAgentPaused = false
    private var agentPauseContinuation: CheckedContinuation<Void, Never>?
    private var pendingSteeringNotes: [String] = []
    let drive = GoogleDriveStore()
    let github = GitHubClient()
    // The profile name, for {{名字}} in prompts; ContentView keeps it current.
    var userName = ""
    // A Drive write waiting for the user's OK; the tool loop resumes when it is answered.
    @Published private(set) var pendingApproval: ToolApproval?
    private var approvalContinuation: CheckedContinuation<Bool, Never>?
    // Daily backup into a folder the user picked (iCloud Drive, Google Drive, …).
    @Published private(set) var backupFolderName: String? = BackupFolder.folderName
    @Published private(set) var lastAutoBackup: Date? = BackupFolder.lastBackup
    @Published private(set) var backupIssue: String?
    private var backupRunning = false
    private var subscriptionObserver: AnyCancellable?
    @Published private(set) var memorizingProjectID: UUID?
    // 1.46: one quiet line above the composer, like Claude's 「记忆已更新。查看记忆 ×」.
    @Published var composerNotice: ComposerNotice?
    // Message counts at which you said no to compacting a chat; asked again 40 messages later.
    var compactionOfferDeclined: [UUID: Int] = [:]
    @Published private(set) var compactingThreadID: UUID?
    private var memoryTask: Task<Void, Never>?
    private var studyMemory: StudyMemoryStore?
    private var installedStudySubjects: [StudySubject] = []
    @Published private(set) var studyRevision = 0 { didSet { studyCloud.changed() } }
    @Published var studyIssue: String?
    let studyCloud = StudyBackupController()
    private var studyCloudObserver: AnyCancellable?
    let driveFullBackup = DriveFullBackupController()
    private var driveFullBackupObserver: AnyCancellable?
    @Published private(set) var restoringStudyBackup = false
    @Published var unifiedRestorePreview: UnifiedRestorePreview?
    @Published private(set) var unifiedBackupBusy = false
    var canRestoreStudyBackup: Bool { canPersist && !isGenerating && !isTranslating && memorizingProjectID == nil && !restoringStudyBackup && !unifiedBackupBusy }
    func notifyStudyBackup(_ text: String) { noticeMessage = text }
    static func studyDatabaseURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("QingJian/Study/learning.sqlite")
    }
    static func studyRecoveryDirectory() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("QingJian/StudyRecovery", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: root.path)
        return root
    }
    func studyBackupCapture() throws -> (AppSnapshot, StudyMemoryArchive) {
        guard canPersist, let studyMemory else { throw StudyMemoryError.unavailable }
        return (snapshot, try studyMemory.exportAllStudyData())
    }
    func restoreStudyBackup(_ backup: StudyBackupPayload) throws {
        guard canRestoreStudyBackup, let persistence, let studyMemory else { throw StudyBackupError.unavailable }
        restoringStudyBackup = true; defer { restoringStudyBackup = false }
        let recovery = try Self.studyRecoveryDirectory()
        do {
            let restored = try StudyRestoreEngine.restore(backup, current: snapshot, store: studyMemory,
                imagesDirectory: ImageStore.directory(), recoveryDirectory: recovery, saveSnapshot: { try persistence.save($0) })
            projects = restored.snapshot.projects ?? []; threads = restored.snapshot.threads
            for index in projects.indices { _ = projects[index].migrateMemoryIfNeeded() }
            activeThreadID = restored.snapshot.activeThreadID; installedStudySubjects = restored.snapshot.installedStudySubjects ?? []
            unlockedProjectIDs.subtract(backup.projectIDs); ImageStore.clearThumbnails(); studyRevision += 1
            noticeMessage = restored.missingPreviousImages.isEmpty ? "学习备份已恢复；恢复前本机版本已另存。" : "学习备份已恢复。恢复前有\(restored.missingPreviousImages.count)张图片已缺失，其余记录和可读取图片已保留。"
            if !backup.isComplete { noticeMessage = "已恢复记录及包内图片；本保底包有\(backup.omittedImages?.count ?? 0)张图片未包含。本机已有原图可沿用，缺失照片不能凭记录恢复。" }
        } catch {
            if FileManager.default.fileExists(atPath: recovery.appendingPathComponent("restore-active.json").path) {
                canPersist = false; errorMessage = "恢复中断且回退尚未完成，请重新打开App恢复，原快照仍保留。"
            }
            throw error
        }
    }
    private func removeStudySafeImages(_ names: [String]) {
        guard let studyMemory else { return }
        do {
            let refs = try StudyBackupCodec.imageReferences(snapshot: snapshot, learning: studyMemory.exportAllStudyData())
            ImageStore.remove(names.filter { !refs.contains($0) })
        } catch { studyIssue = "图片出处暂时无法核对，已保留图片文件。" }
    }

    private var hasExistingLocalStoreFile = false

    private func initializeStudyMemory(persistIfSeeded: Bool = true) {
        guard canPersist else { return }
        let oldProjects = projects, oldThreads = threads, oldInstalled = installedStudySubjects
        do {
            let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("QingJian/Study", isDirectory: true)
            studyMemory = try StudyMemoryStore(url: root.appendingPathComponent("learning.sqlite"))
            try StudyProjects.seed(projects: &projects, installed: &installedStudySubjects)
            ChatModelSelection.migrate(&threads, projects: oldProjects, settings: settings)
            if persistIfSeeded && (projects != oldProjects || threads != oldThreads || installedStudySubjects != oldInstalled) {
                guard persistNow() else { throw StudyMemoryError.unavailable }
            }
        } catch {
            projects = oldProjects; threads = oldThreads; installedStudySubjects = oldInstalled
            studyIssue = error.localizedDescription
        }
    }
    private func updateChatModel(_ change: (inout ChatModelSelection) -> Void) {
        guard canPersist, !isGenerating, let index = threads.firstIndex(where: { $0.id == activeThreadID }), !isHidden(threads[index]) else { return }
        let previous = threads[index].modelSelection
        let previousSettings = settings
        var selection = previous ?? ChatModelSelection(settings: settings, project: activeProject)
        change(&selection)
        threads[index].modelSelection = selection
        if threads[index].projectID == nil {
            settings = selection.applying(to: settings).validated()
        }
        if !persistNow() {
            threads[index].modelSelection = previous
            settings = previousSettings
        }
    }
    private func studyScope(for thread: ChatThread) throws -> StudyScope {
        guard !isHidden(thread), let project = project(thread.projectID), let subject = project.studySubject else {
            throw StudyMemoryError.invalid("请在已解锁的学习项目中操作记忆。")
        }
        return StudyScope(projectID: project.id, threadID: thread.id, subject: subject)
    }
    private func studyStore(for projectID: UUID) throws -> StudyMemoryStore {
        guard project(projectID)?.studySubject != nil, !isLocked(projectID), let studyMemory else {
            throw StudyMemoryError.unavailable
        }
        return studyMemory
    }
    func studyRecords(for projectID: UUID) throws -> [StudyMemoryRecord] { try studyStore(for: projectID).records(projectID: projectID) }
    func studyEvents(for projectID: UUID) throws -> [StudyMemoryEvent] { try studyStore(for: projectID).events(projectID: projectID) }
    func studyPending(for projectID: UUID) throws -> [StudyPendingOperation] { try studyStore(for: projectID).pending(projectID: projectID) }
    func studyContext(for thread: ChatThread) throws -> String {
        let scope = try studyScope(for: thread)
        return try StudyToolExecutor(store: studyStore(for: scope.projectID), scope: scope,
            documents: project(scope.projectID)?.documents ?? []).context(query: thread.messages.last(where: { $0.role == .user })?.content ?? "")
    }
    private func performStudyAction(_ action: StudyToolAction, threadID: UUID, answerID: UUID) throws -> String {
        guard canPersist, let thread = threads.first(where: { $0.id == threadID }),
              thread.messages.last?.id == answerID,
              let sourceMessage = thread.messages.last(where: { $0.role == .user }) else { throw StudyMemoryError.unavailable }
        let scope = try studyScope(for: thread)
        let executor = StudyToolExecutor(store: try studyStore(for: scope.projectID), scope: scope,
            documents: project(scope.projectID)?.documents ?? [])
        defer { studyRevision += 1 }
        let result = try executor.perform(action, sourceMessage: sourceMessage)
        studyOutputGuard.observeTool(name: action.name, result: result, projectID: scope.projectID)
        studyIssue = nil
        return result
    }
    func saveStudyRecord(projectID: UUID, record: StudyMemoryRecord?, category: String, text: String,
                         operationID: String, sourceThreadID: UUID, deleting: Bool = false) -> Bool {
        guard canPersist, let subject = project(projectID)?.studySubject else { return false }
        let threadID = sourceThreadID
        let scope = StudyScope(projectID: projectID, threadID: threadID, subject: subject)
        let source = StudySource(kind: .manual, threadID: threadID, messageID: nil, text: text, quote: text)
        let command = StudyMemoryCommand(action: deleting ? .forget : record == nil ? .remember : .correct,
            recordID: record?.id, expectedRevision: record?.revision, category: category, text: text, source: source)
        defer { studyRevision += 1 }
        do {
            _ = try studyStore(for: projectID).apply(command, scope: scope, operationID: operationID)
            studyIssue = nil; return true
        } catch { studyIssue = error.localizedDescription; return false }
    }
    func undoStudyEvent(_ event: StudyMemoryEvent) {
        guard canPersist else { return }
        defer { studyRevision += 1 }
        do {
            _ = try studyStore(for: event.projectID).undo(projectID: event.projectID, eventID: event.id, expectedRevision: event.after.revision)
            studyIssue = nil
        } catch { studyIssue = error.localizedDescription }
    }
    func retryStudyOperation(_ pending: StudyPendingOperation) {
        guard canPersist else { return }
        defer { studyRevision += 1 }
        do {
            let memory = try studyStore(for: pending.scopeProject)
            if pending.command.source.kind != .manual {
                guard let thread = threads.first(where: { $0.id == pending.scopeThread && $0.projectID == pending.scopeProject }),
                      thread.messages.contains(where: { $0.id == pending.command.source.messageID && $0.role == .user && $0.content == pending.command.source.text && (pending.command.source.attachmentIDs == nil || pending.command.source.attachmentIDs == $0.images) }) else {
                    throw StudyMemoryError.invalid("原消息已修改或移走，请取消这项待处理操作，按新原话重新记录。")
                }
            }
            _ = try memory.apply(pending.command, scope: StudyScope(projectID: pending.scopeProject, threadID: pending.scopeThread, subject: pending.subject), operationID: pending.id)
            studyIssue = nil
        } catch { studyIssue = error.localizedDescription }
    }
    func discardStudyOperation(_ pending: StudyPendingOperation) {
        _ = discardStudyOperation(projectID: pending.scopeProject, operationID: pending.id)
    }
    func discardStudyOperation(projectID: UUID, operationID: String) -> Bool {
        guard canPersist else { return false }
        defer { studyRevision += 1 }
        do { try studyStore(for: projectID).discardPending(projectID: projectID, operationID: operationID); return true }
        catch { studyIssue = error.localizedDescription; return false }
    }
    func exportStudyMemory(projectID: UUID) -> URL? {
        do {
            let archive = try studyStore(for: projectID).export(projectIDs: [projectID])
            var selected = snapshot
            selected.projects = projects.filter { $0.id == projectID }
            selected.threads = threads.filter { $0.projectID == projectID }
            selected.usage = nil; selected.systemPromptPresets = nil
            let images = try ImageStore.directory()
            let captured = try StudyBackupCodec.captureResilient(snapshot: selected, learning: archive, deviceID: "manual-project-export",
                imageSize: { name in try images.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 },
                imageLoader: { name in try Data(contentsOf: images.appendingPathComponent(name)) })
            let (data, backup) = try StudyBackupCodec.encodeResilient(captured)
            let label = backup.isComplete ? "完整" : "记录保底-缺\(backup.omittedImages?.count ?? 0)图"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Sermo学习备份-\(label)-\(projectID.uuidString)-\(UUID().uuidString.prefix(8)).json")
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            if !backup.isComplete { noticeMessage = "已导出记录保底包，\(backup.omittedImages?.count ?? 0)张图片未包含，原文件仍保留本机。" }
            return url
        } catch { studyIssue = error.localizedDescription; return nil }
    }
    func importStudyVocabulary(projectID: UUID, url: URL) async -> Bool {
        guard canPersist, project(projectID)?.studySubject == .english else { return false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let pack = try await Task.detached(priority: .userInitiated) {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 32 * 1024 * 1024 else { throw StudyMemoryError.invalid("请选择 32 MB 以内的词库 JSON。") }
                return try StudyWordPack.decode(Data(contentsOf: url))
            }.value
            let count = try studyStore(for: projectID).importWords(pack, projectID: projectID)
            studyIssue = nil; studyRevision += 1
            noticeMessage = "词库现有 \(count) 个词，已有词条的复习进度保留。"
            return true
        } catch { studyIssue = error.localizedDescription; return false }
    }
    func studyVocabularyCount(projectID: UUID) throws -> Int { try studyStore(for: projectID).wordPack(projectID: projectID)?.cards.count ?? 0 }
    func studyWordSummary(projectID: UUID) throws -> StudyWordPracticeSummary { try studyStore(for: projectID).wordPracticeSummary(projectID: projectID) }
    func studyReadingCount(projectID: UUID) throws -> Int { try studyStore(for: projectID).readingCatalog(projectID: projectID).count }
    func studyReadingAnsweredCount(projectID: UUID) throws -> Int {
        try studyStore(for: projectID).readingAnswers(projectID: projectID).filter { !$0.skipped && $0.choice != nil }.count
    }
    func studyTopics(projectID: UUID) throws -> [StudyTopic] { try studyStore(for: projectID).studyTopics(projectID: projectID) }
    func studyPractices(projectID: UUID) throws -> [StudyPractice] { try studyStore(for: projectID).studyPractices(projectID: projectID) }
    func historyPack(projectID: UUID, kind: String) throws -> StudyHistoryPack? { try studyStore(for: projectID).studyHistoryPack(projectID: projectID, kind: kind) }
    func temporaryHistoryMap(projectID: UUID) throws -> StudyTemporaryMap? { try studyStore(for: projectID).temporaryHistoryMap(projectID: projectID) }
    func importTemporaryHistoryMap(projectID: UUID, url: URL) async -> Bool {
        guard canPersist, project(projectID)?.studySubject == .history else { return false }
        let access = url.startAccessingSecurityScopedResource(); defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let map = try await Task.detached(priority: .userInitiated) {
                guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 8 * 1024 * 1024 else { throw StudyMemoryError.invalid("临时地图超过8MB。") }
                return try StudyTemporaryMap.decode(Data(contentsOf: url))
            }.value
            try studyStore(for: projectID).importTemporaryHistoryMap(map, scope: .init(projectID: projectID, threadID: UUID(), subject: .history))
            studyIssue = nil; studyRevision += 1; noticeMessage = "已导入\(map.entries.count)项临时地图，全部保留“网络整理、待核”标记。"; return true
        } catch { studyIssue = error.localizedDescription; return false }
    }
    func previewHistoryPack(url: URL) async throws -> StudyHistoryPack {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try await Task.detached(priority: .userInitiated) {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 16 * 1024 * 1024 else { throw StudyMemoryError.invalid("请选择16MB以内的历史资料。") }
            return try StudyHistoryPack.decode(Data(contentsOf: url))
        }.value
    }
    func importHistoryPack(projectID: UUID, pack: StudyHistoryPack, confirmed: Bool) -> Bool {
        guard canPersist, let subject = project(projectID)?.studySubject else { return false }
        do {
            let data = pack.kind == "outline" ? StudyHistoryPack(schema: pack.schema, kind: pack.kind, source: pack.source, verification: "用户核对后导入", entries: pack.entries) : pack
            try studyStore(for: projectID).importStudyHistory(data, scope: .init(projectID: projectID, threadID: UUID(), subject: subject), userConfirmedOutline: confirmed)
            studyIssue = nil; studyRevision += 1; return true
        } catch { studyIssue = error.localizedDescription; return false }
    }
    func studyReview(projectID: UUID, kind: String, generate: Bool = false) throws -> StudyReviewPresentation {
        guard let project = project(projectID), let subject = project.studySubject else { throw StudyMemoryError.unavailable }
        let memory = try studyStore(for: projectID)
        let scope = StudyScope(projectID: projectID, threadID: UUID(), subject: subject)
        if kind == "voice" {
            return .init(title: "今日语音复习提示词", text: try memory.voiceReview(scope: scope, instructions: project.instructions), kind: kind, current: true)
        }
        guard !generate || canPersist else { throw StudyMemoryError.unavailable }
        let result = try memory.weeklyReport(scope: scope, weeksAgo: 0, generate: generate)
        if generate { studyRevision += 1 }
        return .init(title: "本周学习周报", text: result.message + "\n\n" + (result.report?.text ?? "还没有周报，点“生成周报”即可根据已有记录整理。"), kind: "weekly", current: result.confirmsCurrentReport)
    }
    func importStudyReadings(projectID: UUID, url: URL) async -> Bool {
        guard canPersist, project(projectID)?.studySubject == .english else { return false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let pack = try await Task.detached(priority: .userInitiated) {
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 32 * 1024 * 1024 else { throw StudyMemoryError.invalid("请选择 32 MB 以内的阅读 JSON。") }
                return try StudyReadingPack.decode(Data(contentsOf: url))
            }.value
            let count = try studyStore(for: projectID).importReadings(pack, projectID: projectID)
            studyIssue = nil; studyRevision += 1
            noticeMessage = "已有 \(count) 篇阅读。在聊天里说年份和 Text 编号即可开始，原进度保留。"
            return true
        } catch { studyIssue = error.localizedDescription; return false }
    }

    var isGenerating: Bool { generatingThreadID != nil }
    func isGenerating(in threadID: UUID?) -> Bool {
        guard let threadID else { return false }
        return generatingThreadID == threadID
    }
    func permissionPolicy(for threadID: UUID?) -> ToolPermissionPolicy {
        _ = agentRunRevision
        return sessionAgentPrefs.preferences(for: threadID).permissionPolicy
    }
    func setPermissionPolicy(_ policy: ToolPermissionPolicy, for threadID: UUID) {
        sessionAgentPrefs.update(for: threadID) { $0.permissionPolicy = policy }
        if policy == .chatOnly && activeThreadID == threadID {
            webSearchEnabled = false
        }
        agentRunRevision += 1
    }
    func isResearchModeEnabled(for threadID: UUID?) -> Bool {
        _ = agentRunRevision
        return sessionAgentPrefs.preferences(for: threadID).researchMode
    }
    func setResearchMode(_ enabled: Bool, for threadID: UUID) {
        sessionAgentPrefs.update(for: threadID) { $0.researchMode = enabled }
        agentRunRevision += 1
    }
    func effectiveDriveTools(for thread: ChatThread?) -> Bool {
        _ = agentRunRevision
        guard let thread else { return drive.connected }
        if let proj = project(thread.projectID) {
            return proj.driveTools ?? drive.connected
        }
        return sessionAgentPrefs.preferences(for: thread.id).driveEnabled ?? drive.connected
    }
    func effectiveGitHubTools(for thread: ChatThread?) -> Bool {
        _ = agentRunRevision
        guard let thread else { return github.connected }
        if let proj = project(thread.projectID) {
            return proj.githubTools ?? github.connected
        }
        return sessionAgentPrefs.preferences(for: thread.id).githubEnabled ?? github.connected
    }
    func effectiveWebTools(for thread: ChatThread?) -> Bool {
        _ = agentRunRevision
        guard let thread else { return true }
        if let proj = project(thread.projectID) {
            return proj.webTools ?? true
        }
        return sessionAgentPrefs.preferences(for: thread.id).webEnabled ?? true
    }
    func setConnectorEnabled(kind: String, enabled: Bool, for threadID: UUID) {
        guard let thread = threads.first(where: { $0.id == threadID }) else { return }
        if let projID = thread.projectID, var proj = project(projID) {
            switch kind {
            case "drive": proj.driveTools = enabled
            case "github": proj.githubTools = enabled
            case "web": proj.webTools = enabled
            default: break
            }
            _ = updateProject(proj)
        } else {
            sessionAgentPrefs.update(for: threadID) { prefs in
                switch kind {
                case "drive": prefs.driveEnabled = enabled
                case "github": prefs.githubEnabled = enabled
                case "web": prefs.webEnabled = enabled
                default: break
                }
            }
        }
        agentRunRevision += 1
    }

    // MARK: Project Literature Library & Deliverable Studio (Module 4)

    func libraryDocuments(for projectID: UUID) -> [ProjectLibraryDocument] {
        _ = workspaceRevision
        guard !isLocked(projectID) else { return [] }
        return (try? projectLibrary.listDocuments(projectID: projectID)) ?? []
    }

    func importLibraryDocument(projectID: UUID, url: URL) async throws -> (doc: ProjectLibraryDocument, warnings: [String]) {
        guard !isLocked(projectID), canPersist, project(projectID) != nil else {
            throw ProjectLibraryError.unavailable("项目已上锁或暂时不可修改")
        }
        let ext = url.pathExtension.lowercased()
        let imported = try await DocumentTextImporter.load(
            url,
            maxCharacters: ProjectLibraryStore.maxLibraryCharactersPerDocument,
            apiKey: apiKey
        )
        try Task.checkCancellation()
        let library = self.projectLibrary
        let doc = try await Task.detached(priority: .userInitiated) {
            try library.ingestDocument(
                projectID: projectID,
                name: imported.name,
                fileExtension: ext,
                text: imported.text
            )
        }.value
        workspaceRevision += 1
        return (doc, imported.warnings)
    }

    /// 1.46: one way to add a file. Short files (all of them together up to
    /// `ChatProject.wholeDocumentBudget` characters) go with every message; anything longer goes to
    /// the on-demand library, where the router looks things up when a question needs them.
    func importProjectFile(projectID: UUID, url: URL) async throws -> (name: String, characters: Int, wholeEveryTime: Bool) {
        guard !isLocked(projectID), canPersist, project(projectID) != nil else {
            throw ProjectLibraryError.unavailable("项目已上锁或暂时不可修改")
        }
        let ext = url.pathExtension.lowercased()
        let imported = try await DocumentTextImporter.load(url, maxCharacters: ProjectLibraryStore.maxLibraryCharactersPerDocument,
                                                           apiKey: apiKey)
        try Task.checkCancellation()
        if var latest = project(projectID), latest.studySubject == nil,
           latest.documents.count < 50,
           latest.includedCharacters + imported.text.count <= ChatProject.wholeDocumentBudget {
            var doc = ProjectDocument(name: String(imported.name.prefix(200)), text: imported.text)
            doc.isIncluded = true
            latest.documents.append(doc)
            if updateProject(latest) { return (doc.name, imported.text.count, true) }
        }
        let library = self.projectLibrary
        let doc = try await Task.detached(priority: .userInitiated) {
            try library.ingestDocument(projectID: projectID, name: imported.name, fileExtension: ext, text: imported.text)
        }.value
        workspaceRevision += 1
        return (doc.name, doc.characterCount, false)
    }

    // MARK: 固定做法 (1.46)

    @discardableResult
    func saveSkill(_ skill: ProjectSkill, in projectID: UUID) -> Bool {
        guard var latest = project(projectID), skill.isValid else { return false }
        var list = latest.skills ?? []
        if let index = list.firstIndex(where: { $0.id == skill.id }) {
            list[index] = skill
        } else {
            guard list.count < ProjectSkill.countLimit else {
                errorMessage = "一个项目最多保存 \(ProjectSkill.countLimit) 个固定做法。"
                return false
            }
            list.append(skill)
        }
        guard Set(list.map { $0.name.lowercased() }).count == list.count else {
            errorMessage = "已经有一个叫「\(skill.name)」的固定做法了，换个名字吧。"
            return false
        }
        var saved = skill
        saved.updatedAt = Date()
        if let index = list.firstIndex(where: { $0.id == skill.id }) { list[index] = saved }
        latest.skills = list
        return updateProject(latest)
    }

    func deleteSkill(_ skillID: UUID, in projectID: UUID) {
        guard var latest = project(projectID) else { return }
        latest.skills?.removeAll { $0.id == skillID }
        if latest.skills?.isEmpty == true { latest.skills = nil }
        _ = updateProject(latest)
    }

    func importLibraryText(projectID: UUID, name: String, text: String) throws -> ProjectLibraryDocument {
        guard !isLocked(projectID), canPersist, project(projectID) != nil else {
            throw ProjectLibraryError.unavailable("项目已上锁或暂时不可修改")
        }
        let doc = try projectLibrary.ingestDocument(projectID: projectID, name: name, fileExtension: "txt", text: text)
        workspaceRevision += 1
        return doc
    }

    func deleteLibraryDocument(projectID: UUID, documentID: String) {
        guard !isLocked(projectID) else { return }
        try? projectLibrary.deleteDocument(projectID: projectID, documentID: documentID)
        workspaceRevision += 1
    }

    func searchLibraryDocuments(projectID: UUID, query: String, limit: Int = 10) -> [ProjectLibraryHit] {
        guard !isLocked(projectID) else { return [] }
        return (try? projectLibrary.search(projectID: projectID, query: query, limit: limit)) ?? []
    }

    func canAccessDeliverable(_ item: ProjectDeliverable, workspaceProjectID: UUID? = nil) -> Bool {
        if let id = workspaceProjectID {
            return project(id) != nil && !isLocked(id) && item.belongs(to: id, thread: nil)
        }
        guard let thread = activeThread, !isHidden(thread),
              item.belongs(to: thread.projectID, thread: thread.id) else { return false }
        return thread.projectID == nil || project(thread.projectID) != nil
    }

    func deliverables(forMessage messageID: UUID) -> [ProjectDeliverable] {
        _ = workspaceRevision
        return deliverables.deliverables(forMessage: messageID).filter { canAccessDeliverable($0) }
    }

    func savedFiles(forMessage messageID: UUID) -> [SavedFile] {
        _ = workspaceRevision
        return savedFileLedger.files(forMessage: messageID).filter(canOpenSavedFile)
    }

    func canOpenSavedFile(_ file: SavedFile) -> Bool {
        guard let thread = activeThread, thread.id == file.threadID, !isHidden(thread) else { return false }
        return file.workspaceProjectID == thread.projectID || (file.workspaceProjectID == nil && project(thread.projectID)?.isLocked != true)
    }

    func workspaceDeliverables(projectID: UUID?, threadID: UUID?) -> [ProjectDeliverable] {
        _ = workspaceRevision
        if let projectID, isLocked(projectID) { return [] }
        return deliverables.latestDeliverablesByGroup(projectID: projectID, threadID: threadID)
    }

    func deliverableVersions(inGroup groupID: UUID, workspaceProjectID: UUID? = nil) -> [ProjectDeliverable] {
        _ = workspaceRevision
        return deliverables.versions(inGroup: groupID).filter { canAccessDeliverable($0, workspaceProjectID: workspaceProjectID) }
    }

    func deleteDeliverable(_ id: UUID, workspaceProjectID: UUID? = nil) {
        guard let item = deliverables.deliverable(by: id), canAccessDeliverable(item, workspaceProjectID: workspaceProjectID) else { return }
        deliverables.deleteDeliverable(id)
        workspaceRevision += 1
    }

    func deliverableTextContent(for item: ProjectDeliverable, workspaceProjectID: UUID? = nil) -> String {
        guard canAccessDeliverable(item, workspaceProjectID: workspaceProjectID) else { return "" }
        let url = deliverables.fileURL(for: item)
        if let data = try? Data(contentsOf: url), let decoded = String(data: data, encoding: .utf8), !decoded.isEmpty {
            return decoded
        }
        return item.sourcePreview
    }

    /// Creates a clean temporary copy using the deliverable's human-readable `fileName`
    /// so iOS QuickLook preview titles and Share/Word/WPS handoff show the real filename.
    func exportableDeliverableURL(for item: ProjectDeliverable, workspaceProjectID: UUID? = nil) -> URL? {
        guard canAccessDeliverable(item, workspaceProjectID: workspaceProjectID) else { return nil }
        let source = deliverables.fileURL(for: item)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        let safeDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SermoDeliverablePreview-\(item.id.uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: safeDir, withIntermediateDirectories: true)
        let safeName = item.fileName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        let destination = safeDir.appendingPathComponent(safeName.isEmpty ? "Sermo成果.\(item.format.fileExtension)" : safeName)
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            return destination
        } catch {
            return source
        }
    }

    func readLibrarySection(projectID: UUID, documentID: String, chunkIndex: Int = 0, window: Int = 2) -> String {
        guard !isLocked(projectID) else { return "" }
        return (try? projectLibrary.readSection(projectID: projectID, documentID: documentID, chunkIndex: chunkIndex, window: window)) ?? ""
    }

    func hasWorkspaceItems(projectID: UUID?, threadID: UUID?) -> Bool {
        _ = workspaceRevision
        if !workspaceDeliverables(projectID: projectID, threadID: threadID).isEmpty { return true }
        if let projectID, !isLocked(projectID), projectLibrary.hasDatabase(for: projectID) { return true }
        return false
    }

    // MARK: Share & Shortcuts Intake (Module 5)

    func enqueueShareIntake(_ item: ShareIntakeItem) {
        if pendingShareIntake == nil {
            pendingShareIntake = item
        } else {
            queuedShareIntakes.append(item)
        }
    }

    func advanceShareIntakeQueue() {
        pendingShareIntake = queuedShareIntakes.isEmpty ? nil : queuedShareIntakes.removeFirst()
    }

    func drainShortcutsShareInbox() {
        let items = shareInboxQueue.drainPending()
        for item in items {
            enqueueShareIntake(item)
        }
    }
    func agentRunRecord(for message: ChatMessage, threadID: UUID?) -> AgentRunRecord? {
        _ = agentRunRevision
        return AgentRunRecord.synthesized(
            from: message,
            threadID: threadID,
            existing: agentRunStore.record(for: message.id)
        )
    }
    func pauseAgentRun() {
        guard isGenerating, !isAgentPaused else { return }
        isAgentPaused = true
        if let msgID = live.messageID, var record = agentRunStore.record(for: msgID) {
            record.phase = .paused
            record.updatedAt = Date()
            agentRunStore.save(record)
        }
        _ = persistNow()
        agentRunRevision += 1
    }
    func resumeAgentRun() {
        guard isAgentPaused else { return }
        isAgentPaused = false
        if let msgID = live.messageID, var record = agentRunStore.record(for: msgID) {
            record.phase = .running
            record.updatedAt = Date()
            agentRunStore.save(record)
        }
        let cont = agentPauseContinuation
        agentPauseContinuation = nil
        cont?.resume()
        agentRunRevision += 1
    }
    @discardableResult
    func steerActiveRun(_ rawNote: String) -> Bool {
        let clean = PendingDocumentCodec.extractEditableUserText(rawNote)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              let threadID = activeThreadID,
              generatingThreadID == threadID,
              let msgID = live.messageID else { return false }
        pendingSteeringNotes.append(clean)
        toolRoundState.steer(sanitized(clean))
        do { try checkpointTools(for: msgID) }
        catch { noticeMessage = "未能保存补充要求，请保持应用在前台。" }
        var record = agentRunStore.record(for: msgID) ?? AgentRunRecord(messageID: msgID, threadID: threadID, phase: isAgentPaused ? .paused : .running)
        record.appendSteeringNote(clean)
        agentRunStore.save(record)
        if isAgentPaused {
            resumeAgentRun()
        } else {
            agentRunRevision += 1
        }
        return true
    }
    private func waitIfAgentPaused() async throws {
        while isAgentPaused {
            try Task.checkCancellation()
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                agentPauseContinuation?.resume()
                agentPauseContinuation = cont
            }
            try Task.checkCancellation()
        }
    }
    private func drainSteeringNotes() -> [String] {
        guard !pendingSteeringNotes.isEmpty else { return [] }
        let notes = pendingSteeringNotes
        pendingSteeringNotes.removeAll()
        return notes
    }
    var hasKey: Bool { !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    // A project answers with the service it was set to; if a built-in study project's default service is not connected, fall back to the user's ready service.
    func provider(for thread: ChatThread?) -> AIProvider {
        let base = thread?.modelSelection?.provider ?? project(thread?.projectID)?.service ?? settings.selectedProvider
        if !isReady(base), project(thread?.projectID)?.studySubject != nil {
            if isReady(settings.selectedProvider) { return settings.selectedProvider }
            if hasKey { return .deepSeek }
            if subscription.ready { return .chatGPT }
        }
        return base
    }
    func isStudyThread(_ thread: ChatThread?) -> Bool {
        guard let thread else { return false }
        return project(thread.projectID)?.studySubject != nil
    }
    func settings(for thread: ChatThread?) -> AppSettings {
        (thread?.modelSelection ?? ChatModelSelection(settings: settings, project: project(thread?.projectID))).applying(to: settings)
    }
    var activeChatSettings: AppSettings { settings(for: activeThread) }
    var activeProvider: AIProvider { provider(for: activeThread) }
    func isReady(_ provider: AIProvider) -> Bool {
        if provider == .colab { return true }
        if provider == .compatible { return (try? compatible.configuration.validatedURL()) != nil }
        return provider == .deepSeek ? hasKey : (isPreview || subscription.ready)
    }
    var canChat: Bool { isReady(activeProvider) }
    var chatUnavailableMessage: String {
        switch activeProvider {
        case .colab: return ColabError.offline.localizedDescription
        case .compatible: return "请先在「设置 → 模型与服务 → 其他模型（兼容端点）」配置模型和地址。"
        case .deepSeek: return ChatError.missingKey.localizedDescription
        case .chatGPT: return subscription.readinessMessage
        }
    }
    // What the composer pill shows, e.g. "Flash High" or "GPT-5.6 Sol Auto".
    var pillModelTitle: String {
        modelTitle(for: activeProvider)
    }
    var pillEffortTitle: String {
        if activeProvider == .colab { return activeChatSettings.colabOptions.thinking ? "思考" : "Off" }
        if activeProvider == .compatible { return compatible.configuration.resolvedReasoningEffort().title }
        if activeProvider == .chatGPT { return activeChatSettings.selectedSubscriptionEffort.title }
        return activeChatSettings.thinkingEnabled ? activeChatSettings.effort.title : "Off"
    }
    var activeThread: ChatThread? { threads.first(where: { $0.id == activeThreadID }) }
    var sortedThreads: [ChatThread] {
        ConversationHistory.visibleThreads(threads, activeID: activeThreadID)
    }
    // A blank page with no draft is not an entry yet.
    private func isEntry(_ thread: ChatThread) -> Bool { !thread.messages.isEmpty || !(thread.draft ?? "").isEmpty }
    // The sidebar's recents: conversations outside every project, plus pinned ones that were
    // moved into a project (pinned stays pinned wherever it lives). Locked projects stay out.
    var recentThreads: [ChatThread] {
        sortedThreads.filter { isEntry($0) && ($0.projectID == nil || ($0.isPinned == true && !isHidden($0))) }
    }
    // Everything that may be shown right now: locked projects stay out until opened.
    var browsableThreads: [ChatThread] { sortedThreads.filter { isEntry($0) && !isHidden($0) } }
    func threads(in projectID: UUID) -> [ChatThread] { sortedThreads.filter { $0.projectID == projectID && isEntry($0) } }
    func project(_ id: UUID?) -> ChatProject? { id.flatMap { id in projects.first(where: { $0.id == id }) } }
    var activeProject: ChatProject? { project(activeThread?.projectID) }
    func canUsePureRoleplay(_ project: ChatProject?) -> Bool {
        guard let project else { return true }
        return project.studySubject == nil && project.id != AppManual.projectID
    }
    func isPureRoleplay(_ thread: ChatThread) -> Bool {
        if let proj = project(thread.projectID) {
            guard canUsePureRoleplay(proj) else { return false }
            if let explicit = proj.pureRoleplay { return explicit }
            return thread.pureRoleplay == true
        }
        return thread.pureRoleplay == true
    }
    func setPureRoleplay(_ enabled: Bool, for threadID: UUID) {
        guard let idx = threads.firstIndex(where: { $0.id == threadID }) else { return }
        let thread = threads[idx]
        if let projID = thread.projectID, var proj = project(projID) {
            guard canUsePureRoleplay(proj) else { return }
            proj.pureRoleplay = enabled
            _ = updateProject(proj)
            if threads[idx].pureRoleplay != nil {
                threads[idx].pureRoleplay = nil
                _ = persistNow()
            }
        } else {
            threads[idx].pureRoleplay = enabled
            threads[idx].updatedAt = Date()
            _ = persistNow()
        }
    }
    func workspaceRoot(for projectID: UUID?) throws -> URL {
        try SermoFiles.workspace(projectID: projectID, lockedProjectIDs: Set(projects.filter { $0.isLocked }.map(\.id)),
            activeProjectID: activeThread?.projectID,
            inaccessible: projectID.map { project($0) == nil || isLocked($0) } ?? false)
    }

    func isLocked(_ projectID: UUID) -> Bool {
        project(projectID)?.isLocked == true && !unlockedProjectIDs.contains(projectID)
    }
    func isHidden(_ thread: ChatThread) -> Bool { thread.projectID.map(isLocked) ?? false }
    var activeDraft: String { activeThread?.draft ?? "" }
    func recordConnectionDiagnostic(_ text: String) { lastConnectionDiagnostic = sanitized(text) }
    var isTranslating: Bool { translatingMessageID != nil }

    init(preview: Bool = ProcessInfo.processInfo.arguments.contains("--ui-preview")) {
        isPreview = preview
        subscriptionObserver = subscription.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        colabObserver = colab.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        compatibleObserver = compatible.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        if preview {
            settings.thinkingEnabled = true
            apiKey = "preview"
            var thread = ChatThread()
            thread.title = "把想法慢慢聊清楚"
            if !ProcessInfo.processInfo.arguments.contains("--preview-empty") {
                thread.messages = [
                    ChatMessage(role: .user, content: "我想把生活过得从容一点。"),
                    ChatMessage(role: .assistant, content: "不必一下子改变所有事情。\n\n先给今天留一点空白。比如把一件事做慢一点，把一段话听完整，或是安静地读完几页书。\n\n### 从一件小事开始\n\n今晚，写下最想留住的一个瞬间。明天再回头看，你会慢慢发现自己的节奏。", isBookmarked: true)
                ]
            }
            if !thread.messages.isEmpty {
                thread.messages[thread.messages.count - 1].usage = TokenUsage(promptTokens: 1680, completionTokens: 630)
                thread.messages[thread.messages.count - 1].model = .flash
                if ProcessInfo.processInfo.arguments.contains("--preview-reply-suggestions") {
                    thread.messages[thread.messages.count - 1].replySuggestions = ReplySuggestionBatch(
                        replies: ["我想从一件很小的事开始，你帮我选一个吧。", "你刚才提到的那个瞬间，我想再说说。", "我们先慢慢聊，不急着做决定。"],
                        usage: TokenUsage(promptTokens: 800, completionTokens: 80), createdAt: Date())
                }
            }
            var second = ChatThread(); second.title = "读书时留下的想法"
            second.isPinned = true
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("--preview-long") {
                thread.title = "长对话滚动检查"
                let paragraphs = (1...20).map { index in
                    "第 \(index) 段滚动检查。\n\n这是一段普通的演示文字，用来检查聊天内容能否滚动到输入框和底栏后面。上下滑动时，侧栏应保持关闭；向右拖动时，侧栏跟随手指展开。"
                }
                thread.messages = [ChatMessage(role: .user, content: "检查长对话的滚动与侧栏。"),
                    ChatMessage(role: .assistant, content: paragraphs.joined(separator: "\n\n") + "\n\n滚动检查结束", usage: TokenUsage(promptTokens: 900, completionTokens: 1700))]
            }
            if arguments.contains(where: { $0.hasPrefix("--preview-reasoning") }), !thread.messages.isEmpty {
                let index = thread.messages.count - 1
                thread.messages[index].reasoning = "The user wants a calmer daily routine. I should suggest one small, practical change instead of a long list.\n\nKeep the response warm and concise, and leave room for the user to choose their own pace."
                thread.messages[index].content = "先给今天留一点空白。\n\n从一件小事开始，把一段话听完整，或是安静地读完几页书。"
                if arguments.contains("--preview-reasoning-translated") || arguments.contains("--preview-reasoning-bilingual") {
                    thread.messages[index].reasoningTranslation = "用户希望每天过得更从容。我应该建议一个小而具体的改变，而不是列出一长串清单。\n\n回答要温和、简洁，并给用户留出空间，让他们选择自己的节奏。"
                }
            }
            second.messages = [ChatMessage(role: .user, content: "怎样读懂一段史料？")]
            if arguments.contains("--preview-waiting") || arguments.contains("--preview-thinking") {
                let thinking = arguments.contains("--preview-thinking")
                thread.messages = [ChatMessage(role: .user, content: "请帮我分析一下这个问题。"),
                    ChatMessage(role: .assistant, reasoning: thinking ? "I am considering the request and checking the relevant details before giving the final answer." : "", createdAt: Date(timeIntervalSinceNow: thinking ? -25 : -65), state: .streaming)]
                generatingThreadID = thread.id
                generationProgress = ChatStreamProgress(phase: thinking ? .thinking : .waiting, elapsedSeconds: thinking ? 25 : 65, receivedBytes: thinking ? 800 : 30, httpStatus: 200)
            }
            var history = ChatProject(name: "明史研读", instructions: "你是一位研究明史多年的老教授，说话平实，喜欢用史料说话。")
            history.documents = [ProjectDocument(name: "考研大纲·明代部分", text: "明代政治制度、张居正改革、明末社会危机。")]
            history.model = .pro; history.thinkingEnabled = true; history.effort = .max; history.isPinned = true
            var projectThread = ChatThread(); projectThread.title = "张居正改革的得失"; projectThread.projectID = history.id
            projectThread.messages = [ChatMessage(role: .user, content: "张居正改革为什么人亡政息？")]
            projects = [history, ChatProject(name: "日常闲聊")]
            threads = [thread, second, projectThread]; activeThreadID = thread.id
            usage = Self.previewLedger()
            balanceText = "42.18 元"
            if arguments.contains("--preview-legacy-history") {
                thread.title = "读书计划"
                thread.messages = [ChatMessage(role: .user, content: "写一份读书计划。"), ChatMessage(role: .assistant, content: "最初的回答。")]
                thread.updatedAt = Date(timeIntervalSinceNow: -120)
                var retry = thread
                retry.id = UUID(); retry.parentThreadID = thread.id
                retry.title = thread.title + " · 重试"; retry.updatedAt = Date(timeIntervalSinceNow: -60)
                var latest = retry
                latest.id = UUID(); latest.parentThreadID = retry.id
                latest.title = retry.title + " · 重试"; latest.updatedAt = Date()
                latest.messages[1].content = "最新的读书计划回答。"
                threads = [thread, retry, latest, second]; activeThreadID = latest.id
            }
            return
        }
        do {
            let storePersistence = try AppPersistence()
            storePersistence.onBackgroundError = { [weak self] message in
                Task { @MainActor in
                    if self?.errorMessage == nil { self?.errorMessage = "后台保存提醒：\(message)" }
                }
            }
            persistence = storePersistence
            do {
                let recoveryStore = try StudyMemoryStore(url: Self.studyDatabaseURL())
                if try StudyRestoreEngine.recover(store: recoveryStore, imagesDirectory: ImageStore.directory(), recoveryDirectory: Self.studyRecoveryDirectory(), saveSnapshot: { try storePersistence.save($0, allowShrink: true) }) {
                    noticeMessage = "上次学习恢复被中断，已回到恢复前状态。"
                }
            } catch {
                studyIssue = "学习恢复检查未完成：\(error.localizedDescription)"
            }
            if let snapshot = try storePersistence.load() {
                hasExistingLocalStoreFile = true
                applyLoadedSnapshot(snapshot)
            }
        } catch {
            canPersist = false
            errorMessage = "无法读取本机记录，原文件没有被覆盖。\(error.localizedDescription)"
        }
        defer { refreshColabEndpoint() }
        do { apiKey = try KeychainStore.read() }
        catch { if errorMessage == nil { errorMessage = error.localizedDescription } }
        if threads.isEmpty { threads = [ChatThread()] }
        // Every launch opens on a fresh page in the project last picked for new chats
        // (none, or a locked one, means outside any project); earlier conversations stay in the sidebar.
        if let mStore = try? OperationManualStore.defaultStore() {
            manualStore = mStore
            operationManual = mStore.load()
        }
        ensureManualProject()
        // Never auto-write a ~30 KB empty shell to disk on a fresh/missing-file launch before user interaction.
        initializeStudyMemory(persistIfSeeded: hasExistingLocalStoreFile)
        studyCloudObserver = studyCloud.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        studyCloud.configure(self)
        driveFullBackupObserver = driveFullBackup.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        driveFullBackup.configure(self)
        governanceUndoCount = governanceUndoStore.entries.count
        IncomingFile.cleanupStaleTempFolders()
        let start = newChatProjectID
        if let blank = threads.first(where: { $0.messages.isEmpty && ($0.draft ?? "").isEmpty && $0.projectID == start }) {
            activeThreadID = blank.id
        } else if threads.count < 2000 {
            var thread = ChatThread()
            thread.projectID = start
            threads.insert(thread, at: 0)
            activeThreadID = thread.id
        }
        applyDefaults(of: start)
        resumePendingBackgroundResponseIfNeeded()
        if !threads.contains(where: { $0.id == activeThreadID }) { activeThreadID = threads.first?.id }
    }

    private func applyLoadedSnapshot(_ snapshot: AppSnapshot, recoverDraft: Bool = true) {
        settings = snapshot.settings.migratingDefaultContext().validated()
        threads = snapshot.threads
        activeThreadID = snapshot.activeThreadID
        projects = snapshot.projects ?? []
        // 1.46: memory text becomes entries once; the original text is kept on the project.
        for index in projects.indices { _ = projects[index].migrateMemoryIfNeeded() }
        installedStudySubjects = snapshot.installedStudySubjects ?? []
        systemPromptPresets = snapshot.systemPromptPresets ?? []
        usage = snapshot.usage ?? UsageLedger.rebuilt(from: snapshot.threads)
        let known = Set(projects.map(\.id))
        for ti in threads.indices where threads[ti].projectID.map({ !known.contains($0) }) ?? false {
            threads[ti].projectID = nil
        }
        if recoverDraft, let draft = StreamingDraftRecovery.load(),
           let ti = threads.firstIndex(where: { $0.id == draft.threadID }),
           let mi = threads[ti].messages.firstIndex(where: { $0.id == draft.messageID }) {
            var recoveredNewer = false
            if draft.content.count > threads[ti].messages[mi].content.count {
                recoveredNewer = true
                threads[ti].messages[mi].content = draft.content
            }
            if draft.reasoning.count > threads[ti].messages[mi].reasoning.count {
                recoveredNewer = true
                threads[ti].messages[mi].reasoning = draft.reasoning
            }
            if let sec = draft.thinkingSeconds, threads[ti].messages[mi].thinkingSeconds == nil {
                threads[ti].messages[mi].thinkingSeconds = sec
            }
            if recoveredNewer || threads[ti].messages[mi].state == .streaming {
                threads[ti].messages[mi].state = .stopped
                threads[ti].messages[mi].note = "上次生成中断了，已从轻量草稿恢复最新进度。"
            }
            StreamingDraftRecovery.clear()
        }
        for ti in threads.indices {
            for mi in threads[ti].messages.indices where threads[ti].messages[mi].state == .streaming {
                threads[ti].messages[mi].state = .stopped
                threads[ti].messages[mi].note = "上次生成中断了，收到的内容已保留。"
            }
        }
    }

    func reloadAfterUnlockIfNeeded() {
        guard !isPreview else { return }
        subscription.reloadIfNeeded()
        if apiKey.isEmpty, let key = try? KeychainStore.read(), !key.isEmpty { apiKey = key }
        if manualStore == nil, let mStore = try? OperationManualStore.defaultStore() {
            manualStore = mStore
            operationManual = mStore.load()
        }
        guard !canPersist else {
            if studyMemory == nil { initializeStudyMemory(persistIfSeeded: hasExistingLocalStoreFile) }
            return
        }
        do {
            if persistence == nil { persistence = try AppPersistence() }
            if let snapshot = try persistence?.load() {
                hasExistingLocalStoreFile = true
                applyLoadedSnapshot(snapshot)
            }
            canPersist = true
            errorMessage = nil
            ensureManualProject()
            initializeStudyMemory(persistIfSeeded: hasExistingLocalStoreFile)
        } catch {}
    }

    // A new page in a project also takes the project's default model and thinking level.
    func createThread(in projectID: UUID? = nil, incognito: Bool = false) {
        guard canPersist else { return }
        cancelReplySuggestions()
        updateMemory(leaving: activeThreadID)
        let old = threads, oldID = activeThreadID, oldSettings = settings
        if let empty = sortedThreads.first(where: { $0.messages.isEmpty && ($0.draft ?? "").isEmpty && $0.projectID == projectID
                                                    && ($0.keepsOutOfMemory == true) == incognito }) {
            activeThreadID = empty.id
        } else {
            guard threads.count < 2000 else { errorMessage = "对话数量已达上限，请先导出并整理记录。"; return }
            var thread = ChatThread()
            thread.projectID = projectID
            if incognito { thread.keepsOutOfMemory = true }
            threads.insert(thread, at: 0)
            activeThreadID = thread.id
        }
        applyDefaults(of: projectID)
        if !persistNow() { threads = old; activeThreadID = oldID; settings = oldSettings }
    }

    /// 1.46 无痕: a new chat in the project that its memory never reads and later chats never find.
    func createIncognitoThread(in projectID: UUID) {
        createThread(in: projectID, incognito: true)
    }

    /// 「不进记忆」 for one conversation. Switching it on also stops the memory from reading what
    /// this chat already said; switching it off lets the next update pick the chat up again.
    func setKeepsOutOfMemory(_ value: Bool, threadID: UUID?) {
        guard canPersist, let threadID, let index = threads.firstIndex(where: { $0.id == threadID }) else { return }
        let old = threads
        threads[index].keepsOutOfMemory = value ? true : nil
        if !persistNow() { threads = old }
    }

    private func applyDefaults(of projectID: UUID?, force: Bool = false) {
        guard let index = threads.firstIndex(where: { $0.id == activeThreadID }), force || threads[index].modelSelection == nil else { return }
        var selection = ChatModelSelection(settings: settings, project: project(projectID))
        if !isReady(selection.provider), project(projectID)?.studySubject != nil {
            if isReady(settings.selectedProvider) { selection.provider = settings.selectedProvider }
            else if hasKey { selection.provider = .deepSeek }
            else if subscription.ready { selection.provider = .chatGPT }
        }
        threads[index].modelSelection = selection
    }

    // The project a new chat starts in: the last one picked on a blank page.
    // A deleted or locked project falls back to no project, so a fresh page
    // never asks for Face ID on its own.
    private static let newChatProjectKey = "qingjian.newChat.projectID"
    var newChatProjectID: UUID? {
        guard !isPreview, let raw = UserDefaults.standard.string(forKey: Self.newChatProjectKey),
              let id = UUID(uuidString: raw), project(id) != nil, !isLocked(id) else { return nil }
        return id
    }
    func createNewChat() { createThread(in: newChatProjectID) }

    // Until the first message is sent, a page can still change project; the
    // choice is remembered for the next new chat.
    var canChooseProject: Bool { activeThread?.messages.isEmpty == true }
    func chooseProjectForNewChat(_ projectID: UUID?) {
        guard canPersist, canChooseProject, let id = activeThreadID,
              let ti = threads.firstIndex(where: { $0.id == id }) else { return }
        if let projectID, project(projectID) == nil || isLocked(projectID) { return }
        if threads[ti].projectID != projectID {
            let old = threads, oldSettings = settings
            threads[ti].projectID = projectID
            applyDefaults(of: projectID, force: true)
            if !persistNow() { threads = old; settings = oldSettings; return }
        }
        guard !isPreview else { return }
        if let projectID { UserDefaults.standard.set(projectID.uuidString, forKey: Self.newChatProjectKey) }
        else { UserDefaults.standard.removeObject(forKey: Self.newChatProjectKey) }
    }

    // MARK: Projects

    @discardableResult func createProject(name: String) -> UUID? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canPersist, !clean.isEmpty else { return nil }
        guard projects.count < 200 else { errorMessage = "项目数量已达上限。"; return nil }
        let old = projects
        let project = ChatProject(name: String(clean.prefix(80)))
        projects.insert(project, at: 0)
        if !persistNow() { projects = old; return nil }
        return project.id
    }
    // MARK: 让 AI 帮我建项目 (1.25)

    /// Writes a project setup from a short description, or revises `base`. Nothing is saved here.
    func designProject(_ wish: String, base: ProjectDraft?) async throws -> ProjectDraft {
        guard !isPreview else { throw ChatError.server("预览模式不连接模型。") }
        let request = try ProjectDesigner.request(wish, base: base)
        let buffer = DesignBufferBox()
        let provider = settings.auxiliaryProviderPolicy == .follow ? (base?.sourceProvider ?? activeProvider) : auxiliaryProvider()
        guard isReady(provider) else { throw ChatError.server(chatUnavailableMessage) }
        try await streamModel(request, provider: provider, requestTimeout: 120, resourceTimeout: 240,
            onRestart: { buffer.value = TextAccumulator(limit: 60000) }) { buffer.value.consume($0) }
        recordUsage(buffer.value.usage, model: provider == .deepSeek ? .pro : nil, at: Date(), provider: provider)
        persistInBackground()
        var result = try ProjectDesigner.parse(try buffer.value.result())
        result.sourceProvider = base?.sourceProvider ?? activeProvider
        return result
    }

    @discardableResult func createProject(from draft: ProjectDraft) -> UUID? {
        guard draft.isValid, let id = createProject(name: draft.name), var project = project(id) else { return nil }
        apply(draft, to: &project, includingMemory: true)
        // The empty project already exists; a failed save leaves it for you to fill in by hand.
        _ = updateProject(project)
        return id
    }

    @discardableResult func applyDraft(_ draft: ProjectDraft, to projectID: UUID, includingMemory: Bool) -> Bool {
        guard draft.isValid, var project = project(projectID) else { return false }
        apply(draft, to: &project, includingMemory: includingMemory)
        return updateProject(project)
    }

    private func apply(_ draft: ProjectDraft, to project: inout ChatProject, includingMemory: Bool) {
        project.name = draft.name
        project.instructions = draft.instructions
        project.timeAwareness = draft.timeAwareness
        if project.studySubject != nil {
            project.autoMemory = true
            project.pureRoleplay = nil
        } else {
            if project.id != AppManual.projectID && (project.pureRoleplay != nil || draft.pureRoleplay) {
                project.pureRoleplay = draft.pureRoleplay
            }
            // 1.46: every ordinary project remembers unless switched off.
            project.autoMemory = draft.autoMemory
            if includingMemory {
                let memory = draft.memory.trimmingCharacters(in: .whitespacesAndNewlines)
                _ = project.migrateMemoryIfNeeded()
                if memory != (project.memory ?? "") {
                    let result = ProjectMemoryBook.reconcile(project.currentMemoryItems, with: memory, byUser: true)
                    project.recordMemory(result.items, changes: result.changes)
                }
            }
        }
    }

    func updateProject(_ next: ChatProject) -> Bool {
        guard let index = projects.firstIndex(where: { $0.id == next.id }) else { return false }
        var clean = next
        clean.name = String(clean.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        clean.updatedAt = Date()
        do { try clean.validate() } catch {
            errorMessage = clean.includedCharacters > ChatProject.documentCharacterLimit ?
                "启用的资料合计超过 10 万字，请关掉一部分再保存。" : "请填写项目名称，并检查指令和资料的长度。"
            return false
        }
        let old = projects
        let removedDocuments = clean.documents.count < projects[index].documents.count
        projects[index] = clean
        // Suggestions in flight were written for the old instructions.
        cancelReplySuggestions()
        if !persistNow(allowShrink: removedDocuments) { projects = old; return false }
        return true
    }
    // keepConversations moves the project's chats back to recents instead of deleting them.
    func deleteProject(_ id: UUID, keepConversations: Bool) {
        guard projects.contains(where: { $0.id == id }) else { return }
        let members = threads.filter { $0.projectID == id }.map(\.id)
        guard generatingThreadID.map({ !members.contains($0) }) ?? true,
              compactingThreadID.map({ !members.contains($0) }) ?? true else { return }
        if let project = project(id), project.studySubject != nil {
            do { try studyStore(for: id).archiveProject(project, keptThreadIDs: keepConversations ? members : []) }
            catch { errorMessage = "项目未删除，学习记录归档失败：\(error.localizedDescription)"; return }
        }
        let old = threads, oldProjects = projects, oldID = activeThreadID
        var removedPictures: [String] = []
        if !keepConversations, !members.isEmpty {
            let families = members.reduce(into: Set<UUID>()) { acc, tid in
                acc.formUnion(ConversationHistory.memberIDs(for: tid, in: threads))
            }
            if suggestingThreadID.map({ families.contains($0) }) ?? false { cancelReplySuggestions() }
            removedPictures = threads.filter { families.contains($0.id) }.flatMap { thread in
                thread.messages.flatMap { $0.images ?? [] }
            }
            threads.removeAll { families.contains($0.id) }
            if threads.isEmpty { threads = [ChatThread()] }
            if activeThreadID.map({ families.contains($0) }) ?? false { activeThreadID = sortedThreads.first?.id }
            if translatingThreadID.map({ families.contains($0) }) ?? false { translationTask?.cancel() }
        } else {
            for i in threads.indices where threads[i].projectID == id { threads[i].projectID = nil }
        }
        projects.removeAll { $0.id == id }
        unlockedProjectIDs.remove(id)
        if !persistNow(allowShrink: true) { threads = old; projects = oldProjects; activeThreadID = oldID; return }
        projectLibrary.removeProjectDatabase(id)
        workspaceRevision += 1
        if !removedPictures.isEmpty {
            let remainingPictures = Set(threads.flatMap { thread in
                thread.messages.flatMap { $0.images ?? [] }
            })
            removeStudySafeImages(removedPictures.filter { !remainingPictures.contains($0) })
        }
        // A deleted manual stays deleted until it is restored from the feature overview.
        if id == AppManual.projectID { UserDefaults.standard.set(true, forKey: Self.manualDismissedKey) }
    }
    func archivedStudyProjects() -> [StudyArchivedProject] {
        do { return try studyMemory?.archivedProjects().filter { item in !projects.contains { $0.id == item.id } } ?? [] }
        catch { studyIssue = error.localizedDescription; return [] }
    }
    func restoreStudyProject(_ item: StudyArchivedProject) -> Bool {
        guard canPersist, projects.count < 200, !projects.contains(where: { $0.id == item.id }) else { return false }
        do { try item.project.validate() } catch { studyIssue = error.localizedDescription; return false }
        let oldProjects = projects, oldThreads = threads
        projects.append(item.project)
        for index in threads.indices where threads[index].projectID == nil && item.keptThreadIDs.contains(threads[index].id) {
            threads[index].projectID = item.id
        }
        guard persistNow() else { projects = oldProjects; threads = oldThreads; return false }
        do { try studyMemory?.finishRestoringProject(item.id) }
        catch { studyIssue = "项目已恢复，归档标记清理稍后重试。" }
        studyRevision += 1
        return true
    }

    // MARK: System prompt library

    func canChooseSystemPrompt(for thread: ChatThread?) -> Bool {
        guard let thread else { return false }
        return !isHidden(thread)
    }

    func systemPromptTitle(for thread: ChatThread?) -> String {
        guard let thread else { return "默认指令" }
        if let preset = thread.systemPromptPreset { return preset.name }
        return project(thread.projectID) == nil ? "默认指令" : "跟随项目"
    }

    @discardableResult
    func upsertSystemPromptPreset(_ value: SystemPromptPreset) -> Bool {
        guard canPersist else { return false }
        var next = value
        next.name = next.name.trimmingCharacters(in: .whitespacesAndNewlines)
        next.content = next.content.trimmingCharacters(in: .whitespacesAndNewlines)
        next.updatedAt = Date()
        do { try next.validate() } catch { errorMessage = error.localizedDescription; return false }
        let index = systemPromptPresets.firstIndex(where: { $0.id == next.id })
        guard index != nil || systemPromptPresets.count < 100 else {
            errorMessage = "系统指令库已达到100份上限，请先整理。"
            return false
        }
        let old = systemPromptPresets
        if let index { systemPromptPresets[index] = next } else { systemPromptPresets.append(next) }
        if !persistNow() { systemPromptPresets = old; return false }
        return true
    }

    @discardableResult
    func deleteSystemPromptPreset(_ id: UUID) -> Bool {
        guard canPersist else { return false }
        let old = systemPromptPresets
        systemPromptPresets.removeAll { $0.id == id }
        if !persistNow() { systemPromptPresets = old; return false }
        return true
    }

    // MARK: Built-in on-demand operation manual (Stage D)

    func setManualChapterEnabled(_ enabled: Bool, id: String) {
        var next = operationManual
        guard next.setEnabled(enabled, chapterID: id) else { return }
        if persistOperationManual(next) {
            operationManual = next
        }
    }

    func saveManualChapter(_ chapter: OperationManualChapter, creatingNew: Bool) -> Result<Void, Error> {
        var next = operationManual
        do {
            try next.saveChapter(chapter, creatingNew: creatingNew)
            guard persistOperationManual(next) else {
                return .failure(ChatError.server("规范保存失败，请检查本机存储权限。"))
            }
            operationManual = next
            noticeMessage = creatingNew ? "已添加规范章节「\(chapter.title)」。" : "已保存规范章节「\(chapter.title)」。"
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    @discardableResult
    func resetManualChapter(id: String) -> Bool {
        var next = operationManual
        guard next.resetBuiltInChapter(id: id), persistOperationManual(next) else { return false }
        operationManual = next
        noticeMessage = "已恢复本章默认规范。"
        return true
    }

    @discardableResult
    func resetAllBuiltInManualChapters() -> Bool {
        var next = operationManual
        next.resetAllBuiltInChapters()
        guard persistOperationManual(next) else { return false }
        operationManual = next
        noticeMessage = "全部内置章节已恢复默认。"
        return true
    }

    @discardableResult
    func deleteCustomManualChapter(id: String) -> Bool {
        var next = operationManual
        guard next.deleteCustomChapter(id: id), persistOperationManual(next) else { return false }
        operationManual = next
        noticeMessage = "已删除自建规范章节。"
        return true
    }

    func persistOperationManual(_ book: OperationManualBook) -> Bool {
        if isPreview { return true }
        do {
            if manualStore == nil { manualStore = try OperationManualStore.defaultStore() }
            try manualStore?.save(book)
            return true
        } catch {
            errorMessage = "内置文档规范保存失败：\(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func selectSystemPromptPreset(_ id: UUID?, in threadID: UUID) -> Bool {
        guard canPersist, !isGenerating,
              let index = threads.firstIndex(where: { $0.id == threadID }),
              canChooseSystemPrompt(for: threads[index]) else {
            errorMessage = "当前对话暂时不能切换系统指令，请等待回答结束或重新打开对话。"
            return false
        }
        let selected: SystemPromptPreset?
        if let id {
            guard let value = systemPromptPresets.first(where: { $0.id == id }) else {
                errorMessage = "这份指令已不在指令库，请重新选择。"
                return false
            }
            selected = value
        } else { selected = nil }
        let old = threads
        threads[index].systemPromptPreset = selected
        cancelReplySuggestions()
        if !persistNow() { threads = old; return false }
        return true
    }

    /// `memoryBlock` (1.46) is the memory part a conversation carries; leave it out for the whole text.
    private func normalSystemPrompt(for thread: ChatThread, resolving variables: PromptVariables.Context,
                                    memoryBlock: String?? = nil) -> String {
        if let project = project(thread.projectID) {
            if let memoryBlock {
                return project.systemPrompt(resolving: variables, instructionsOverride: thread.systemPromptPreset?.content,
                                            memoryBlock: memoryBlock)
            }
            guard !isLocked(project.id) else { return "" }
            let items = project.currentMemoryItems.filter { visibleMemory($0, in: project.id) }
            return project.systemPrompt(resolving: variables, instructionsOverride: thread.systemPromptPreset?.content,
                                        memoryBlock: ProjectMemoryBook.alwaysBlock(ProjectMemoryBook.select(items, query: "", now: variables.now).always))
        }
        let prompt = PromptVariables.apply(thread.systemPromptPreset?.content ?? settings.systemPrompt, variables)
        guard thread.keepsOutOfMemory != true, !isPureRoleplay(thread),
              let block = memoryBlock ?? globalMemoryBlock(now: variables.now) else { return prompt }
        return prompt + "\n\n" + block
    }

    func conversationVersions(for threadID: UUID) -> [ChatThread] {
        guard let thread = threads.first(where: { $0.id == threadID }), !isHidden(thread) else { return [] }
        let family = ConversationHistory.memberIDs(for: threadID, in: threads)
        return threads.filter { family.contains($0.id) && !isHidden($0) }.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    @discardableResult
    func selectConversationVersion(_ id: UUID) -> Bool {
        let family = ConversationHistory.memberIDs(for: id, in: threads)
        guard canPersist, !isGenerating,
              compactingThreadID.map({ !family.contains($0) }) ?? true,
              let thread = threads.first(where: { $0.id == id }), !isHidden(thread) else {
            errorMessage = "这个版本暂时不能打开，请等待回答结束或解锁项目。"
            return false
        }
        let oldID = activeThreadID, oldThreads = threads
        cancelReplySuggestions()
        activeThreadID = id
        if let index = threads.firstIndex(where: { $0.id == id }) { threads[index].updatedAt = Date() }
        if !persistNow() { activeThreadID = oldID; threads = oldThreads; return false }
        if let projID = thread.projectID, project(projID)?.studySubject != nil {
            try? studyMemory?.rebindSessions(from: family.subtracting([id]), to: id, projectID: projID)
        }
        return true
    }

    // MARK: Built-in manual project

    private static let manualDismissedKey = "qingjian.manual.dismissed"
    var manualDismissed: Bool { project(AppManual.projectID) == nil }
    /// Adds the "Sermo 说明书" project, or brings its manual document up to date.
    private func ensureManualProject() {
        guard !isPreview, canPersist else { return }
        if let index = projects.firstIndex(where: { $0.id == AppManual.projectID }) {
            if let next = AppManual.refreshed(projects[index]) { projects[index] = next }
        } else if !UserDefaults.standard.bool(forKey: Self.manualDismissedKey), projects.count < 200 {
            projects.append(AppManual.newProject())
        }
    }
    func restoreManualProject() {
        UserDefaults.standard.removeObject(forKey: Self.manualDismissedKey)
        let old = projects
        ensureManualProject()
        if !persistNow() { projects = old }
    }
    // Moves whole conversations, including old retry copies, into a project or back out (nil).
    func moveThreads(_ ids: Set<UUID>, to projectID: UUID?) {
        guard canPersist, projectID == nil || project(projectID) != nil else { return }
        var family = Set<UUID>()
        for id in ids { family.formUnion(ConversationHistory.memberIDs(for: id, in: threads)) }
        guard !family.isEmpty else { return }
        if let active = generatingThreadID, family.contains(active) {
            errorMessage = "请先停止生成，再移动这条对话。"
            return
        }
        if let pending = PendingBackgroundResponseStore.load(), family.contains(pending.threadID) {
            errorMessage = "请先同步或取消云端任务，再移动这条对话。"
            return
        }
        if suggestingThreadID.map({ family.contains($0) }) ?? false { cancelReplySuggestions() }
        let old = threads
        for i in threads.indices where family.contains(threads[i].id) { threads[i].projectID = projectID }
        if !persistNow() { threads = old }
    }
    func togglePinnedProject(_ id: UUID) {
        guard let project = project(id) else { return }
        var next = project
        next.isPinned = !(project.isPinned == true)
        _ = updateProject(next)
    }
    func unlock(_ projectID: UUID) {
        unlockedProjectIDs.insert(projectID)
        resumePendingBackgroundResponseIfNeeded()
    }
    // Called when the app leaves the foreground: lock projects again and always detach from any locked page,
    // even if a response is still streaming in the background on its own threadID.
    func relockProjects() {
        if project(activeThread?.projectID)?.isLocked != true { updateMemory(leaving: activeThreadID) }
        guard !unlockedProjectIDs.isEmpty else { return }
        unlockedProjectIDs.removeAll()
        for i in threads.indices where threads[i].memorySnapshot != nil || threads[i].memorySnapshotAt != nil {
            threads[i].memorySnapshot = nil
            threads[i].memorySnapshotAt = nil
        }
        if let id = memorizingProjectID, isLocked(id) { memoryTask?.cancel() }
        if let id = generatingThreadID, let owner = threads.first(where: { $0.id == id }), isHidden(owner) {
            backgroundRecoveryTask?.cancel()
            cancelLocalGeneration()
        }
        if let thread = activeThread, isHidden(thread) {
            if let empty = sortedThreads.first(where: { $0.messages.isEmpty && ($0.draft ?? "").isEmpty && $0.projectID == nil }) {
                activeThreadID = empty.id
                _ = persistNow()
            } else {
                createThread(in: nil)
            }
        }
    }

    func refreshBalance(force: Bool = false) {
        guard hasKey, !isPreview, force || Date().timeIntervalSince(balanceCheckedAt) > 300 else {
            if isPreview { balanceText = "42.18 元" }
            return
        }
        balanceCheckedAt = Date()
        let key = apiKey
        Task { [weak self] in
            guard let balance = try? await DeepSeekClient().checkConnection(key: key) else { return }
            self?.balanceText = balance.summary.isEmpty ? nil : balance.summary
        }
    }

    func exportConversation(_ id: UUID, userName: String) -> URL? {
        guard let thread = threads.first(where: { $0.id == id }) else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(ConversationExport.fileName(for: thread))
        do {
            try Data(ConversationExport.markdown(thread, userName: userName).utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return url
        } catch { errorMessage = "无法导出这个对话：\(error.localizedDescription)"; return nil }
    }

    func recordUsage(_ value: TokenUsage?, model: DeepSeekModel?, at date: Date, provider: AIProvider? = nil) {
        guard let value else { return }
        usage.record(value, model: provider == .colab ? nil : model, at: date, provider: provider)
    }

    static func previewLedger() -> UsageLedger {
        var ledger = UsageLedger()
        var seed: UInt64 = 7
        let calendar = Calendar.current
        for offset in 0..<126 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let roll = Int((seed >> 33) % 100)
            guard roll > 28, let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else { continue }
            let tokens = (roll * roll * 9) * (offset < 30 ? 2 : 1)
            ledger.record(TokenUsage(promptTokens: tokens * 3 / 4, completionTokens: tokens / 4), model: roll > 90 ? .pro : .flash, at: date)
        }
        return ledger
    }
    func select(_ id: UUID) {
        cancelReplySuggestions()
        if id != activeThreadID { updateMemory(leaving: activeThreadID) }
        activeThreadID = id; persistNow()
    }
    func deleteThread(_ id: UUID) {
        deleteThreads([id])
    }
    func deleteThreads(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        var family = Set<UUID>()
        for id in ids {
            family.formUnion(ConversationHistory.memberIDs(for: id, in: threads))
        }
        guard !family.isEmpty,
              generatingThreadID.map({ !family.contains($0) }) ?? true,
              compactingThreadID.map({ !family.contains($0) }) ?? true else { return }
        if suggestingThreadID.map({ family.contains($0) }) ?? false { cancelReplySuggestions() }
        let old = threads, oldID = activeThreadID
        let pictures = threads.filter { family.contains($0.id) }.flatMap { thread in
            thread.messages.flatMap { $0.images ?? [] }
        }
        threads.removeAll { family.contains($0.id) }
        if threads.isEmpty { threads = [ChatThread()] }
        if activeThreadID.map({ family.contains($0) }) ?? false { activeThreadID = sortedThreads.first?.id }
        if !persistNow(allowShrink: true) { threads = old; activeThreadID = oldID; return }
        let remainingPictures = Set(threads.flatMap { thread in
            thread.messages.flatMap { $0.images ?? [] }
        })
        removeStudySafeImages(pictures.filter { !remainingPictures.contains($0) })
        if translatingThreadID.map({ family.contains($0) }) ?? false { translationTask?.cancel() }
    }
    func renameThread(_ id: UUID, title: String) {
        guard threads.contains(where: { $0.id == id }) else { return }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        let old = threads
        let family = ConversationHistory.memberIDs(for: id, in: threads)
        let bounded = String(clean.prefix(80))
        for i in threads.indices where family.contains(threads[i].id) {
            threads[i].title = bounded
        }
        if !persistNow() { threads = old }
    }
    func togglePinned(_ id: UUID) {
        guard threads.contains(where: { $0.id == id }) else { return }
        let old = threads
        let family = ConversationHistory.memberIDs(for: id, in: threads)
        let pinned = !threads.contains { family.contains($0.id) && $0.isPinned == true }
        for i in threads.indices where family.contains(threads[i].id) { threads[i].isPinned = pinned }
        if !persistNow() { threads = old }
    }
    func toggleBookmark(threadID: UUID, messageID: UUID) {
        guard let ti = threads.firstIndex(where: { $0.id == threadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == messageID }) else { return }
        let old = threads
        threads[ti].messages[mi].isBookmarked = !(threads[ti].messages[mi].isBookmarked == true)
        if !persistNow() { threads = old }
    }
    @discardableResult
    func appendImportedText(_ text: String, to threadID: UUID) -> Bool {
        guard canPersist, let index = threads.firstIndex(where: { $0.id == threadID }),
              !isHidden(threads[index]) else {
            errorMessage = "原对话已不存在、项目已上锁或当前不能保存，文件没有加入草稿。"
            return false
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorMessage = "文件没有可导入的文字。"
            return false
        }
        let previous = threads[index].draft ?? ""
        let combined = previous.isEmpty ? text : previous + "\n\n" + text
        guard combined.count <= 100_000 else {
            errorMessage = "文件和已有草稿合计超过 10 万字，请分段导入，或放入项目资料；原草稿未改动。"
            return false
        }
        let old = threads
        threads[index].draft = combined
        draftSaveTask?.cancel()
        if !persistNow() { threads = old; return false }
        return true
    }

    func setDraft(_ text: String) {
        guard let activeThreadID else { return }
        setDraft(text, threadID: activeThreadID)
    }
    func draft(of threadID: UUID) -> String { threads.first { $0.id == threadID }?.draft ?? "" }
    func setDraft(_ text: String, threadID: UUID) {
        guard let ti = threads.firstIndex(where: { $0.id == threadID }), threads[ti].draft != text else { return }
        threads[ti].draft = text
        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 600_000_000) } catch { return }
            self?.persistInBackground()
        }
    }
    func modelTitle(for provider: AIProvider) -> String {
        if provider == .colab { return colab.configuration.model.isEmpty ? "Colab" : colab.configuration.model }
        if provider == .compatible {
            let model = compatible.configuration.activeModel
            return model.isEmpty ? compatible.configuration.activePreset.title : model
        }
        return provider == .chatGPT ? subscription.title(for: activeChatSettings.subscriptionModel) : activeChatSettings.model.title
    }
    func refreshColabEndpoint() {
        guard !isPreview, drive.connected else { return }
        Task { [weak self] in
            guard let self else { return }
            do { try await self.colab.refresh(from: self.drive) } catch { }
        }
    }
    func setProvider(_ provider: AIProvider) {
        guard !isGenerating else { return }
        cancelReplySuggestions()
        if provider != .chatGPT { imageGenerationEnabled = false }
        updateChatModel { $0.provider = provider }
        if provider == .colab { refreshColabEndpoint() }
    }
    func setColabThinking(_ enabled: Bool) {
        updateChatModel { $0.colabThinking = enabled }
    }
    func saveColab(configuration: ColabConfiguration, key: String, options: ColabOptions) -> Bool {
        guard canPersist else { return false }
        do {
            _ = try configuration.url()
            let previous = settings
            settings.colab = options
            guard persistNow() else { settings = previous; return false }
            do { try colab.save(configuration, key: key) }
            catch { settings = previous; persistNow(); throw error }
            cancelReplySuggestions()
            return true
        } catch { colab.issue = error.localizedDescription; return false }
    }
    /// The first service a helper request should use; see `auxiliaryCandidates(for:)`.
    private func auxiliaryProvider(for thread: ChatThread? = nil) -> AIProvider {
        auxiliaryCandidates(for: thread).first ?? provider(for: thread ?? activeThread)
    }
    func setWebSearchChannel(_ channel: WebSearchChannel, for provider: AIProvider) {
        WebSearchRouting.set(channel, for: provider)
        webRoutingRevision += 1
        if provider == activeProvider && channel == .directLinksOnly {
            webSearchEnabled = false
        }
    }

    var enrichedUsageLedger: UsageLedger {
        usage.enrichedWithChatGPT(from: threads)
    }

    private func beginBackgroundGenerationTask() {
        endBackgroundGenerationTask()
        guard !isPreview else { return }
        var capturedID: UIBackgroundTaskIdentifier = .invalid
        capturedID = UIApplication.shared.beginBackgroundTask(withName: "SermoStreamGeneration") { [weak self] in
            let expireWork = {
                MainActor.assumeIsolated {
                    guard let self else {
                        if capturedID != .invalid { UIApplication.shared.endBackgroundTask(capturedID) }
                        return
                    }
                    guard capturedID != .invalid, self.backgroundTaskID == capturedID else { return }
                    self.handleBackgroundTaskExpiration()
                    self.backgroundTaskID = .invalid
                    if capturedID != .invalid {
                        UIApplication.shared.endBackgroundTask(capturedID)
                        capturedID = .invalid
                    }
                }
            }
            if Thread.isMainThread {
                expireWork()
            } else {
                DispatchQueue.main.sync(execute: expireWork)
            }
        }
        backgroundTaskID = capturedID
    }

    private func endBackgroundGenerationTask() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    func streamModel(_ request: ChatRequest, provider: AIProvider,
                             subscriptionModel: String? = nil, effort: SubscriptionEffort = .low,
                             colabOptions: ColabOptions? = nil,
                             summary: Bool = false,
                             nativeWebSearch: Bool = false,
                             nativeImageGeneration: Bool = false,
                             allowCloudBackground: Bool = false,
                             requestTimeout: TimeInterval = 600,
                             resourceTimeout: TimeInterval = 1800,
                             onProgress: (@MainActor (ChatStreamProgress) -> Void)? = nil,
                             onRestart: @escaping @MainActor () -> Void = {},
                             onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
        let useCloudBG = allowCloudBackground && !isPreview && BackgroundExecutionSettings.cloudBackgroundEnabled
            && (availablePendingResponse(releaseLocked: true).map { $0.messageID == live.messageID } ?? true)
        if allowCloudBackground {
            flushPending()
            roundPrefixBytes = (live.content.utf8.count, live.reasoning.utf8.count)
        }
        try await RequestUsageTrace.$projectSources.withValue(request.debugProjectSources) {
            switch provider {
            case .colab:
                try await colab.stream(request, options: colabOptions ?? settings.colabOptions, drive: drive,
                    onProgress: onProgress, onRestart: onRestart, onEvent: onEvent)
            case .compatible:
                try await compatible.stream(request, cloudBackground: useCloudBG, onProgress: onProgress, onEvent: onEvent)
            case .chatGPT:
                try await subscription.stream(request: request, model: subscriptionModel ?? settings.subscriptionModel,
                    effort: effort, summary: summary,
                    nativeWebSearch: nativeWebSearch, nativeImageGeneration: nativeImageGeneration,
                    cloudBackground: useCloudBG, onProgress: onProgress ?? { _ in }, onEvent: onEvent)
            case .deepSeek:
                try await DeepSeekClient(requestTimeout: requestTimeout, resourceTimeout: resourceTimeout)
                    .stream(request: request, key: apiKey, onProgress: onProgress, onEvent: onEvent)
            }
        }
    }
    func restartColabOutput(threadID: UUID, messageID: UUID, content: String = "", reasoning: String = "") {
        studyOutputGuard = StudyOutputGuard()
        flushTask?.cancel(); flushTask = nil
        pendingTarget = nil; pendingContent = ""; pendingReasoning = ""
        guard let ti = threads.firstIndex(where: { $0.id == threadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == messageID }) else { return }
        threads[ti].messages[mi].content = content
        threads[ti].messages[mi].reasoning = reasoning
        threads[ti].messages[mi].lastRequestUsage = nil
        threads[ti].messages[mi].note = nil
        live.begin(messageID: messageID, startedAt: threads[ti].messages[mi].createdAt)
        live.append(content: content, reasoning: reasoning)
    }
    func retryColabWithDeepSeek(threadID: UUID, messageID: UUID) {
        guard !isGenerating, canPersist, hasKey,
              let thread = threads.first(where: { $0.id == threadID }), !isHidden(thread),
              let mi = thread.messages.firstIndex(where: { $0.id == messageID }),
              thread.messages[mi].provider == .colab, thread.messages[mi].state == .failed else {
            if !hasKey { errorMessage = ChatError.missingKey.localizedDescription }
            return
        }
        var original = thread
        original.messages = Array(original.messages.prefix(mi + 1))
        do { _ = replaceConversation(try ConversationEditing.retryCopy(of: original), generate: true, providerOverride: .deepSeek) }
        catch { errorMessage = error.localizedDescription }
    }

    func setModel(_ model: DeepSeekModel) {
        updateChatModel { $0.model = model }
    }
    func setSubscriptionModel(_ slug: String) {
        let supported = subscription.availableEfforts(for: slug)
        updateChatModel { selection in
            selection.subscriptionModel = slug
            if !supported.contains(selection.subscriptionEffort) {
                selection.subscriptionEffort = .automatic
            }
        }
    }
    func setSubscriptionEffort(_ effort: SubscriptionEffort) {
        updateChatModel { $0.subscriptionEffort = effort }
    }
    func saveSettings(_ next: AppSettings, key: String) -> Bool {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.contains("\n"), !cleanKey.contains("\r") else {
            errorMessage = "API Key 里有换行，请重新粘贴完整的一行。"
            return false
        }
        do { try KeychainStore.save(cleanKey) }
        catch { errorMessage = error.localizedDescription; return false }
        let old = settings
        let oldThreads = threads
        apiKey = cleanKey
        settings = next.validated()
        for i in threads.indices where threads[i].projectID == nil && threads[i].messages.isEmpty {
            threads[i].modelSelection = ChatModelSelection(settings: settings, project: nil)
        }
        cancelReplySuggestions()
        if !persistNow() { settings = old; threads = oldThreads; return false }
        return true
    }
    /// Persists only the global default provider from Settings Home without touching Keychain or sub-page drafts.
    @discardableResult
    func saveDefaultProvider(_ provider: AIProvider) -> Bool {
        guard settings.selectedProvider != provider else { return true }
        let old = settings
        let oldThreads = threads
        var next = settings
        next.provider = provider
        settings = next.validated()
        for i in threads.indices where threads[i].projectID == nil && threads[i].messages.isEmpty {
            threads[i].modelSelection = ChatModelSelection(settings: settings, project: nil)
        }
        cancelReplySuggestions()
        if !persistNow() { settings = old; threads = oldThreads; return false }
        if provider == .colab { refreshColabEndpoint() }
        return true
    }
    func toggleThinking() {
        updateChatModel { $0.thinking.toggle() }
    }
    func setThinkingEffort(_ effort: ThinkingEffort) {
        updateChatModel { $0.effort = effort; $0.thinking = true }
    }
    // images are prepared JPEG data (see ImageStore.prepared), at most a few per message.
    @discardableResult func send(_ text: String, images: [Data] = []) -> Bool {
        guard !isGenerating, canPersist else { return false }
        if compactingThreadID == activeThreadID {
            errorMessage = "当前对话正在浓缩上文，请稍候几秒再发送。"
            return false
        }
        guard canChat else { errorMessage = chatUnavailableMessage; return false }
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty || !images.isEmpty else { return false }
        let clean = typed.isEmpty ? "请看图片。" : typed
        let maxSendChars = clean.contains("[[SERMO_FILE_START:") ? 250_000 : 100_000
        guard clean.count <= maxSendChars else { errorMessage = "这段内容太长，请拆分成多条发送。"; return false }
        guard let threadID = activeThreadID, let ti = threads.firstIndex(where: { $0.id == threadID }) else { return false }
        var names: [String] = []
        for data in images {
            do { names.append(try ImageStore.save(data)) }
            catch {
                removeStudySafeImages(names)
                errorMessage = "图片未能保存，请检查手机可用空间后重试。"
                return false
            }
        }
        draftSaveTask?.cancel()
        cancelReplySuggestions()
        let old = threads
        if threads[ti].messages.isEmpty {
            let decoded = PendingDocumentCodec.decode(clean)
            let titleSource = decoded.userText.isEmpty ? (decoded.attachments.first?.name ?? clean) : decoded.userText
            threads[ti].title = String(titleSource.prefix(20)).replacingOccurrences(of: "\n", with: " ")
        }
        let input = ChatMessage(role: .user, content: clean, images: names.isEmpty ? nil : names)
        threads[ti].messages.append(input)
        threads[ti].draft = ""
        if startGeneration(threadID: threadID) { return true }
        threads = old
        removeStudySafeImages(names)
        return false
    }
    func regenerate() {
        guard !isGenerating, compactingThreadID == nil, canChat, canPersist, let threadID = activeThreadID,
              let ti = threads.firstIndex(where: { $0.id == threadID }),
              threads[ti].messages.last?.role == .assistant else { return }
        do { _ = replaceConversation(try ConversationEditing.retryCopy(of: threads[ti]), generate: true) }
        catch { errorMessage = error.localizedDescription }
    }
    func editMessage(_ id: UUID, text: String, resend: Bool) -> Bool {
        guard !isGenerating, compactingThreadID == nil, canPersist, let original = activeThread else { return false }
        if resend && !canChat { errorMessage = chatUnavailableMessage; return false }
        do {
            let finalContent: String
            if let existing = original.messages.first(where: { $0.id == id }), existing.role == .user {
                finalContent = PendingDocumentCodec.replaceEditableUserText(in: existing.content, with: text)
            } else {
                finalContent = text
            }
            let edited = try ConversationEditing.editedCopy(of: original, messageID: id, text: finalContent, resend: resend)
            return replaceConversation(edited, generate: resend && edited.messages.last?.role == .user)
        } catch { errorMessage = error.localizedDescription; return false }
    }
    private func replaceConversation(_ edited: ChatThread, generate: Bool, providerOverride: AIProvider? = nil) -> Bool {
        guard let index = threads.firstIndex(where: { $0.id == edited.id }) else { return false }
        cancelReplySuggestions()
        let old = threads
        var replacement = edited
        replacement.title = ConversationHistory.displayTitle(for: edited, in: threads)
        if generate {
            // Preserve the complete prior path, including answers and its selected prompt.
            guard threads.count < 2000 else { errorMessage = "对话与历史版本合计已达2000份，请先导出并整理。"; return false }
            replacement.id = UUID()
            replacement.parentThreadID = threads[index].id
            replacement.createdAt = Date()
            replacement.updatedAt = replacement.createdAt
            let oldID = activeThreadID, oldProjects = projects
            if let pi = projects.firstIndex(where: { $0.id == replacement.projectID }),
               let count = projects[pi].memorizedCounts?[threads[index].id.uuidString] {
                var unchangedSettled = 0
                for (before, after) in zip(threads[index].messages, replacement.messages) {
                    guard before.id == after.id, before.role == after.role, before.content == after.content else { break }
                    if !after.content.isEmpty && (after.role == .user || after.state == .complete) { unchangedSettled += 1 }
                }
                projects[pi].memorizedCounts?[replacement.id.uuidString] = min(count, unchangedSettled)
            }
            let previousThreadID = threads[index].id
            if let projID = replacement.projectID, project(projID)?.studySubject != nil {
                try? studyMemory?.rebindSessions(from: [previousThreadID], to: replacement.id, projectID: projID)
            }
            threads.insert(replacement, at: 0)
            activeThreadID = replacement.id
            let saved = startGeneration(threadID: replacement.id, providerOverride: providerOverride)
            if !saved {
                if let projID = replacement.projectID, project(projID)?.studySubject != nil {
                    try? studyMemory?.rebindSessions(from: [replacement.id], to: previousThreadID, projectID: projID)
                }
                threads = old; projects = oldProjects; activeThreadID = oldID
            }
            return saved
        }
        threads[index] = replacement
        let saved = generate ? startGeneration(threadID: edited.id, providerOverride: providerOverride) : persistNow()
        if !saved { threads = old }
        return saved
    }
    func stopGeneration() {
        explicitStopRequested = true
        if let pending = activeRemoteResponse ?? PendingBackgroundResponseStore.load(), pending.threadID == generatingThreadID {
            clearRemoteResponse(for: pending.messageID)
            cancelRemoteResponse(pending)
        }
        backgroundRecoveryTask?.cancel()
        cancelLocalGeneration()
    }

    func cancelLocalGeneration() {
        isAgentPaused = false
        let pauseCont = agentPauseContinuation
        agentPauseContinuation = nil
        pauseCont?.resume()
        pendingSteeringNotes.removeAll()
        resolveApproval(false)
        generationTask?.cancel()
    }

    func resolveApproval(_ allowed: Bool) {
        pendingApproval = nil
        approvalContinuation?.resume(returning: allowed)
        approvalContinuation = nil
    }
    private func askApproval(_ approval: ToolApproval) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            approvalContinuation?.resume(returning: false)
            approvalContinuation = continuation
            pendingApproval = approval
        }
    }

    func translateReasoning(threadID: UUID, messageID: UUID) {
        guard !isTranslating, canPersist,
              let original = threads.first(where: { $0.id == threadID })?.messages.first(where: { $0.id == messageID }),
              original.reasoningTranslation == nil else { return }
        translationIssue = nil
        // The service that wrote the answer also translates its thinking.
        let provider: AIProvider = original.provider ?? .deepSeek
        guard isReady(provider) else {
            translationIssue = (threadID, messageID, provider == .deepSeek ? ChatError.missingKey.localizedDescription : subscription.readinessMessage)
            return
        }
        let request: ChatRequest
        do { request = try ReasoningTranslation.request(for: original) }
        catch { translationIssue = (threadID, messageID, error.localizedDescription); return }
        translatingThreadID = threadID
        translatingMessageID = messageID
        translationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.translatingThreadID = nil
                self.translatingMessageID = nil
                self.translationTask = nil
            }
            do {
                let buffer = TranslationBuffer()
                if self.isPreview {
                    buffer.value.consume(StreamEvent(content: "这是一段按需翻译的中文演示。", finishReason: "stop", isDone: true))
                } else {
                    try await self.streamModel(request, provider: provider,
                        subscriptionModel: original.subscriptionModel ?? self.settings.subscriptionModel,
                        onRestart: { buffer.value = TranslationAccumulator() }) { buffer.value.consume($0) }
                }
                try Task.checkCancellation()
                self.recordUsage(buffer.value.usage, model: provider == .deepSeek ? .flash : nil, at: Date(), provider: provider)
                let text = try buffer.value.result()
                guard let ti = self.threads.firstIndex(where: { $0.id == threadID }),
                      let mi = self.threads[ti].messages.firstIndex(where: { $0.id == messageID }),
                      self.threads[ti].messages[mi].reasoning == original.reasoning else { return }
                self.threads[ti].messages[mi].reasoningTranslation = text
                self.threads[ti].messages[mi].translationUsage = buffer.value.usage
                self.threads[ti].messages[mi].translatedBy = provider
                if !self.persistNow() {
                    // Keep the result in memory so a disk error does not trigger another paid request.
                    self.translationIssue = (threadID, messageID, "译文已生成，但暂未保存到本机。请保持应用打开并检查可用空间。")
                }
            } catch {
                if !Task.isCancelled && !(error is CancellationError) {
                    self.translationIssue = (threadID, messageID, "翻译未完成：\(error.localizedDescription)")
                }
            }
        }
    }

    func cancelTranslation() { translationTask?.cancel() }

    func isTranslating(threadID: UUID, messageID: UUID) -> Bool {
        translatingThreadID == threadID && translatingMessageID == messageID
    }

    func translationError(threadID: UUID, messageID: UUID) -> String? {
        guard translationIssue?.threadID == threadID, translationIssue?.messageID == messageID else { return nil }
        return translationIssue?.text
    }

    @discardableResult func startGeneration(threadID: UUID, providerOverride: AIProvider? = nil,
                             continuing: ChatMessage? = nil, recoveredEvents: [StreamEvent]? = nil) -> Bool {
        guard let ti = threads.firstIndex(where: { $0.id == threadID }), !isHidden(threads[ti]) else { return false }
        speech.stop()
        if isPreview {
            let previewAnswer = ChatMessage(role: .assistant, content: "这是界面预览中的示例回答。")
            threads[ti].messages.append(previewAnswer)
            if settings.shouldSuggestReplies, !isStudyThread(threads[ti]) {
                generateReplySuggestions(threadID: threadID, messageID: previewAnswer.id)
            }
            return true
        }
        let old = threads
        if let continuing, threads[ti].messages.last?.id != continuing.id { return false }
        let provider = providerOverride ?? self.provider(for: threads[ti])
        var configured = self.settings(for: threads[ti])
        let restored = continuing?.interruptedRound
        if let model = continuing?.model { configured.model = model }
        if let thinking = restored?.thinking { configured.thinkingEnabled = thinking }
        if let effort = restored?.effort { configured.effort = effort }
        if let limit = restored?.outputLimit { configured.maxOutputTokens = limit }
        let settings = configured
        let permPolicy = permissionPolicy(for: threadID)
        let researchModeOn = isResearchModeEnabled(for: threadID)
        let webChannel = WebSearchRouting.channel(for: provider)
        let searchQuery = threads[ti].messages.last(where: { $0.role == .user })?.content ?? ""
        let directURLsPresent = !WebText.extractURLs(from: searchQuery).isEmpty
        // 1.48 发链接先读: up to two links from what you wrote (not from an attached document),
        // read before the answer whenever this chat may go online, whatever the model can do.
        let linksInMessage = WebText.extractURLs(from: PendingDocumentCodec.extractEditableUserText(searchQuery))
        // Links to files (a picture, a PDF, a zip) are not pages to read: the model is told it can
        // download them instead (1.48.1).
        let pastedLinks = Array(linksInMessage.filter { !WebText.looksLikeFile($0) }.prefix(2))
        let fileLinks = Array(linksInMessage.filter { WebText.looksLikeFile($0) }.prefix(5))
        let useNativeOpenAIWebSearch = permPolicy != .chatOnly && (provider == .chatGPT && webChannel == .nativeChatGPT)
        let armImageGen = permPolicy != .chatOnly && (provider == .chatGPT && imageGenerationEnabled)
        if armImageGen { imageGenerationEnabled = false }
        let searchRequested: Bool = {
            guard permPolicy != .chatOnly else { return false }
            guard webSearchEnabled || researchModeOn else { return false }
            if useNativeOpenAIWebSearch { return false }
            switch webChannel {
            case .nativeChatGPT:
                return subscription.ready || directURLsPresent
            case .deepSeek:
                return provider == .deepSeek || hasKey || directURLsPresent
            case .directLinksOnly:
                return directURLsPresent
            }
        }()
        let searchContextHint: String = {
            let prior = threads[ti].messages.dropLast().suffix(4)
            return prior.map { msg in
                let prefix = msg.role == .user ? "用户：" : "助手："
                return prefix + String(msg.content.prefix(200))
            }.joined(separator: "\n")
        }()

        // Flash, ChatGPT, Colab, and Compatible read pictures directly (#16.2); V4 Pro uses cached/extracted vision notes (#18).
        let supportsDirectVision = ToolCapabilityRegistry.supportsDirectVision(provider: provider, deepSeekModel: settings.model)
        let loader: ((String) -> String?)? = supportsDirectVision ? { ImageStore.dataURL(named: $0) } : nil
        let needsProVisionBridge = !supportsDirectVision && provider == .deepSeek && settings.model == .pro
        let cachedVisionResolver: ((ChatMessage) -> String?)? = needsProVisionBridge ? { [visionCache] msg in
            guard let imgs = msg.images, !imgs.isEmpty else { return nil }
            return visionCache.cachedDescription(for: Array(imgs.prefix(4)))
        } : nil
        let chatProject = project(threads[ti].projectID)
        let pureRP = isPureRoleplay(threads[ti])
        var specs: [ToolSpec] = [], notes: [String] = []
        let canRunTools = !pureRP && permPolicy != .chatOnly
            && ToolCapabilityRegistry.supportsFunctionTools(
                provider: provider,
                colabToolsEnabled: settings.colabOptions.tools,
                compatibleToolsEnabled: compatible.configuration.allowsTools
            )
        let sessionPrefs = sessionAgentPrefs.preferences(for: threadID)
        let hasStudyTools = chatProject?.studySubject != nil && canRunTools
        let useDrive = canRunTools && (chatProject?.driveTools ?? sessionPrefs.driveEnabled ?? drive.connected)
        let useGitHub = canRunTools && (chatProject?.githubTools ?? sessionPrefs.githubEnabled ?? github.connected)
        let useWeb = canRunTools && (chatProject?.webTools ?? sessionPrefs.webEnabled ?? true)
        let mayGoOnline = !pureRP && permPolicy != .chatOnly && (chatProject?.webTools ?? sessionPrefs.webEnabled ?? true)
        let readsPastedLinks = !pastedLinks.isEmpty && mayGoOnline
        let chatGPTBuiltInWebSearch = useNativeOpenAIWebSearch && (webSearchEnabled || researchModeOn || useWeb)
        // The study context depends on the latest question, so it travels with that question
        // instead of changing the system prompt (and breaking the context cache) every turn.
        var studyNote: String?
        if chatProject?.studySubject != nil {
            do { studyNote = try studyContext(for: threads[ti]) }
            catch { studyIssue = error.localizedDescription; errorMessage = error.localizedDescription; return false }
            if hasStudyTools {
                specs += StudyTools.specs
                if let subject = chatProject?.studySubject { specs += StudyLessonTools.specs(for: subject) }
                if chatProject?.studySubject == .english {
                    specs += StudyWordTools.specs + StudyReadingTools.specs
                    notes.append(StudyWordTools.note)
                }
            }
        }
        if useDrive { specs += DriveTools.specs; notes.append(DriveTools.systemNote) }
        if useGitHub { specs += GitHubTools.specs; notes.append(GitHubTools.systemNote) }
        if useWeb {
            if useNativeOpenAIWebSearch {
                // Use OpenAI's built-in web_search instead of DeepSeek-backed web_search function tool.
                specs += WebTools.readOnlySpecs
                notes.append(WebTools.nativeOpenAISystemNote)
            } else {
                specs += WebTools.specs
                notes.append(WebTools.systemNote)
            }
        }
        let requestedDeliverable = DocumentDeliverableRouter.detectExplicitRequest(in: searchQuery)
        let hasProjectDocs = chatProject.map { projectLibrary.hasDatabase(for: $0.id) || !$0.documents.isEmpty } ?? false
        if canRunTools {
            if chatProject != nil, hasProjectDocs {
                specs += ProjectLibraryTools.specs
                notes.append(ProjectLibraryTools.systemNote)
            }
            specs += DocumentStudioTools.specs
            notes.append(DocumentStudioTools.systemNote)
            specs += SandboxTools.specs
            notes.append(SandboxTools.systemNote)
            specs += WorkspaceReaderTools.specs
            notes.append(WorkspaceReaderTools.systemNote)
            specs += SermoGovernanceTools.specs(emperorEnabled: SermoGovernance.isEnabled)
            notes.append(SermoGovernanceTools.systemNote(emperorEnabled: SermoGovernance.isEnabled))
            // 1.48: downloads (when this chat may go online) and the 下载 folder.
            specs += FileTools.workspaceSpecs
            if useWeb { specs += FileTools.downloadSpecs }
            notes.append(FileTools.systemNote)
            if chatProject != nil {
                notes.append("当前项目的下载、缓存和导入附件仅存于项目私有工作区。请从聊天文件卡片分享或导出，不能直接在系统下载目录找到。")
            }
        } else if let requestedDeliverable {
            let reason: DeliverableToolsUnavailableReason
            if pureRP {
                reason = .pureRoleplay
            } else if permPolicy == .chatOnly {
                reason = .chatOnlyPolicy
            } else {
                reason = .providerToolsDisabled(provider)
            }
            notes.append(DocumentDeliverableRouter.toolsUnavailableSystemNote(for: requestedDeliverable, reason: reason))
        }
        if armImageGen {
            notes.append("用户已在本次对话中开启生图功能。请根据用户描述直接调用内置 image_generation 工具绘制高清图片，并用简短中文说明画面亮点。")
        }
        if canRunTools,
           let manualBundle = OperationManualTools.systemPromptNote(
               book: operationManual,
               studySubject: hasStudyTools ? chatProject?.studySubject : nil,
               usesDrive: useDrive,
               usesGitHub: useGitHub,
               usesWeb: useWeb,
               allowGeneralOnly: true
           ) {
            if manualBundle.includeTools { specs += OperationManualTools.specs }
            notes.append(manualBundle.note)
        }
        var turnNotes: [String] = []
        if permPolicy != .chatOnly && ToolCapabilityRegistry.shouldUseAgentResearchPrompt(
            userText: searchQuery,
            explicitResearchMode: researchModeOn,
            hasTools: !specs.isEmpty || chatGPTBuiltInWebSearch
        ) {
            turnNotes.append(ToolCapabilityRegistry.researchAgentSystemNote)
        }
        let usesTools = !specs.isEmpty
        // {{时间}} and the other placeholders are filled in here, for this request only.
        // Static/dynamic boundary (CC Prompt Caching optimization): keep `systemPrompt` static across minutes
        // by attaching minute-level time notes to the latest user turn rather than the system prefix.
        let now = Date()
        let variables = PromptVariables.Context(now: now, userName: userName,
                                                modelName: modelTitle(for: provider))
        // 1.46: the memory part of the system prompt is fixed per conversation; entries that only
        // matter for this question ride along with it.
        var memoryBlock: String?? = nil
        var memoryNote: String?
        if let proj = chatProject, proj.studySubject == nil {
            let parts = memoryParts(for: threads[ti], project: proj,
                                    query: PendingDocumentCodec.extractEditableUserText(searchQuery), now: now)
            memoryBlock = .some(parts.block)
            memoryNote = parts.note
            if parts.renewed {
                threads[ti].memorySnapshot = parts.block ?? ""
                threads[ti].memorySnapshotAt = now
            }
        }
        if chatProject == nil { memoryBlock = .some(globalMemoryBlock(now: now)) }
        let basePrompt = normalSystemPrompt(for: threads[ti], resolving: variables, memoryBlock: memoryBlock)
        let systemPrompt = ([basePrompt] + notes).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n\n")
        let history = continuing == nil ? threads[ti].messages : Array(threads[ti].messages.dropLast())
        let latestUserID = history.last(where: { $0.role == .user })?.id
        let uncachedProImageTurns: [(content: String, images: [String], isLatest: Bool)] = {
            guard needsProVisionBridge else { return [] }
            let picTurns = history.filter { $0.role == .user && !($0.images ?? []).isEmpty }.suffix(ChatRequest.imageMessageLimit)
            return picTurns.compactMap { msg in
                let imgs = Array((msg.images ?? []).prefix(4))
                guard !imgs.isEmpty, visionCache.cachedDescription(for: imgs) == nil else { return nil }
                return (content: msg.content, images: imgs, isLatest: msg.id == latestUserID)
            }
        }()
        let requestContextBudget: Int? = {
            if provider == .compatible {
                return compatible.configuration.resolvedContextByteBudget()
            }
            if provider == .chatGPT,
               let window = subscription.models.first(where: { $0.slug == settings.subscriptionModel })?.contextWindow,
               window > 0 {
                return max(ChatRequest.contextByteBudget, min(window * 3, 2_400_000))
            }
            return nil
        }()
        let echoDeepSeekReasoning = usesTools && (provider == .deepSeek || (provider == .compatible && compatible.configuration.isDeepSeekTarget()))
        var built = ChatRequest(settings: settings, messages: history, imageLoader: loader,
                                imageNoteResolver: cachedVisionResolver, systemPrompt: systemPrompt,
                                includeReasoning: echoDeepSeekReasoning,
                                contextByteBudget: requestContextBudget)
            .withTools(specs)
        if RequestUsageTrace.enabled {
            built.debugProjectSources = (chatProject?.documents ?? []).filter(\.isIncluded).map { "《\($0.name)》\n\($0.text)" }
            if let studyNote { built.debugProjectSources.append(studyNote) }
        }
        var timeText: String?
        if chatProject?.timeAwareness != false,
           let last = threads[ti].messages.lastIndex(where: { $0.role == .user }) {
            let previous = last > 0 ? threads[ti].messages[last - 1].createdAt : nil
            let timeNote = PromptVariables.currentTimeNote(variables)
            let text = PromptVariables.elapsedNote(since: previous, context: variables).map { timeNote + "\n" + $0 } ?? timeNote
            timeText = text
            built = built.prefixingLastUserMessage(text)
        }
        if let studyNote, !studyNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            built = built.prefixingLastUserMessage(studyNote)
        }
        if let memoryNote { built = built.prefixingLastUserMessage(memoryNote) }
        // 1.46 先判断再取用. Routines and looking back work with every service; going out without
        // tools is for DeepSeek, where a request with tools bills every earlier turn's reasoning.
        let latestText = PendingDocumentCodec.extractEditableUserText(searchQuery)
        let hasDocuments = !PendingDocumentCodec.decode(searchQuery).attachments.isEmpty
        let projectSkills = chatProject?.skills ?? []
        let explicitSkill = ProjectSkills.explicit(in: latestText, skills: projectSkills)
        if let explicitSkill { built = built.prefixingLastUserMessage(ProjectSkills.note(explicitSkill)) }
        var routingDraft: TurnRouting?
        // Pure role-play never asks the router (1.48.1): it has no tools to decide about.
        if settings.routesTurns, !pureRP, !hasStudyTools, !researchModeOn, !armImageGen {
            let canGoPlain = !hasDocuments && provider == .deepSeek && canRunTools && requestedDeliverable == nil
            let looseDocs = chatProject.map { projectLibrary.hasDatabase(for: $0.id) || $0.documents.contains { !$0.isIncluded } } ?? false
            let hasDocs = looseDocs && (canGoPlain || !canRunTools)
            let pastChats = chatProject.map { proj in
                threads(in: proj.id).contains { $0.id != threadID && $0.keepsOutOfMemory != true && $0.messages.count >= 2 }
            } ?? false
            let skillHints = ProjectSkills.hints(projectSkills.filter { $0.id != explicitSkill?.id })
            if canGoPlain || hasDocs || pastChats || !skillHints.isEmpty {
                var plain: ChatRequest?
                if canGoPlain {
                    var request = ChatRequest(settings: settings, messages: history, imageLoader: loader,
                                              imageNoteResolver: cachedVisionResolver, systemPrompt: basePrompt,
                                              includeReasoning: false)
                    if let timeText { request = request.prefixingLastUserMessage(timeText) }
                    if let memoryNote { request = request.prefixingLastUserMessage(memoryNote) }
                    if let explicitSkill { request = request.prefixingLastUserMessage(ProjectSkills.note(explicitSkill)) }
                    // 1.48.1: said plainly, so the model does not conclude (or remember) that it
                    // has no tools at all.
                    request.debugProjectSources = built.debugProjectSources
                    plain = request.prefixingLastUserMessage(TurnRouter.plainTurnNote)
                }
                let recent = history.filter { !$0.content.isEmpty && ($0.role == .user || $0.state == .complete) }
                    .dropLast().suffix(4)
                    .map { TurnRouter.Line(role: $0.role == .user ? "用户" : "助手", text: $0.content) }
                routingDraft = TurnRouting(
                    context: TurnRouter.Context(
                        latest: latestText,
                        recent: Array(recent),
                        webAllowed: canGoPlain && useWeb && (webChannel != .directLinksOnly || directURLsPresent),
                        hasDocs: hasDocs,
                        hasChats: pastChats,
                        skills: skillHints,
                        offersTools: canGoPlain),
                    plain: plain)
            }
        }
        let routing = routingDraft
        for note in turnNotes { built = built.prefixingLastUserMessage(note) }
        if let requestedDeliverable, canRunTools {
            built = built.prefixingLastUserMessage(
                DocumentDeliverableRouter.turnLevelDirective(
                    for: requestedDeliverable,
                    isProjectChat: chatProject != nil,
                    hasProjectDocs: hasProjectDocs
                )
            )
        }
        if let continuing {
            if let restored, !restored.summaries.isEmpty || !restored.steering.isEmpty {
                built = built.prefixingLastUserMessage(restored.context)
            }
            if recoveredEvents == nil {
                if !continuing.content.isEmpty {
                    var previous = APIMessage(role: "assistant", content: String(continuing.content.suffix(48_000)))
                    if echoDeepSeekReasoning, !continuing.reasoning.isEmpty { previous.reasoningContent = String(continuing.reasoning.suffix(8000)) }
                    built = built.appending([previous])
                }
                let activities = continuing.toolActivity?.suffix(10).map { String($0.title.prefix(120)) }.joined(separator: "、") ?? ""
                let prompt = continuing.content.isEmpty
                    ? "上次在思考或调用工具时中断，尚无正文。请接着原问题完成回答。之前的思考片段和活动仅供参考：\n\(continuing.reasoning.suffix(2000))\n\(activities)"
                    : "请从截断处直接继续，拼接到上段末尾，不要复述或另加开场。"
                built = built.appending([APIMessage(role: "user", content: sanitized(prompt) + "\n已执行的操作不要重复执行。")])
            }
        }
        let request = built
        var answer = continuing ?? ChatMessage(role: .assistant, state: .streaming, model: provider == .deepSeek ? settings.model : nil)
        answer.state = .streaming
        answer.note = nil
        answer.finishReason = nil
        answer.interruptedRound = nil
        answer.provider = provider
        if provider == .chatGPT {
            answer.modelInputWindow = subscription.models.first(where: { $0.slug == settings.subscriptionModel })?.contextWindow
        } else if provider == .colab {
            answer.modelInputWindow = min(max(settings.colabOptions.context, 1024), 262144)
        } else if provider == .compatible {
            answer.modelInputWindow = compatible.configuration.resolvedContextWindow()
        } else if provider == .deepSeek {
            answer.modelInputWindow = 1_000_000
        }
        if provider == .colab { answer.colabModel = colab.configuration.model }
        let subscriptionModel = continuing?.subscriptionModel ?? settings.subscriptionModel
        let subscriptionEffort = restored?.subscriptionEffort ?? settings.selectedSubscriptionEffort
        if provider == .chatGPT { answer.provider = .chatGPT; answer.subscriptionModel = subscriptionModel }
        if continuing != nil { threads[ti].messages.removeLast() }
        threads[ti].messages.append(answer)
        threads[ti].updatedAt = Date()
        let key = apiKey, ghToken = github.savedToken, answerID = answer.id
        guard persistNow() else { threads = old; return false }
        explicitStopRequested = false
        toolRoundState = restored ?? ToolRoundState(model: settings.model, thinking: settings.thinkingEnabled,
            effort: settings.effort, subscriptionEffort: subscriptionEffort, outputLimit: settings.maxOutputTokens,
            expected: canRunTools ? requestedDeliverable : nil)
        if recoveredEvents == nil {
            countedUsageBeforeContinuation = continuing?.usage
            // A manual continuation is a new request, not a replay of the stopped tool round.
            toolRoundState.completed.removeAll()
            toolRoundState.remainingRounds = ToolLoop.maxRounds
        }
        pendingRenderedPageImages.removeAll()
        progressTracker.startedAt = Date()
        live.begin(messageID: answerID, startedAt: progressTracker.startedAt)
        if let continuing { live.append(content: continuing.content, reasoning: continuing.reasoning) }
        studyOutputGuard = StudyOutputGuard()
        isAgentPaused = false
        pendingSteeringNotes.removeAll()
        generatingThreadID = threadID
        refreshIdleTimerLock()
        generationProgress = ChatStreamProgress(phase: .connecting, elapsedSeconds: 0, receivedBytes: 0, httpStatus: nil)
        beginBackgroundGenerationTask()
        generationTask = Task { [weak self] in
            guard let self else { return }
            defer { self.endBackgroundGenerationTask() }
            do {
                var outgoing = request
                var runsTools = usesTools
                var routedWebQuery: String?
                if continuing == nil, let routing {
                    let plan = await self.planTurn(routing.context, thread: self.threads.first(where: { $0.id == threadID }))
                    try Task.checkCancellation()
                    if let plain = routing.plain, !plan.tools {
                        outgoing = plain
                        runsTools = false
                        if plan.web { routedWebQuery = plan.webQuery ?? searchQuery }
                    }
                    let tag = answerID.uuidString.prefix(6)
                    if let query = plan.docsQuery, let proj = chatProject {
                        let id = "route-docs-\(tag)"
                        do {
                            let note = try await self.projectMaterialNote(query, project: proj)
                            if RequestUsageTrace.enabled, let note { outgoing.debugProjectSources.append(note) }
                            outgoing = outgoing.prefixingLastUserMessage(note ?? "【项目资料】本次检索没有匹配原文，回答时请说明。")
                            self.record(ToolActivity(id: id, title: note == nil ? "项目资料未找到匹配" : "查阅项目资料：\(String(query.prefix(24)))",
                                status: .done, detail: nil, kind: "library"), threadID: threadID, answerID: answerID)
                        } catch {
                            outgoing = outgoing.prefixingLastUserMessage("【项目资料】本次未能读取文献库，回答时请说明，勿据此声称查无资料。")
                            self.record(ToolActivity(id: id, title: "项目资料读取失败", status: .failed,
                                detail: error.localizedDescription, kind: "library"), threadID: threadID, answerID: answerID)
                        }
                        try Task.checkCancellation()
                    }
                    if let query = plan.chatsQuery, let proj = chatProject,
                       let found = await self.pastChatsNote(query, projectID: proj.id, excluding: threadID) {
                        outgoing = outgoing.prefixingLastUserMessage(found.note)
                        self.record(ToolActivity(id: "route-chats-\(tag)",
                            title: "翻看以前的对话：\(String(query.prefix(24)))", status: .done,
                            detail: found.titles.joined(separator: "\n"), kind: "recall"),
                            threadID: threadID, answerID: answerID)
                    }
                    if let name = plan.skill, let skill = projectSkills.first(where: { $0.name == name }) {
                        outgoing = outgoing.prefixingLastUserMessage(ProjectSkills.note(skill))
                        self.record(ToolActivity(id: "route-skill-\(tag)",
                            title: "按固定做法「\(skill.name)」", status: .done, detail: nil, kind: "skill"),
                            threadID: threadID, answerID: answerID)
                    }
                }
                if !uncachedProImageTurns.isEmpty && !key.isEmpty {
                    for turn in uncachedProImageTurns {
                        try await self.waitIfAgentPaused()
                        if let ocrNote = await self.extractImageOCRNote(imageNames: turn.images, key: key) {
                            if turn.isLatest {
                                outgoing = outgoing.prefixingLastUserMessage(ocrNote)
                            } else {
                                outgoing = outgoing.prefixingUserMessage(matching: turn.content, with: ocrNote)
                            }
                        }
                        try Task.checkCancellation()
                    }
                }
                // 1.48 发链接先读: the links in your message are read before the answer starts, so
                // it works from the page itself, or says why the page could not be read, instead
                // of searching for the address. A search you switched on reads them itself.
                if continuing == nil && readsPastedLinks && !searchRequested {
                    try await self.waitIfAgentPaused()
                    let linkID = "link-read-\(answerID.uuidString.prefix(6))"
                    let hosts = pastedLinks.compactMap(\.host).joined(separator: "、")
                    self.searchingThreadID = threadID
                    self.record(ToolActivity(id: linkID, title: "正在读取你发的链接：\(hosts)", status: .running,
                                             detail: nil, kind: "web"), threadID: threadID, answerID: answerID)
                    let reading = await WebSearchClient().readLinks(pastedLinks, key: key, githubToken: ghToken)
                    self.searchingThreadID = nil
                    try Task.checkCancellation()
                    let readCount = reading.sources.count
                    let title: String
                    if readCount == pastedLinks.count {
                        title = "已读取你发的链接：\(hosts)"
                    } else if readCount == 0 {
                        title = "没读到你发的链接"
                    } else {
                        title = "读到 \(readCount) 个链接，\(pastedLinks.count - readCount) 个没读到"
                    }
                    self.record(ToolActivity(id: linkID, title: title, status: readCount == 0 ? .failed : .done,
                                             detail: reading.searchLog.isEmpty ? nil : reading.searchLog, kind: "web"),
                                threadID: threadID, answerID: answerID)
                    if readCount > 0,
                       let ti = self.threads.firstIndex(where: { $0.id == threadID }),
                       let mi = self.threads[ti].messages.firstIndex(where: { $0.id == answerID }) {
                        self.threads[ti].messages[mi].webSources = reading.sources
                    }
                    outgoing = outgoing.addingWebContext(reading.context)
                    // The page is what the question is about: no keyword search for the address as well.
                    if let query = routedWebQuery, !WebText.extractURLs(from: query).isEmpty { routedWebQuery = nil }
                }
                if mayGoOnline && !fileLinks.isEmpty {
                    outgoing = outgoing.addingWebContext(WebText.fileLinksNote(fileLinks, canDownload: runsTools))
                }
                if continuing == nil && (searchRequested || routedWebQuery != nil) {
                    try await self.waitIfAgentPaused()
                    self.searchingThreadID = threadID
                    let deepSearchID = "web-deep-\(answerID.uuidString.prefix(6))"
                    let query = routedWebQuery ?? searchQuery
                    self.record(ToolActivity(
                        id: deepSearchID,
                        title: webChannel == .nativeChatGPT ? "正在进行 ChatGPT 联网检索" : "正在深度联网探索与核对网页",
                        status: .running,
                        detail: routedWebQuery == nil ? nil : "检索词：\(query)",
                        kind: "web"
                    ), threadID: threadID, answerID: answerID)
                    var found: WebSearchResult?
                    do {
                        if webChannel == .nativeChatGPT && self.subscription.ready && !directURLsPresent {
                            found = try await self.subscription.quickWebSearch(query: query, model: subscriptionModel)
                        } else {
                            let effectiveKey = (webChannel == .directLinksOnly) ? "" : key
                            found = try await WebSearchClient().searchOrReadDirectURLs(
                                query: query,
                                contextHint: searchContextHint,
                                key: effectiveKey,
                                githubToken: ghToken
                            )
                        }
                    } catch {
                        self.searchingThreadID = nil
                        // A search you switched on yourself fails the answer as before; one the
                        // router asked for is skipped and the answer goes on without it.
                        if searchRequested || error is CancellationError || Task.isCancelled { throw error }
                        self.record(ToolActivity(id: deepSearchID, title: "联网检索没有完成，先不带网页回答",
                            status: .failed, detail: error.localizedDescription, kind: "web"),
                            threadID: threadID, answerID: answerID)
                    }
                    self.searchingThreadID = nil
                    if let result = found {
                        if let ti = self.threads.firstIndex(where: { $0.id == threadID }),
                           let mi = self.threads[ti].messages.firstIndex(where: { $0.id == answerID }) {
                            let earlier = self.threads[ti].messages[mi].webSources ?? []
                            self.threads[ti].messages[mi].webSources = earlier
                                + result.sources.filter { source in !earlier.contains { $0.url == source.url } }
                            self.threads[ti].messages[mi].searchUsage = result.usage
                        }
                        let onlyUnreadLinks = result.sources.isEmpty && !result.unreadLinks.isEmpty
                        self.record(ToolActivity(
                            id: deepSearchID,
                            title: onlyUnreadLinks ? "没读到你发的链接"
                                : webChannel == .nativeChatGPT
                                ? "ChatGPT 联网检索 · \(result.sources.count) 篇来源"
                                : "深度联网探索 · 已核对 \(result.sources.count) 篇网页",
                            status: onlyUnreadLinks ? .failed : .done,
                            detail: result.searchLog.isEmpty ? nil : result.searchLog,
                            kind: "web"
                        ), threadID: threadID, answerID: answerID)
                        self.recordUsage(result.usage, model: nil, at: Date(), provider: webChannel == .nativeChatGPT ? .chatGPT : nil)
                        self.persistNow()
                        try Task.checkCancellation()
                        outgoing = outgoing.addingWebContext(result.context)
                    }
                }
                let staticReqSummary = request.diagnosticSummary
                let modelTitleForDiag = provider == .chatGPT ? subscriptionModel : request.model
                let onProgress: @MainActor (ChatStreamProgress) -> Void = { [weak self] update in
                    self?.progressTracker.progress = update
                    self?.progressTracker.lastDiagnostic = SermoGovernanceTools.redactSecrets(in: update.diagnostic(model: modelTitleForDiag, endpoint: provider.rawValue) + "\n" + staticReqSummary)
                }
                let onEvent: @MainActor (StreamEvent) -> Void = { [weak self] event in
                    self?.receive(event, threadID: threadID, messageID: answerID)
                }
                if recoveredEvents != nil && !runsTools { throw ToolError.disabledTool("已暂停工具调用") }
                if runsTools {
                    let total = try await self.runToolLoop(outgoing, key: key, threadID: threadID, answerID: answerID,
                        subscriptionModel: subscriptionModel, subscriptionEffort: subscriptionEffort,
                        nativeWebSearch: chatGPTBuiltInWebSearch, nativeImageGeneration: armImageGen,
                        expectedDeliverable: self.toolRoundState.expected,
                        recoveredEvents: recoveredEvents, previousUsage: continuing?.usage,
                        onProgress: onProgress, onEvent: onEvent)
                    self.storeUsage(total, threadID: threadID, answerID: answerID)
                } else {
                    var streamReq = outgoing
                    var accumulated: TokenUsage? = continuing?.usage
                    for pass in 0..<4 {
                        try await self.waitIfAgentPaused()
                        let priorText = self.live.content
                        self.beginRequest(threadID: threadID, answerID: answerID)
                        var receipt: TokenUsage?
                        defer {
                            accumulated = TokenUsage.combined(accumulated, receipt)
                            self.storeUsage(accumulated, threadID: threadID, answerID: answerID)
                        }
                        try await RequestUsageTrace.$answerID.withValue(answerID) {
                            try await self.streamModel(streamReq, provider: provider, subscriptionModel: subscriptionModel,
                                effort: subscriptionEffort, colabOptions: settings.colabOptions, summary: provider == .chatGPT,
                                nativeWebSearch: chatGPTBuiltInWebSearch, nativeImageGeneration: armImageGen && pass == 0,
                                allowCloudBackground: true, onProgress: onProgress, onRestart: {
                                    receipt = nil
                                    self.restartColabOutput(threadID: threadID, messageID: answerID, content: priorText)
                                }, onEvent: { event in
                                    if let usage = event.usage { receipt = usage }
                                    onEvent(event)
                                })
                        }
                        try Task.checkCancellation()
                        let steered = self.drainSteeringNotes()
                        guard !steered.isEmpty, pass < 3 else { break }
                        self.flushPending()
                        let currentText = self.live.content
                        if !currentText.isEmpty {
                            streamReq = streamReq.appending([APIMessage(role: "assistant", content: currentText)])
                            onEvent(StreamEvent(content: "\n\n"))
                        }
                        streamReq = streamReq.appending([APIMessage(role: "user", content: "【用户中途补充要求】\n" + steered.joined(separator: "\n"))])
                    }
                }
                try Task.checkCancellation()
                self.clearRemoteResponse(for: answerID)
                self.finish(threadID: threadID, messageID: answerID, state: .complete)
            } catch {
                if !Task.isCancelled && !self.isRecoverableStreamDisconnect(error) {
                    self.clearRemoteResponse(for: answerID)
                }
                if let pending = self.activeRemoteResponse, pending.messageID == answerID,
                   PendingBackgroundResponseStore.load()?.responseID == pending.responseID {
                    self.finish(threadID: threadID, messageID: answerID, state: .stopped, note: "已转入云端后台继续生成，回到前台将自动同步结果。")
                } else if !self.explicitStopRequested && (Task.isCancelled || self.isRecoverableStreamDisconnect(error)) {
                    self.finish(threadID: threadID, messageID: answerID, state: .stopped, note: "切到后台或网络波动导致连接暂停，已保留当前内容，可点下方「继续生成」无缝接着写。")
                } else if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                    self.finish(threadID: threadID, messageID: answerID, state: .stopped, note: "已停止生成。")
                } else {
                    if let failure = error as? ChatConnectionFailure { self.lastConnectionDiagnostic = self.sanitized(failure.diagnostic + "\n" + request.diagnosticSummary) }
                    let detail = (error as? URLError).map { self.networkMessage($0) } ?? error.localizedDescription
                    self.finish(threadID: threadID, messageID: answerID, state: .failed, note: self.sanitized(detail))
                }
            }
            self.searchingThreadID = nil
            self.generatingThreadID = nil
            self.generationProgress = nil
            self.generationTask = nil
            self.refreshIdleTimerLock()
            self.persistNow()
            self.resumePendingBackgroundResponseIfNeeded()
            guard self.threads.first(where: { $0.id == threadID })?.messages.last?.state == .complete else { return }
            self.updateMemoryAfterAnswer(threadID: threadID)
            self.considerCompactionOffer(threadID: threadID)
            if self.settings.shouldSuggestReplies, self.activeThreadID == threadID,
               !self.isStudyThread(self.threads.first(where: { $0.id == threadID })) {
                self.generateReplySuggestions(threadID: threadID, messageID: answerID)
            }
        }
        return true
    }

    private func extractImageOCRNote(imageNames: [String], key: String) async -> String? {
        guard !imageNames.isEmpty else { return nil }
        if let cached = visionCache.cachedDescription(for: imageNames) {
            return cached
        }
        generationProgress = ChatStreamProgress(phase: .thinking, elapsedSeconds: 0, receivedBytes: 0, httpStatus: nil)
        lastConnectionDiagnostic = "正在识别附图内容（共 \(imageNames.count) 张）…"
        let dataURLs = imageNames.compactMap { ImageStore.dataURL(named: $0) }
        var hasReadableImage = !dataURLs.isEmpty
        if !dataURLs.isEmpty {
            do {
                let (rawVisionText, visionUsage) = try await DeepSeekVisionBridge.describeImagesWithUsage(dataURLs: dataURLs, key: key)
                if let visionUsage {
                    recordUsage(visionUsage, model: .flash, at: Date(), provider: .deepSeek)
                }
                let visionText = rawVisionText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !visionText.isEmpty {
                    let formatted = "【用户附图内容（已自动提取图中全部文字与画面信息）】\n\(visionText)"
                    visionCache.storeDescription(formatted, for: imageNames)
                    return formatted
                }
            } catch {
                if error is CancellationError || Task.isCancelled { return nil }
            }
        }
        if Task.isCancelled { return nil }

        let client = DeepSeekOCRClient()
        var blocks: [String] = []
        for (index, name) in imageNames.enumerated() {
            if Task.isCancelled { return nil }
            guard let data = ImageStore.jpegData(named: name) else { continue }
            hasReadableImage = true
            do {
                let pages = try await client.recognize(
                    data: data,
                    fileName: "image_\(index + 1).jpg",
                    mimeType: "image/jpeg",
                    key: key
                )
                let text = pages.keys.sorted()
                    .compactMap { pages[$0] }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
                if !text.isEmpty {
                    let trimmed = text.count > 12_000 ? String(text.prefix(12_000)) + "……" : text
                    blocks.append("【附图 \(index + 1) OCR 识别文字】\n\(trimmed)")
                }
            } catch {
                if error is CancellationError || Task.isCancelled { return nil }
            }
        }
        if blocks.isEmpty {
            return hasReadableImage
                ? "（当前未能自动提取附图内容，\(DeepSeekModel.pro.title) 暂无法查看图片细节，请根据文字作答或请用户补充描述。）"
                : nil
        }
        let ocrFormatted = """
        以下为你附带的 \(imageNames.count) 张图片通过 DeepSeek OCR 提取的文字内容（\(DeepSeekModel.pro.title) 暂不直接接收图像像素，仅提供图中文字识别结果）：
        \(blocks.joined(separator: "\n\n"))
        """
        visionCache.storeDescription(ocrFormatted, for: imageNames)
        return ocrFormatted
    }
    // One answer that may call tools: stream, run what the model asked for, send the
    // results back, repeat. Text and thinking from every round land in the same answer.
    // Returns the usage of all rounds together; it is also written to the answer after
    // every round, so stopping or a failure midway still counts the rounds already paid for.
    func runToolLoop(_ first: ChatRequest, key: String, threadID: UUID, answerID: UUID,
                             subscriptionModel: String? = nil, subscriptionEffort: SubscriptionEffort = .automatic,
                             nativeWebSearch: Bool = false, nativeImageGeneration: Bool = false,
                             expectedDeliverable: DeliverableFormat? = nil,
                             recoveredEvents: [StreamEvent]? = nil, previousUsage: TokenUsage? = nil,
                             onProgress: @escaping @MainActor (ChatStreamProgress) -> Void,
                             onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws -> TokenUsage? {
        var request = first
        let provider = threads.first(where: { $0.id == threadID })?.messages.first(where: { $0.id == answerID })?.provider ?? .deepSeek
        var total: TokenUsage? = previousUsage
        var didEnforceDeliverable = toolRoundState.enforced
        let rounds = min(ToolLoop.maxRounds, max(1, toolRoundState.remainingRounds))
        for round in 0..<rounds {
            toolRoundState.remainingRounds = rounds - round
            try await waitIfAgentPaused()
            let last = round == rounds - 1
            if last { request = request.answeringWithoutTools() }
            let buffer = ToolRoundBuffer()
            let prefixContent = live.content, prefixReasoning = live.reasoning
            do {
                if round == 0, let recoveredEvents {
                    for event in recoveredEvents { buffer.consume(event) }
                } else {
                    beginRequest(threadID: threadID, answerID: answerID)
                    let thread = threads.first(where: { $0.id == threadID })
                    try await RequestUsageTrace.$answerID.withValue(answerID) {
                        try await streamModel(request, provider: provider, subscriptionModel: subscriptionModel, effort: subscriptionEffort,
                                              colabOptions: settings(for: thread).colabOptions, summary: provider == .chatGPT,
                                              nativeWebSearch: nativeWebSearch && !last,
                                              nativeImageGeneration: nativeImageGeneration && round == 0,
                                              allowCloudBackground: true, onProgress: onProgress, onRestart: {
                            buffer.reset()
                            self.restartColabOutput(threadID: threadID, messageID: answerID, content: prefixContent, reasoning: prefixReasoning)
                        }) { event in
                            buffer.consume(event)
                            onEvent(event)
                        }
                    }
                }
                try Task.checkCancellation()
            } catch {
                storeUsage(TokenUsage.combined(total, buffer.usage), threadID: threadID, answerID: answerID)
                throw error
            }
            total = TokenUsage.combined(total, buffer.usage)
            storeUsage(total, threadID: threadID, answerID: answerID)
            let calls = buffer.collector.calls
            if !buffer.reasoning.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!calls.isEmpty || round > 0) {
                var run = agentRunStore.record(for: answerID) ?? AgentRunRecord(
                    messageID: answerID,
                    threadID: threadID,
                    phase: isAgentPaused ? .paused : .running
                )
                run.appendPlanningNote(buffer.reasoning)
                agentRunStore.save(run, flushImmediately: false)
                agentRunRevision += 1
            }
            let steered = drainSteeringNotes()
            if calls.isEmpty {
                if let expected = expectedDeliverable,
                   !didEnforceDeliverable,
                   !last,
                   !deliverables.deliverables(forMessage: answerID).contains(where: { $0.format == expected }) {
                    didEnforceDeliverable = true
                    toolRoundState.enforced = true
                    flushPending()
                    let keptReasoning = live.reasoning
                    restartColabOutput(threadID: threadID, messageID: answerID, content: "", reasoning: keptReasoning)
                    record(ToolActivity(
                        id: "enforce-doc-\(answerID.uuidString.prefix(6))",
                        title: "触发本地真实 \(expected.displayLabel) 文件生成工具",
                        status: .running,
                        detail: "检测到首轮未调用文档工具，已自动纠正并要求生成真实可下载文件。",
                        kind: "studio"
                    ), threadID: threadID, answerID: answerID)
                    if !buffer.content.isEmpty || !buffer.reasoning.isEmpty || !buffer.subscriptionItems.isEmpty {
                        var assistantTurn = APIMessage(role: "assistant", content: buffer.content)
                        if !buffer.reasoning.isEmpty { assistantTurn.reasoningContent = buffer.reasoning }
                        assistantTurn.subscriptionItems = buffer.subscriptionItems
                        request = request.appending([assistantTurn])
                    }
                    request = request.appending([APIMessage(
                        role: "user",
                        content: DocumentDeliverableRouter.correctiveRetryDirective(for: expected)
                    )])
                    continue
                }
                if !steered.isEmpty, !last {
                    if !buffer.content.isEmpty || !buffer.reasoning.isEmpty || !buffer.subscriptionItems.isEmpty {
                        var assistantTurn = APIMessage(role: "assistant", content: buffer.content)
                        if !buffer.reasoning.isEmpty { assistantTurn.reasoningContent = buffer.reasoning }
                        assistantTurn.subscriptionItems = buffer.subscriptionItems
                        request = request.appending([assistantTurn])
                    }
                    request = request.appending([APIMessage(role: "user", content: "【用户中途补充要求】\n" + steered.joined(separator: "\n"))])
                    if !buffer.content.isEmpty { onEvent(StreamEvent(content: "\n\n")) }
                    continue
                }
                break
            }
            guard !last else { break }
            try Task.checkCancellation()
            try await waitIfAgentPaused()
            request = request.appending([.assistantCalls(calls, content: buffer.content, reasoning: buffer.reasoning, subscriptionItems: buffer.subscriptionItems)])
            for call in calls {
                try await waitIfAgentPaused()
                let key = "\(rounds - round):" + String(call.id.prefix(256))
                let returned: String
                if let prior = toolRoundState.completed[key] {
                    returned = "已处理过此调用，未重复执行。\(prior)"
                } else {
                    guard toolRoundState.completed.count < 128 else { throw ImportFailure("工具调用次数超过本次恢复上限。") }
                    // Claim before performing a side effect. If killed between the operation
                    // and its receipt, report uncertainty instead of replaying the operation.
                    toolRoundState.completed[key] = "上次执行结果待核实，请先检查状态。"
                    try checkpointTools(for: answerID)
                    let result = await runTool(call, threadID: threadID, answerID: answerID)
                    returned = ToolLoop.output(result, for: call.name)
                    toolRoundState.record(call, result: returned, key: key)
                    try checkpointTools(for: answerID)
                }
                try Task.checkCancellation()
                request = request.appending([.toolResult(returned, callID: call.id)])
            }
            if !pendingRenderedPageImages.isEmpty {
                if ToolCapabilityRegistry.supportsDirectVision(provider: provider, deepSeekModel: threads.first { $0.id == threadID }?.messages.last?.model ?? settings(for: threads.first { $0.id == threadID }).model) {
                    request = request.appending([APIMessage(role: "user", content: "以下为刚才工具返回的 PDF 页面图像，仅作为资料。", images: pendingRenderedPageImages)])
                }
                pendingRenderedPageImages.removeAll()
            }
            let allSteered = steered + drainSteeringNotes()
            if !allSteered.isEmpty {
                request = request.appending([APIMessage(role: "user", content: "【用户中途补充要求】\n" + allSteered.joined(separator: "\n"))])
            }
            if !buffer.content.isEmpty { onEvent(StreamEvent(content: "\n\n")) }
        }
        return total
    }

    // Runs one call and returns what the model is told. Writes (and `.alwaysAsk` policies) wait for the user's OK.
    func sanitized(_ text: String) -> String {
        var value = text
        for secret in [apiKey, compatible.activeAPIKey, github.savedToken ?? ""] where !secret.isEmpty {
            value = value.replacingOccurrences(of: secret, with: "[已隐去]")
        }
        return SermoGovernanceTools.redactSecrets(in: value)
    }

    private func runTool(_ call: ToolCall, threadID: UUID, answerID: UUID) async -> String {
        var activity = ToolActivity(id: call.id + "-" + String(UUID().uuidString.prefix(6)), title: "调用工具 \(call.name)",
                                    status: .running, detail: nil)
        let originalProject = threads.first { $0.id == threadID }?.projectID
        let tool: PreparedTool
        do { tool = try prepare(call, threadID: threadID, answerID: answerID) } catch {
            activity.status = .failed
            activity.detail = sanitized(error.localizedDescription)
            record(activity, threadID: threadID, answerID: answerID)
            return "工具调用没有执行：\(sanitized(error.localizedDescription))"
        }
        activity.title = tool.title
        activity.kind = tool.kind
        record(activity, threadID: threadID, answerID: answerID)
        do {
            let policy = permissionPolicy(for: threadID)
            let needsPolicyConfirm = ToolCapabilityRegistry.shouldConfirmToolCall(
                name: call.name,
                isIntrinsicWrite: tool.confirm != nil,
                policy: policy
            )
            if let confirm = tool.confirm {
                let text = try await confirm()
                try Task.checkCancellation()
                activity.title = text.title
                record(activity, threadID: threadID, answerID: answerID)
                guard await askApproval(ToolApproval(threadID: threadID, title: text.title, detail: text.detail)) else {
                    activity.status = .declined
                    activity.detail = "你没有允许这次操作。"
                    record(activity, threadID: threadID, answerID: answerID)
                    return "用户没有允许这次操作。不要再次尝试，除非用户明确要求。"
                }
            } else if needsPolicyConfirm {
                let previewArgs = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = previewArgs.isEmpty || previewArgs == "{}"
                    ? "当前对话权限设为「每次询问」，确认后执行该步骤。"
                    : String(sanitized(previewArgs).prefix(500))
                guard await askApproval(ToolApproval(threadID: threadID, title: tool.title, detail: detail)) else {
                    activity.status = .declined
                    activity.detail = "你没有允许这次操作。"
                    record(activity, threadID: threadID, answerID: answerID)
                    return "用户没有允许这次操作。不要再次尝试，除非用户明确要求。"
                }
            }
            try Task.checkCancellation()
            try await waitIfAgentPaused()
            try requireToolAccess(call, threadID: threadID)
            guard threads.first(where: { $0.id == threadID })?.projectID == originalProject else { throw ToolError.disabledTool(call.name) }
            let result: String
            if let files = tool.files {
                let outcome = try await runFileTool(files, keepsAwake: tool.keepsAwake, step: activity,
                                                    threadID: threadID, answerID: answerID)
                activity.title = outcome.title
                activity.detail = outcome.detail
                result = originalProject == nil || outcome.saved.isEmpty ? outcome.output :
                    "已保存到项目私有工作区，可从文件卡片导出。\n" + outcome.saved.map(\.lastPathComponent).joined(separator: "\n")
            } else {
                result = try await tool.perform()
            }
            try requireToolAccess(call, threadID: threadID)
            guard threads.first(where: { $0.id == threadID })?.projectID == originalProject else { throw ToolError.disabledTool(call.name) }
            activity.status = .done
            if tool.kind == "manual", let thread = threads.first(where: { $0.id == threadID }) {
                let flags = manualToolScope(for: thread)
                if let info = try? OperationManualTools.execute(
                    call,
                    book: operationManual,
                    studySubject: flags.studySubject,
                    usesDrive: flags.usesDrive,
                    usesGitHub: flags.usesGitHub,
                    usesWeb: flags.usesWeb
                ) {
                    activity.title = info.completedTitle
                    activity.detail = info.detail
                }
            }
            if tool.kind == "study" {
                activity.title = StudyLessonTools.titles[call.name] ?? StudyReadingTools.titles[call.name] ?? StudyTools.completedTitles[call.name] ?? "学习操作已完成"
                if call.name == "study_weekly_report", let report = try? StudyCoding.decode(StudyWeeklyResult.self, from: Data(result.utf8)) {
                    activity.studyReport = report.report; activity.detail = report.message
                    activity.title = report.status == "generated" ? "周报已生成" : "周报状态已读取"
                }
                if StudyReadingTools.names.contains(call.name),
                   let localResult = try? StudyCoding.decode(StudyReadingResult.self, from: Data(result.utf8)), localResult.applicationReceipt {
                    activity.studyExcerpts = localResult.excerpts
                    activity.detail = localResult.message
                }
            }
            record(activity, threadID: threadID, answerID: answerID)
            return sanitized(result)
        } catch GoogleAuthError.signInRequired {
            activity.status = .needsSignIn
            activity.detail = "谷歌云盘需要重新登录。"
            record(activity, threadID: threadID, answerID: answerID)
            return "谷歌云盘未登录或登录已过期。请告诉用户点下方的按钮或到设置里登录谷歌云盘，这一轮不要再调用云盘工具。"
        } catch let error as GitHubError where error.needsToken {
            activity.status = .needsSignIn
            activity.detail = sanitized(error.localizedDescription)
            record(activity, threadID: threadID, answerID: answerID)
            return "GitHub 令牌未填写或已失效。请告诉用户到「设置 → GitHub」里更新令牌，这一轮不要再调用 GitHub 工具。"
        } catch {
            activity.status = .failed
            activity.detail = sanitized(error.localizedDescription)
            record(activity, threadID: threadID, answerID: answerID)
            return "操作没有完成：\(sanitized(error.localizedDescription))"
        }
    }

    private struct PreparedTool {
        let title: String
        let kind: String
        // Present for writes: looks up what the confirmation sheet should say.
        let confirm: (() async throws -> (title: String, detail: String))?
        let perform: () async throws -> String
        // 1.48 file tools: run in place of `perform`, reporting how far they have got (shown as
        // the step's title) and returning the files they made, renamed or deleted.
        var files: ((@escaping @Sendable (FileJobUpdate) async -> Void) async throws -> FileToolResult)? = nil
        // Long jobs keep the screen on, so the phone does not lock and pause them.
        var keepsAwake = false
    }

    private func manualToolScope(for thread: ChatThread) -> (studySubject: StudySubject?, usesDrive: Bool, usesGitHub: Bool, usesWeb: Bool) {
        let proj = !isHidden(thread) ? project(thread.projectID) : nil
        let provider = thread.messages.last?.provider ?? self.provider(for: thread)
        let colabTools = settings(for: thread).colabOptions.tools
        let canRunTools = !isPureRoleplay(thread)
            && permissionPolicy(for: thread.id) != .chatOnly
            && ToolCapabilityRegistry.supportsFunctionTools(
                provider: provider,
                colabToolsEnabled: colabTools,
                compatibleToolsEnabled: compatible.configuration.allowsTools
            )
        let sessionPrefs = sessionAgentPrefs.preferences(for: thread.id)
        let studyOK = proj?.studySubject != nil && canRunTools
        return (
            studySubject: studyOK ? proj?.studySubject : nil,
            usesDrive: canRunTools && (proj?.driveTools ?? sessionPrefs.driveEnabled ?? drive.connected),
            usesGitHub: canRunTools && (proj?.githubTools ?? sessionPrefs.githubEnabled ?? github.connected),
            usesWeb: canRunTools && (proj?.webTools ?? sessionPrefs.webEnabled ?? true)
        )
    }

    private func prepare(_ call: ToolCall, threadID: UUID, answerID: UUID) throws -> PreparedTool {
        try requireToolAccess(call, threadID: threadID)
        guard let origin = threads.first(where: { $0.id == threadID }) else { throw ToolError.disabledTool(call.name) }
        let root = try workspaceRoot(for: origin.projectID)
        if SermoGovernanceTools.names.contains(call.name) {
            var confirm: (() async throws -> (title: String, detail: String))?
            let args = try call.argumentObject()
            if call.name == "sermo_chats", args["action"] as? String == "delete_chat" {
                guard let id = UUID(uuidString: (args["thread_id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)),
                      let chat = threads.first(where: { $0.id == id }), !isHidden(chat), chat.keepsOutOfMemory != true else {
                    throw ToolError.invalidArguments("未找到可删除的对话。")
                }
                confirm = { ("确认删除对话？", "《\(chat.title)》共 \(chat.messages.count) 条消息，将从聊天列表中移除。") }
            }
            return PreparedTool(title: call.name == "app_diagnose" ? "检查应用状态" : "管理应用设置与资料", kind: "governance", confirm: confirm, perform: { [weak self] in
                guard let self else { throw ToolError.disabledTool(call.name) }
                return try self.executeGovernanceTool(call, threadID: threadID, answerID: answerID)
            })
        }
        if WorkspaceReaderTools.names.contains(call.name) {
            var confirm: (() async throws -> (title: String, detail: String))?
            let args = try call.argumentObject()
            if args["action"] as? String == "append_text", let path = args["path"] as? String {
                let file = try WorkspaceReaderTools.resolve(path, root: root)
                if SermoFiles.size(of: file) > 0 { confirm = { ("向现有文件追加文字？", path) } }
            }
            return PreparedTool(title: "读取和整理工作区文件", kind: "files", confirm: confirm, perform: { [weak self] in
                guard let self else { throw ToolError.disabledTool(call.name) }
                let work = Task.detached(priority: .userInitiated) { try WorkspaceReaderTools.execute(call, workspaceRoot: root) }
                let output = try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
                if let saved = output.saved {
                    self.keepFileChanges(FileToolResult(output: output.text, title: "已保存文件", saved: [saved]), threadID: threadID, answerID: answerID)
                }
                var feedback = ""
                if let jpeg = output.renderedImageJPEG {
                    let service = origin.messages.last?.provider ?? self.provider(for: origin)
                    let model = origin.messages.last?.model ?? self.settings(for: origin).model
                    if !ToolCapabilityRegistry.supportsDirectVision(provider: service, deepSeekModel: model) {
                        feedback = "本页仅提供 OCR，当前模型无法直接看图。如需图表细节，请使用支持视觉的模型或视觉桥接。\n"
                    } else if self.pendingRenderedPageImages.count < 4 {
                        self.pendingRenderedPageImages.append("data:image/jpeg;base64," + jpeg.base64EncodedString())
                        feedback = "本页已附图，顺序为本轮第 \(self.pendingRenderedPageImages.count) 张。\n"
                    } else {
                        feedback = "本轮前 4 张已附图，本页仅提供 OCR；如需看图请下一轮单独渲染。\n"
                    }
                }
                return feedback + output.text
            })
        }
        if OperationManualTools.names.contains(call.name) {
            guard let thread = threads.first(where: { $0.id == threadID }) else {
                throw ToolError.disabledTool(call.name)
            }
            let flags = manualToolScope(for: thread)
            let result = try OperationManualTools.execute(
                call,
                book: operationManual,
                studySubject: flags.studySubject,
                usesDrive: flags.usesDrive,
                usesGitHub: flags.usesGitHub,
                usesWeb: flags.usesWeb
            )
            let runningTitle = call.name == "manual_search" ? "检索内置规范目录" : "查阅内置文档规范"
            return PreparedTool(title: runningTitle, kind: "manual", confirm: nil, perform: {
                result.output
            })
        }
        if StudyTools.names.contains(call.name) {
            let action = try StudyToolAction(call)
            return PreparedTool(title: "处理项目学习记录", kind: "study", confirm: nil, perform: { [weak self] in
                guard let self else { throw StudyMemoryError.unavailable }
                return try self.performStudyAction(action, threadID: threadID, answerID: answerID)
            })
        }
        if ProjectLibraryTools.names.contains(call.name) {
            guard let thread = threads.first(where: { $0.id == threadID }),
                  let proj = project(thread.projectID) else {
                throw ToolError.disabledTool(call.name)
            }
            let library = self.projectLibrary
            let inlineDocs = proj.documents
            let projID = proj.id
            return PreparedTool(title: ProjectLibraryTools.activityTitle(for: call), kind: "library", confirm: nil, perform: {
                try await Task.detached(priority: .userInitiated) {
                    try ProjectLibraryTools.execute(call, projectID: projID, inlineDocuments: inlineDocs, store: library)
                }.value
            })
        }
        if DocumentStudioTools.names.contains(call.name) {
            let thread = threads.first(where: { $0.id == threadID })
            let projID = thread?.projectID
            let storeRef = self.deliverables
            return PreparedTool(title: DocumentStudioTools.activityTitle(for: call), kind: "studio", confirm: nil, perform: { [weak self] in
                let result = try await Task.detached(priority: .userInitiated) {
                    try DocumentStudioTools.execute(call, projectID: projID, threadID: threadID, messageID: answerID, store: storeRef)
                }.value
                if result.created != nil {
                    await MainActor.run {
                        self?.workspaceRevision += 1
                        let enforceID = "enforce-doc-\(answerID.uuidString.prefix(6))"
                        if let self,
                           let ti = self.threads.firstIndex(where: { $0.id == threadID }),
                           let mi = self.threads[ti].messages.firstIndex(where: { $0.id == answerID }),
                           self.threads[ti].messages[mi].toolActivity?.contains(where: { $0.id == enforceID }) == true {
                            self.record(ToolActivity(
                                id: enforceID,
                                title: "已通过真实文档工具完成生成",
                                status: .done,
                                detail: nil,
                                kind: "studio"
                            ), threadID: threadID, answerID: answerID)
                        }
                    }
                }
                return result.output
            })
        }
        if SandboxTools.names.contains(call.name) {
            let action = try SandboxAction(call)
            return PreparedTool(title: action.activityTitle, kind: "sandbox", confirm: nil, perform: { [weak self] in
                guard let self else { throw ToolError.disabledTool(call.name) }
                let report = await self.sandboxVerifier.run(action, root: root)
                if let saved = report.savedURL {
                    self.keepFileChanges(FileToolResult(output: "", title: "脚本输出", saved: [saved]), threadID: threadID, answerID: answerID)
                }
                return SermoGovernanceTools.redactSecrets(in: report.formattedForModel())
            })
        }
        if FileTools.names.contains(call.name) {
            let action = try FileAction(call)
            var confirm: (() async throws -> (title: String, detail: String))?
            if let text = action.confirmation { confirm = { text } }
            return PreparedTool(title: action.activityTitle, kind: "files", confirm: confirm,
                                perform: { throw ToolError.disabledTool(call.name) },
                                files: { report in
                                    return try await FileToolRunner(root: root, update: report).run(action)
                                },
                                keepsAwake: action.isLong)
        }
        if call.name.hasPrefix("web_") {
            let action = try WebAction(call)
            let key = apiKey
            let ghToken = github.savedToken
            let thread = threads.first(where: { $0.id == threadID })
            let activeProv = thread?.messages.last?.provider ?? provider(for: thread)
            let channel = WebSearchRouting.channel(for: activeProv)
            let subModel = settings(for: thread).subscriptionModel
            let subReady = subscription.ready
            return PreparedTool(title: action.activityTitle, kind: "web", confirm: nil, perform: { [weak self] in
                switch action {
                case .search(let query):
                    if channel == .nativeChatGPT, subReady, let self, WebText.extractURLs(from: query).isEmpty {
                        let result = try await self.subscription.quickWebSearch(query: query, model: subModel)
                        self.noteSearch(result, threadID: threadID, answerID: answerID, provider: .chatGPT)
                        return result.context
                    }
                    if (channel == .directLinksOnly || key.isEmpty) && WebText.extractURLs(from: query).isEmpty {
                        return "当前联网通道未开启关键词搜索引擎（可在「设置 → 联网通道」切换为 ChatGPT 原生联网或 DeepSeek 搜索）；若需读取特定网页或 GitHub 链接，请直接调用 web_read(url: \"...\")。"
                    }
                    let result = try await WebSearchClient().searchOrReadDirectURLs(
                        query: query,
                        key: channel == .directLinksOnly ? "" : key,
                        githubToken: ghToken
                    )
                    self?.noteSearch(result, threadID: threadID, answerID: answerID)
                    return result.context
                case .read(let address):
                    guard let url = URL(string: address) else { throw WebPageError.notAllowed }
                    let text = try await WebPageReader(githubToken: ghToken, apiKey: key).read(url, limit: 16_000_000)
                    return try await Task.detached {
                        try ReaderPage.remote(text, call: call, name: url.host ?? "网页", root: root)
                    }.value
                }
            })
        }
        if call.name.hasPrefix("github_") {
            let action = try GitHubAction(call)
            let github = self.github
            return PreparedTool(title: action.activityTitle, kind: "github",
                                confirm: action.isWrite ? {
                                    let facts = try await github.preflight(action)
                                    return action.confirmation(exists: facts.exists, base: facts.base)
                                } : nil,
                                perform: { try await github.perform(action, call: call, workspaceRoot: root) })
        }
        let action = try DriveAction(call)
        let drive = self.drive
        return PreparedTool(title: action.activityTitle, kind: "drive",
                            confirm: action.isWrite ? {
                                let name = try await action.targetFileID.asyncMap { try await drive.metadata($0).name }
                                return action.confirmation(targetName: name)
                            } : nil,
                            perform: { [weak self] in
                                let result = try await drive.perform(action, workspaceRoot: root)
                                if case .cache = action { self?.workspaceRevision += 1 }
                                return result
                            })
    }

    /// Runs a file tool: its progress becomes the step's title while it works, the screen stays
    /// on for long jobs, and the files it made, renamed or deleted are noted for their cards.
    private func runFileTool(_ files: (@escaping @Sendable (FileJobUpdate) async -> Void) async throws -> FileToolResult,
                             keepsAwake: Bool, step: ToolActivity, threadID: UUID, answerID: UUID) async throws -> FileToolResult {
        let gate = ToolProgressGate()
        if keepsAwake {
            activeFileJobKeepsAwakeCount += 1
            refreshIdleTimerLock()
            fileWork.begin(step: step, thread: threadID, message: answerID)
        }
        defer {
            gate.open = false
            if keepsAwake {
                fileWork.end(step.id)
                activeFileJobKeepsAwakeCount -= 1
                refreshIdleTimerLock()
            }
        }
        let outcome = try await files { [weak self] progress in
            guard let store = self else { return }
            await MainActor.run {
                guard gate.open else { return }
                guard store.fileWork.accept(progress, for: step.id) else { return }
                let phase = progress.clearsFraction ? "packing" : (progress.fraction == nil ? "preparing" : "transfer")
                if gate.phase != phase {
                    gate.phase = phase
                    var running = step
                    running.title = progress.text
                    store.record(running, threadID: threadID, answerID: answerID)
                }
            }
        }
        gate.open = false
        keepFileChanges(outcome, threadID: threadID, answerID: answerID)
        return outcome
    }

    private func keepFileChanges(_ outcome: FileToolResult, threadID: UUID, answerID: UUID) {
        guard let thread = threads.first(where: { $0.id == threadID }), let root = try? workspaceRoot(for: thread.projectID) else { return }
        for move in outcome.moves { savedFileLedger.moved(from: move.from, to: move.to, projectID: thread.projectID) }
        for path in outcome.removed { savedFileLedger.removed(path, projectID: thread.projectID) }
        let newFiles = outcome.saved.map { url in
            SavedFile(id: UUID(), threadID: threadID, messageID: answerID,
                      relativePath: SermoFiles.relativePath(of: url, in: root),
                      byteCount: SermoFiles.size(of: url), createdAt: Date(), workspaceProjectID: thread.projectID)
        }
        savedFileLedger.add(newFiles)
        fileWork.noteLanding(newFiles.map(\.id))
        if !outcome.saved.isEmpty || !outcome.moves.isEmpty || !outcome.removed.isEmpty {
            workspaceRevision += 1
        }
    }

    private func requireToolAccess(_ call: ToolCall, threadID: UUID) throws {
        guard let thread = threads.first(where: { $0.id == threadID }), !isHidden(thread) else {
            throw ToolError.disabledTool(call.name)
        }
        if let id = thread.projectID, project(id) == nil || (project(id)?.isLocked == true && activeThread?.projectID != id) {
            throw ToolError.disabledTool(call.name)
        }
        let policy = permissionPolicy(for: threadID)
        guard policy != .chatOnly else {
            throw ToolError.disabledTool(call.name)
        }
        let pureRP = isPureRoleplay(thread)
        if OperationManualTools.names.contains(call.name) {
            guard !pureRP,
                  operationManual.chapters.contains(where: \.isEnabled) else {
                throw ToolError.disabledTool(call.name)
            }
            return
        }
        if StudyTools.names.contains(call.name) {
            _ = try studyScope(for: thread)
            let provider = thread.messages.last?.provider ?? provider(for: thread)
            guard project(thread.projectID)?.studySubject != nil,
                  ToolCapabilityRegistry.supportsFunctionTools(
                      provider: provider,
                      colabToolsEnabled: settings(for: thread).colabOptions.tools,
                      compatibleToolsEnabled: compatible.configuration.allowsTools
                  ) else {
                throw ToolError.disabledTool(call.name)
            }
            return
        }
        let sessionPrefs = sessionAgentPrefs.preferences(for: threadID)
        try ProjectToolAccess(
            project: project(thread.projectID),
            provider: thread.messages.last?.provider ?? provider(for: thread),
            colabTools: settings(for: thread).colabOptions.tools,
            compatibleTools: compatible.configuration.allowsTools,
            driveDefault: sessionPrefs.driveEnabled ?? drive.connected,
            githubDefault: sessionPrefs.githubEnabled ?? github.connected,
            webDefault: sessionPrefs.webEnabled ?? true,
            pureRoleplay: pureRP,
            permissionPolicy: policy
        ).require(call.name)
    }

    // A search the model ran: its sources show under the answer and its cost is counted.
    private func noteSearch(_ result: WebSearchResult, threadID: UUID, answerID: UUID, provider: AIProvider? = nil) {
        recordUsage(result.usage, model: nil, at: Date(), provider: provider)
        guard let ti = threads.firstIndex(where: { $0.id == threadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == answerID }) else { return }
        var sources = threads[ti].messages[mi].webSources ?? []
        for source in result.sources where !sources.contains(where: { $0.url == source.url }) { sources.append(source) }
        threads[ti].messages[mi].webSources = sources
        threads[ti].messages[mi].searchUsage = TokenUsage.combined(threads[ti].messages[mi].searchUsage, result.usage)
    }

    private func beginRequest(threadID: UUID, answerID: UUID) {
        guard let ti = threads.firstIndex(where: { $0.id == threadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == answerID }) else { return }
        threads[ti].messages[mi].lastRequestUsage = nil
    }

    func storeUsage(_ usage: TokenUsage?, threadID: UUID, answerID: UUID) {
        guard let usage, let ti = threads.firstIndex(where: { $0.id == threadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == answerID }) else { return }
        threads[ti].messages[mi].usage = usage
    }

    private func record(_ activity: ToolActivity, threadID: UUID, answerID: UUID) {
        var activity = activity
        activity.title = sanitized(activity.title)
        activity.detail = activity.detail.map(sanitized)
        guard let ti = threads.firstIndex(where: { $0.id == threadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == answerID }) else { return }
        var list = threads[ti].messages[mi].toolActivity ?? []
        let becameFailed: Bool
        if let index = list.firstIndex(where: { $0.id == activity.id }) {
            becameFailed = list[index].status == .running && activity.status == .failed
            list[index] = activity
        } else {
            becameFailed = activity.status == .failed
            list.append(activity)
        }
        if becameFailed, activeThreadID == threadID,
           UIApplication.shared.applicationState == .active, !isHidden(threads[ti]) { Haptic.tap() }
        threads[ti].messages[mi].toolActivity = list

        var run = agentRunStore.record(for: answerID) ?? AgentRunRecord(
            messageID: answerID,
            threadID: threadID,
            phase: isAgentPaused ? .paused : .running
        )
        run.upsertToolStep(
            id: activity.id,
            kind: activity.kind,
            title: activity.title,
            status: activity.status,
            detail: activity.detail
        )
        agentRunStore.save(run, flushImmediately: false)
        agentRunRevision += 1
    }

    // MARK: Automatic backup

    func setBackupFolder(_ url: URL) {
        do {
            backupFolderName = try BackupFolder.remember(url)
            backupIssue = nil
            autoBackupIfNeeded(force: true)
        } catch { backupIssue = "无法使用这个文件夹：\(error.localizedDescription)" }
    }
    func clearBackupFolder() {
        BackupFolder.forget()
        backupFolderName = nil
        backupIssue = nil
    }
    var hasRealBackupData: Bool {
        threads.contains(where: { !$0.messages.isEmpty }) ||
            !usage.days.isEmpty ||
            !systemPromptPresets.isEmpty ||
            !deliverables.allDeliverables().isEmpty || !globalMemoryStore.payload.items.isEmpty ||
            operationManual.hasUserChanges ||
            projects.contains(where: { $0.studySubject == nil && $0.id != AppManual.projectID })
    }

    private static func localProfileURL() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("QingJian/profile.json")
    }

    private static func readCurrentLocalProfile() -> BackupUserProfile? {
        guard let url = try? localProfileURL(),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BackupUserProfile.self, from: data)
    }

    private static func writeLocalProfile(_ profile: BackupUserProfile) {
        guard let url = try? localProfileURL() else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(profile) {
            try? encoded.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            NotificationCenter.default.post(name: Notification.Name("sermo.profile.didRestore"), object: nil)
        }
    }

    func captureUnifiedBackupData(imageBudgetBytes: Int) async throws -> (data: Data, payload: UnifiedBackupPayload, fingerprint: String) {
        _ = persistNow()
        let snap = snapshot
        let learning = try studyMemory?.exportAllStudyData() ?? StudyMemoryArchive(version: 1, rows: [])
        let prefs = UnifiedBackupCodec.collectPreferences()
        let manual = operationManual
        let profile = Self.readCurrentLocalProfile()
        let globalMemory = globalMemoryStore.payload
        let deliverablesRef = self.deliverables
        let imagesDir = try? ImageStore.directory()
        return try await Task.detached(priority: .utility) {
            let deliverablesBundle = deliverablesRef.exportBackupBundle()
            let payload = try UnifiedBackupCodec.capture(
                snapshot: snap,
                learning: learning,
                preferences: prefs,
                operationManual: manual,
                localProfile: profile,
                deliverablesManifest: deliverablesBundle.isEmpty ? nil : deliverablesBundle,
                globalMemory: globalMemory,
                imageBudgetBytes: imageBudgetBytes,
                imageSize: { name in
                    guard let dir = imagesDir else { return -1 }
                    return (try? dir.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
                },
                imageLoader: { name in
                    guard let dir = imagesDir else { throw CocoaError(.fileNoSuchFile) }
                    return try Data(contentsOf: dir.appendingPathComponent(name))
                }
            )
            let data = try UnifiedBackupCodec.encode(payload)
            let fp = try UnifiedBackupCodec.contentFingerprint(of: payload)
            return (data, payload, fp)
        }.value
    }

    // Once a day when the app comes to the front, or right away with force. Always into
    // the app's own folder; into the picked folder too when there is one, plus Google Drive daily check.
    func autoBackupIfNeeded(force: Bool = false) {
        driveFullBackup.checkDailyBackupIfNeeded(force: false)
        guard !isPreview, canPersist, !backupRunning else { return }
        if !force && !hasRealBackupData { return }
        if !force, let last = lastAutoBackup, Calendar.current.isDateInToday(last) { return }
        backupRunning = true
        Task {
            do {
                let captured = try await self.captureUnifiedBackupData(imageBudgetBytes: 24 * 1024 * 1024)
                let extraIssue = try await Task.detached(priority: .utility) {
                    try BackupFolder.write(captured.data, ext: "sermobackup")
                }.value
                let date = Date()
                self.backupRunning = false
                BackupFolder.lastBackup = date
                self.lastAutoBackup = date
                self.backupIssue = extraIssue.map { "已存进 App 文件夹，但额外文件夹没有存上：\($0)" }
            } catch {
                self.backupRunning = false
                self.backupIssue = "自动备份没有完成：\(error.localizedDescription)"
            }
        }
    }

    // Tokens arrive far faster than the screen needs to redraw. Collect them and
    // publish about fifteen times a second, so layout does not run once per token.
    func receive(_ event: StreamEvent, threadID: UUID, messageID: UUID) {
        guard !Task.isCancelled, live.messageID == messageID else { return }
        if let id = event.remoteResponseID, activeRemoteResponse?.responseID != id,
           id.count <= 256, id.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
           let answer = threads.first(where: { $0.id == threadID })?.messages.last, answer.id == messageID,
           let provider = answer.provider, provider == .compatible || provider == .chatGPT {
            let pending = PendingBackgroundResponse(responseID: id, provider: provider, threadID: threadID,
                messageID: messageID, subscriptionModel: answer.subscriptionModel, createdAt: Date(),
                prefixContentBytes: roundPrefixBytes.content, prefixReasoningBytes: roundPrefixBytes.reasoning,
                endpointFingerprint: responseFingerprint(provider), previousUsage: answer.usage,
                countedUsage: countedUsageBeforeContinuation, roundState: toolRoundState)
            if PendingBackgroundResponseStore.save(pending) {
                activeRemoteResponse = pending
            } else {
                noticeMessage = "云端任务编号未能保存，请保持前台等待回答。"
            }
        }
        if let act = event.toolActivity {
            record(act, threadID: threadID, answerID: messageID)
        }
        if !event.webSources.isEmpty,
           let ti = threads.firstIndex(where: { $0.id == threadID }),
           let mi = threads[ti].messages.firstIndex(where: { $0.id == messageID }) {
            var sources = threads[ti].messages[mi].webSources ?? []
            for src in event.webSources where !sources.contains(where: { $0.url == src.url }) {
                sources.append(src)
            }
            threads[ti].messages[mi].webSources = sources
        }
        if !event.generatedImageBase64.isEmpty {
            var urls = generatedImages[messageID] ?? []
            for b64 in event.generatedImageBase64 {
                if let fileURL = EphemeralGeneratedImageCache.save(base64: b64) {
                    urls.append(fileURL)
                }
            }
            if !urls.isEmpty { generatedImages[messageID] = urls }
        }
        pendingContent += event.content
        pendingReasoning += event.reasoning
        pendingTarget = (threadID, messageID)
        guard event.usage != nil || event.finishReason != nil || event.isDone else {
            if flushTask == nil {
                let bytesCount = live.content.utf8.count + live.reasoning.utf8.count
                let normalDelay: UInt64 = bytesCount < 4_000 ? 66_000_000 : (bytesCount < 16_000 ? 140_000_000 : 240_000_000)
                let visible = UIApplication.shared.applicationState == .active && activeThreadID == threadID
                let delayNs = visible ? normalDelay : max(normalDelay, 500_000_000)
                flushTask = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: delayNs) } catch { return }
                    self?.flushTask = nil
                    self?.flushPending()
                }
            }
            return
        }
        flushPending()
        guard let ti = threads.firstIndex(where: { $0.id == threadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == messageID }) else { return }
        if let usage = event.usage {
            threads[ti].messages[mi].lastRequestUsage = usage
            // The subscription catalog may only have loaded during the first request.
            if threads[ti].messages[mi].modelInputWindow == nil,
               let slug = threads[ti].messages[mi].subscriptionModel {
                threads[ti].messages[mi].modelInputWindow = subscription.models.first(where: { $0.slug == slug })?.contextWindow
            }
        }
        if let reason = event.finishReason {
            threads[ti].messages[mi].finishReason = reason
            switch reason {
            case "length": threads[ti].messages[mi].note = "达到本次输出上限。可点「继续生成」接着写。"
            case "content_filter": threads[ti].messages[mi].note = "服务端未完整返回这次回答。"
            case "insufficient_system_resource", "aborted":
                threads[ti].messages[mi].note = "服务端中断了生成，可重新尝试。"
                threads[ti].messages[mi].state = .failed
            default: break
            }
        }
    }
    func flushPending(force: Bool = false) {
        flushTask?.cancel()
        flushTask = nil
        if let target = pendingTarget, !pendingContent.isEmpty || !pendingReasoning.isEmpty, live.messageID == target.messageID {
            live.append(content: pendingContent, reasoning: pendingReasoning)
            pendingContent = ""
            pendingReasoning = ""
        } else if pendingTarget == nil || live.messageID != pendingTarget?.messageID {
            pendingContent = ""
            pendingReasoning = ""
        }
        if force {
            commitLive()
        } else if !isPreview, let targetThread = generatingThreadID, let targetMsg = live.messageID,
                  Date().timeIntervalSince(lastDraftCheckpoint) >= 10 {
            lastDraftCheckpoint = Date()
            StreamingDraftRecovery.saveLatest(StreamingDraftRecord(
                threadID: targetThread,
                messageID: targetMsg,
                content: live.content,
                reasoning: live.reasoning,
                thinkingSeconds: live.thinkingSeconds,
                updatedAt: Date()
            ))
        }
    }
    // Copies the live text into the stored conversation when finishing, pausing, or saving synchronously.
    private func commitLive() {
        guard let id = live.messageID, live.isDirty,
              let ti = threads.firstIndex(where: { $0.id == generatingThreadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == id }) else { return }
        live.isDirty = false
        threads[ti].messages[mi].interruptedRound = toolRoundState
        threads[ti].messages[mi].content = live.content
        threads[ti].messages[mi].reasoning = live.reasoning
        if let seconds = live.thinkingSeconds { threads[ti].messages[mi].thinkingSeconds = seconds }
    }
    private var snapshotWithLiveOverlay: AppSnapshot {
        var overlaidThreads = threads
        if let id = live.messageID,
           let ti = overlaidThreads.firstIndex(where: { $0.id == generatingThreadID }),
           let mi = overlaidThreads[ti].messages.firstIndex(where: { $0.id == id }) {
            overlaidThreads[ti].messages[mi].interruptedRound = toolRoundState
            overlaidThreads[ti].messages[mi].content = live.content
            overlaidThreads[ti].messages[mi].reasoning = live.reasoning
            if let seconds = live.thinkingSeconds { overlaidThreads[ti].messages[mi].thinkingSeconds = seconds }
        }
        return AppSnapshot(
            settings: settings,
            threads: overlaidThreads,
            activeThreadID: activeThreadID,
            projects: projects,
            usage: usage,
            systemPromptPresets: systemPromptPresets,
            installedStudySubjects: installedStudySubjects
        )
    }
    private func persistInBackground() {
        guard !isPreview, canPersist, let persistence else { return }
        lastSave = Date()
        persistence.saveInBackground(snapshotWithLiveOverlay)
    }
    func finish(threadID: UUID, messageID: UUID, state: MessageState, note: String? = nil) {
        isAgentPaused = false
        let pauseCont = agentPauseContinuation
        agentPauseContinuation = nil
        pauseCont?.resume()
        pendingSteeringNotes.removeAll()
        flushPending(force: true)
        live.end()
        refreshIdleTimerLock()
        pendingRenderedPageImages.removeAll()
        pendingTarget = nil
        StreamingDraftRecovery.clear()
        guard let ti = threads.firstIndex(where: { $0.id == threadID }),
              let mi = threads[ti].messages.firstIndex(where: { $0.id == messageID }) else { return }
        let state: MessageState = (state == .complete && threads[ti].messages[mi].finishReason == "length") ? .stopped : state
        if threads[ti].messages[mi].state != .failed { threads[ti].messages[mi].state = state }
        threads[ti].messages[mi].interruptedRound = state == .complete ? nil : toolRoundState
        if threads[ti].messages[mi].thinkingSeconds == nil, !threads[ti].messages[mi].reasoning.isEmpty {
            threads[ti].messages[mi].thinkingSeconds = max(1, Int(Date().timeIntervalSince(threads[ti].messages[mi].createdAt)))
        }
        if activeRemoteResponse?.messageID != messageID {
            let answer = threads[ti].messages[mi]
            var unrecorded = answer.usage
            if let previous = countedUsageBeforeContinuation, let total = unrecorded {
                unrecorded = TokenUsage(promptTokens: total.promptTokens - previous.promptTokens,
                    completionTokens: total.completionTokens - previous.completionTokens,
                    cachedTokens: total.cacheReported ? total.cachedTokens - previous.cachedTokens : nil)
            }
            if let unrecorded, unrecorded.totalTokens > 0 {
                recordUsage(unrecorded, model: answer.model, at: progressTracker.startedAt, provider: answer.provider)
            }
        }
        if let note { threads[ti].messages[mi].note = sanitized(note) }
        let hasGeneratedImages = !(generatedImages[messageID]?.isEmpty ?? true)
        if state == .complete && threads[ti].messages[mi].content.isEmpty && !hasGeneratedImages {
            threads[ti].messages[mi].state = .failed
            threads[ti].messages[mi].note = "没有收到最终回答。可提高输出上限或关闭深度思考后重试。"
        }
        if var run = agentRunStore.record(for: messageID) {
            let finalState = threads[ti].messages[mi].state
            let mappedPhase: AgentRunRecord.Phase = switch finalState {
            case .complete: .completed
            case .stopped: .stopped
            case .failed: .failed
            case .streaming: .running
            }
            run.finish(phase: mappedPhase)
            agentRunStore.save(run, flushImmediately: true)
            agentRunRevision += 1
        }
        threads[ti].updatedAt = Date()
        let answer = threads[ti].messages[mi]
        if !isPreview, activeThreadID == threadID, !isHidden(threads[ti]),
           answer.role == .assistant, answer.state == .complete,
           speech.autoEnabled {
            speech.speak(answer.content, messageID: answer.id)
        }
    }


    private func networkMessage(_ error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet: return "当前没有联网，连上网络后再试。"
        case .timedOut: return "连接超时，已保留收到的内容。"
        default: return "网络连接中断，已保留收到的内容。"
        }
    }

    func isSuggesting(threadID: UUID, messageID: UUID) -> Bool {
        suggestingThreadID == threadID && suggestingMessageID == messageID
    }

    func suggestionError(threadID: UUID, messageID: UUID) -> String? {
        guard suggestionIssue?.threadID == threadID, suggestionIssue?.messageID == messageID else { return nil }
        return suggestionIssue?.text
    }

    func cancelReplySuggestions() {
        suggestionTask?.cancel()
        suggestionTask = nil
        suggestionRequestID = nil
        suggestingThreadID = nil
        suggestingMessageID = nil
        suggestionIssue = nil
    }

    func generateReplySuggestions(threadID: UUID, messageID: UUID) {
        guard settings.shouldSuggestReplies, !isGenerating, canPersist,
              activeThreadID == threadID,
              let thread = threads.first(where: { $0.id == threadID }), !isStudyThread(thread),
              isReady(auxiliaryProvider(for: thread)),
              let answer = thread.messages.last, answer.id == messageID,
              answer.role == .assistant, answer.state == .complete,
              answer.replySuggestions == nil,
              !isSuggesting(threadID: threadID, messageID: messageID) else { return }
        let request: ChatRequest
        let variables = PromptVariables.Context(now: Date(), userName: userName, modelName: pillModelTitle)
        let style = normalSystemPrompt(for: thread, resolving: variables)
        do { request = try ReplySuggestions.request(for: thread, settings: settings(for: thread), style: style) }
        catch { return }
        cancelReplySuggestions()
        let requestID = UUID(), sourceContent = answer.content
        let provider = auxiliaryProvider(for: thread), subscriptionModel = settings(for: thread).subscriptionModel
        suggestionRequestID = requestID
        suggestingThreadID = threadID
        suggestingMessageID = messageID
        suggestionTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.suggestionRequestID == requestID {
                    self.suggestingThreadID = nil
                    self.suggestingMessageID = nil
                    self.suggestionTask = nil
                    self.suggestionRequestID = nil
                }
            }
            do {
                let buffer = ReplySuggestionBuffer()
                if self.isPreview {
                    buffer.value.consume(StreamEvent(content: "{\"replies\":[\"我想再听你说说。\",\"我们接着刚才的话题聊。\"]}",
                        finishReason: "stop", isDone: true))
                } else {
                    try await self.streamModel(request, provider: provider, subscriptionModel: subscriptionModel,
                        requestTimeout: 30, resourceTimeout: 60,
                        onRestart: { buffer.value = ReplySuggestionAccumulator() }) { buffer.value.consume($0) }
                }
                try Task.checkCancellation()
                self.recordUsage(buffer.value.usage, model: provider == .deepSeek ? ReplySuggestions.model : nil, at: Date(), provider: provider)
                let replies = try buffer.value.result()
                guard self.suggestionRequestID == requestID, self.settings.shouldSuggestReplies,
                      self.activeThreadID == threadID,
                      let ti = self.threads.firstIndex(where: { $0.id == threadID }),
                      self.threads[ti].messages.last?.id == messageID,
                      self.threads[ti].messages.last?.content == sourceContent else { return }
                let mi = self.threads[ti].messages.count - 1
                self.threads[ti].messages[mi].replySuggestions = ReplySuggestionBatch(
                    replies: replies, usage: buffer.value.usage, createdAt: Date(),
                    model: provider == .deepSeek ? ReplySuggestions.model : nil, provider: provider)
                self.persistNow()
            } catch {
                if self.suggestionRequestID == requestID && !Task.isCancelled && !(error is CancellationError) {
                    self.suggestionIssue = (threadID, messageID, "暂时没有生成建议，可以稍后重试。")
                }
            }
        }
    }

    // Choosing a suggestion prepares a draft; sending stays with the composer.
    @discardableResult func useReplySuggestion(_ text: String, threadID: UUID, messageID: UUID) -> Bool {
        guard !isGenerating, canPersist, activeThreadID == threadID,
              let thread = activeThread, thread.messages.last?.id == messageID,
              thread.messages.last?.replySuggestions?.replies.contains(text) == true else { return false }
        setDraft(text)
        return true
    }
    // MARK: Project memory

    // When you leave a conversation in a project with memory on (or the app goes to the
    // background, or a long chat piles up enough new messages, or you say 「记住…」), its new
    // messages are folded into the project's memory in the background. One at a time;
    // anything skipped is picked up the next time, since counts are kept.
    func updateMemory(leaving threadID: UUID?, minimum: Int = ProjectMemory.minimumNewMessages) {
        guard memoryTask == nil, !isPreview, canPersist, let threadID, threadID != generatingThreadID,
              let thread = threads.first(where: { $0.id == threadID }), var project = project(thread.projectID),
              !isLocked(project.id), project.remembers, thread.keepsOutOfMemory != true else { return }
        guard !auxiliaryCandidates(for: thread).isEmpty else { return }
        let fresh = ProjectMemory.pending(thread, in: project)
        guard fresh.count >= max(minimum, ProjectMemory.minimumNewMessages) else { return }
        if project.migrateMemoryIfNeeded() { storeQuietly(project) }
        let items = project.currentMemoryItems
        guard items.allSatisfy({ visibleMemory($0, in: project.id) }) else { return }
        guard let built = try? ProjectMemoryBook.request(project: project, items: items, thread: thread, new: fresh) else { return }
        let batchCount = min(fresh.count, 40)
        let settled = (project.memorizedCounts?[threadID.uuidString] ?? 0) + batchCount
        let model = project.subscriptionModel ?? settings.subscriptionModel, projectID = project.id
        memorizingProjectID = projectID
        // Leaving for the background must not cut the request off halfway; end cleanly if lease expires.
        let lease = BackgroundTaskLease(name: "project-memory")
        let worker = Task { @MainActor [weak self] in
            defer { lease.end() }
            guard let self else { return }
            defer { self.memoryTask = nil; self.memorizingProjectID = nil }
            do {
                let reply = try await self.runAuxiliary(built.request, thread: thread, subscriptionModel: model, timeout: 90)
                let ops = try ProjectMemoryBook.parseOps(reply.text, ids: built.ids, messages: fresh)
                // You may have edited the memory meanwhile; your version wins.
                guard !Task.isCancelled, self.canPersist, !self.isLocked(projectID), var latest = self.project(projectID),
                      latest.remembers, latest.remembersPrivate == project.remembersPrivate,
                      let source = self.threads.first(where: { $0.id == threadID }),
                      source.projectID == projectID, source.keepsOutOfMemory != true,
                      latest.currentMemoryItems == items, items.allSatisfy({ self.visibleMemory($0, in: projectID) }) else { return }
                let result = ProjectMemoryBook.apply(ops, to: items, threadID: threadID)
                var counts = latest.memorizedCounts ?? [:]
                counts[threadID.uuidString] = settled
                latest.memorizedCounts = counts
                if !result.changes.isEmpty { latest.recordMemory(result.items, changes: result.changes) }
                guard self.storeQuietly(latest) else { return }
                if let batch = result.changes.first?.batchID {
                    self.composerNotice = ComposerNotice(threadID: nil, projectID: projectID,
                        kind: .memoryUpdated(projectID: projectID, batchID: batch))
                }
            } catch {
                // Said once, quietly: nothing is lost, the same messages are tried next time.
                if !(error is CancellationError), !Task.isCancelled {
                    self.composerNotice = ComposerNotice(threadID: nil, projectID: projectID,
                        kind: .memoryIssue("记忆这次没有更新：\(error.localizedDescription)"))
                }
            }
        }
        lease.bind(worker)
        memoryTask = worker
    }
    // After an answer: a long chat is folded in midway, and 「记住…」「忘掉…」 right away.
    func updateMemoryAfterAnswer(threadID: UUID) {
        guard let thread = threads.first(where: { $0.id == threadID }),
              let project = project(thread.projectID), project.remembers else { return }
        let explicit = thread.messages.last(where: { $0.role == .user }).map { ProjectMemory.isExplicitCommand($0.content) } ?? false
        updateMemory(leaving: threadID, minimum: explicit ? ProjectMemory.minimumNewMessages : ProjectMemory.midConversationMessages)
    }
    // Saves a project without the side effects of an edit (no alerts, suggestions stay).
    @discardableResult private func storeQuietly(_ project: ChatProject) -> Bool {
        guard let index = projects.firstIndex(where: { $0.id == project.id }), (try? project.validate()) != nil else { return false }
        let old = projects
        projects[index] = project
        guard persistNow() else { projects = old; return false }
        return true
    }
    /// Saves the memory edited as text: kept lines keep their entry, the rest is logged as one
    /// change you can undo.
    func setMemory(_ text: String?, for projectID: UUID) -> Bool {
        guard !isLocked(projectID), var project = project(projectID),
              project.currentMemoryItems.allSatisfy({ visibleMemory($0, in: projectID) }) else { return false }
        _ = project.migrateMemoryIfNeeded()
        let clean = String((text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(ChatProject.memoryCharacterLimit))
        let result = ProjectMemoryBook.reconcile(project.currentMemoryItems, with: clean, byUser: true)
        project.recordMemory(result.items, changes: result.changes)
        return updateProject(project)
    }

    /// Claude Code style `/compact`: summarizes long conversation history into a structured 4-part
    /// briefing while preserving the full original conversation in 「旧答案」.
    func compactActiveThread() {
        guard !isGenerating, compactingThreadID == nil, canPersist,
              let thread = activeThread else { return }
        guard threads.count < 2000 else {
            errorMessage = "对话与历史版本合计已达 2000 份，请先导出并整理。"
            return
        }
        let provider = auxiliaryProvider(for: thread)
        guard isReady(provider) else {
            errorMessage = "请先在设置中配置可用的模型服务后再浓缩对话。"
            return
        }
        guard !isHidden(thread) else { return }
        var proj = project(thread.projectID)
        if let current = proj {
            let visible = current.currentMemoryItems.filter { visibleMemory($0, in: current.id) }
            proj?.memoryItems = visible
            proj?.memory = ProjectMemoryBook.render(visible)
        }
        let plan: ProjectMemory.CompactionPlan
        do {
            plan = try ProjectMemory.prepareCompaction(thread: thread, project: proj)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let threadID = thread.id
        let subModel = proj?.subscriptionModel ?? settings.subscriptionModel
        compactingThreadID = threadID
        let lease = BackgroundTaskLease(name: "compact-thread")
        let worker = Task { @MainActor [weak self] in
            defer { lease.end() }
            guard let self else { return }
            defer { self.compactingThreadID = nil }
            let buffer = MemoryBuffer()
            do {
                try await self.streamModel(
                    plan.request,
                    provider: provider,
                    subscriptionModel: subModel,
                    requestTimeout: 90,
                    resourceTimeout: 150,
                    onRestart: { buffer.value = MemoryAccumulator() }
                ) { buffer.value.consume($0) }
                self.recordUsage(buffer.value.usage, model: provider == .deepSeek ? .flash : nil, at: Date(), provider: provider)
                let raw = try buffer.value.result()
                let summary = ProjectMemory.parseCompactSummary(raw)
                guard !summary.isEmpty else {
                    self.errorMessage = "浓缩摘要未返回有效内容，原对话保持不变。"
                    return
                }
                guard let current = self.threads.first(where: { $0.id == threadID }), !self.isHidden(current),
                      current.projectID == thread.projectID, self.threads.count < 2000 else { return }
                let cleanTitle = ConversationHistory.displayTitle(for: current, in: self.threads)
                let compactedThread = ProjectMemory.buildCompactedThread(
                    from: current,
                    summary: summary,
                    compactedCount: plan.compactedCount,
                    cleanTitle: cleanTitle
                )
                let oldThreads = self.threads, oldActive = self.activeThreadID
                self.threads.insert(compactedThread, at: 0)
                if self.activeThreadID == threadID {
                    self.activeThreadID = compactedThread.id
                }
                if !self.persistNow() {
                    self.threads = oldThreads
                    self.activeThreadID = oldActive
                } else {
                    if let projID = current.projectID {
                        if self.project(projID)?.studySubject != nil {
                            try? self.studyMemory?.rebindSessions(from: [threadID], to: compactedThread.id, projectID: projID)
                        } else if var latestProj = self.project(projID),
                                  latestProj.memorizedCounts?[threadID.uuidString] != nil {
                            var counts = latestProj.memorizedCounts ?? [:]
                            counts[compactedThread.id.uuidString] = compactedThread.messages.count
                            latestProj.memorizedCounts = counts
                            self.storeQuietly(latestProj)
                        }
                    }
                    self.noticeMessage = "已将前 \(plan.compactedCount) 条对话无损浓缩为四板块摘要，后续消息完整保留（原记录随时可在右上角『旧答案』切回）。"
                }
            } catch is CancellationError {
                // Cancelled cleanly on background expiration
            } catch {
                self.errorMessage = "浓缩对话未完成：\(error.localizedDescription)"
            }
        }
        lease.bind(worker)
    }

    /// Triggers an immediate Auto-Dream consolidation pass on the active project's memory.
    func dreamConsolidateActiveProject() {
        guard memoryTask == nil else {
            errorMessage = "后台正在整理项目记忆，请稍候片刻再试。"
            return
        }
        guard !isGenerating else {
            errorMessage = "请等当前回答完成后再整理项目记忆。"
            return
        }
        guard canPersist else { return }
        guard let thread = activeThread, let proj = project(thread.projectID) else {
            errorMessage = "请先进入一个项目对话，再使用 /做梦 整理项目记忆。"
            return
        }
        guard proj.studySubject == nil else {
            errorMessage = "考研学习项目使用独立学习记忆库自动记录，无需手动执行 /做梦。"
            return
        }
        let provider = auxiliaryProvider(for: thread)
        guard isReady(provider) else {
            errorMessage = "请先配置可用的模型服务后再执行记忆整合。"
            return
        }
        let projectThreads = Array(self.threads(in: proj.id).filter { $0.keepsOutOfMemory != true }.prefix(5))
        let request: ChatRequest
        do {
            request = try ProjectMemory.dreamRequest(project: proj, recentThreads: projectThreads)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        let subModel = proj.subscriptionModel ?? settings.subscriptionModel
        guard !isLocked(proj.id), proj.currentMemoryItems.allSatisfy({ visibleMemory($0, in: proj.id) }) else { return }
        let before = proj.memory
        let settledCountsByThread: [String: Int] = Dictionary(uniqueKeysWithValues: projectThreads.map { t in
            let settled = t.messages.filter { !$0.content.isEmpty && ($0.role == .user || $0.state == .complete) }.count
            return (t.id.uuidString, settled)
        })
        memorizingProjectID = proj.id
        let lease = BackgroundTaskLease(name: "project-dream")
        let worker = Task { @MainActor [weak self] in
            defer { lease.end() }
            guard let self else { return }
            defer { self.memoryTask = nil; self.memorizingProjectID = nil }
            let buffer = MemoryBuffer()
            do {
                try await self.streamModel(
                    request,
                    provider: provider,
                    subscriptionModel: subModel,
                    requestTimeout: 90,
                    resourceTimeout: 150,
                    onRestart: { buffer.value = MemoryAccumulator() }
                ) { buffer.value.consume($0) }
                self.recordUsage(buffer.value.usage, model: provider == .deepSeek ? .flash : nil, at: Date(), provider: provider)
                let cleaned = try buffer.value.result()
                guard !cleaned.isEmpty, !self.isLocked(proj.id), var latest = self.project(proj.id), latest.memory == before else { return }
                _ = latest.migrateMemoryIfNeeded()
                let result = ProjectMemoryBook.reconcile(latest.currentMemoryItems, with: cleaned, byUser: false)
                latest.recordMemory(result.items, changes: result.changes)
                var counts = latest.memorizedCounts ?? [:]
                for (tid, count) in settledCountsByThread {
                    counts[tid] = max(counts[tid] ?? 0, count)
                }
                latest.memorizedCounts = counts
                guard self.storeQuietly(latest) else { return }
                if let batch = result.changes.first?.batchID {
                    self.composerNotice = ComposerNotice(threadID: nil, projectID: proj.id,
                        kind: .memoryUpdated(projectID: proj.id, batchID: batch))
                } else {
                    self.noticeMessage = "「\(proj.name)」的记忆已经很整齐，没有要改的。"
                }
            } catch is CancellationError {
                // Cancelled cleanly on background expiration
            } catch {
                self.errorMessage = "记忆整合未完成：\(error.localizedDescription)"
            }
        }
        lease.bind(worker)
        memoryTask = worker
    }


    private var snapshot: AppSnapshot {
        AppSnapshot(settings: settings, threads: threads, activeThreadID: activeThreadID, projects: projects, usage: usage,
                    systemPromptPresets: systemPromptPresets, installedStudySubjects: installedStudySubjects)
    }
    @discardableResult func persistNow(allowShrink: Bool = false) -> Bool {
        if isPreview { return true }
        guard canPersist, let persistence else { return false }
        commitLive()
        do {
            try persistence.save(snapshot, allowShrink: allowShrink)
            hasExistingLocalStoreFile = true
            lastSave = Date()
            studyCloud.changed()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    struct LocalDataDiagnostics {
        var conversationsBytes: Int64
        var conversationsModified: Date?
        var visibleThreads: Int
        var totalThreads: Int
        var totalMessages: Int
        var projectCount: Int
        var documentCount: Int
        var presetCount: Int
        var usageDays: Int
        var studyBytes: Int64
        var studyRows: Int
        var imageCount: Int
        var imageBytes: Int64
    }

    func localDataDiagnostics() -> LocalDataDiagnostics {
        let fileStats: (size: Int64, modified: Date?) = persistence?.fileStats() ?? (size: 0, modified: nil)
        let studyURL = try? Self.studyDatabaseURL()
        let studySize = Int64((try? studyURL?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let studyRows = (try? studyMemory?.exportAllStudyData().rows.count) ?? 0
        let imageStats = ImageStore.storageStats()
        let docs = projects.reduce(0) { $0 + $1.documents.count }
        let messages = threads.reduce(0) { $0 + $1.messages.count }
        return LocalDataDiagnostics(
            conversationsBytes: fileStats.size,
            conversationsModified: fileStats.modified,
            visibleThreads: browsableThreads.count,
            totalThreads: threads.count,
            totalMessages: messages,
            projectCount: projects.count,
            documentCount: docs,
            presetCount: systemPromptPresets.count,
            usageDays: usage.days.count,
            studyBytes: studySize,
            studyRows: studyRows,
            imageCount: imageStats.count,
            imageBytes: imageStats.bytes
        )
    }

    func safetySnapshots() -> [SafetySnapshotInfo] {
        persistence?.safetySnapshots() ?? []
    }

    @discardableResult
    func createManualSafetySnapshot() -> Bool {
        guard canPersist, let persistence else { return false }
        _ = persistNow()
        do {
            if let _ = try persistence.createSafetyCopy(prefix: "manual-safety") {
                noticeMessage = "已创建当前数据的安全快照。"
                return true
            }
            errorMessage = "当前还没有落盘的主记录文件。"
            return false
        } catch {
            errorMessage = "安全快照创建失败：\(error.localizedDescription)"
            return false
        }
    }

    func localAutoBackupFiles() -> [(name: String, size: Int64, date: Date, url: URL)] {
        guard let folder = try? BackupFolder.localFolder(),
              let urls = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey], options: [.skipsHiddenFiles]
              ) else { return [] }
        return urls.filter { $0.lastPathComponent.hasPrefix(BackupFolder.prefix) }.compactMap { url in
            let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            return (url.lastPathComponent, Int64(v?.fileSize ?? 0), v?.contentModificationDate ?? .distantPast, url)
        }.sorted { $0.date > $1.date }
    }

    func handleIncomingBackupFile(_ url: URL) {
        prepareBackupRestore(url)
    }

    func exportUnifiedBackup() async -> URL? {
        guard canPersist, !isGenerating, !unifiedBackupBusy else { return nil }
        unifiedBackupBusy = true
        defer { unifiedBackupBusy = false }
        do {
            let captured = try await captureUnifiedBackupData(imageBudgetBytes: UnifiedBackupCodec.maximumImageBudgetBytes)
            return try await Task.detached(priority: .userInitiated) {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let url = FileManager.default.temporaryDirectory
                    .appendingPathComponent("Sermo完整备份-\(formatter.string(from: Date())).sermobackup")
                try captured.data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                return url
            }.value
        } catch {
            errorMessage = "完整备份未能导出：\(error.localizedDescription)"
            return nil
        }
    }

    func prepareBackupRestore(_ url: URL, removeWhenDone: Bool = false) {
        guard canRestoreStudyBackup else {
            errorMessage = "请先等待当前回答、翻译或读书任务结束后再恢复备份。"
            if removeWhenDone { try? FileManager.default.removeItem(at: url) }
            return
        }
        unifiedBackupBusy = true
        Task {
            defer {
                self.unifiedBackupBusy = false
                if removeWhenDone { try? FileManager.default.removeItem(at: url) }
            }
            do {
                let preview = try await Task.detached(priority: .userInitiated) { () throws -> UnifiedRestorePreview in
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    guard size <= UnifiedBackupCodec.maximumUncompressedBytes + 1024 else {
                        throw ChatError.invalidBackup("备份文件过大，请选择有效的 Sermo 备份文件。")
                    }
                    let data = try Data(contentsOf: url)
                    let pkg = try UnifiedBackupCodec.decodeAny(data)
                    return UnifiedRestorePreview(fileName: url.lastPathComponent, fileSize: Int64(data.count), package: pkg)
                }.value
                self.unifiedRestorePreview = preview
            } catch {
                self.errorMessage = "无法读取这个备份文件：\(error.localizedDescription)"
            }
        }
    }

    func confirmUnifiedRestore(_ preview: UnifiedRestorePreview, mode: UnifiedRestoreMode) {
        guard canRestoreStudyBackup else {
            errorMessage = "当前状态暂时无法执行恢复，请稍后再试。"
            return
        }
        unifiedRestorePreview = nil
        switch preview.package {
        case .unified(let payload):
            restoreUnifiedPayload(payload, mode: mode)
        case .legacyStudy(let studyPayload):
            do {
                _ = try persistence?.createSafetyCopy(prefix: "before-restore")
                try restoreStudyBackup(studyPayload)
            } catch {
                errorMessage = "学习备份恢复未完成：\(error.localizedDescription)"
            }
        case .legacyChat(let incomingSnapshot):
            do {
                _ = try persistence?.createSafetyCopy(prefix: "before-restore")
                restoreLegacyChatSnapshot(incomingSnapshot, replace: mode == .replace)
            } catch {
                errorMessage = "恢复前的安全副本创建失败，已停止导入：\(error.localizedDescription)"
            }
        }
    }

    private func restoreLegacyChatSnapshot(_ incomingOrig: AppSnapshot, replace: Bool) {
        var incoming = incomingOrig
        ChatModelSelection.migrate(&incoming.threads, projects: incoming.projects ?? [], settings: incoming.settings)
        let oldThreads = threads, oldProjects = projects, oldUsage = usage, oldPresets = systemPromptPresets, oldSettings = settings, oldActive = activeThreadID
        if replace {
            settings = incoming.settings.migratingDefaultContext().validated()
            projects = incoming.projects ?? []
            threads = incoming.threads
            systemPromptPresets = incoming.systemPromptPresets ?? []
            usage = incoming.usage ?? UsageLedger.rebuilt(from: incoming.threads)
            activeThreadID = incoming.activeThreadID ?? threads.first?.id
            ensureManualProject()
            guard persistNow(allowShrink: true) else {
                threads = oldThreads; projects = oldProjects; usage = oldUsage; systemPromptPresets = oldPresets; settings = oldSettings; activeThreadID = oldActive
                return
            }
            noticeMessage = "已按备份完整恢复 \(threads.count) 条对话、\(projects.count) 个项目；恢复前数据已存为安全快照。"
            return
        }
        do {
            let knownIDs = Set(threads.map(\.id))
            var added = incoming.threads.filter { !knownIDs.contains($0.id) }
            var mergedPresets = systemPromptPresets
            var presetRemap: [UUID: UUID] = [:]
            for originalPreset in incoming.systemPromptPresets ?? [] {
                var preset = originalPreset
                if let existing = mergedPresets.first(where: { $0.id == preset.id }) {
                    if existing.name == preset.name && existing.content == preset.content { continue }
                    if let identical = mergedPresets.first(where: { $0.name == preset.name && $0.content == preset.content }) {
                        presetRemap[originalPreset.id] = identical.id
                        continue
                    }
                    preset.id = UUID()
                    presetRemap[originalPreset.id] = preset.id
                }
                mergedPresets.append(preset)
            }
            guard mergedPresets.count <= 100 else { throw ChatError.invalidBackup("合并后的系统指令超过100份，请先整理指令库。") }
            for index in added.indices {
                if let originalID = added[index].systemPromptPreset?.id, let newID = presetRemap[originalID] {
                    added[index].systemPromptPreset?.id = newID
                }
            }
            let knownProjects = Set(projects.map(\.id))
            let addedProjects = (incoming.projects ?? []).filter { !knownProjects.contains($0.id) }
            let projectIDs = knownProjects.union(addedProjects.map(\.id))
            for ti in added.indices where added[ti].projectID.map({ !projectIDs.contains($0) }) ?? false { added[ti].projectID = nil }
            for ti in added.indices {
                for mi in added[ti].messages.indices where added[ti].messages[mi].state == .streaming {
                    added[ti].messages[mi].state = .stopped
                    added[ti].messages[mi].note = "从备份恢复的未完成回答。"
                }
            }
            guard threads.count + added.count <= 5000 else { throw ChatError.invalidBackup("合并后的对话过多。") }
            guard projects.count + addedProjects.count <= 200 else { throw ChatError.invalidBackup("合并后的项目过多。") }
            threads.append(contentsOf: added)
            projects.append(contentsOf: addedProjects)
            systemPromptPresets = mergedPresets
            usage.merge(missingDaysFrom: incoming.usage ?? UsageLedger.rebuilt(from: incoming.threads))
            guard persistNow(allowShrink: true) else {
                threads = oldThreads; projects = oldProjects; usage = oldUsage; systemPromptPresets = oldPresets
                return
            }
            let addedPresetCount = mergedPresets.count - oldPresets.count
            noticeMessage = "已合并导入 \(added.count) 个对话" + (addedProjects.isEmpty ? "" : "、\(addedProjects.count) 个项目")
                + (addedPresetCount == 0 ? "" : "、\(addedPresetCount) 份系统指令") + "；恢复前状态已另存安全快照。"
        } catch {
            errorMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func restoreUnifiedPayload(_ payload: UnifiedBackupPayload, mode: UnifiedRestoreMode) {
        guard canRestoreStudyBackup else { return }
        unifiedBackupBusy = true
        defer { unifiedBackupBusy = false }
        let oldThreads = threads, oldProjects = projects, oldUsage = usage, oldPresets = systemPromptPresets, oldSettings = settings, oldActive = activeThreadID, oldInstalled = installedStudySubjects, oldManual = operationManual
        let oldPrefs = UnifiedBackupCodec.collectPreferences()
        let oldProfile = Self.readCurrentLocalProfile()
        let oldStudyArchive = try? studyMemory?.exportAllStudyData()
        let oldGlobal = globalMemoryStore.payload, oldUndo = governanceUndoStore.entries, oldUnlocked = unlockedProjectIDs
        let oldDeliverablesBundle = deliverables.exportBackupBundle()
        var addedImagePaths: [URL] = []
        do {
            try UnifiedBackupCodec.validate(payload)
            _ = try persistence?.createSafetyCopy(prefix: "before-restore", keep: 5)
            let imagesDir = try ImageStore.directory()
            try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
            for image in payload.images {
                let target = imagesDir.appendingPathComponent(image.name)
                if !FileManager.default.fileExists(atPath: target.path) {
                    try image.data.write(to: target, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
                    addedImagePaths.append(target)
                }
            }
            ImageStore.clearThumbnails()
            if let incomingDeliverables = payload.deliverablesManifest, !incomingDeliverables.isEmpty {
                try deliverables.restoreBackupBundle(incomingDeliverables, mode: mode)
                workspaceRevision += 1
            }
            if let studyMemory, !payload.learning.rows.isEmpty {
                let studyProjectIDs = Set(payload.learning.rows.map(\.projectID)).union(
                    (payload.snapshot.projects ?? []).filter { $0.studySubject != nil }.map(\.id)
                )
                try studyMemory.replaceStudyData(payload.learning, projectIDs: studyProjectIDs, trustedRecovery: true)
                studyRevision += 1
            }
            if mode == .replace {
                try globalMemoryStore.replace(payload.globalMemory ?? GlobalMemoryPayload())
                try governanceUndoStore.replace([])
                governanceUndoCount = 0
                unlockedProjectIDs.removeAll()
                UnifiedBackupCodec.applyPreferences(payload.preferences)
                if let incomingProfile = payload.localProfile {
                    Self.writeLocalProfile(incomingProfile)
                }
                var incoming = payload.snapshot
                ChatModelSelection.migrate(&incoming.threads, projects: incoming.projects ?? [], settings: incoming.settings)
                applyLoadedSnapshot(incoming, recoverDraft: false)
                ensureManualProject()
                initializeStudyMemory(persistIfSeeded: false)
                if activeThreadID == nil || !threads.contains(where: { $0.id == activeThreadID }) {
                    activeThreadID = threads.first?.id
                }
                if let incomingManual = payload.operationManual {
                    let nextManual = operationManual.mergedFromBackup(incomingManual, mode: .replace)
                    if persistOperationManual(nextManual) { operationManual = nextManual }
                }
                guard persistNow(allowShrink: true) else {
                    throw ChatError.invalidBackup("恢复后写入本机文件失败，已自动回滚。")
                }
                activeRemoteResponse = nil
                PendingBackgroundResponseStore.clear()
                StreamingDraftRecovery.clear()
                let omittedNote = payload.isComplete ? "" : "（另有 \(payload.omittedImages?.count ?? 0) 张超额图片未包含在备份包中）"
                noticeMessage = "已完整恢复 \(threads.count) 条对话、\(projects.count) 个项目及学习进度\(omittedNote)。恢复前数据已保存在「安全快照」中。"
            } else {
                if let incoming = payload.globalMemory {
                    let ids = Set(oldGlobal.items.map(\.id))
                    let known = Set(oldGlobal.log.map(\.batchID))
                    let changes = oldGlobal.log + incoming.log.filter { !known.contains($0.batchID) }
                    let combined = oldGlobal.items + incoming.items.filter { !ids.contains($0.id) }
                    guard combined.count <= ProjectMemoryItem.countLimit else {
                        throw ChatError.invalidBackup("合并后全局记忆超出条数上限，已保留本机数据。")
                    }
                    try globalMemoryStore.replace(GlobalMemoryPayload(items: combined,
                        log: Array(changes.suffix(ProjectMemoryChange.logLimit))))
                }
                if oldProfile == nil, let incomingProfile = payload.localProfile {
                    Self.writeLocalProfile(incomingProfile)
                }
                var incoming = payload.snapshot
                ChatModelSelection.migrate(&incoming.threads, projects: incoming.projects ?? [], settings: incoming.settings)
                let studyProjectIDs = Set((incoming.projects ?? []).filter { $0.studySubject != nil }.map(\.id))
                var nextProjects = projects.filter { !studyProjectIDs.contains($0.id) }
                let knownProjectIDs = Set(nextProjects.map(\.id))
                for proj in incoming.projects ?? [] {
                    if studyProjectIDs.contains(proj.id) || !knownProjectIDs.contains(proj.id) {
                        nextProjects.append(proj)
                    }
                }
                var nextThreads = threads.filter { !($0.projectID.map(studyProjectIDs.contains) ?? false) }
                let knownThreadIDs = Set(nextThreads.map(\.id))
                for var thread in incoming.threads {
                    for mi in thread.messages.indices where thread.messages[mi].state == .streaming {
                        thread.messages[mi].state = .stopped
                        thread.messages[mi].note = "从备份恢复的未完成回答。"
                    }
                    if (thread.projectID.map(studyProjectIDs.contains) ?? false) || !knownThreadIDs.contains(thread.id) {
                        nextThreads.append(thread)
                    }
                }
                var mergedPresets = systemPromptPresets
                for var preset in incoming.systemPromptPresets ?? [] {
                    if mergedPresets.contains(where: { $0.name == preset.name && $0.content == preset.content }) { continue }
                    if mergedPresets.contains(where: { $0.id == preset.id }) { preset.id = UUID() }
                    if mergedPresets.count < 100 { mergedPresets.append(preset) }
                }
                projects = nextProjects
                threads = nextThreads
                systemPromptPresets = mergedPresets
                installedStudySubjects = StudySubject.allCases.filter {
                    Set(installedStudySubjects + (incoming.installedStudySubjects ?? [])).contains($0)
                }
                usage.merge(missingDaysFrom: incoming.usage ?? UsageLedger.rebuilt(from: incoming.threads))
                ensureManualProject()
                initializeStudyMemory(persistIfSeeded: false)
                if activeThreadID == nil || !threads.contains(where: { $0.id == activeThreadID }) {
                    activeThreadID = threads.first?.id
                }
                if let incomingManual = payload.operationManual {
                    let nextManual = operationManual.mergedFromBackup(incomingManual, mode: .merge)
                    if persistOperationManual(nextManual) { operationManual = nextManual }
                }
                guard persistNow(allowShrink: true) else {
                    throw ChatError.invalidBackup("合并保存失败，已自动回滚。")
                }
                noticeMessage = "已合并恢复备份中的对话、项目、学习库与图片；恢复前状态已另存安全快照。"
            }
        } catch {
            unlockedProjectIDs = oldUnlocked
            try? globalMemoryStore.replace(oldGlobal)
            try? governanceUndoStore.replace(oldUndo)
            governanceUndoCount = oldUndo.count
            // Full automatic rollback on any failure so local state is never half-mutated
            for added in addedImagePaths { try? FileManager.default.removeItem(at: added) }
            ImageStore.clearThumbnails()
            if !oldDeliverablesBundle.isEmpty {
                try? deliverables.restoreBackupBundle(oldDeliverablesBundle, mode: .replace)
                workspaceRevision += 1
            }
            if let studyMemory, let oldStudyArchive {
                let allIDs = Set(oldStudyArchive.rows.map(\.projectID)).union(
                    (payload.snapshot.projects ?? []).filter { $0.studySubject != nil }.map(\.id)
                ).union(payload.learning.rows.map(\.projectID))
                try? studyMemory.replaceStudyData(oldStudyArchive, projectIDs: allIDs, trustedRecovery: true)
            }
            UnifiedBackupCodec.applyPreferences(oldPrefs)
            if let oldProfile { Self.writeLocalProfile(oldProfile) }
            threads = oldThreads; projects = oldProjects; usage = oldUsage; systemPromptPresets = oldPresets
            settings = oldSettings; activeThreadID = oldActive; installedStudySubjects = oldInstalled
            if operationManual != oldManual { _ = persistOperationManual(oldManual); operationManual = oldManual }
            _ = persistNow(allowShrink: true)
            errorMessage = "恢复未完成，已自动回退到恢复前状态：\(error.localizedDescription)"
        }
    }

    func exportBackup() -> URL? {
        do { return try persistence?.export(snapshot) }
        catch { errorMessage = "无法导出备份：\(error.localizedDescription)"; return nil }
    }
    func importBackup(_ url: URL) {
        guard !isGenerating, canPersist else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 50 * 1024 * 1024 else { throw ChatError.invalidBackup("请选择小于 50 MB 的备份文件。") }
            var incoming = try AppSnapshot.decode(Data(contentsOf: url))
            ChatModelSelection.migrate(&incoming.threads, projects: incoming.projects ?? [], settings: incoming.settings)
            let knownIDs = Set(threads.map(\.id))
            var added = incoming.threads.filter { !knownIDs.contains($0.id) }
            var mergedPresets = systemPromptPresets
            var presetRemap: [UUID: UUID] = [:]
            for originalPreset in incoming.systemPromptPresets ?? [] {
                var preset = originalPreset
                if let existing = mergedPresets.first(where: { $0.id == preset.id }) {
                    if existing.name == preset.name && existing.content == preset.content { continue }
                    if let identical = mergedPresets.first(where: { $0.name == preset.name && $0.content == preset.content }) {
                        presetRemap[originalPreset.id] = identical.id
                        continue
                    }
                    preset.id = UUID()
                    presetRemap[originalPreset.id] = preset.id
                }
                mergedPresets.append(preset)
            }
            guard mergedPresets.count <= 100 else { throw ChatError.invalidBackup("合并后的系统指令超过100份，请先整理指令库。") }
            for index in added.indices {
                if let originalID = added[index].systemPromptPreset?.id, let newID = presetRemap[originalID] {
                    // The selected text stays a snapshot even if the backup library has a newer edit.
                    added[index].systemPromptPreset?.id = newID
                }
            }
            let knownProjects = Set(projects.map(\.id))
            let addedProjects = (incoming.projects ?? []).filter { !knownProjects.contains($0.id) }
            let projectIDs = knownProjects.union(addedProjects.map(\.id))
            for ti in added.indices where added[ti].projectID.map({ !projectIDs.contains($0) }) ?? false { added[ti].projectID = nil }
            for ti in added.indices {
                for mi in added[ti].messages.indices where added[ti].messages[mi].state == .streaming {
                    added[ti].messages[mi].state = .stopped
                    added[ti].messages[mi].note = "从备份恢复的未完成回答。"
                }
            }
            guard threads.count + added.count <= 2000 else { throw ChatError.invalidBackup("合并后的对话过多。") }
            guard projects.count + addedProjects.count <= 200 else { throw ChatError.invalidBackup("合并后的项目过多。") }
            let old = threads, oldProjects = projects, oldUsage = usage, oldPresets = systemPromptPresets
            threads.append(contentsOf: added)
            projects.append(contentsOf: addedProjects)
            systemPromptPresets = mergedPresets
            usage.merge(missingDaysFrom: incoming.usage ?? UsageLedger.rebuilt(from: incoming.threads))
            guard persistNow() else { threads = old; projects = oldProjects; usage = oldUsage; systemPromptPresets = oldPresets; return }
            let addedPresetCount = mergedPresets.count - oldPresets.count
            noticeMessage = "已导入 \(added.count) 个新对话" + (addedProjects.isEmpty ? "" : "、\(addedProjects.count) 个项目")
                + (addedPresetCount == 0 ? "" : "、\(addedPresetCount) 份系统指令") + "，现有记录、默认设置和 API Key 保持不变。"
        } catch { errorMessage = "导入失败：\(error.localizedDescription)" }
    }
}

@MainActor
private final class ToolRoundBuffer {
    var collector = ToolCallCollector()
    var content = ""
    var reasoning = ""
    var usage: TokenUsage?
    var subscriptionItems: [JSONValue] = []
    func reset() { collector = ToolCallCollector(); content = ""; reasoning = ""; usage = nil; subscriptionItems = [] }
    func consume(_ event: StreamEvent) {
        collector.consume(event.toolCalls)
        content += event.content
        reasoning += event.reasoning
        subscriptionItems += event.subscriptionItems
        if let value = event.usage { usage = value }
    }
}

/// Closed once a file tool has finished, so a late progress line cannot overwrite its result.
@MainActor
private final class ToolProgressGate {
    var phase: String?
    var open = true
}

struct ToolApproval: Identifiable, Equatable {
    let id = UUID()
    let threadID: UUID
    let title: String
    let detail: String
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let value = self else { return nil }
        return try await transform(value)
    }
}

@MainActor
private final class TranslationBuffer {
    var value = TranslationAccumulator()
}

@MainActor
private final class ReplySuggestionBuffer {
    var value = ReplySuggestionAccumulator()
}

@MainActor
private final class DesignBufferBox {
    var value = TextAccumulator(limit: 60000)
}

@MainActor
private final class MemoryBuffer {
    var value = MemoryAccumulator()
}

// Text of the answer that is being written. Only views that observe it redraw per chunk.
@MainActor
final class LiveStream: ObservableObject {
    @Published private(set) var revision = 0
    private(set) var content = ""
    private(set) var reasoning = ""
    private(set) var displayChunks: [String] = []
    private func updateDisplayChunks(_ more: String) {
        guard content.utf8.count > 4096 else { return }
        let tail: String
        if let last = displayChunks.popLast() { tail = last + more }
        else { tail = content }
        var rest = tail[...]
        while rest.utf8.count > 3072 {
            // Freeze only complete paragraphs outside a fenced code block.
            let head = rest.prefix(4096)
            var fenced = false
            var boundary: String.Index?
            var pos = head.startIndex
            while let newline = head[pos...].firstIndex(where: \.isNewline) {
                let line = head[pos..<newline].drop(while: { $0 == " " || $0 == "\t" })
                if line.hasPrefix("```") || line.hasPrefix("~~~") { fenced.toggle() }
                pos = head.index(after: newline)
                if line.isEmpty && !fenced { boundary = pos }
            }
            guard let cut = boundary else { break }
            displayChunks.append(String(rest[..<cut]))
            rest = rest[cut...]
        }
        displayChunks.append(String(rest))
    }
    private(set) var messageID: UUID?
    private(set) var thinkingSeconds: Int?
    /// 1.47.1, for 出字震动: how many characters the answer has, and where in it the latest
    /// sentences and paragraphs end. Counted chunk by chunk, so never by walking the whole text.
    private(set) var contentCount = 0
    private(set) var stops: [Int] = []
    private static let stopMarks: Set<Character> = ["。", "！", "？", "!", "?", "…", "；", "\n"]
    private var startedAt = Date()
    var isDirty = false

    func begin(messageID: UUID, startedAt: Date) {
        revision &+= 1
        displayChunks.removeAll()
        self.messageID = messageID
        self.startedAt = startedAt
        content = ""
        reasoning = ""
        contentCount = 0
        stops = []
        thinkingSeconds = nil
        isDirty = false
    }
    func append(content more: String, reasoning thought: String) {
        guard !more.isEmpty || !thought.isEmpty else { return }
        revision &+= 1
        if !more.isEmpty, content.isEmpty, (!reasoning.isEmpty || !thought.isEmpty) {
            thinkingSeconds = max(1, Int(Date().timeIntervalSince(startedAt)))
        }
        if !more.isEmpty {
            for character in more {
                if Self.stopMarks.contains(character) { stops.append(contentCount) }
                contentCount += 1
            }
            if stops.count > 64 { stops.removeFirst(stops.count - 32) }
            content += more
            updateDisplayChunks(more)
        }
        if !thought.isEmpty { reasoning += thought }
        isDirty = true
    }
    func end() {
        revision &+= 1
        displayChunks.removeAll()
        messageID = nil
        thinkingSeconds = nil
        isDirty = false
        contentCount = 0
        stops = []
        content = ""
        reasoning = ""
    }
    func applied(to message: ChatMessage) -> ChatMessage {
        guard message.id == messageID else { return message }
        var copy = message
        copy.content = content
        copy.reasoning = reasoning
        if let thinkingSeconds { copy.thinkingSeconds = thinkingSeconds }
        return copy
    }
}

private final class BackgroundTaskLease: @unchecked Sendable {
    private var id: UIBackgroundTaskIdentifier = .invalid
    private var worker: Task<Void, Never>?

    @MainActor init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.expireOnMain()
                }
            } else {
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated {
                        self?.expireOnMain()
                    }
                }
            }
        }
    }

    @MainActor func bind(_ task: Task<Void, Never>) {
        worker = task
        if id == .invalid {
            task.cancel()
        }
    }

    @MainActor private func expireOnMain() {
        let currentID = id
        id = .invalid
        let currentWorker = worker
        worker = nil
        currentWorker?.cancel()
        if currentID != .invalid {
            UIApplication.shared.endBackgroundTask(currentID)
        }
    }

    @MainActor func end() {
        let currentID = id
        id = .invalid
        worker = nil
        if currentID != .invalid {
            UIApplication.shared.endBackgroundTask(currentID)
        }
    }
}
