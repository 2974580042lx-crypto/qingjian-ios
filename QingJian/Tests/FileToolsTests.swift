import CoreGraphics
import ImageIO
import XCTest
@testable import DeepSeekCore

// 1.48: the 下载 folder, the archive writers, WEBTOON page reading and the file tool calls.
final class FileToolsTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FileToolsTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testPathsStayInsideTheFolder() throws {
        let root = try temporaryFolder()
        XCTAssertEqual(SermoFiles.resolve("漫画/a.epub", in: root)?.lastPathComponent, "a.epub")
        let named = try XCTUnwrap(SermoFiles.resolve("下载/a.epub", in: root))
        XCTAssertEqual(named.deletingLastPathComponent().lastPathComponent, root.lastPathComponent)
        XCTAssertNil(SermoFiles.resolve("../secret", in: root))
        XCTAssertNil(SermoFiles.resolve("a/../../b", in: root))
        // An absolute path is read as one inside the folder.
        let absolute = try XCTUnwrap(SermoFiles.resolve("/etc/passwd", in: root))
        XCTAssertEqual(SermoFiles.relativePath(of: absolute, in: root), "etc/passwd")
        XCTAssertEqual(SermoFiles.safeName("a/b:c?.txt"), "a_b_c_.txt")
        XCTAssertEqual(SermoFiles.safeName("..hidden"), "hidden")
        XCTAssertEqual(SermoFiles.safeName("  "), "文件")
    }

    func testUniqueNamesCountUp() throws {
        let root = try temporaryFolder()
        let first = SermoFiles.uniqueURL(named: "书.epub", in: root)
        XCTAssertEqual(first.lastPathComponent, "书.epub")
        FileManager.default.createFile(atPath: first.path, contents: Data())
        XCTAssertEqual(SermoFiles.uniqueURL(named: "书.epub", in: root).lastPathComponent, "书 2.epub")
    }

    func testZipIsReadBackWithRightChecksums() throws {
        let root = try temporaryFolder()
        let big = root.appendingPathComponent("big.bin")
        let payload = Data((0..<2_500_000).map { UInt8($0 % 251) })
        try payload.write(to: big)
        XCTAssertEqual(CRC32.checksum(payload), SimpleZipWriter.crc32(payload))

        let zipURL = root.appendingPathComponent("t.zip")
        let writer = try StreamingZipWriter(creating: zipURL)
        try writer.add(path: "hello.txt", data: Data("你好".utf8))
        try writer.add(path: "文件夹/big.bin", file: big)
        try writer.finish()

        let reader = try StreamZipReader(url: zipURL)
        let hello = try XCTUnwrap(reader.entry(named: "hello.txt"))
        XCTAssertEqual(try reader.readEntry(hello), Data("你好".utf8))
        let bigEntry = try XCTUnwrap(reader.entry(named: "文件夹/big.bin"))
        XCTAssertEqual(try reader.readEntry(bigEntry, maxBytes: 4_000_000), payload)
        // The checksum patched into the local header after copying matches the content.
        let archive = try Data(contentsOf: zipURL)
        let start = Int(bigEntry.localHeaderOffset) + 14
        let stored = archive[start..<start + 4].enumerated().reduce(UInt32(0)) { $0 | (UInt32($1.element) << (8 * UInt32($1.offset))) }
        XCTAssertEqual(stored, SimpleZipWriter.crc32(payload))
    }

    func testEpubHasTheShapeReadersExpect() throws {
        let root = try temporaryFolder()
        let picture = root.appendingPathComponent("p1")
        try Data([0xFF, 0xD8, 0xFF, 0xE0] + [UInt8](repeating: 0, count: 64)).write(to: picture)
        let notPicture = root.appendingPathComponent("p2")
        try Data("hello".utf8).write(to: notPicture)

        let bookURL = root.appendingPathComponent("b.epub")
        let writer = try EpubWriter(creating: bookURL, book: EpubMetadata(title: "测试 & <书>"))
        try writer.addChapter(title: "第一章", paragraphs: ["第一段", "a < b"])
        XCTAssertEqual(try writer.addChapter(title: "第1話", pictures: [picture, notPicture]), 1)
        try writer.finish()

        let data = try Data(contentsOf: bookURL)
        // The first entry is "mimetype", stored as it is.
        XCTAssertEqual(String(decoding: data[30..<38], as: UTF8.self), "mimetype")
        XCTAssertEqual(String(decoding: data[38..<58], as: UTF8.self), "application/epub+zip")
        let entries = try ZipArchive.entries(data)
        XCTAssertNotNil(entries["OEBPS/images/c0002-001.jpg"])
        XCTAssertNotNil(entries["OEBPS/nav.xhtml"])
        XCTAssertNotNil(entries["OEBPS/toc.ncx"])
        // Sermo's own EPUB reader reads it back.
        let book = try EpubBook.pages(from: data)
        XCTAssertTrue(book.title?.contains("测试") == true)
        XCTAssertEqual(book.pages.count, 2)
        XCTAssertTrue(book.pages[0].text.contains("第一段"))
    }

    func testPicturesBecomePDFPages() throws {
        let root = try temporaryFolder()
        let png = root.appendingPathComponent("p.png")
        let context = try XCTUnwrap(CGContext(data: nil, width: 20, height: 40, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 40))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertEqual(PictureKind.of(png), .png)

        let pdf = root.appendingPathComponent("p.pdf")
        XCTAssertEqual(try ImagePDFWriter.write(pictures: [png], to: pdf), 1)
        XCTAssertEqual(String(decoding: try Data(contentsOf: pdf).prefix(4), as: UTF8.self), "%PDF")
    }

    func testWebtoonPagesAreReadFromTheSitesMarkup() throws {
        let list = """
        <meta property="og:title" content="玩物" />
        <ul id="_listUl">
        <li class="_episodeItem" id="episode_2" data-episode-no="2">
          <a href="https://www.webtoons.com/zh-hant/school/her-toys/%E7%AC%AC2%E8%A9%B1/viewer?title_no=6583&amp;episode_no=2" class="_episodeItemLink">
            <span class="subj"><span>第2話</span></span></a></li>
        <li class="_episodeItem" id="episode_1" data-episode-no="1">
          <a href="/zh-hant/school/her-toys/ep1/viewer?title_no=6583&amp;episode_no=1"><span class="subj"><span>第1話</span></span></a></li>
        </ul>
        """
        XCTAssertEqual(WebtoonSite.comicTitle(fromListHTML: list), "玩物")
        let episodes = WebtoonSite.episodes(fromListHTML: list)
        XCTAssertEqual(episodes.map(\.number), [2, 1])
        XCTAssertEqual(episodes.first?.title, "第2話")
        XCTAssertEqual(WebtoonSite.episodeNumber(in: episodes[1].url), 1)
        XCTAssertEqual(episodes[1].url.host, "www.webtoons.com")

        let viewer = """
        <h1 class="subj_episode" title="第1話">第1話</h1>
        <div class="viewer_img _img_viewer_area " id="_imageList">
          <img src="https://webtoons-static.pstatic.net/image/bg_transparency.png" data-url="https://webtoon-phinf.pstatic.net/a/1.jpg?type=q90" class="_images _centerImg" alt="image">
          <img src="x" data-url="https://webtoon-phinf.pstatic.net/a/2.jpg?type=q90&amp;x=1" class="_images" alt="image">
          <img src="x" data-url="https://evil.example/3.jpg" class="_images" alt="image">
        </div>
        """
        XCTAssertEqual(WebtoonSite.episodeTitle(fromViewerHTML: viewer), "第1話")
        XCTAssertEqual(WebtoonSite.pageURLs(fromViewerHTML: viewer).map(\.absoluteString),
                       ["https://webtoon-phinf.pstatic.net/a/1.jpg?type=q90", "https://webtoon-phinf.pstatic.net/a/2.jpg?type=q90&x=1"])

        let link = try XCTUnwrap(URL(string: "https://www.webtoons.com/zh-hant/school/her-toys/%E7%AC%AC1%E8%A9%B1/viewer?title_no=6583&episode_no=1"))
        let series = try XCTUnwrap(WebtoonSite.series(from: link))
        XCTAssertEqual(series.titleNo, 6583)
        XCTAssertEqual(series.list(page: 3)?.absoluteString,
                       "https://www.webtoons.com/zh-hant/school/her-toys/list?title_no=6583&page=3")
        XCTAssertEqual(WebtoonSite.viewer(link, episode: 5).flatMap { WebtoonSite.episodeNumber(in: $0) }, 5)
    }

    func testTextIsSplitAtHeadings() {
        let chapters = TextChapters.split("序\n第一章 开始\n段落一\n\n段落二\n## 第二部分\n段落三", fallbackTitle: "书")
        XCTAssertEqual(chapters.map(\.title), ["书", "第一章 开始", "第二部分"])
        XCTAssertEqual(chapters[1].paragraphs, ["段落一", "段落二"])
    }

    func testFileToolCallsAreRead() throws {
        let delete = try FileAction(ToolCall(id: "1", name: "files", arguments: #"{"action":"delete","paths":["a.epub","b.zip"]}"#))
        XCTAssertNotNil(delete.confirmation)
        let comic = try FileAction(ToolCall(id: "2", name: "comic_epub",
                                            arguments: #"{"url":"https://www.webtoons.com/zh-hant/school/her-toys/list?title_no=6583","from":"3","to":10}"#))
        guard case .comic(let order) = comic else { return XCTFail("not a comic order") }
        XCTAssertEqual(order.from, 3)
        XCTAssertEqual(order.to, 10)
        XCTAssertTrue(comic.isLong)
        XCTAssertThrowsError(try FileAction(ToolCall(id: "3", name: "comic_epub", arguments: #"{"url":"https://example.com/x"}"#)))
        XCTAssertThrowsError(try FileAction(ToolCall(id: "4", name: "file_download", arguments: #"{"url":"http://192.168.1.1/x"}"#)))
        XCTAssertThrowsError(try FileAction(ToolCall(id: "5", name: "files", arguments: #"{"action":"format"}"#)))
    }

    func testCardsFollowRenamesAndDeletes() throws {
        let root = try temporaryFolder()
        let ledgerURL = root.appendingPathComponent("ledger.json")
        let ledger = SavedFileLedger(url: ledgerURL)
        let message = UUID()
        ledger.add([SavedFile(id: UUID(), threadID: UUID(), messageID: message, relativePath: "漫画/a.epub",
                              byteCount: 1, createdAt: Date())])
        ledger.moved(from: "漫画", to: "书")
        XCTAssertEqual(ledger.files(forMessage: message).first?.relativePath, "书/a.epub")
        XCTAssertEqual(SavedFileLedger(url: ledgerURL).files(forMessage: message).count, 1)
        ledger.removed("书/a.epub")
        XCTAssertTrue(ledger.files(forMessage: message).isEmpty)
    }

    func testFolderWorkThroughTheRunner() async throws {
        let root = try temporaryFolder()
        try Data("第一章 起\n正文".utf8).write(to: root.appendingPathComponent("a.txt"))
        let runner = FileToolRunner(root: root, report: { _ in })
        let made = try await runner.run(.epub(paths: ["a.txt"], title: "小书", name: nil))
        XCTAssertEqual(made.saved.first?.lastPathComponent, "小书.epub")
        let renamed = try await runner.run(.rename(path: "小书.epub", newName: "大书"))
        XCTAssertEqual(renamed.moves, [FileMove(from: "小书.epub", to: "大书.epub")])
        let listed = try await runner.run(.list(folder: ""))
        XCTAssertTrue(listed.output.contains("大书.epub"))
        let zipped = try await runner.run(.zip(paths: ["大书.epub", "a.txt"], name: "包"))
        XCTAssertEqual(zipped.saved.first?.lastPathComponent, "包.zip")
        let removed = try await runner.run(.delete(paths: ["a.txt", "不存在.txt"]))
        XCTAssertEqual(removed.removed, ["a.txt"])
        do {
            _ = try await runner.run(.rename(path: "../x", newName: "y"))
            XCTFail("left the folder")
        } catch {}
    }
}
