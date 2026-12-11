import Foundation

// Every write goes through one serial queue, so a background save started
// during streaming can never land after, and overwrite, a newer one.
struct SafetySnapshotInfo: Identifiable, Sendable {
    var id: String { url.path }
    let name: String
    let size: Int64
    let date: Date
    let url: URL
}

final class AppPersistence: @unchecked Sendable {
    private let directory: URL
    private let safetyDirectory: URL
    let file: URL
    private let queue = DispatchQueue(label: "com.xiaolong.qingjian.persistence", qos: .utility)
    private let bgLock = NSLock()
    private var pendingBackgroundSnapshot: AppSnapshot?
    private var isBackgroundWriteRunning = false
    private var lastNonEmptyThreadCount = 0
    var onBackgroundError: (@Sendable (String) -> Void)?

    convenience init() throws {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appendingPathComponent("QingJian", isDirectory: true)
        try self.init(baseDirectory: support)
    }

    init(baseDirectory: URL) throws {
        directory = baseDirectory
        safetyDirectory = directory.appendingPathComponent("Safety", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: safetyDirectory, withIntermediateDirectories: true)
        #if os(iOS)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: safetyDirectory.path)
        #endif
        file = directory.appendingPathComponent("conversations.json")
        #if os(iOS)
        if FileManager.default.fileExists(atPath: file.path) {
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        }
        #endif
    }
    func load() throws -> AppSnapshot? {
        try queue.sync {
            guard FileManager.default.fileExists(atPath: file.path) else { return nil }
            let loaded = try AppSnapshot.decodeLocal(Data(contentsOf: file))
            lastNonEmptyThreadCount = loaded.threads.filter { !$0.messages.isEmpty }.count
            return loaded
        }
    }
    func save(_ snapshot: AppSnapshot, allowShrink: Bool = false) throws {
        try queue.sync { try write(snapshot, allowShrink: allowShrink) }
    }
    func saveInBackground(_ snapshot: AppSnapshot) {
        bgLock.lock()
        pendingBackgroundSnapshot = snapshot
        let shouldStart = !isBackgroundWriteRunning
        if shouldStart { isBackgroundWriteRunning = true }
        bgLock.unlock()
        guard shouldStart else { return }

        queue.async { [self] in
            while true {
                bgLock.lock()
                let next = pendingBackgroundSnapshot
                pendingBackgroundSnapshot = nil
                if next == nil {
                    isBackgroundWriteRunning = false
                    bgLock.unlock()
                    break
                }
                bgLock.unlock()
                if let next {
                    do { try write(next, allowShrink: false) }
                    catch { onBackgroundError?(error.localizedDescription) }
                }
            }
        }
    }
    private static var atomicWriteOptions: Data.WritingOptions {
        #if os(iOS)
        return [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        return [.atomic]
        #endif
    }
    private func write(_ snapshot: AppSnapshot, allowShrink: Bool) throws {
        let data = try snapshot.encoded(pretty: false, isLocalStore: true)
        let newNonEmpty = snapshot.threads.filter { !$0.messages.isEmpty }.count
        if !allowShrink, FileManager.default.fileExists(atPath: file.path) {
            let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
            let oldSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            let drasticByteDrop = oldSize > 100 * 1024 && data.count * 5 < oldSize
            let drasticThreadDrop = lastNonEmptyThreadCount >= 1 && newNonEmpty == 0
            if drasticByteDrop || drasticThreadDrop {
                let copy = try? copyCurrentFile(prefix: "before-shrink", keep: 5)
                throw ChatError.server(copy == nil
                    ? "对话记录异常减少，已停止覆盖原文件。未能创建安全副本。"
                    : "对话记录异常减少，已保留原文件，并在 Safety 目录创建了副本。")
            }
        }
        try data.write(to: file, options: Self.atomicWriteOptions)
        lastNonEmptyThreadCount = newNonEmpty
    }
    @discardableResult
    func createSafetyCopy(prefix: String = "manual-safety", keep: Int = 5) throws -> URL? {
        try queue.sync { try copyCurrentFile(prefix: prefix, keep: keep) }
    }
    private func copyCurrentFile(prefix: String, keep: Int) throws -> URL? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(prefix)-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(4)).json"
        let target = safetyDirectory.appendingPathComponent(name)
        let raw = try Data(contentsOf: file)
        try raw.write(to: target, options: Self.atomicWriteOptions)
        pruneSafetyCopies(prefix: prefix, keep: keep)
        return target
    }
    private func pruneSafetyCopies(prefix: String, keep: Int) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: safetyDirectory, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]
        ) else { return }
        let bucketPrefix = prefix + "-"
        let sorted = urls
            .filter { $0.pathExtension == "json" && $0.lastPathComponent.hasPrefix(bucketPrefix) }
            .sorted {
                let d0 = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                let d1 = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
                return d0 > d1
            }
        for old in sorted.dropFirst(max(1, keep)) {
            try? FileManager.default.removeItem(at: old)
        }
    }
    func safetySnapshots() -> [SafetySnapshotInfo] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: safetyDirectory, includingPropertiesForKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls.filter { $0.pathExtension == "json" }.compactMap { url in
            let values = try? url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey, .contentModificationDateKey])
            let size = Int64(values?.fileSize ?? 0)
            let date = values?.contentModificationDate ?? values?.creationDate ?? .distantPast
            return SafetySnapshotInfo(name: url.lastPathComponent, size: size, date: date, url: url)
        }.sorted { $0.date > $1.date }
    }
    func fileStats() -> (size: Int64, modified: Date?) {
        guard FileManager.default.fileExists(atPath: file.path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: file.path) else {
            return (0, nil)
        }
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let mod = attrs[.modificationDate] as? Date
        return (size, mod)
    }
    func export(_ snapshot: AppSnapshot) throws -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Sermo备份-\(formatter.string(from: Date())).json")
        try snapshot.encoded(pretty: true, isLocalStore: false).write(to: url, options: Self.atomicWriteOptions)
        return url
    }
}

struct StreamingDraftRecord: Codable, Equatable, Sendable {
    let threadID: UUID
    let messageID: UUID
    let content: String
    let reasoning: String
    let thinkingSeconds: Int?
    let updatedAt: Date
}

/// Single-flight lightweight draft checkpoint written during long responses so Sermo never copies
/// or re-encodes the full `conversations.json` database every few seconds.
enum StreamingDraftRecovery {
    private static let queue = DispatchQueue(label: "com.xiaolong.qingjian.streamingDraft", qos: .utility)
    private static let lock = NSLock()
    private static var pending: (record: StreamingDraftRecord, url: URL)?
    private static var writing = false

    static func defaultURL() -> URL {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("QingJian/streaming-draft.json")
    }

    static func saveLatest(_ record: StreamingDraftRecord, to customURL: URL? = nil) {
        let targetURL = customURL ?? defaultURL()
        lock.lock()
        pending = (record, targetURL)
        let shouldStart = !writing
        if shouldStart { writing = true }
        lock.unlock()
        guard shouldStart else { return }

        queue.async {
            while true {
                lock.lock()
                let job = pending
                pending = nil
                if job == nil {
                    writing = false
                    lock.unlock()
                    break
                }
                lock.unlock()
                if let job, let data = try? JSONEncoder().encode(job.record) {
                    try? FileManager.default.createDirectory(at: job.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? data.write(to: job.url, options: .atomic)
                }
            }
        }
    }

    static func load(from customURL: URL? = nil) -> StreamingDraftRecord? {
        let url = customURL ?? defaultURL()
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(StreamingDraftRecord.self, from: data)
    }

    static func clear(at customURL: URL? = nil) {
        let url = customURL ?? defaultURL()
        lock.lock()
        pending = nil
        lock.unlock()
        queue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
