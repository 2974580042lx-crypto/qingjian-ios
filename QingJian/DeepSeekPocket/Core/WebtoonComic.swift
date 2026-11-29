import Foundation

// 1.48: a comic from WEBTOON (www.webtoons.com, any language) made into one EPUB: one chapter
// per episode, its pages one under another. Pages are fetched the way a browser does (with the
// site as referrer), a few at a time, and written into the book as each episode arrives.

enum WebtoonSite {
    struct Series: Equatable, Sendable {
        let titleNo: Int
        let language: String
        let genre: String
        let slug: String

        func list(page: Int) -> URL? {
            var parts = URLComponents()
            parts.scheme = "https"
            parts.host = "www.webtoons.com"
            parts.path = "/\(language)/\(genre)/\(slug)/list"
            var query = [URLQueryItem(name: "title_no", value: String(titleNo))]
            if page > 1 { query.append(URLQueryItem(name: "page", value: String(page))) }
            parts.queryItems = query
            return parts.url
        }
    }

    struct Episode: Equatable, Sendable {
        let number: Int
        let url: URL
        let title: String?
    }

    static let referer = "https://www.webtoons.com/"
    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    static func isWebtoon(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "webtoons.com" || host.hasSuffix(".webtoons.com")
    }

    /// The series a list or episode link belongs to:
    /// /{language}/{genre}/{series}/list?title_no=… or /{language}/{genre}/{series}/{episode}/viewer?title_no=…
    static func series(from url: URL) -> Series? {
        guard isWebtoon(url),
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let titleNo = query.first(where: { $0.name == "title_no" })?.value.flatMap({ Int($0) }) else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3 else { return nil }
        return Series(titleNo: titleNo, language: parts[0], genre: parts[1], slug: parts[2])
    }

    static func episodeNumber(in url: URL) -> Int? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first(where: { $0.name == "episode_no" })?.value.flatMap { Int($0) }
    }

    /// The same link for another episode (for one missing from the list).
    static func viewer(_ known: URL, episode: Int) -> URL? {
        guard var parts = URLComponents(url: known, resolvingAgainstBaseURL: false) else { return nil }
        var query = (parts.queryItems ?? []).filter { $0.name != "episode_no" }
        query.append(URLQueryItem(name: "episode_no", value: String(episode)))
        parts.queryItems = query
        return parts.url
    }

    static func comicTitle(fromListHTML html: String) -> String? {
        let candidates = [
            #"<meta[^>]+property="og:title"[^>]+content="([^"]*)""#,
            #"<meta[^>]+content="([^"]*)"[^>]+property="og:title""#,
            #"<h1[^>]*class="[^"]*subj[^"]*"[^>]*>(.*?)</h1>"#
        ]
        for pattern in candidates {
            if let raw = firstCapture(html, pattern), let text = plain(raw), !text.isEmpty { return text }
        }
        return nil
    }

    /// The episodes on one page of the list (newest first on the site).
    static func episodes(fromListHTML html: String) -> [Episode] {
        var found: [Episode] = []
        for match in captures(html, #"<li\b[^>]*data-episode-no="(\d+)"[^>]*>(.*?)</li>"#, groups: 2) {
            guard let number = Int(match[0]),
                  let href = firstCapture(match[1], #"href="([^"]*viewer[^"]*)""#),
                  let url = URL(string: WebText.decodeEntities(href), relativeTo: URL(string: referer))?.absoluteURL,
                  isWebtoon(url) else { continue }
            let title = firstCapture(match[1], #"<span class="subj"[^>]*>(.*?)</span>\s*</span>"#)
                ?? firstCapture(match[1], #"<span class="subj"[^>]*>(.*?)</span>"#)
            found.append(Episode(number: number, url: url, title: title.flatMap(plain)))
        }
        return found
    }

    static func episodeTitle(fromViewerHTML html: String) -> String? {
        if let raw = firstCapture(html, #"<h1[^>]*class="[^"]*subj_episode[^"]*"[^>]*title="([^"]*)""#)
            ?? firstCapture(html, #"<h1[^>]*class="[^"]*subj_episode[^"]*"[^>]*>(.*?)</h1>"#),
           let text = plain(raw), !text.isEmpty {
            return text
        }
        return nil
    }

    /// The pages of an episode: the pictures marked `_images` (with their real address in
    /// `data-url`) in the viewer's picture area.
    static func pageURLs(fromViewerHTML html: String) -> [URL] {
        var scope = Substring(html)
        if let start = html.range(of: "id=\"_imageList\"") { scope = html[start.lowerBound...] }
        var urls: [URL] = []
        var seen = Set<String>()
        for tag in captures(String(scope), #"(<img\b[^>]*>)"#, groups: 1).map({ $0[0] }) where tag.contains("_images") {
            guard let raw = firstCapture(tag, #"data-url="([^"]+)""#) else { continue }
            let address = WebText.decodeEntities(raw).trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: address), url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased(),
                  host.hasSuffix("pstatic.net") || host.hasSuffix("webtoons.com"),
                  seen.insert(address).inserted else { continue }
            urls.append(url)
        }
        return urls
    }

    // MARK: Text helpers

    private static func plain(_ html: String) -> String? {
        let noTags = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        let text = WebText.decodeEntities(noTags)
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return text.isEmpty ? nil : text
    }

    private static func firstCapture(_ text: String, _ pattern: String) -> String? {
        captures(text, pattern, groups: 1, limit: 1).first?.first
    }

    private static func captures(_ text: String, _ pattern: String, groups: Int, limit: Int = .max) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }
        let ns = text as NSString
        var results: [[String]] = []
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var row: [String] = []
            for group in 1...groups {
                let range = match.range(at: group)
                row.append(range.location == NSNotFound ? "" : ns.substring(with: range))
            }
            results.append(row)
            if results.count >= limit { break }
        }
        return results
    }
}

enum ComicError: LocalizedError {
    case unsupported, noEpisodes, nothingInRange(Int, Int), nothingDownloaded(String)
    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "目前只会下 WEBTOON（webtoons.com）的漫画：请给这部漫画的目录页或任意一话的链接。"
        case .noEpisodes:
            return "没在目录页找到章节：可能要登录、有年龄限制，或者网站改了页面结构。"
        case .nothingInRange(let from, let to):
            return "目录里没有第 \(from)–\(to) 话。"
        case .nothingDownloaded(let why):
            return "一话也没下载成：\(why)"
        }
    }
}

struct ComicOrder: Sendable {
    let url: URL
    let from: Int?
    let to: Int?
    let title: String?
}

/// Downloads a WEBTOON comic into an EPUB in 下载.
struct ComicEpubJob: Sendable {
    static let maxEpisodes = 200
    static let maxBytes: Int64 = 1_800 * 1_048_576
    private static let pagesAtOnce = 4

    let order: ComicOrder
    let root: URL
    let update: @Sendable (FileJobUpdate) async -> Void

    func run() async throws -> FileToolResult {
        guard let series = WebtoonSite.series(from: order.url) else { throw ComicError.unsupported }
        let session = Self.makeSession()
        defer { session.finishTasksAndInvalidate() }
        await update(FileJobUpdate(text: "正在读取漫画目录"))

        // The list, newest first: read until the first wanted episode has been seen.
        guard let firstPage = series.list(page: 1) else { throw ComicError.unsupported }
        let firstHTML = try await Self.text(firstPage, session: session)
        let comicTitle = (order.title?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? WebtoonSite.comicTitle(fromListHTML: firstHTML) ?? series.slug
        var known: [Int: WebtoonSite.Episode] = [:]
        for episode in WebtoonSite.episodes(fromListHTML: firstHTML) { known[episode.number] = episode }
        guard let latest = known.keys.max() else { throw ComicError.noEpisodes }
        let from = max(1, order.from ?? 1)
        var to = min(latest, order.to ?? latest)
        guard from <= to else { throw ComicError.nothingInRange(from, order.to ?? latest) }
        var notes: [String] = []
        if to - from + 1 > Self.maxEpisodes {
            to = from + Self.maxEpisodes - 1
            notes.append("一次最多 \(Self.maxEpisodes) 话，这次做到第 \(to) 话。")
        }
        var page = 2
        while (known.keys.min() ?? 0) > from, page <= 200 {
            try Task.checkCancellation()
            await update(FileJobUpdate(text: "正在读取漫画目录 · 第 \(page) 页"))
            guard let next = series.list(page: page) else { break }
            let listHTML = try await Self.text(next, session: session)
            let found = WebtoonSite.episodes(fromListHTML: listHTML)
            let fresh = found.filter { known[$0.number] == nil }
            if fresh.isEmpty { break }
            for episode in fresh { known[episode.number] = episode }
            page += 1
        }
        let sample = known.values.first?.url ?? order.url
        let wanted: [WebtoonSite.Episode] = (from...to).compactMap { number in
            known[number] ?? WebtoonSite.viewer(sample, episode: number).map { WebtoonSite.Episode(number: number, url: $0, title: nil) }
        }
        guard !wanted.isEmpty else { throw ComicError.nothingInRange(from, to) }

        let span = from == to ? "第\(from)话" : "第\(from)-\(to)话"
        let target = SermoFiles.uniqueURL(named: SermoFiles.safeName("\(comicTitle) \(span).epub", fallback: "漫画.epub"), in: root)
        let scratch = try SermoFiles.scratch()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let writer = try EpubWriter(creating: target, book: EpubMetadata(title: comicTitle, language: series.language))
        var finished = false
        defer {
            if !finished {
                writer.abandon()
                try? FileManager.default.removeItem(at: target)
            }
        }

        var bytes: Int64 = 0
        var skipped: [String] = []
        var lastDone: Int?
        var lastReport = Date.distantPast
        for (position, episode) in wanted.enumerated() {
            try Task.checkCancellation()
            if bytes > Self.maxBytes {
                notes.append("已经超过 \(SermoFiles.sizeText(Self.maxBytes))，先做到第 \(lastDone ?? episode.number - 1) 话；剩下的可以再从第 \(episode.number) 话开始做一本。")
                break
            }
            let html: String
            do { html = try await Self.text(episode.url, session: session) } catch {
                if error is CancellationError { throw error }
                skipped.append("第\(episode.number)话（\(error.localizedDescription)）")
                continue
            }
            let pages = WebtoonSite.pageURLs(fromViewerHTML: html)
            let title = WebtoonSite.episodeTitle(fromViewerHTML: html) ?? episode.title ?? "第\(episode.number)话"
            guard !pages.isEmpty else {
                skipped.append("第\(episode.number)话（没有找到图片，可能要付费、登录，或已下架）")
                continue
            }
            let folder = scratch.appendingPathComponent(String(episode.number), isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let files = try await Self.fetchPages(pages, into: folder, session: session) { done in
                guard Date().timeIntervalSince(lastReport) > 0.4 else { return }
                lastReport = Date()
                let title = "下载漫画《\(comicTitle)》· 第 \(position + 1)/\(wanted.count) 话 · \(done)/\(pages.count) 张 · \(SermoFiles.sizeText(bytes))"
                let episodes = Double(position) + Double(done) / Double(pages.count)
                let fraction = episodes / Double(wanted.count)
                await update(FileJobUpdate(text: title, fraction: fraction))
            }
            let missing = pages.count - files.count
            let added = try writer.addChapter(title: title, pictures: files)
            bytes += files.reduce(Int64(0)) { $0 + SermoFiles.size(of: $1) }
            try? FileManager.default.removeItem(at: folder)
            if added == 0 {
                skipped.append("第\(episode.number)话（图片都没下载成）")
                continue
            }
            if missing > 0 { skipped.append("第\(episode.number)话缺了 \(missing) 张图") }
            lastDone = episode.number
            // A little room between episodes, so the site is not hammered.
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        guard writer.chapterCount > 0 else {
            throw ComicError.nothingDownloaded(skipped.first ?? "网站没有给出图片。")
        }
        await update(FileJobUpdate(text: "正在打包 EPUB", clearsFraction: true))
        try writer.finish()
        finished = true

        let size = SermoFiles.size(of: target)
        let relative = SermoFiles.relativePath(of: target, in: root)
        var lines = ["已做好 EPUB：《\(comicTitle)》，\(writer.chapterCount) 话，\(writer.pictureCount) 张图，\(SermoFiles.sizeText(size))。",
                     "保存在「文件」App → 我的 iPhone → Sermo → \(SermoFiles.folderName) → \(relative)，回答下方也有文件卡片，可用「图书」打开。"]
        if !skipped.isEmpty { lines.append("没做进去或不完整：" + skipped.prefix(20).joined(separator: "；") + (skipped.count > 20 ? "……" : "")) }
        lines += notes
        return FileToolResult(
            output: lines.joined(separator: "\n"),
            title: "已做好漫画 EPUB：《\(comicTitle)》\(writer.chapterCount) 话",
            detail: ([relative] + skipped.prefix(10) + notes).joined(separator: "\n"),
            saved: [target]
        )
    }

    // MARK: Fetching

    private static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 25
        configuration.timeoutIntervalForResource = 120
        configuration.httpAdditionalHeaders = [
            "User-Agent": WebtoonSite.userAgent,
            "Accept-Language": "zh-TW,zh;q=0.9,en;q=0.6"
        ]
        return URLSession(configuration: configuration, delegate: PublicRedirectsOnly(), delegateQueue: nil)
    }

    private static func text(_ url: URL, session: URLSession) async throws -> String {
        var request = URLRequest(url: url)
        request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue(WebtoonSite.referer, forHTTPHeaderField: "Referer")
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw WebPageError.http(http.statusCode)
            }
            return String(decoding: data, as: UTF8.self)
        } catch {
            throw WebPageError.from(error)
        }
    }

    /// The pages, a few at a time, saved as 001, 002…; a page that fails twice is left out.
    private static func fetchPages(_ pages: [URL], into folder: URL, session: URLSession,
                                   progress: (Int) async -> Void) async throws -> [URL] {
        var saved: [Int: URL] = [:]
        var done = 0
        try await withThrowingTaskGroup(of: (Int, URL?).self) { group in
            var next = 0
            while next < min(pagesAtOnce, pages.count) {
                group.addTask(operation: pageTask(index: next, address: pages[next], folder: folder, session: session))
                next += 1
            }
            while let finished = try await group.next() {
                if let file = finished.1 { saved[finished.0] = file }
                done += 1
                await progress(done)
                if next < pages.count {
                    group.addTask(operation: pageTask(index: next, address: pages[next], folder: folder, session: session))
                    next += 1
                }
            }
        }
        return saved.keys.sorted().compactMap { saved[$0] }
    }

    /// One page, tried twice.
    private static func pageTask(index: Int, address: URL, folder: URL,
                                 session: URLSession) -> @Sendable () async throws -> (Int, URL?) {
        let file = folder.appendingPathComponent(String(format: "%03d", index + 1))
        return {
            for attempt in 0..<2 {
                try Task.checkCancellation()
                if attempt > 0 { try await Task.sleep(nanoseconds: 800_000_000) }
                var request = URLRequest(url: address)
                request.setValue(WebtoonSite.referer, forHTTPHeaderField: "Referer")
                request.setValue("image/avif,image/webp,image/png,image/jpeg,*/*;q=0.8", forHTTPHeaderField: "Accept")
                guard let fetched = try? await session.data(for: request) else { continue }
                let okStatus = (fetched.1 as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? true
                guard okStatus, PictureKind.of(fetched.0) != nil, (try? fetched.0.write(to: file)) != nil else { continue }
                return (index, file)
            }
            return (index, nil)
        }
    }
}
