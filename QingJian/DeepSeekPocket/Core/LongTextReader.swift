import Foundation

struct TextSearchOptions: Equatable, Sendable {
    let query: String
    var regex = false
    var before = 300
    var after = 600
    var maxMatches = 12
    var contextLines: Int?

    init(query: String, args: [String: Any] = [:], lines: Bool = false) throws {
        guard !query.isEmpty, query.count <= 500 else { throw ImportFailure("搜索词需为 1 到 500 字。") }
        self.query = query
        regex = args["regex"] as? Bool ?? false
        before = min(2000, max(0, args["context_before"] as? Int ?? 300))
        after = min(3000, max(0, args["context_after"] as? Int ?? 600))
        maxMatches = min(30, max(1, args["max_matches"] as? Int ?? 12))
        if lines { contextLines = min(10, max(0, args["context_lines"] as? Int ?? 2)) }
        if regex { _ = try NSRegularExpression(pattern: query) }
    }
}

/// File offsets are Swift Characters. Regex matches are converted from UTF-16 at the boundary.
struct LongTextReader {
    struct Heading {
        let level: Int
        let title: String
        let first: Int
        var end: Int
    }
    let text: String
    private var starts: [String.Index] = []
    private var offsets: [Int] = []
    private(set) var headings: [Heading] = []
    var lineCount: Int { starts.count - 1 }
    var characterCount: Int { offsets.last ?? 0 }

    init(_ text: String) {
        self.text = text
        var pos = text.startIndex, count = 0, stack: [Int] = []
        var fence: Character?
        while pos < text.endIndex {
            let number = starts.count
            starts.append(pos)
            offsets.append(count)
            let next = text[pos...].firstIndex(where: \.isNewline) ?? text.endIndex
            let line = text[pos..<next].drop(while: { $0 == " " || $0 == "\t" })
            if line.hasPrefix("~~~") || line.hasPrefix("```") {
                if fence == nil { fence = line.first } else if fence == line.first { fence = nil }
            } else if fence == nil, line.first == "#" {
                let level = line.prefix(5).prefix(while: { $0 == "#" }).count
                let tail = line.dropFirst(level)
                if level <= 4, tail.first?.isWhitespace == true {
                    while let top = stack.last, headings[top].level >= level {
                        headings[top].end = number
                        stack.removeLast()
                    }
                    stack.append(headings.count)
                    headings.append(Heading(level: level, title: tail.trimmingCharacters(in: .whitespaces),
                                            first: number, end: 0))
                }
            }
            let end = next == text.endIndex ? next : text.index(after: next)
            count += text.distance(from: pos, to: end)
            pos = end
        }
        for i in stack { headings[i].end = starts.count }
        starts.append(text.endIndex)
        offsets.append(count)
    }

    var outline: String {
        headings.map { h in
            "\(String(repeating: "#", count: h.level)) \(h.title) ｜ 第 \(h.first+1)～\(h.end) 行 ｜ \(offsets[h.end]-offsets[h.first]) 字"
        }.joined(separator: "\n")
    }

    func section(heading: String = "", startLine: Int = 1, lineCount requested: Int? = nil) throws -> String {
        let first: Int, end: Int
        if !heading.isEmpty {
            guard let h = headings.first(where: { $0.title == heading }) ?? headings.first(where: { $0.title.localizedCaseInsensitiveContains(heading) })
            else { throw ImportFailure("未找到该标题。") }
            first = h.first
            end = h.end
        } else {
            guard startLine >= 1, startLine <= lineCount else { throw ImportFailure("起始行超出文件范围。") }
            first = startLine - 1
            end = first + min(lineCount-first, max(1, requested ?? lineCount))
        }
        return String(text[starts[first]..<starts[end]])
    }

    private func lineIndex(_ pos: String.Index) -> Int {
        var lo = 0, hi = lineCount
        while hi - lo > 1 {
            let mid = (hi + lo) / 2
            if starts[mid] <= pos { lo = mid } else { hi = mid }
        }
        return lo
    }

    func search(_ options: TextSearchOptions) throws -> [String] {
        guard lineCount > 0 else { return [] }
        let pattern = options.regex ? options.query : NSRegularExpression.escapedPattern(for: options.query)
        let re = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines])
        var hits: [String] = []
        var expired = false
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        re.enumerateMatches(in: text, options: [.reportProgress], range: NSRange(text.startIndex..<text.endIndex, in: text)) { match, _, stop in
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime > deadline {
                expired = true
                stop.pointee = true
                return
            }
            guard let match, match.range.length > 0, let range = Range(match.range, in: text) else { return }
            let line = self.lineIndex(range.lowerBound)
            let offset = self.offsets[line] + self.text.distance(from: self.starts[line], to: range.lowerBound)
            let title = self.headings.last(where: { $0.first <= line && line < $0.end })?.title ?? "无标题"
            let lo: String.Index, hi: String.Index
            if let n = options.contextLines {
                lo = self.starts[max(0, line - n)]
                hi = self.starts[min(self.lineCount, self.lineIndex(self.text.index(before: range.upperBound)) + 1 + n)]
            } else {
                lo = self.text.index(range.lowerBound, offsetBy: -options.before, limitedBy: self.text.startIndex) ?? self.text.startIndex
                hi = self.text.index(range.upperBound, offsetBy: options.after, limitedBy: self.text.endIndex) ?? self.text.endIndex
            }
            let context: String
            if self.text[lo..<hi].utf8.count > 48_000 {
                context = String(self.text[lo..<range.lowerBound].suffix(2000)) + String(self.text[range.lowerBound..<hi].prefix(6000)) + "…（长行，请按行读取）"
            } else { context = String(self.text[lo..<hi]) }
            hits.append("第 \(line + 1) 行 · offset=\(offset) · \(title)\n\(context)")
            if hits.count >= options.maxMatches { stop.pointee = true }
        }
        try Task.checkCancellation()
        if expired { throw ImportFailure("检索超时，请缩短正则或限定范围。") }
        return hits
    }
}
