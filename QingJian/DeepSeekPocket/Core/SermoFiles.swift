import Foundation

// 1.48: the folder where what Sermo downloads and makes is kept, visible in the Files app as
// 文件 → 我的 iPhone → Sermo → 下载. Every path the model gives is resolved inside it.

enum SermoFiles {
    static let folderName = "下载"

    /// The folder, created on first use.
    static func root(fileManager: FileManager = .default) throws -> URL {
        let documents = try fileManager.url(for: .documentDirectory, in: .userDomainMask,
                                            appropriateFor: nil, create: true)
        let folder = documents.appendingPathComponent(folderName, isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // All project workspaces are private from creation so enabling a lock later
    // never leaves an earlier copy in the shared Downloads folder.
    static func workspace(projectID: UUID?, lockedProjectIDs: Set<UUID>, activeProjectID: UUID?,
                          inaccessible: Bool, support: URL? = nil) throws -> URL {
        guard let projectID else { return try root() }
        guard !inaccessible, !lockedProjectIDs.contains(projectID) || projectID == activeProjectID else {
            throw ImportFailure("请先打开并解锁文件所属的项目。")
        }
        let base = try support ?? FileManager.default.url(for: .applicationSupportDirectory,
            in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = base.appendingPathComponent("QingJian/PrivateAttachments/\(projectID.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Scratch space for one job (pages being fetched, a download in flight); the job removes it.
    static func scratch(fileManager: FileManager = .default) throws -> URL {
        let folder = fileManager.temporaryDirectory
            .appendingPathComponent("SermoFiles-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// `relative` inside `root`, or nil when it would lead out of it.
    static func resolve(_ relative: String, in root: URL) -> URL? {
        var parts: [String] = []
        for piece in relative.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == "/" || $0 == "\\" }) {
            let part = String(piece)
            if part.isEmpty || part == "." { continue }
            if part == ".." { return nil }
            parts.append(part)
        }
        // 「下载/a.epub」 names a file in the folder, not in a folder 下载 inside it.
        if parts.first == folderName { parts.removeFirst() }
        var url = root
        for part in parts { url.appendPathComponent(part) }
        let base = canonicalPath(root)
        let target = canonicalPath(url)
        guard target == base || target.hasPrefix(base + "/") else { return nil }
        return url
    }

    /// The path of `url` inside `root`, as the model and the cards name it (「漫画/a.epub」).
    static func relativePath(of url: URL, in root: URL) -> String {
        let base = canonicalPath(root)
        let path = canonicalPath(url)
        guard path.hasPrefix(base + "/") else { return url.lastPathComponent }
        return String(path.dropFirst(base.count + 1))
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// A name a file can have: no folders in it, nothing the Files app refuses, not hidden,
    /// not overly long (the extension is kept when it is shortened).
    static func safeName(_ raw: String, fallback: String = "文件") -> String {
        let banned = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var name = raw.unicodeScalars.map { banned.contains($0) ? "_" : String($0) }.joined()
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = fallback }
        if name.count > 120 {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            let kept = String(stem.prefix(ext.isEmpty || ext.count > 10 ? 120 : 110))
            name = ext.isEmpty || ext.count > 10 ? kept : kept + "." + ext
        }
        return name
    }

    /// `name` in `folder`, numbered when the name is taken: a.epub, a 2.epub, a 3.epub…
    static func uniqueURL(named name: String, in folder: URL, fileManager: FileManager = .default) -> URL {
        let first = folder.appendingPathComponent(name)
        guard fileManager.fileExists(atPath: first.path) else { return first }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for number in 2...9_999 {
            let candidate = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)")
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        return folder.appendingPathComponent("\(UUID().uuidString.prefix(8)) \(name)")
    }

    static func sizeText(_ bytes: Int64) -> String {
        let value = Double(max(0, bytes))
        if value < 1_024 { return "\(Int(value)) B" }
        if value < 1_048_576 { return String(format: "%.0f KB", value / 1_024) }
        if value < 1_073_741_824 { return String(format: "%.1f MB", value / 1_048_576) }
        return String(format: "%.2f GB", value / 1_073_741_824)
    }

    static func size(of url: URL, fileManager: FileManager = .default) -> Int64 {
        (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// An extension for a file whose name has none, from what the server said it is.
    static func fileExtension(forMIME mime: String?) -> String? {
        guard let mime = mime?.lowercased().split(separator: ";").first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) else { return nil }
        let table: [String: String] = [
            "image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp",
            "image/heic": "heic", "image/svg+xml": "svg", "application/pdf": "pdf", "application/epub+zip": "epub",
            "application/zip": "zip", "application/x-zip-compressed": "zip", "text/html": "html", "text/plain": "txt",
            "text/markdown": "md", "text/csv": "csv", "application/json": "json", "video/mp4": "mp4",
            "video/quicktime": "mov", "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/x-m4a": "m4a",
            "application/msword": "doc",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document": "docx",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "xlsx",
            "application/vnd.openxmlformats-officedocument.presentationml.presentation": "pptx"
        ]
        return table[mime]
    }

    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "bmp", "tif", "tiff"]
    static let textExtensions: Set<String> = ["txt", "md", "markdown", "text"]
}

/// A file Sermo saved while answering, shown as a card under that answer.
struct SavedFile: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let threadID: UUID
    let messageID: UUID
    /// Inside 下载 (see `SermoFiles`); follows the file when the AI renames or moves it.
    var relativePath: String
    var byteCount: Int64
    let createdAt: Date

    var workspaceProjectID: UUID? = nil
    var name: String { (relativePath as NSString).lastPathComponent }
    var fileExtension: String { (relativePath as NSString).pathExtension.lowercased() }
}

/// Which files belong to which answer, kept beside the conversations (never inside them).
final class SavedFileLedger: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()
    private var items: [SavedFile] = []
    private static let keep = 3_000

    init(url: URL = SavedFileLedger.defaultURL()) {
        self.url = url
        if let data = try? Data(contentsOf: url), let decoded = try? JSONDecoder().decode([SavedFile].self, from: data) {
            items = decoded
        }
    }

    static func defaultURL() -> URL {
        let support = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                     appropriateFor: nil, create: true)) ?? FileManager.default.temporaryDirectory
        return support.appendingPathComponent("QingJian/SavedFiles.json")
    }

    func files(forMessage messageID: UUID) -> [SavedFile] {
        lock.lock(); defer { lock.unlock() }
        return items.filter { $0.messageID == messageID }
    }

    func add(_ files: [SavedFile]) {
        guard !files.isEmpty else { return }
        lock.lock()
        items.append(contentsOf: files)
        if items.count > Self.keep { items.removeFirst(items.count - Self.keep) }
        let snapshot = items
        lock.unlock()
        save(snapshot)
    }

    /// A file or folder was renamed or moved: its cards follow it.
    func moved(from old: String, to new: String, projectID: UUID? = nil) {
        lock.lock()
        var changed = false
        for index in items.indices where items[index].workspaceProjectID == projectID {
            let path = items[index].relativePath
            if path == old {
                items[index].relativePath = new
                changed = true
            } else if path.hasPrefix(old + "/") {
                items[index].relativePath = new + String(path.dropFirst(old.count))
                changed = true
            }
        }
        let snapshot = items
        lock.unlock()
        if changed { save(snapshot) }
    }

    /// A file or folder was deleted: its cards go.
    func removed(_ path: String, projectID: UUID? = nil) {
        lock.lock()
        let before = items.count
        items.removeAll { $0.workspaceProjectID == projectID && ($0.relativePath == path || $0.relativePath.hasPrefix(path + "/")) }
        let changed = items.count != before
        let snapshot = items
        lock.unlock()
        if changed { save(snapshot) }
    }

    private func save(_ snapshot: [SavedFile]) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
