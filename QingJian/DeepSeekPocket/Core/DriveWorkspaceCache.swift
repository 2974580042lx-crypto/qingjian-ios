import Foundation
import CryptoKit

struct DriveCacheRecord: Codable, Equatable, Sendable {
    let relativePath: String
    let name: String
    let mimeType: String
    let modifiedTime: String?
    let sizeBytes: Int64
    let cachedAt: Date
    let md5Checksum: String?
    let version: String?
    let localDigest: String
    let characters: Int?
    let lines: Int?

    func matches(_ file: DriveFile) -> Bool {
        guard file.modifiedTime != nil || file.version != nil || file.md5Checksum != nil else { return false }
        if !file.isGoogleNative, let bytes = file.size.flatMap(Int64.init), bytes != sizeBytes { return false }
        return name == file.name && mimeType == file.mimeType && modifiedTime == file.modifiedTime &&
            md5Checksum == file.md5Checksum && version == file.version
    }
    func summary(hit: Bool) -> String {
        if mimeType == "application/vnd.google-apps.spreadsheet", relativePath.lowercased().hasSuffix(".csv") {
            return "XLSX 导出失败，已降级为 CSV，仅包含首张工作表，其他工作表未同步。路径：\(relativePath)"
        }
        let counts = characters.map { "共 \($0) 字、\(lines ?? 0) 行" } ?? "未统计字数与行数，请按页或条目读取"
        return "\(hit ? "命中本地缓存" : "已同步完整文件") \(relativePath)\n\(sizeBytes) 字节，\(counts)\n可用 workspace_manage、document_read、archive_read 或 sandbox_run_js(input_file: \"\(relativePath)\")。"
    }
}

actor DriveWorkspaceCache {
    static let shared = DriveWorkspaceCache()
    static let folder = "云盘缓存"
    static let indexName = ".drive-cache-index.json"
    private let customRoot: URL?
    init(workspaceRoot: URL? = nil) { customRoot = workspaceRoot }

    private func location() throws -> (root: URL, folder: URL, index: URL) {
        let root = try customRoot ?? SermoFiles.root()
        let folder = try WorkspaceReaderTools.resolve(Self.folder, root: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let index = try WorkspaceReaderTools.resolve(Self.folder + "/" + Self.indexName, root: root)
        return (root, folder, index)
    }

    private func records(at index: URL) throws -> [String: DriveCacheRecord] {
        guard FileManager.default.fileExists(atPath: index.path) else { return [:] }
        return try JSONDecoder().decode([String: DriveCacheRecord].self, from: Data(contentsOf: index))
    }

    private func digest(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var sha = SHA256()
        while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty {
            try Task.checkCancellation()
            sha.update(data: data)
        }
        return sha.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func existing(_ record: DriveCacheRecord, root: URL) throws -> URL? {
        guard record.relativePath.hasPrefix(Self.folder + "/"),
              record.relativePath.split(separator: "/").count == 2,
              let url = try? WorkspaceReaderTools.resolve(record.relativePath, root: root),
              !url.lastPathComponent.hasPrefix("."), FileManager.default.fileExists(atPath: url.path),
              SermoFiles.size(of: url) == record.sizeBytes,
              try digest(url) == record.localDigest else { return nil }
        return url
    }

    func cached(_ file: DriveFile) throws -> DriveCacheRecord? {
        let place = try location()
        guard let item = try records(at: place.index)[file.id], item.matches(file),
              try existing(item, root: place.root) != nil else { return nil }
        return item
    }

    func install(_ file: DriveFile, temporary: URL, exportedExtension: String? = nil) throws -> DriveCacheRecord {
        try Task.checkCancellation()
        let place = try location()
        var index = try records(at: place.index)
        let size = SermoFiles.size(of: temporary)
        guard size <= 500 * 1024 * 1024 else { throw ImportFailure("文件超过缓存上限 500 MB。") }
        if let space = try place.root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           Int64(space) < size + 16 * 1024 * 1024 { throw ImportFailure("可用空间不足，未覆盖缓存。") }
        if exportedExtension == nil, let expected = file.size.flatMap(Int64.init), expected != size {
            throw ImportFailure("下载长度与云盘元数据不符，已保留原缓存。")
        }
        var name = file.name
        if let ext = exportedExtension, (name as NSString).pathExtension.lowercased() != ext { name += "." + ext }
        name = SermoFiles.safeName(name)
        var target = SermoFiles.uniqueURL(named: name, in: place.folder)
        if let old = index[file.id], old.name == file.name, old.mimeType == file.mimeType,
           let path = try existing(old, root: place.root), path.pathExtension == target.pathExtension {
            target = path
        }
        var characters: Int?, lines: Int?
        if exportedExtension != "xlsx", file.isTextDocument, let text = try? WorkspaceReaderTools.readText(temporary, maxBytes: 64 * 1024 * 1024) {
            characters = text.count
            lines = text.isEmpty ? 0 : text.reduce(0) { $0 + ($1.isNewline ? 1 : 0) } + (text.last?.isNewline == true ? 0 : 1)
        }
        let item = DriveCacheRecord(relativePath: SermoFiles.relativePath(of: target, in: place.root),
            name: file.name, mimeType: file.mimeType, modifiedTime: file.modifiedTime, sizeBytes: size,
            cachedAt: Date(), md5Checksum: file.md5Checksum, version: file.version,
            localDigest: try digest(temporary), characters: characters, lines: lines)
        let staging = place.folder.appendingPathComponent("." + UUID().uuidString)
        let fm = FileManager.default
        try fm.copyItem(at: temporary, to: staging)
        defer { try? fm.removeItem(at: staging) }
        try Task.checkCancellation()
        if fm.fileExists(atPath: target.path) { _ = try fm.replaceItemAt(target, withItemAt: staging) }
        else { try fm.moveItem(at: staging, to: target) }
        index[file.id] = item
        try JSONEncoder().encode(index).write(to: place.index, options: .atomic)
        return item
    }

    func text(_ record: DriveCacheRecord) throws -> String {
        let root = try location().root
        return try WorkspaceReaderTools.readText(WorkspaceReaderTools.resolve(record.relativePath, root: root), maxBytes: 64 * 1024 * 1024)
    }
}
