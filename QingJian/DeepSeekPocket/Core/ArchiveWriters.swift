import CoreGraphics
import Foundation
import ImageIO

// 1.48: ZIP, EPUB and picture-PDF files written straight to disk, a piece at a time, so a
// comic of a few hundred pictures never has to fit in memory.

enum ArchiveError: LocalizedError {
    case tooLarge, tooManyEntries, empty, unreadable(String), cannotCreate
    var errorDescription: String? {
        switch self {
        case .tooLarge: return "文件太大了（超过 4 GB），请分成几次做。"
        case .tooManyEntries: return "文件数量太多了（超过 6 万个），请分成几次做。"
        case .empty: return "没有可以放进去的内容。"
        case .unreadable(let name): return "读不了「\(name)」。"
        case .cannotCreate: return "没能创建文件。"
        }
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index -> UInt32 in
        var value = UInt32(index)
        for _ in 0..<8 { value = (value & 1) != 0 ? (0xEDB8_8320 ^ (value >> 1)) : (value >> 1) }
        return value
    }

    static let start: UInt32 = 0xFFFF_FFFF

    static func update(_ crc: UInt32, with data: Data) -> UInt32 {
        var value = crc
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            table.withUnsafeBufferPointer { lookup in
                for byte in raw { value = lookup[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8) }
            }
        }
        return value
    }

    static func finish(_ crc: UInt32) -> UInt32 { crc ^ 0xFFFF_FFFF }

    static func checksum(_ data: Data) -> UInt32 { finish(update(start, with: data)) }
}

/// A ZIP written entry by entry to disk, without compression: pictures are compressed
/// already, and an EPUB's first entry must not be. Up to 4 GB and 65,535 entries.
final class StreamingZipWriter {
    private let handle: FileHandle
    private var central = Data()
    private var entries = 0
    private var offset: UInt64 = 0
    private var closed = false
    private let stamp: (time: UInt16, date: UInt16)
    private static let sizeLimit: UInt64 = 0xFFFF_0000

    init(creating url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw ArchiveError.cannotCreate }
        handle = try FileHandle(forWritingTo: url)
        stamp = StreamingZipWriter.dosStamp(Date())
    }

    deinit { if !closed { try? handle.close() } }

    /// Adds a small entry held in memory.
    func add(path: String, data: Data) throws {
        let name = Data(path.utf8)
        let crc = CRC32.checksum(data)
        try checkRoom(adding: UInt64(data.count) + UInt64(name.count) + 30)
        let headerOffset = offset
        try write(localHeader(name: name, path: path, crc: crc, size: UInt32(data.count)))
        try write(data)
        appendCentral(name: name, path: path, crc: crc, size: UInt32(data.count), headerOffset: headerOffset)
    }

    /// Adds a file from disk, read a megabyte at a time.
    func add(path: String, file: URL) throws {
        let name = Data(path.utf8)
        let total = UInt64(SermoFiles.size(of: file))
        try checkRoom(adding: total + UInt64(name.count) + 30)
        guard let reader = try? FileHandle(forReadingFrom: file) else {
            throw ArchiveError.unreadable(file.lastPathComponent)
        }
        defer { try? reader.close() }
        let headerOffset = offset
        // Sizes and checksum are written once the file has been copied.
        try write(localHeader(name: name, path: path, crc: 0, size: 0))
        var crc = CRC32.start
        var copied: UInt64 = 0
        while true {
            let chunk = try autoreleasepool { try reader.read(upToCount: 1_048_576) } ?? Data()
            if chunk.isEmpty { break }
            crc = CRC32.update(crc, with: chunk)
            copied += UInt64(chunk.count)
            guard offset + UInt64(chunk.count) < Self.sizeLimit else { throw ArchiveError.tooLarge }
            try write(chunk)
        }
        crc = CRC32.finish(crc)
        var patch = Data()
        Self.append32(&patch, crc)
        Self.append32(&patch, UInt32(copied))
        Self.append32(&patch, UInt32(copied))
        try handle.seek(toOffset: headerOffset + 14)
        try handle.write(contentsOf: patch)
        try handle.seekToEnd()
        appendCentral(name: name, path: path, crc: crc, size: UInt32(copied), headerOffset: headerOffset)
    }

    /// Writes the directory at the end; the archive is complete after this.
    func finish() throws {
        guard !closed else { return }
        let centralOffset = offset
        try write(central)
        var end = Data()
        Self.append32(&end, 0x0605_4B50)
        Self.append16(&end, 0)
        Self.append16(&end, 0)
        Self.append16(&end, UInt16(entries))
        Self.append16(&end, UInt16(entries))
        Self.append32(&end, UInt32(central.count))
        Self.append32(&end, UInt32(centralOffset))
        Self.append16(&end, 0)
        try write(end)
        try handle.close()
        closed = true
    }

    /// Stops without finishing (the caller removes the file).
    func abandon() {
        guard !closed else { return }
        try? handle.close()
        closed = true
    }

    private func checkRoom(adding bytes: UInt64) throws {
        guard entries < 65_000 else { throw ArchiveError.tooManyEntries }
        guard offset + bytes + UInt64(central.count) < Self.sizeLimit else { throw ArchiveError.tooLarge }
    }

    private func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        offset += UInt64(data.count)
    }

    private func flags(for path: String) -> UInt16 {
        path.unicodeScalars.allSatisfy(\.isASCII) ? 0 : 0x0800
    }

    private func localHeader(name: Data, path: String, crc: UInt32, size: UInt32) -> Data {
        var header = Data()
        Self.append32(&header, 0x0403_4B50)
        Self.append16(&header, 20)
        Self.append16(&header, flags(for: path))
        Self.append16(&header, 0)                 // stored
        Self.append16(&header, stamp.time)
        Self.append16(&header, stamp.date)
        Self.append32(&header, crc)
        Self.append32(&header, size)
        Self.append32(&header, size)
        Self.append16(&header, UInt16(name.count))
        Self.append16(&header, 0)
        header.append(name)
        return header
    }

    private func appendCentral(name: Data, path: String, crc: UInt32, size: UInt32, headerOffset: UInt64) {
        Self.append32(&central, 0x0201_4B50)
        Self.append16(&central, 20)
        Self.append16(&central, 20)
        Self.append16(&central, flags(for: path))
        Self.append16(&central, 0)
        Self.append16(&central, stamp.time)
        Self.append16(&central, stamp.date)
        Self.append32(&central, crc)
        Self.append32(&central, size)
        Self.append32(&central, size)
        Self.append16(&central, UInt16(name.count))
        Self.append16(&central, 0)
        Self.append16(&central, 0)
        Self.append16(&central, 0)
        Self.append16(&central, 0)
        Self.append32(&central, 0)
        Self.append32(&central, UInt32(headerOffset))
        central.append(name)
        entries += 1
    }

    private static func dosStamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, min(2107, parts.year ?? 1980))
        let hour = UInt16(parts.hour ?? 0)
        let minute = UInt16(parts.minute ?? 0)
        let twoSecondIntervals = UInt16((parts.second ?? 0) / 2)
        let time = (hour << 11) | (minute << 5) | twoSecondIntervals

        let yearOffset = UInt16(year - 1980)
        let month = UInt16(parts.month ?? 1)
        let dayOfMonth = UInt16(parts.day ?? 1)
        let day = (yearOffset << 9) | (month << 5) | dayOfMonth
        return (time, day)
    }

    private static func append16(_ data: inout Data, _ value: UInt16) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private static func append32(_ data: inout Data, _ value: UInt32) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}

/// What kind of picture a file holds, from its first bytes (names and servers can be wrong).
enum PictureKind: String {
    case jpeg, png, gif, webp

    var fileExtension: String { self == .jpeg ? "jpg" : rawValue }
    var mediaType: String { "image/\(rawValue)" }

    static func of(_ file: URL) -> PictureKind? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 12) else { return nil }
        return of(head)
    }

    static func of(_ head: Data) -> PictureKind? {
        let bytes = [UInt8](head.prefix(12))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return .jpeg }
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47 { return .png }
        if bytes.count >= 3, bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46 { return .gif }
        if bytes.count >= 12, bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 { return .webp }
        return nil
    }
}

struct EpubMetadata {
    var title: String
    var author: String?
    var language = "zh"
    var identifier = "urn:uuid:" + UUID().uuidString
}

/// An EPUB 3 book written straight to disk, with an EPUB 2 table of contents as well for
/// older readers. Chapters are text, pictures (a comic's pages, top to bottom), or both.
final class EpubWriter {
    private let zip: StreamingZipWriter
    private let book: EpubMetadata
    private var chapters: [(file: String, title: String)] = []
    private var manifest: [String] = []
    private var cover: String?
    private(set) var pictureCount = 0

    init(creating url: URL, book: EpubMetadata) throws {
        self.book = book
        zip = try StreamingZipWriter(creating: url)
        do {
            try zip.add(path: "mimetype", data: Data("application/epub+zip".utf8))
            try zip.add(path: "META-INF/container.xml", data: Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8))
        } catch {
            zip.abandon()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    var chapterCount: Int { chapters.count }

    /// A chapter of text: one paragraph per item.
    func addChapter(title: String, paragraphs: [String]) throws {
        let number = chapters.count + 1
        let body = paragraphs.map { "<p>\(Self.escape($0))</p>" }.joined(separator: "\n")
        try addPage(number: number, title: title, bodyClass: "text", body: body)
    }

    /// A chapter of pictures, shown one under another at the page's full width. Files that
    /// are not pictures are left out; returns how many went in.
    @discardableResult
    func addChapter(title: String, pictures: [URL]) throws -> Int {
        let number = chapters.count + 1
        var tags: [String] = []
        for picture in pictures {
            guard let kind = PictureKind.of(picture) else { continue }
            let index = tags.count + 1
            let name = String(format: "c%04d-%03d.%@", number, index, kind.fileExtension)
            try zip.add(path: "OEBPS/images/\(name)", file: picture)
            let id = String(format: "i%04d-%03d", number, index)
            let isCover = cover == nil
            if isCover { cover = id }
            manifest.append("<item id=\"\(id)\" href=\"images/\(name)\" media-type=\"\(kind.mediaType)\"\(isCover ? " properties=\"cover-image\"" : "")/>")
            tags.append("<div class=\"picture\"><img src=\"../images/\(name)\" alt=\"\"/></div>")
        }
        guard !tags.isEmpty else { return 0 }
        pictureCount += tags.count
        try addPage(number: number, title: title, bodyClass: "pictures", body: tags.joined(separator: "\n"))
        return tags.count
    }

    private func addPage(number: Int, title: String, bodyClass: String, body: String) throws {
        let file = String(format: "c%04d.xhtml", number)
        let page = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(book.language)" lang="\(book.language)">
        <head><meta charset="UTF-8"/><title>\(Self.escape(title))</title><link rel="stylesheet" type="text/css" href="../style.css"/></head>
        <body class="\(bodyClass)">
        <section epub:type="chapter">
        <h2>\(Self.escape(title))</h2>
        \(body)
        </section>
        </body>
        </html>
        """
        try zip.add(path: "OEBPS/text/\(file)", data: Data(page.utf8))
        manifest.append("<item id=\"c\(String(format: "%04d", number))\" href=\"text/\(file)\" media-type=\"application/xhtml+xml\"/>")
        chapters.append((file, title))
    }

    /// Writes the contents, the table of contents and the package; the book is complete after this.
    func finish() throws {
        guard !chapters.isEmpty else { throw ArchiveError.empty }
        let title = Self.escape(book.title)
        try zip.add(path: "OEBPS/style.css", data: Data("""
        body { margin: 0; padding: 0; }
        body.text { margin: 0 5%; line-height: 1.75; }
        h2 { text-align: center; font-weight: 600; font-size: 1.1em; margin: 1.2em 0 0.8em; }
        body.pictures h2 { font-size: 0.85em; color: #888; margin: 0.8em 0 0.5em; }
        p { text-indent: 2em; margin: 0 0 0.6em; }
        div.picture { margin: 0; padding: 0; line-height: 0; text-align: center; }
        div.picture img { display: block; width: 100%; height: auto; margin: 0 auto; }
        """.utf8))
        let items = chapters.map { "<li><a href=\"text/\($0.file)\">\(Self.escape($0.title))</a></li>" }.joined(separator: "\n")
        try zip.add(path: "OEBPS/nav.xhtml", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE html>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="\(book.language)" lang="\(book.language)">
        <head><meta charset="UTF-8"/><title>目录</title></head>
        <body><nav epub:type="toc" id="toc"><h1>\(title)</h1><ol>
        \(items)
        </ol></nav></body>
        </html>
        """.utf8))
        let points = chapters.enumerated().map { index, chapter in
            "<navPoint id=\"n\(index + 1)\" playOrder=\"\(index + 1)\"><navLabel><text>\(Self.escape(chapter.title))</text></navLabel><content src=\"text/\(chapter.file)\"/></navPoint>"
        }.joined(separator: "\n")
        try zip.add(path: "OEBPS/toc.ncx", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
        <head><meta name="dtb:uid" content="\(Self.escape(book.identifier))"/><meta name="dtb:depth" content="1"/><meta name="dtb:totalPageCount" content="0"/><meta name="dtb:maxPageNumber" content="0"/></head>
        <docTitle><text>\(title)</text></docTitle>
        <navMap>
        \(points)
        </navMap>
        </ncx>
        """.utf8))
        let modified = ISO8601DateFormatter().string(from: Date())
        let spine = chapters.indices.map { "<itemref idref=\"c\(String(format: "%04d", $0 + 1))\"/>" }.joined(separator: "\n")
        let author = book.author.map { "<dc:creator>\(Self.escape($0))</dc:creator>\n" } ?? ""
        let coverMeta = cover.map { "<meta name=\"cover\" content=\"\($0)\"/>\n" } ?? ""
        try zip.add(path: "OEBPS/content.opf", data: Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="bookid" xml:lang="\(book.language)">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="bookid">\(Self.escape(book.identifier))</dc:identifier>
        <dc:title>\(title)</dc:title>
        <dc:language>\(book.language)</dc:language>
        \(author)<meta property="dcterms:modified">\(modified)</meta>
        \(coverMeta)</metadata>
        <manifest>
        <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
        <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
        <item id="css" href="style.css" media-type="text/css"/>
        \(manifest.joined(separator: "\n"))
        </manifest>
        <spine toc="ncx">
        \(spine)
        </spine>
        </package>
        """.utf8))
        try zip.finish()
    }

    func abandon() { zip.abandon() }

    static func escape(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            default:
                // Characters XML does not allow at all are dropped.
                let value = scalar.value
                if value == 0x9 || value == 0xA || value == 0xD || (value >= 0x20 && value != 0xFFFE && value != 0xFFFF) {
                    result.unicodeScalars.append(scalar)
                }
            }
        }
        return result
    }
}

/// A PDF with one page per picture, each page the picture's own shape (595 pt wide, as A4).
enum ImagePDFWriter {
    static func write(pictures: [URL], to url: URL) throws -> Int {
        guard let consumer = CGDataConsumer(url: url as CFURL) else { throw ArchiveError.cannotCreate }
        var defaultBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let context = CGContext(consumer: consumer, mediaBox: &defaultBox, nil) else { throw ArchiveError.cannotCreate }
        var pages = 0
        for picture in pictures {
            autoreleasepool {
                let options = [kCGImageSourceShouldCache: false] as CFDictionary
                guard let source = CGImageSourceCreateWithURL(picture as CFURL, options),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, options),
                      image.width > 0, image.height > 0 else { return }
                let ratio = CGFloat(image.height) / CGFloat(image.width)
                var width: CGFloat = 595
                var height = width * ratio
                // PDF pages stop at 200 inches; a very long strip is narrowed to fit.
                if height > 14_400 { height = 14_400; width = height / ratio }
                var box = CGRect(x: 0, y: 0, width: width, height: height)
                let boxData = withUnsafeBytes(of: &box) { Data($0) }
                context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
                context.draw(image, in: box)
                context.endPDFPage()
                pages += 1
            }
        }
        context.closePDF()
        guard pages > 0 else {
            try? FileManager.default.removeItem(at: url)
            throw ArchiveError.empty
        }
        return pages
    }
}
