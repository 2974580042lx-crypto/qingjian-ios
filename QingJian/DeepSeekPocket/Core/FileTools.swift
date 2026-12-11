import Foundation

// 1.48: the model's hands for files. It can download a link's file, make a WEBTOON comic into
// an EPUB, and look after what is in 下载 (list, rename, delete with your OK, zip, pictures
// into a PDF, text or pictures into an EPUB). Everything stays inside that one folder.

/// What a file tool did: what the model is told, what the step shows, and what changed on disk.
struct FileToolResult: Sendable {
    var output: String
    var title: String
    var detail: String?
    /// New files, shown as cards under the answer.
    var saved: [URL] = []
    /// Renamed files (paths inside 下载), so their cards follow them.
    var moves: [FileMove] = []
    /// Deleted files (paths inside 下载), whose cards go.
    var removed: [String] = []
}

struct FileMove: Equatable, Sendable {
    let from: String
    let to: String
}

enum FileToolError: LocalizedError {
    case badPath(String), notFound(String), exists(String), noPictures, noText, nothing
    var errorDescription: String? {
        switch self {
        case .badPath(let path): return "「\(path)」不在「下载」文件夹里，不能操作。"
        case .notFound(let path): return "「下载」文件夹里没有「\(path)」。可以先用 files 的 list 看看有哪些文件。"
        case .exists(let name): return "已经有一个叫「\(name)」的文件了，换个名字。"
        case .noPictures: return "给的文件里没有图片。"
        case .noText: return "给的文件里没有能读的文字（支持 TXT 和 Markdown）。"
        case .nothing: return "没有给要处理的文件。"
        }
    }
}

enum FileAction: Sendable {
    case download(url: URL, name: String?, referer: URL?)
    case comic(ComicOrder)
    case list(folder: String)
    case rename(path: String, newName: String)
    case delete(paths: [String])
    case zip(paths: [String], name: String)
    case pdf(paths: [String], name: String)
    case epub(paths: [String], title: String, name: String?)

    init(_ call: ToolCall) throws {
        let args = try call.argumentObject()
        for name in ["url", "referer"] {
            if let raw = args[name] as? String, raw.utf8.count > 8192 {
                throw ToolError.invalidArguments("\(name) 超过 8192 字节，请提供较短的有效网址。")
            }
        }
        switch call.name {
        case "file_download":
            guard let raw = Self.text(args["url"]), let url = URL(string: raw), WebText.isFetchable(url) else {
                throw ToolError.invalidArguments("url 不是可下载的公开网址（http 或 https）。")
            }
            let referer = Self.text(args["referer"]).flatMap { URL(string: $0) }.flatMap { WebText.isFetchable($0) ? $0 : nil }
            self = .download(url: url, name: Self.text(args["name"]), referer: referer)
        case "comic_epub":
            guard let raw = Self.text(args["url"]), let url = URL(string: raw), WebText.isFetchable(url) else {
                throw ToolError.invalidArguments("url 不是有效的漫画链接。")
            }
            guard WebtoonSite.isWebtoon(url) else { throw ComicError.unsupported }
            self = .comic(try ComicOrder(url: url, from: Self.number(args["from"]), to: Self.number(args["to"]),
                                     title: Self.text(args["title"])))
        case "files":
            let action = Self.text(args["action"])?.lowercased() ?? "list"
            let paths = Self.texts(args["paths"]) ?? Self.texts(args["path"]) ?? []
            switch action {
            case "list":
                self = .list(folder: Self.text(args["path"]) ?? "")
            case "rename":
                guard let path = paths.first, let newName = Self.text(args["new_name"]) ?? Self.text(args["name"]) else {
                    throw ToolError.invalidArguments("改名需要 path（原文件）和 new_name（新名字）。")
                }
                self = .rename(path: path, newName: newName)
            case "delete":
                guard !paths.isEmpty else { throw FileToolError.nothing }
                self = .delete(paths: Array(paths.prefix(200)))
            case "zip":
                guard !paths.isEmpty else { throw FileToolError.nothing }
                self = .zip(paths: paths, name: Self.text(args["name"]) ?? "打包")
            case "pdf":
                guard !paths.isEmpty else { throw FileToolError.nothing }
                self = .pdf(paths: paths, name: Self.text(args["name"]) ?? "图片合集")
            case "epub":
                guard !paths.isEmpty else { throw FileToolError.nothing }
                let title = Self.text(args["title"]) ?? Self.text(args["name"]).map { ($0 as NSString).deletingPathExtension } ?? "电子书"
                self = .epub(paths: paths, title: title, name: Self.text(args["name"]))
            default:
                throw ToolError.invalidArguments("action 只能是 list、rename、delete、zip、pdf、epub 之一。")
            }
        default:
            throw ToolError.unknownTool(call.name)
        }
    }

    var activityTitle: String {
        switch self {
        case .download(let url, let name, _): return "下载文件：\(name ?? url.host ?? url.absoluteString)"
        case .comic: return "下载漫画并做成 EPUB"
        case .list(let folder): return folder.isEmpty ? "查看「下载」文件夹" : "查看文件夹：\(folder)"
        case .rename(let path, let newName): return "改名：\(path) → \(newName)"
        case .delete(let paths): return "删除 \(paths.count) 个文件"
        case .zip(_, let name): return "打包：\(name)"
        case .pdf(_, let name): return "图片拼成 PDF：\(name)"
        case .epub(_, let title, _): return "做成 EPUB：\(title)"
        }
    }

    /// Takes long enough that the screen should stay on (the app must stay open meanwhile).
    var isLong: Bool {
        switch self {
        case .download, .comic, .zip, .pdf, .epub: return true
        default: return false
        }
    }

    /// What the confirmation asks, for the actions that cannot be undone.
    var confirmation: (title: String, detail: String)? {
        guard case .delete(let paths) = self else { return nil }
        let shown = paths.prefix(12).map { "· \($0)" }.joined(separator: "\n")
        return ("删除「下载」里的 \(paths.count) 个文件？", shown + (paths.count > 12 ? "\n……" : "") + "\n删除后不能恢复。")
    }

    // MARK: Arguments

    private static func text(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func texts(_ value: Any?) -> [String]? {
        if let list = value as? [Any] {
            let strings = list.compactMap { text($0) }
            return strings.isEmpty ? nil : strings
        }
        return text(value).map { [$0] }
    }

    private static func number(_ value: Any?) throws -> Int? {
        guard let value, !(value is NSNull) else { return nil }
        let number: Int?
        if let raw = value as? String { number = Int(raw.trimmingCharacters(in: .whitespaces)) }
        else if let double = value as? Double { number = Int(exactly: double) }
        else { number = nil }
        guard let number, (1...1_000_000).contains(number) else {
            throw ToolError.invalidArguments("漫画话数必须是 1 到 1000000 之间的整数。")
        }
        return number
    }
}

enum FileTools {
    static let downloadNames: Set<String> = ["file_download", "comic_epub"]
    static let workspaceNames: Set<String> = ["files"]
    static var names: Set<String> { downloadNames.union(workspaceNames) }

    static let downloadSpecs: [ToolSpec] = [
        ToolSpec(name: "file_download",
                 description: "把一个链接上的文件（图片、PDF、文档、压缩包、音视频等）下载到用户手机「文件」App → 我的 iPhone → Sermo → 下载。用户要你下载、保存某个链接上的文件时使用；单个文件上限 500 MB。",
                 parameters: schema([
                    "url": field("string", "文件的直接链接，http 或 https"),
                    "name": field("string", "保存的文件名（可省略，默认用网站给的名字）"),
                    "referer": field("string", "需要来源页才肯给文件的网站，填文件所在的网页地址（可省略）")
                 ], required: ["url"])),
        ToolSpec(name: "comic_epub",
                 description: "把 WEBTOON（webtoons.com，任意语言）上的一部漫画按话下载，做成一本 EPUB（每话一章，可用「图书」看），存进「下载」文件夹。用户给 WEBTOON 漫画的目录页或任意一话的链接，想下载、离线看、做成书时使用。整部漫画可能要几分钟，下载时用户需开着 Sermo。",
                 parameters: schema([
                    "url": field("string", "这部漫画的目录页或任意一话的链接"),
                    "from": field("integer", "从第几话开始（可省略，默认第 1 话）"),
                    "to": field("integer", "到第几话结束（可省略，默认到最新一话）"),
                    "title": field("string", "书名（可省略，默认用漫画名）")
                 ], required: ["url"]))
    ]

    static let workspaceSpecs: [ToolSpec] = [
        ToolSpec(name: "files",
                 description: "管理用户手机「文件」App → 我的 iPhone → Sermo → 下载 里的文件，路径都相对这个文件夹。action：list 列出（path 为子文件夹，可省略）；rename 改名（path + new_name）；delete 删除（paths，会请用户确认）；zip 打包（paths + name）；pdf 把图片按顺序拼成 PDF（paths 可以是图片或装图片的文件夹 + name）；epub 把 TXT/Markdown 文字或图片做成 EPUB（paths + title，可加 name）。",
                 parameters: schema([
                    "action": choice(["list", "rename", "delete", "zip", "pdf", "epub"], "要做的事"),
                    "path": field("string", "一个文件或文件夹"),
                    "paths": list("多个文件或文件夹"),
                    "new_name": field("string", "rename 的新文件名"),
                    "name": field("string", "生成的文件名"),
                    "title": field("string", "epub 的书名")
                 ], required: ["action"]))
    ]

    static let systemNote = """
    你可以替用户处理文件：`file_download` 把链接上的文件存进手机「文件」App 里的 Sermo/下载 文件夹；`comic_epub` 把 WEBTOON 漫画做成 EPUB；`files` 列出、改名、删除、打包、拼 PDF、做 EPUB。做好的文件会以卡片出现在你的回答下方，用户点开就能看或分享，所以回答里简单说做好了什么、存在哪就行，不用贴路径细节。下载漫画或大文件要一段时间，开始前可以提醒用户开着 Sermo。
    """

    private static func schema(_ properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object(["type": .string("object"), "properties": .object(properties),
                 "required": .array(required.map { .string($0) })])
    }

    private static func field(_ type: String, _ description: String) -> JSONValue {
        .object(["type": .string(type), "description": .string(description)])
    }

    private static func list(_ description: String) -> JSONValue {
        .object(["type": .string("array"), "items": .object(["type": .string("string")]), "description": .string(description)])
    }

    private static func choice(_ values: [String], _ description: String) -> JSONValue {
        .object(["type": .string("string"), "enum": .array(values.map { .string($0) }), "description": .string(description)])
    }
}

struct FileJobUpdate: Sendable {
    let text: String
    var fraction: Double? = nil
    var clearsFraction: Bool = false
    var sequence: Int64? = nil
}

struct FileToolRunner: Sendable {
    let root: URL
    let update: @Sendable (FileJobUpdate) async -> Void

    init(root: URL, update: @escaping @Sendable (FileJobUpdate) async -> Void) {
        self.root = root
        self.update = update
    }

    init(root: URL, report: @escaping @Sendable (String) async -> Void) {
        self.init(root: root, update: { await report($0.text) })
    }

    func run(_ action: FileAction) async throws -> FileToolResult {
        switch action {
        case .download(let url, let name, let referer): return try await download(url, name: name, referer: referer)
        case .comic(let order): return try await ComicEpubJob(order: order, root: root, update: update).run()
        case .list(let folder): return try list(folder)
        case .rename(let path, let newName): return try rename(path, to: newName)
        case .delete(let paths): return try delete(paths)
        case .zip(let paths, let name): return try await zip(paths, name: name)
        case .pdf(let paths, let name): return try await pdf(paths, name: name)
        case .epub(let paths, let title, let name): return try await epub(paths, title: title, name: name)
        }
    }

    // MARK: Download

    private func download(_ url: URL, name: String?, referer: URL?) async throws -> FileToolResult {
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1",
                         forHTTPHeaderField: "User-Agent")
        if let referer { request.setValue(referer.absoluteString, forHTTPHeaderField: "Referer") }
        let shown = name ?? (url.lastPathComponent.isEmpty || url.lastPathComponent == "/" ? (url.host ?? "文件") : url.lastPathComponent)
        let throttle = ReportThrottle()
        let update = self.update
        let downloader = FileDownloader(progress: { written, expected in
            guard throttle.ready() else { return }
            let amount = expected.map { "\(SermoFiles.sizeText(written)) / \(SermoFiles.sizeText($0))" } ?? SermoFiles.sizeText(written)
            let title = "下载中：\(shown) · \(amount)"
            let fraction = expected.flatMap { $0 > 0 ? Double(written) / Double($0) : nil }
            Task { await update(FileJobUpdate(text: title, fraction: fraction, sequence: written)) }
        })
        await update(FileJobUpdate(text: "正在连接：\(url.host ?? url.absoluteString)"))
        let got = try await downloader.download(request)
        defer { try? FileManager.default.removeItem(at: got.file) }

        // The name: the one asked for, else the server's, else the link's; given an extension
        // when it has none.
        let serverName = got.suggestedName.flatMap { $0 == "Unknown" || $0.isEmpty ? nil : $0 }
        var fileName = SermoFiles.safeName(name ?? serverName ?? url.lastPathComponent, fallback: "下载文件")
        if (fileName as NSString).pathExtension.isEmpty {
            let ext = serverName.map { ($0 as NSString).pathExtension }.flatMap { $0.isEmpty ? nil : $0 }
                ?? SermoFiles.fileExtension(forMIME: got.mimeType)
                ?? PictureKind.of(got.file)?.fileExtension
            if let ext { fileName += "." + ext }
        }
        let target = SermoFiles.uniqueURL(named: fileName, in: root)
        try FileManager.default.moveItem(at: got.file, to: target)
        let relative = SermoFiles.relativePath(of: target, in: root)
        let size = SermoFiles.sizeText(got.bytes)
        var output = "已下载「\(relative)」（\(size)），保存在「文件」App → 我的 iPhone → Sermo → \(SermoFiles.folderName)。"
        if got.mimeType?.lowercased().contains("html") == true {
            output += "注意：这个链接给的是一个网页，不是文件本身。若用户要的是网页里的图片或漫画，请说明，并改用具体的图片链接或 comic_epub。"
        }
        return FileToolResult(output: output, title: "已下载：\(relative)", detail: "\(size) · \(url.host ?? "")", saved: [target])
    }

    // MARK: The folder

    private func list(_ folder: String) throws -> FileToolResult {
        guard let directory = try? WorkspaceReaderTools.resolve(folder, root: root) else { throw FileToolError.badPath(folder) }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw FileToolError.notFound(folder)
        }
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey]
        let items = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys,
                                                                options: [.skipsHiddenFiles])
        let dated = items.filter { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) == nil }.map { item -> (URL, Date) in
            let date = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            return (item, date)
        }.sorted { $0.1 > $1.1 }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        var lines: [String] = []
        for (item, date) in dated.prefix(200) {
            let values = try? item.resourceValues(forKeys: Set(keys))
            let path = SermoFiles.relativePath(of: item, in: root)
            if values?.isDirectory == true {
                let count = (try? FileManager.default.contentsOfDirectory(atPath: item.path).filter { !$0.hasPrefix(".") }.count) ?? 0
                lines.append("[文件夹] \(path)/（\(count) 项）")
            } else {
                lines.append("\(path)（\(SermoFiles.sizeText(Int64(values?.fileSize ?? 0)))，\(formatter.string(from: date))）")
            }
        }
        let place = folder.isEmpty ? "「下载」文件夹" : "「\(folder)」"
        let output = lines.isEmpty ? "\(place)是空的。"
            : "\(place)里有 \(items.count) 项（新的在前\(items.count > 200 ? "，只列前 200 项" : "")）：\n" + lines.joined(separator: "\n")
        return FileToolResult(output: output, title: "查看了\(place) · \(items.count) 项", detail: nil)
    }

    private func existing(_ path: String) throws -> URL {
        guard let url = try? WorkspaceReaderTools.resolve(path, root: root) else { throw FileToolError.badPath(path) }
        guard url.standardizedFileURL.path != root.standardizedFileURL.path,
              FileManager.default.fileExists(atPath: url.path) else { throw FileToolError.notFound(path) }
        return url
    }

    private func rename(_ path: String, to newName: String) throws -> FileToolResult {
        let source = try existing(path)
        var name = SermoFiles.safeName(newName)
        let oldExtension = source.pathExtension
        var isDirectory: ObjCBool = false
        _ = FileManager.default.fileExists(atPath: source.path, isDirectory: &isDirectory)
        if !isDirectory.boolValue, (name as NSString).pathExtension.isEmpty, !oldExtension.isEmpty {
            name += "." + oldExtension
        }
        let target = source.deletingLastPathComponent().appendingPathComponent(name)
        guard !FileManager.default.fileExists(atPath: target.path) else { throw FileToolError.exists(name) }
        let from = SermoFiles.relativePath(of: source, in: root)
        try FileManager.default.moveItem(at: source, to: target)
        let to = SermoFiles.relativePath(of: target, in: root)
        return FileToolResult(output: "已把「\(from)」改名为「\(to)」。", title: "已改名：\(to)", detail: nil,
                              moves: [FileMove(from: from, to: to)])
    }

    private func delete(_ paths: [String]) throws -> FileToolResult {
        var removed: [String] = []
        var missing: [String] = []
        for path in paths {
            guard let url = try? existing(path) else { missing.append(path); continue }
            let relative = SermoFiles.relativePath(of: url, in: root)
            try FileManager.default.removeItem(at: url)
            removed.append(relative)
        }
        guard !removed.isEmpty else { throw FileToolError.notFound(missing.first ?? "") }
        var output = "已删除 \(removed.count) 个：" + removed.joined(separator: "、") + "。"
        if !missing.isEmpty { output += "没找到：" + missing.joined(separator: "、") + "。" }
        return FileToolResult(output: output, title: "已删除 \(removed.count) 个文件", detail: removed.joined(separator: "\n"),
                              removed: removed)
    }

    // MARK: Making files

    /// The files named (folders opened, in name order), each with the name it gets inside an archive.
    private func expand(_ paths: [String]) throws -> [(url: URL, entry: String)] {
        var result: [(url: URL, entry: String)] = []
        for path in paths {
            let url = try existing(path)
            var isDirectory: ObjCBool = false
            _ = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            guard isDirectory.boolValue else {
                result.append((url: url, entry: url.lastPathComponent))
                continue
            }
            let base = url.deletingLastPathComponent()
            let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsHiddenFiles])
            var inside: [URL] = []
            while let next = walker?.nextObject() as? URL {
                guard (try? FileManager.default.destinationOfSymbolicLink(atPath: next.path)) == nil else { continue }
                if (try? next.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { inside.append(next) }
            }
            inside.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            for file in inside {
                result.append((url: file, entry: SermoFiles.relativePath(of: file, in: base)))
            }
        }
        return result
    }

    private func newFile(_ name: String, extension ext: String) -> URL {
        var fileName = SermoFiles.safeName(name, fallback: "文件")
        if (fileName as NSString).pathExtension.lowercased() != ext { fileName += "." + ext }
        return SermoFiles.uniqueURL(named: fileName, in: root)
    }

    private func zip(_ paths: [String], name: String) async throws -> FileToolResult {
        let files = try expand(paths)
        guard !files.isEmpty else { throw FileToolError.nothing }
        let target = newFile(name, extension: "zip")
        let writer = try StreamingZipWriter(creating: target)
        do {
            var seen = Set<String>()
            for (index, file) in files.enumerated() {
                try Task.checkCancellation()
                var entry = file.entry
                if !seen.insert(entry).inserted { entry = "\(index + 1)-\(entry)" }
                try writer.add(path: entry, file: file.url)
                if index % 20 == 0 || index == files.count - 1 {
                    await update(FileJobUpdate(text: "打包中：\(index + 1)/\(files.count)",
                                             fraction: Double(index + 1) / Double(files.count)))
                }
            }
            try writer.finish()
        } catch {
            writer.abandon()
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return made(target, what: "压缩包（\(files.count) 个文件）")
    }

    private func pdf(_ paths: [String], name: String) async throws -> FileToolResult {
        let pictures = try expand(paths).map { $0.url }.filter { PictureKind.of($0) != nil
            || SermoFiles.imageExtensions.contains($0.pathExtension.lowercased()) }
        guard !pictures.isEmpty else { throw FileToolError.noPictures }
        await update(FileJobUpdate(text: "正在把 \(pictures.count) 张图拼成 PDF"))
        let target = newFile(name, extension: "pdf")
        let pages = try ImagePDFWriter.write(pictures: pictures, to: target)
        return made(target, what: "PDF（\(pages) 页）")
    }

    private func epub(_ paths: [String], title: String, name: String?) async throws -> FileToolResult {
        let files = try expand(paths)
        guard !files.isEmpty else { throw FileToolError.nothing }
        let target = newFile(name ?? title, extension: "epub")
        let writer = try EpubWriter(creating: target, book: EpubMetadata(title: title))
        do {
            // Pictures in a row become one chapter (named after their folder); each text file
            // becomes chapters of its own, split at its headings.
            var pictureRun: [URL] = []
            var runTitle = title
            func flushPictures() throws {
                guard !pictureRun.isEmpty else { return }
                try writer.addChapter(title: runTitle, pictures: pictureRun)
                pictureRun.removeAll()
            }
            for (index, file) in files.enumerated() {
                try Task.checkCancellation()
                let ext = file.url.pathExtension.lowercased()
                if SermoFiles.textExtensions.contains(ext) {
                    try flushPictures()
                    guard let data = try? Data(contentsOf: file.url), let raw = PlainText.decode(data) else { continue }
                    let fallback = (file.url.lastPathComponent as NSString).deletingPathExtension
                    for chapter in TextChapters.split(PlainText.normalized(raw), fallbackTitle: fallback) {
                        try writer.addChapter(title: chapter.title, paragraphs: chapter.paragraphs)
                    }
                } else if PictureKind.of(file.url) != nil {
                    let folderTitle = file.entry.contains("/")
                        ? (file.entry as NSString).deletingLastPathComponent : title
                    if folderTitle != runTitle { try flushPictures(); runTitle = folderTitle }
                    pictureRun.append(file.url)
                }
                if index % 20 == 0 || index == files.count - 1 {
                    await update(FileJobUpdate(text: "做 EPUB 中：\(index + 1)/\(files.count)",
                                             fraction: Double(index + 1) / Double(files.count)))
                }
            }
            try flushPictures()
            guard writer.chapterCount > 0 else { throw FileToolError.noText }
            try writer.finish()
        } catch {
            writer.abandon()
            try? FileManager.default.removeItem(at: target)
            throw error
        }
        return made(target, what: "EPUB（\(writer.chapterCount) 章）")
    }

    private func made(_ target: URL, what: String) -> FileToolResult {
        let relative = SermoFiles.relativePath(of: target, in: root)
        let size = SermoFiles.sizeText(SermoFiles.size(of: target))
        return FileToolResult(
            output: "已做好\(what)「\(relative)」（\(size)），保存在「文件」App → 我的 iPhone → Sermo → \(SermoFiles.folderName)。",
            title: "已做好：\(relative)", detail: size, saved: [target])
    }
}

/// At most one progress line every so often, from any thread.
final class ReportThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var last = Date.distantPast
    private let interval: TimeInterval

    init(interval: TimeInterval = 0.4) { self.interval = interval }

    func ready() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(last) >= interval else { return false }
        last = now
        return true
    }
}

/// A text split into chapters at its headings (第一章, Chapter 3, Markdown #…); a long text
/// without any is cut into parts of about twenty thousand characters at paragraph breaks.
enum TextChapters {
    struct Chapter: Equatable {
        let title: String
        let paragraphs: [String]
    }

    private static let heading = try? NSRegularExpression(
        pattern: #"^\s*(?:#{1,3}\s+.+|第\s*[0-9一二三四五六七八九十百千零〇两]+\s*[章回节卷集话話部篇].{0,30}|(?:chapter|CHAPTER|Chapter)\s+\d+.{0,40})$"#)

    static func split(_ text: String, fallbackTitle: String) -> [Chapter] {
        var chapters: [Chapter] = []
        var title = fallbackTitle
        var paragraphs: [String] = []
        var length = 0
        var part = 1
        func close() {
            guard !paragraphs.isEmpty else { return }
            chapters.append(Chapter(title: title, paragraphs: paragraphs))
            paragraphs.removeAll()
            length = 0
        }
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let ns = line as NSString
            if line.count <= 60, heading?.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) != nil {
                close()
                title = line.hasPrefix("#") ? line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces) : line
                part = 1
                continue
            }
            paragraphs.append(line)
            length += line.count
            if length > 20_000 {
                close()
                part += 1
                title = "\(title.components(separatedBy: "（").first ?? title)（\(part)）"
            }
        }
        close()
        return chapters
    }
}
