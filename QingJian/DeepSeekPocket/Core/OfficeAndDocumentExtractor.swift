import Foundation

/// Extracts plain text from Office Open XML (`.docx`, `.xlsx`, `.pptx`), `.rtf`, `.epub`,
/// and binary `.plist` files without any third-party dependencies.
enum OfficeAndDocumentExtractor {
    static func extractDOCX(_ data: Data) throws -> String {
        try extractDOCX(from: try StreamZipReader(data: data))
    }

    static func extractDOCX(url: URL) throws -> String {
        try extractDOCX(from: try StreamZipReader(url: url))
    }

    private static func extractDOCX(from reader: StreamZipReader) throws -> String {
        guard let docEntry = reader.entry(named: "word/document.xml") else {
            throw ImportFailure("这个 DOCX 文件缺少正文内容（word/document.xml）。")
        }
        let xmlData = try reader.readEntry(docEntry)
        let bodyText = DOCXParser(data: xmlData).parse().trimmingCharacters(in: .whitespacesAndNewlines)

        var sections: [String] = []
        if !bodyText.isEmpty {
            sections.append(bodyText)
        }
        if let footnotesEntry = reader.entry(named: "word/footnotes.xml"),
           let footnotesData = try? reader.readEntry(footnotesEntry) {
            let notes = DOCXNotesParser(data: footnotesData, noteElement: "footnote", labelPrefix: "注").parse()
            if !notes.isEmpty {
                sections.append("## 脚注\n" + notes.joined(separator: "\n"))
            }
        }
        if let endnotesEntry = reader.entry(named: "word/endnotes.xml"),
           let endnotesData = try? reader.readEntry(endnotesEntry) {
            let notes = DOCXNotesParser(data: endnotesData, noteElement: "endnote", labelPrefix: "尾注").parse()
            if !notes.isEmpty {
                sections.append("## 尾注\n" + notes.joined(separator: "\n"))
            }
        }

        let combined = sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !combined.isEmpty else { throw ImportFailure("这个 DOCX 文件没有读出可提取的文字。") }
        return combined
    }

    static func extractXLSX(_ data: Data) throws -> String {
        try extractXLSX(from: try StreamZipReader(data: data))
    }

    static func extractXLSX(url: URL) throws -> String {
        try extractXLSX(from: try StreamZipReader(url: url))
    }

    private static func extractXLSX(from reader: StreamZipReader) throws -> String {
        var sharedStrings: [String] = []
        if let ssEntry = reader.entry(named: "xl/sharedStrings.xml"),
           let ssData = try? reader.readEntry(ssEntry) {
            sharedStrings = XLSXSharedStringsParser(data: ssData).parse()
        }

        let (sheetEntries, sheetNames) = try OfficeParts.ordered(reader, workbook: true)
        guard !sheetEntries.isEmpty else {
            throw ImportFailure("这个 XLSX 文件里没有找到工作表。")
        }

        var sections: [String] = []
        for (idx, entry) in sheetEntries.enumerated() {
            let sheetData = try reader.readEntry(entry)
            let rows = try XLSXSheetParser(data: sheetData, sharedStrings: sharedStrings).parse()
            let nonEmptyRows = rows.filter { !$0.allSatisfy { $0.isEmpty } }
            guard !nonEmptyRows.isEmpty else { continue }
            let title = idx < sheetNames.count ? sheetNames[idx] : "工作表 \(idx + 1)"
            let body = nonEmptyRows.map { $0.joined(separator: "\t") }.joined(separator: "\n")
            sections.append("## \(title)\n\(body)")
        }

        let joined = sections.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { throw ImportFailure("这个 XLSX 文件没有读出可提取的单元格文字。") }
        return joined
    }

    static func extractPPTX(_ data: Data) throws -> String {
        try extractPPTX(from: try StreamZipReader(data: data))
    }

    static func extractPPTX(url: URL) throws -> String {
        try extractPPTX(from: try StreamZipReader(url: url))
    }

    private static func extractPPTX(from reader: StreamZipReader) throws -> String {
        let slideEntries = try OfficeParts.ordered(reader, workbook: false).0
        guard !slideEntries.isEmpty else {
            throw ImportFailure("这个 PPTX 文件里没有找到幻灯片页面。")
        }

        var pages: [String] = []
        for (idx, entry) in slideEntries.enumerated() {
            var lines: [String] = []
            if let slideData = try? reader.readEntry(entry) {
                let text = PPTXSlideParser(data: slideData).parse().trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { lines.append(text) }
            }
            if let noteEntry = try OfficeParts.notes(for: entry, in: reader),
               let noteData = try? reader.readEntry(noteEntry) {
                let noteText = PPTXSlideParser(data: noteData).parse().trimmingCharacters(in: .whitespacesAndNewlines)
                if !noteText.isEmpty { lines.append("【备注】\n\(noteText)") }
            }
            if !lines.isEmpty {
                pages.append("## 第 \(idx + 1) 页\n" + lines.joined(separator: "\n\n"))
            }
        }

        let joined = pages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { throw ImportFailure("这个 PPTX 文件没有读出可提取的文字。") }
        return joined
    }

    static func extractEPUB(_ data: Data) throws -> (title: String?, text: String) {
        let parsed = try EpubBook.pages(from: data)
        let body = parsed.pages.map { page in
            if let title = page.title, !title.isEmpty, !page.text.hasPrefix(title) {
                return "## \(title)\n\(page.text)"
            }
            return page.text
        }.joined(separator: "\n\n")
        return (parsed.title, body)
    }

    static func decodeBinaryPlist(_ data: Data) throws -> String {
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        let xmlData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        guard let xml = String(data: xmlData, encoding: .utf8), !xml.isEmpty else {
            throw ImportFailure("二进制 plist 转换文本失败。")
        }
        return xml
    }

    static func numericOrder(_ path: String) -> Int {
        let digits = path.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
        return Int(digits) ?? 0
    }
}

// MARK: - XML Parsers

final class DOCXParser: NSObject, XMLParserDelegate {
    private let data: Data
    private var output = ""
    private var inText = false
    private var deletedDepth = 0
    private var inRow = false
    private var firstCellInRow = true

    private let paginated: Bool
    init(data: Data, paginated: Bool = false) { self.data = data; self.paginated = paginated }

    func parse() -> String {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return output
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(elementName)
        switch local {
        case "del", "moveFrom":
            deletedDepth += 1
        case "t":
            if deletedDepth == 0 { inText = true }
        case "footnoteReference":
            if deletedDepth == 0, let id = wordAttribute("id", in: attributeDict), !isReservedWordNoteID(id) {
                output += "[注\(id)]"
            }
        case "endnoteReference":
            if deletedDepth == 0, let id = wordAttribute("id", in: attributeDict), !isReservedWordNoteID(id) {
                output += "[尾注\(id)]"
            }
        case "tab":
            if deletedDepth == 0 { output += "\t" }
        case "lastRenderedPageBreak":
            if paginated && deletedDepth == 0 { output += "\u{c}" }
        case "br", "cr":
            if deletedDepth == 0 { output += paginated && wordAttribute("type", in: attributeDict) == "page" ? "\u{c}" : "\n" }
        case "tr":
            inRow = true
            firstCellInRow = true
        case "tc":
            if inRow && !firstCellInRow { output += "\t" }
            firstCellInRow = false
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText && deletedDepth == 0 { output += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(elementName)
        switch local {
        case "del", "moveFrom":
            deletedDepth = max(0, deletedDepth - 1)
        case "t":
            inText = false
        case "p":
            if !output.hasSuffix("\n") && !output.hasSuffix("\t") { output += "\n" }
        case "tr":
            inRow = false
            if !output.hasSuffix("\n") { output += "\n" }
        default:
            break
        }
    }
}

final class DOCXNotesParser: NSObject, XMLParserDelegate {
    private let data: Data
    private let noteElement: String
    private let labelPrefix: String
    private var notes: [String] = []
    private var currentID: String?
    private var currentText = ""
    private var inText = false
    private var deletedDepth = 0

    init(data: Data, noteElement: String, labelPrefix: String) {
        self.data = data
        self.noteElement = noteElement
        self.labelPrefix = labelPrefix
    }

    func parse() -> [String] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return notes
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(elementName)
        if local == noteElement {
            let noteType = (wordAttribute("type", in: attributeDict) ?? "").lowercased()
            let id = wordAttribute("id", in: attributeDict) ?? ""
            if noteType.contains("separator") || (noteElement == "comment" ? id.isEmpty : isReservedWordNoteID(id)) {
                currentID = nil
            } else {
                currentID = id
                currentText = ""
            }
            deletedDepth = 0
            inText = false
            return
        }
        guard currentID != nil else { return }
        switch local {
        case "del", "moveFrom":
            deletedDepth += 1
        case "t":
            if deletedDepth == 0 { inText = true }
        case "tab":
            if deletedDepth == 0 { currentText += "\t" }
        case "br", "cr":
            if deletedDepth == 0 { currentText += " " }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if currentID != nil && inText && deletedDepth == 0 {
            currentText += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(elementName)
        if local == noteElement {
            if let id = currentID {
                let cleaned = currentText
                    .replacingOccurrences(of: "\n", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    notes.append("[\(labelPrefix)\(id)] \(cleaned)")
                }
            }
            currentID = nil
            currentText = ""
            inText = false
            deletedDepth = 0
            return
        }
        guard currentID != nil else { return }
        switch local {
        case "del", "moveFrom":
            deletedDepth = max(0, deletedDepth - 1)
        case "t":
            inText = false
        case "p":
            if !currentText.isEmpty && !currentText.hasSuffix(" ") {
                currentText += " "
            }
        default:
            break
        }
    }
}

private func wordAttribute(_ name: String, in attributes: [String: String]) -> String? {
    if let direct = attributes["w:\(name)"] ?? attributes[name] {
        return direct.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return attributes.first(where: { localName($0.key) == name })?.value.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func isReservedWordNoteID(_ id: String) -> Bool {
    id.isEmpty || id == "0" || id == "-1"
}

final class XLSXSharedStringsParser: NSObject, XMLParserDelegate {
    private let data: Data
    private var strings: [String] = []
    private var current = ""
    private var inSI = false
    private var inT = false

    init(data: Data) { self.data = data }

    func parse() -> [String] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return strings
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(elementName)
        if local == "si" {
            inSI = true
            current = ""
        } else if inSI && local == "t" {
            inT = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inT { current += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(elementName)
        if local == "t" { inT = false }
        else if local == "si" {
            inSI = false
            strings.append(current)
        }
    }
}

/// Preserve the order in workbook/presentation XML, resolving relationship targets
/// relative to the owning part. Some older writers omit relationships altogether.
private final class OfficePartParser: NSObject, XMLParserDelegate {
    var names: [String] = []
    var ids: [String] = []
    var targets: [String: String] = [:]
    var notes: String?

    init(_ data: Data) throws {
        super.init()
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else { throw ImportFailure("Office 目录或关系 XML 损坏。") }
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attr: [String: String] = [:]) {
        switch localName(elementName) {
        case "sheet", "sldId":
            ids.append(attr["r:id"] ?? attr.first(where: { $0.key.hasSuffix(":id") })?.value ?? "")
            names.append(attr["name"] ?? "")
        case "Relationship":
            guard let id = attr["Id"], let path = attr["Target"], attr["TargetMode"] != "External" else { return }
            targets[id] = path
            if attr["Type"]?.hasSuffix("/notesSlide") == true { notes = path }
        default: break
        }
    }
}

enum OfficeParts {
    private static func path(_ target: String, base: String) -> String {
        let path = target.hasPrefix("/") ? target : "/" + base + "/" + target
        return String((path as NSString).standardizingPath.dropFirst())
    }

    static func ordered(_ zip: StreamZipReader, workbook: Bool) throws -> ([StreamZipReader.Entry], [String]) {
        let base = workbook ? "xl" : "ppt"
        let file = workbook ? "workbook.xml" : "presentation.xml"
        let prefix = workbook ? "xl/worksheets/sheet" : "ppt/slides/slide"
        let main = try zip.entry(named: "\(base)/\(file)").map { try OfficePartParser(zip.readEntry($0)) }
        if let main, !main.ids.isEmpty, let rel = zip.entry(named: "\(base)/_rels/\(file).rels") {
            let links = try OfficePartParser(zip.readEntry(rel))
            let entries = try main.ids.map { id -> StreamZipReader.Entry in
                guard let target = links.targets[id], let entry = zip.entry(named: path(target, base: base)) else {
                    throw ImportFailure("Office 目录中缺少关联的工作表或幻灯片。")
                }
                return entry
            }
            return (entries, main.names)
        }
        let entries = zip.entries.filter { $0.name.hasPrefix(prefix) && $0.name.hasSuffix(".xml") }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (entries, main?.names ?? [])
    }

    static func notes(for slide: StreamZipReader.Entry, in zip: StreamZipReader) throws -> StreamZipReader.Entry? {
        let name = (slide.name as NSString).lastPathComponent
        if let entry = zip.entry(named: "ppt/slides/_rels/\(name).rels") {
            guard let target = try OfficePartParser(zip.readEntry(entry)).notes else { return nil }
            return zip.entry(named: path(target, base: "ppt/slides"))
        }
        return zip.entry(named: "ppt/notesSlides/notesSlide\(OfficeAndDocumentExtractor.numericOrder(slide.name)).xml")
    }
}

final class XLSXSheetParser: NSObject, XMLParserDelegate {
    private let data: Data
    private let sharedStrings: [String]
    private var rows: [[String]] = []
    private(set) var references: [[String]] = []
    private(set) var rowNumbers: [Int] = []
    private var refs: [String] = []
    private var rowNumber = 0
    private var currentRow: [String] = []
    private var cells = 0
    private var cellType = ""
    private var cellValue = ""
    private var inValue = false
    private var inInlineText = false

    init(data: Data, sharedStrings: [String]) {
        self.data = data
        self.sharedStrings = sharedStrings
    }

    func parse() throws -> [[String]] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else { throw ImportFailure("工作表 XML 损坏或单元格超出上限。") }
        return rows
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(elementName)
        switch local {
        case "row":
            currentRow = []
            refs = []
            rowNumber = Int(attributeDict["r"] ?? "") ?? (rows.count + 1)
        case "c":
            if let ref = attributeDict["r"] {
                var col = 0
                for b in ref.uppercased().utf8.prefix(while: { (65...90).contains($0) }) {
                    col = col * 26 + Int(b - 64)
                    guard col <= 16_384 else { parser.abortParsing(); return }
                }
                while refs.count + 1 < col {
                    refs.append("")
                    currentRow.append("")
                    cells += 1
                }
            }
            cells += 1
            guard cells <= 2_000_000 else { parser.abortParsing(); return }
            refs.append(attributeDict["r"] ?? "R\(rowNumber)C\(refs.count + 1)")
            cellType = attributeDict["t"] ?? ""
            cellValue = ""
        case "v":
            inValue = true
        case "t":
            if cellType == "inlineStr" { inInlineText = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inValue || inInlineText { cellValue += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(elementName)
        switch local {
        case "v":
            inValue = false
        case "t":
            inInlineText = false
        case "c":
            if cellType == "s", let index = Int(cellValue.trimmingCharacters(in: .whitespacesAndNewlines)),
               index >= 0, index < sharedStrings.count {
                currentRow.append(sharedStrings[index])
            } else {
                currentRow.append(cellValue)
            }
        case "row":
            rows.append(currentRow)
            references.append(refs)
            rowNumbers.append(rowNumber)
        default:
            break
        }
    }
}

final class PPTXSlideParser: NSObject, XMLParserDelegate {
    private let data: Data
    private var output = ""
    private var inText = false

    init(data: Data) { self.data = data }

    func parse() -> String {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return output
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let local = localName(elementName)
        if local == "t" { inText = true }
        else if local == "br" { output += "\n" }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inText { output += string }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let local = localName(elementName)
        if local == "t" { inText = false }
        else if local == "p" && !output.hasSuffix("\n") { output += "\n" }
    }
}

private func localName(_ elementName: String) -> String {
    if let colon = elementName.lastIndex(of: ":") {
        return String(elementName[elementName.index(after: colon)...])
    }
    return elementName
}
