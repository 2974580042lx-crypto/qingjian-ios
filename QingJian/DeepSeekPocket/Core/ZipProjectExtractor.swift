import Foundation
#if canImport(PDFKit)
import PDFKit
#endif

/// Extracts a readable directory tree and prioritized source/config/document contents from a `.zip`
/// archive up to 300 MB, filtering out build artifacts, VCS internals, and binary media.
enum ZipProjectExtractor {
    static let maximumZipBytes = 300 * 1024 * 1024
    static let defaultCharacterBudget = 95_000
    private static let maximumExpandedEntryBytes = 16 * 1024 * 1024
    private static let maximumNestedDocumentBytes = 32 * 1024 * 1024

    private static let ignoredDirectorySegments: Set<String> = [
        ".git", "node_modules", "pods", "deriveddata", "build", ".build",
        "__pycache__", ".venv", "venv", ".trash", "__macosx", ".idea", ".gradle"
    ]

    private static let ignoredFileNames: Set<String> = [
        ".ds_store", "thumbs.db", "desktop.ini"
    ]

    private static let binaryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "ico",
        "mp3", "mp4", "mov", "wav", "m4a", "aac", "ogg", "flac", "avi", "mkv",
        "ttf", "otf", "woff", "woff2", "eot",
        "o", "a", "so", "dylib", "dll", "exe", "bin", "class", "jar", "war",
        "pyc", "nib", "car", "zip", "ipa", "gz", "tar", "7z", "rar",
        "sqlite", "db", "realm", "metallib"
    ]

    private static let richDocumentExtensions: Set<String> = [
        "docx", "xlsx", "pptx", "epub", "pdf", "rtf"
    ]

    private static let priorityConfigNames: Set<String> = [
        "package.swift", "package.json", "podfile", "cargo.toml", "pyproject.toml",
        "requirements.txt", "go.mod", "cmakelists.txt", "makefile", "dockerfile",
        "tsconfig.json", "info.plist", "gemfile", "rakefile"
    ]

    static func extract(url: URL, maxCharacters: Int = defaultCharacterBudget) throws -> ImportedTextDocument {
        let reader = try StreamZipReader(url: url, maxArchiveBytes: maximumZipBytes)
        return try extract(reader: reader, fileName: url.lastPathComponent, maxCharacters: maxCharacters)
    }

    static func extract(data: Data, fileName: String = "archive.zip", maxCharacters: Int = defaultCharacterBudget) throws -> ImportedTextDocument {
        let reader = try StreamZipReader(data: data, maxArchiveBytes: maximumZipBytes)
        return try extract(reader: reader, fileName: fileName, maxCharacters: maxCharacters)
    }

    static func extract(reader: StreamZipReader, fileName: String, maxCharacters: Int = defaultCharacterBudget) throws -> ImportedTextDocument {
        let allFiles = reader.entries.filter { !$0.isDirectory }
        var keptFiles: [StreamZipReader.Entry] = []
        var skippedDirs: Set<String> = []
        var binaryFiles: [StreamZipReader.Entry] = []

        for entry in allFiles {
            if let ignoredSegment = firstIgnoredDirectory(in: entry.name) {
                skippedDirs.insert(ignoredSegment)
                continue
            }
            let baseName = (entry.name as NSString).lastPathComponent.lowercased()
            if ignoredFileNames.contains(baseName) { continue }
            let ext = (entry.name as NSString).pathExtension.lowercased()
            if binaryExtensions.contains(ext) {
                binaryFiles.append(entry)
                continue
            }
            keptFiles.append(entry)
        }

        let sortedForTree = keptFiles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var sections: [String] = []
        sections.append("# 压缩包内容：\(fileName)")
        sections.append("")
        sections.append("## 目录树（共 \(keptFiles.count) 个可读文本/文档文件\(binaryFiles.isEmpty ? "" : "，另有 \(binaryFiles.count) 个图片/二进制文件")）")
        if !skippedDirs.isEmpty {
            sections.append("- 已自动过滤目录：\(skippedDirs.sorted().joined(separator: "、"))")
        }
        sections.append("```")
        if sortedForTree.isEmpty && !binaryFiles.isEmpty {
            let sortedBinary = binaryFiles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            for entry in sortedBinary.prefix(500) {
                sections.append("\(entry.name) (\(formatSize(entry.uncompressedSize)))")
            }
            if sortedBinary.count > 500 {
                sections.append("... 其余 \(sortedBinary.count - 500) 个文件")
            }
        } else {
            for entry in sortedForTree.prefix(500) {
                sections.append("\(entry.name) (\(formatSize(entry.uncompressedSize)))")
            }
            if sortedForTree.count > 500 {
                sections.append("... 其余 \(sortedForTree.count - 500) 个文件")
            }
        }
        sections.append("```")

        var output = sections.joined(separator: "\n")
        var warnings: [String] = []

        if keptFiles.isEmpty && !binaryFiles.isEmpty {
            warnings.append("压缩包内全是图片或二进制媒体文件（共 \(binaryFiles.count) 个），已提取完整文件名清单。")
        }

        // Sort by priority: README / manifests / configs first, then source code & documents
        let prioritized = keptFiles.sorted { lhs, rhs in
            let p1 = priorityRank(lhs.name)
            let p2 = priorityRank(rhs.name)
            if p1 != p2 { return p1 < p2 }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        var unexpanded: [StreamZipReader.Entry] = []
        var expandedCount = 0

        let trailerReserve = prioritized.count > 1 ? min(1800, max(200, maxCharacters / 6)) : 0
        let expandBudget = max(400, maxCharacters - trailerReserve)

        var used = output.count
        var decodedBytes: UInt64 = 0
        for entry in prioritized {
            try Task.checkCancellation()
            let ext = (entry.name as NSString).pathExtension.lowercased()
            let maxAllowed = richDocumentExtensions.contains(ext) ? maximumNestedDocumentBytes : maximumExpandedEntryBytes
            if entry.uncompressedSize > UInt64(maxAllowed) {
                unexpanded.append(entry)
                continue
            }
            guard used < expandBudget, decodedBytes + entry.uncompressedSize <= 128 * 1024 * 1024 else {
                unexpanded.append(entry)
                continue
            }
            decodedBytes += entry.uncompressedSize
            let decoded: String? = autoreleasepool {
                guard let raw = try? reader.readEntry(entry, maxBytes: maxAllowed) else { return nil }
                return decodeEntryContent(raw, path: entry.name)
            }
            guard let text = decoded else {
                continue
            }
            let maxEntryChars = min(max(400, expandBudget - used - 60), 40_000)
            let clippedText = text.count > maxEntryChars && expandedCount == 0
                ? String(text.prefix(max(120, maxEntryChars))) + "\n…〔单文件过长，其余内容可用 archive_read 按需读取〕"
                : text
            let block = "\n\n### \(entry.name)\n```\n\(clippedText)\n```"
            let blockLength = block.count
            if used + blockLength <= expandBudget {
                used += blockLength
                output += block
                expandedCount += 1
            } else if expandedCount == 0 {
                let remaining = max(120, expandBudget - used - 120)
                if remaining > 0 {
                    output += "\n\n### \(entry.name)\n```\n\(String(text.prefix(remaining)))\n...\n```"
                    used = output.count
                    expandedCount += 1
                } else {
                    unexpanded.append(entry)
                }
            } else {
                unexpanded.append(entry)
            }
        }

        if !unexpanded.isEmpty {
            let header = "\n\n## 未展开文件清单（共 \(unexpanded.count) 个，因字数预算限制未展开正文）\n"
            if output.count + header.count <= maxCharacters {
                output += header
                var listed = 0
                for item in unexpanded.prefix(100) {
                    let line = "- `\(item.name)` (\(formatSize(item.uncompressedSize)))\n"
                    if output.count + line.count + 32 <= maxCharacters {
                        output += line
                        listed += 1
                    } else {
                        break
                    }
                }
                if unexpanded.count > listed {
                    let moreLine = "- ... 其余 \(unexpanded.count - listed) 个\n"
                    if output.count + moreLine.count <= maxCharacters {
                        output += moreLine
                    }
                }
            }
            warnings.append("压缩包已提取完整目录树与 \(expandedCount) 个核心文件，其余 \(unexpanded.count) 个文件因预算仅保留路径清单。")
        }

        if output.count > maxCharacters {
            output = String(output.prefix(maxCharacters))
        }

        let cleanName = (fileName as NSString).deletingPathExtension
        return ImportedTextDocument(name: cleanName.isEmpty ? fileName : cleanName, text: output, warnings: warnings)
    }

    private static func firstIgnoredDirectory(in path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        for part in parts.dropLast() {
            let lower = part.lowercased()
            if ignoredDirectorySegments.contains(lower) {
                return String(part)
            }
        }
        return nil
    }

    private static func priorityRank(_ path: String) -> Int {
        let base = (path as NSString).lastPathComponent.lowercased()
        if base.hasPrefix("readme") { return 0 }
        if priorityConfigNames.contains(base) { return 1 }
        let ext = (path as NSString).pathExtension.lowercased()
        if ["yaml", "yml", "toml", "json", "xcconfig", "podspec"].contains(ext) { return 2 }
        if richDocumentExtensions.contains(ext) { return 3 }
        return 4
    }

    static func decodeEntryContent(_ data: Data, path: String) -> String? {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "docx":
            return try? OfficeAndDocumentExtractor.extractDOCX(data)
        case "xlsx":
            return try? OfficeAndDocumentExtractor.extractXLSX(data)
        case "pptx":
            return try? OfficeAndDocumentExtractor.extractPPTX(data)
        case "epub":
            return try? OfficeAndDocumentExtractor.extractEPUB(data).text
        case "rtf":
            return try? OfficeAndDocumentExtractor.extractRTF(data)
        case "pdf":
            return extractPDFText(data)
        default:
            return decodeReadableText(data, path: path)
        }
    }

    private static func extractPDFText(_ data: Data) -> String? {
        #if canImport(PDFKit)
        guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying, pdf.pageCount > 0 else { return nil }
        var parts: [String] = ["[PDF 共 \(pdf.pageCount) 页]"]
        var chars = 0
        for idx in 0..<min(pdf.pageCount, 80) {
            let text = (pdf.page(at: idx)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                let pageBlock = "[第 \(idx + 1) 页]\n\(text)"
                parts.append(pageBlock)
                chars += pageBlock.count
                if chars >= 45_000 { break }
            }
        }
        if parts.count == 1 {
            parts.append("〔此 PDF 为扫描版或暂无内嵌文字层，提取附件后可用 document_read(action: \"render_page\") 识图识别〕")
        }
        return parts.joined(separator: "\n\n")
        #else
        return nil
        #endif
    }

    private static func decodeReadableText(_ data: Data, path: String) -> String? {
        if data.isEmpty { return "" }
        if data.starts(with: Array("bplist00".utf8)),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let xmlData = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0),
           let xml = String(data: xmlData, encoding: .utf8) {
            return xml
        }
        guard let decoded = PlainText.decode(data) else { return nil }
        let normalized = decoded.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if normalized.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0.value != 9 && $0.value != 10 }) {
            return nil
        }
        return normalized
    }

    private static func formatSize(_ bytes: UInt64) -> String {
        if bytes >= 1024 * 1024 { return String(format: "%.1f MB", Double(bytes) / (1024 * 1024)) }
        if bytes >= 1024 { return String(format: "%.1f KB", Double(bytes) / 1024) }
        return "\(bytes) B"
    }
}
