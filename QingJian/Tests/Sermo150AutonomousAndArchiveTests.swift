import Foundation
import XCTest
@testable import DeepSeekCore

final class Sermo150AutonomousAndArchiveTests: XCTestCase {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func call(_ name: String, _ args: [String: Any]) throws -> ToolCall {
        ToolCall(id: "test", name: name, arguments: String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self))
    }

    private func run(_ root: URL, _ name: String, _ action: String, _ path: String, _ args: [String: Any] = [:]) throws -> WorkspaceReaderTools.Output {
        var input = args
        input["action"] = action
        input["path"] = path
        return try WorkspaceReaderTools.execute(call(name, input), workspaceRoot: root)
    }

    func testLegacyChineseNameAndDeflatedEmptyEntry() throws {
        var bytes = try SimpleZipWriter.archive([.init(path: "1234.txt", data: Data())])
        let cd = try XCTUnwrap(bytes.range(of: Data([0x50,0x4b,1,2]))).lowerBound
        let name = Data([0xd6,0xd0,0xce,0xc4]) // 中文 in GB18030
        bytes.replaceSubrange(30..<34, with: name)
        bytes.replaceSubrange((cd+46)..<(cd+50), with: name)
        bytes[7] = 0
        bytes[cd+9] = 0
        bytes[8] = 8
        bytes[cd+10] = 8
        let zip = try StreamZipReader(data: bytes)
        let entry = try XCTUnwrap(zip.entry(named: "中文.txt"))
        XCTAssertEqual(entry.method, 8)
        XCTAssertTrue(try zip.readEntry(entry).isEmpty)
    }

    func testArchiveNestedOfficePDFAndBinaryListing() throws {
        let root = try directory()
        let pdf = try DocumentStudioCompiler.compilePDF(title: "史料甲", markdown: "测试资料甲")
        let spec = DocxDocumentSpec(title: "乙", markdown: "试题正文[^1]\n\n[^1]: 档案脚注", useCircledNumbers: true, restartFootnotesPerPage: true)
        let doc = try DocumentStudioCompiler.compileDOCX(spec).data
        let zip = try SimpleZipWriter.archive([.init(path: "资料/甲.pdf", data: pdf), .init(path: "乙.docx", data: doc)])
        let result = try ZipProjectExtractor.extract(data: zip)
        XCTAssertTrue(result.text.contains("测试资料甲"))
        XCTAssertTrue(result.text.contains("试题正文"))
        let binary = try SimpleZipWriter.archive([.init(path: "封面.png", data: Data([1,2,3]))])
        XCTAssertTrue(try ZipProjectExtractor.extract(data: binary).text.contains("封面.png"))
        try zip.write(to: root.appendingPathComponent("docs.zip"))
        XCTAssertTrue(try run(root, "archive_read", "list", "docs.zip").text.contains("资料/甲.pdf"))
        XCTAssertTrue(try run(root, "archive_read", "read_entry", "docs.zip", ["entry":"乙.docx"]).text.contains("试题正文"))
        _ = try run(root, "archive_read", "extract_entry", "docs.zip", ["entry":"乙.docx"])
        XCTAssertTrue(try run(root, "document_read", "footnotes", "乙.docx").text.contains("档案脚注"))
        XCTAssertThrowsError(try run(root, "archive_read", "extract_entry", "docs.zip", ["entry":"乙.docx","output_file":"../escape"]))
    }

    func testPDFPagesSearchAndRender() throws {
        let root = try directory()
        let data = try DocumentStudioCompiler.compilePDF(title: "核验", markdown: "第一份阅读材料")
        try data.write(to: root.appendingPathComponent("a.pdf"))
        XCTAssertTrue(try run(root, "document_read", "info", "a.pdf").text.contains("1 页"))
        XCTAssertTrue(try run(root, "document_read", "read_pages", "a.pdf").text.contains("阅读材料"))
        XCTAssertTrue(try run(root, "document_read", "search", "a.pdf", ["query":"阅读"]).text.contains("第 1 页"))
        let image = try XCTUnwrap(run(root, "document_read", "render_page", "a.pdf").renderedImageJPEG)
        XCTAssertEqual(Array(image.prefix(2)), [0xff,0xd8])
        XCTAssertThrowsError(try run(root, "document_read", "render_page", "a.pdf", ["page":100]))
    }

    func testBinaryChatAttachmentIsMirroredButLibraryIsStrict() async throws {
        let root = try directory()
        let source = root.appendingPathComponent(UUID().uuidString + ".opaque")
        let bytes = Data([0,1,0,2,0xff])
        try bytes.write(to: source)
        let result = try await DocumentTextImporter.load(source)
        let path = "导入附件/" + source.lastPathComponent
        let copy = try SermoFiles.root().appendingPathComponent(path)
        defer { try? FileManager.default.removeItem(at: copy) }
        XCTAssertTrue(result.text.contains(path))
        XCTAssertTrue(result.text.contains("5 字节"))
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        do {
            _ = try await DocumentTextImporter.load(source, maxCharacters: ChatProject.documentCharacterLimit + 1)
            XCTFail("Library import accepted an unsupported file")
        } catch { XCTAssertTrue(error is ImportFailure) }
    }

    func testResponseIDAndRecovery() throws {
        var decoder = ResponsesStreamDecoder()
        let sse = #"data: {"type":"response.created","response":{"id":"resp_123"}}"# + "\n\n"
        let received = try sse.utf8.compactMap { try decoder.consume($0) }
        XCTAssertEqual(received.first?.remoteResponseID, "resp_123")
        let data = Data(#"{"status":"completed","output":[{"type":"reasoning","summary":[{"text":"分析"}]},{"type":"message","content":[{"text":"结果"}]},{"type":"function_call","call_id":"call_1","name":"app_diagnose","arguments":"{}"},{"type":"image_generation_call","result":"YQ=="}],"usage":{"input_tokens":8,"output_tokens":5}}"#.utf8)
        let done = try ResponsesStreamDecoder.parseCompletedResponse(data)
        XCTAssertEqual(done.status, "completed")
        XCTAssertEqual(done.events.map(\.content).joined(), "结果")
        XCTAssertEqual(done.events.map(\.reasoning).joined(), "分析")
        XCTAssertEqual(done.events.flatMap(\.toolCalls).first?.name, "app_diagnose")
        XCTAssertEqual(done.events.flatMap(\.generatedImageBase64), ["YQ=="])
        XCTAssertEqual(done.events.last?.usage?.totalTokens, 13)
        let partial = try ResponsesStreamDecoder.parseCompletedResponse(Data(#"{"status":"in_progress","output_text":"片段"}"#.utf8))
        XCTAssertEqual(partial.events.first?.content, "片段")
        XCTAssertFalse(partial.events.contains(where: \.isDone))
        let url = try directory().appendingPathComponent("pending.json")
        let record = PendingBackgroundResponse(responseID: "resp_123", provider: .chatGPT, threadID: UUID(), messageID: UUID(),
                                               subscriptionModel: "test", createdAt: Date(), prefixContentBytes: 18)
        PendingBackgroundResponseStore.save(record, to: url)
        XCTAssertEqual(PendingBackgroundResponseStore.load(from: url), record)
        PendingBackgroundResponseStore.clear(at: url)
        XCTAssertNil(PendingBackgroundResponseStore.load(from: url))
    }

    func testGovernanceUndoLimitProvenanceAndRedaction() throws {
        let root = try directory(), thread = UUID()
        let url = root.appendingPathComponent("undo.json")
        let undo = GovernanceUndoStore(customURL: url)
        for i in 1...22 { try undo.push(GovernanceUndoEntry(action: String(i), change: .settings(AppSettings()))) }
        let restored = GovernanceUndoStore(customURL: url)
        XCTAssertEqual(restored.entries.count, 20)
        XCTAssertEqual(restored.entries.first?.action, "3")
        XCTAssertEqual(try restored.pop()?.action, "22")
        XCTAssertEqual(GovernanceUndoStore(customURL: url).entries.count, 19)
        let memoryURL = root.appendingPathComponent("memory.json")
        let memory = GlobalMemoryStore(customURL: memoryURL)
        let item = try memory.upsertItem(text: "偏爱简体中文", sourceThreadID: thread, sourceQuote: "请用简体中文")
        XCTAssertEqual(item.sourceThreadID, thread)
        XCTAssertEqual(item.sourceQuote, "请用简体中文")
        XCTAssertNotNil(GlobalMemoryStore(customURL: memoryURL).activePromptBlock())
        XCTAssertNil(memory.activePromptBlock(visible: { _ in false }))
        try memory.upsertItem(id: item.id, text: "偏爱短句", sourceThreadID: thread, sourceQuote: "请用短句")
        try memory.deleteItem(id: item.id, sourceThreadID: thread)
        XCTAssertNil(memory.activePromptBlock())
        XCTAssertEqual(memory.payload.log.map(\.kind), [.add,.update,.delete])
        XCTAssertEqual(memory.payload.log.last?.before?.sourceQuote, "请用短句")
        let key = "sk-" + String(repeating: "x", count: 20)
        let redacted = SermoGovernanceTools.redactSecrets(in: "凭证 \(key)\nAuthorization: Bearer abcd\naccess_token=1234")
        for value in [key,"abcd","1234"] { XCTAssertFalse(redacted.contains(value)) }
        XCTAssertEqual(SermoGovernanceTools.specs(emperorEnabled: false).map(\.name), ["app_diagnose"])
    }

    func testWorkspaceSearchAppendAndContainment() throws {
        let root = try directory()
        let other = try directory()
        _ = try run(root, "workspace_manage", "write_text", "目录/甲.md", ["text":"# 标题\n前文\n"])
        _ = try run(root, "workspace_manage", "append_text", "目录/甲.md", ["text":"真题 25\n后文"])
        _ = try run(root, "workspace_manage", "write_text", "乙.md", ["text":"真题 26"])
        let result = try run(root, "workspace_manage", "grep", "", ["query":#"真题 \d+"#, "regex":true, "context_lines":1]).text
        for fragment in ["甲.md", "前文", "真题 25", "后文", "乙.md", "真题 26"] { XCTAssertTrue(result.contains(fragment), fragment) }
        XCTAssertTrue(try run(root, "workspace_manage", "stat", "乙.md").text.contains("SHA-256"))
        XCTAssertTrue(try run(root, "workspace_manage", "tree", "").text.contains("甲.md"))
        XCTAssertTrue(try run(root, "workspace_manage", "read_text", "目录/甲.md").text.hasSuffix("后文"))
        XCTAssertThrowsError(try run(root, "workspace_manage", "write_text", "../outside", ["text":"a"]))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: other)
        XCTAssertThrowsError(try run(root, "workspace_manage", "write_text", "link/a", ["text":"a"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: other.appendingPathComponent("a").path))
    }

    func testJSLegacyAndExtendedOptions() throws {
        let old = try SandboxAction(call("sandbox_run_js", ["code":"return input"]))
        guard case .runJS(let code, _) = old else { return XCTFail("Unexpected legacy action") }
        XCTAssertEqual(code, "return input")
        XCTAssertEqual(old.resolvedJSOptions?.timeoutSeconds, 5)
        let extended = try SandboxAction(call("sandbox_run_js", ["code":"return fileText","input_file":"甲.md","output_file":"乙.txt","timeout_seconds":80]))
        XCTAssertEqual(extended.resolvedJSOptions?.inputFile, "甲.md")
        XCTAssertEqual(extended.resolvedJSOptions?.outputFile, "乙.txt")
        XCTAssertEqual(extended.resolvedJSOptions?.timeoutSeconds, 25)
        XCTAssertEqual(try SandboxAction(call("sandbox_run_js", ["code":"return 1","timeout_seconds":0])).resolvedJSOptions?.timeoutSeconds, 1)
    }

    func testDrivePagesAndSearchOptions() throws {
        let id = "abcde"
        XCTAssertEqual(try DriveAction(call("drive_read", ["file_id":id])), .read(fileID: id))
        XCTAssertEqual(try DriveAction(call("drive_read", ["file_id":id,"offset":-1,"limit":20])), .readPage(fileID: id, offset: 0, limit: 500))
        let body = String(repeating: "中", count: 29_999) + "末" + "👨‍👩‍👧‍👦" + String(repeating: "尾", count: 20_000)
        let first = DriveFormat.fileContent(body, name: "合订本")
        XCTAssertTrue(first.contains("offset=30000"))
        XCTAssertTrue(ToolLoop.output(first, for: "drive_read").contains("末\n</drive_file>"))
        let next = DriveFormat.fileContent(body, name: "合订本", offset: 30_000, limit: 15_000)
        XCTAssertTrue(next.contains("第 30001～45000 字 / 共 50001 字"))
        XCTAssertTrue(next.contains("<drive_file>\n👨‍👩‍👧‍👦"))
        let action = try DriveAction(call("drive_grep", ["file_id":id,"query":"考点[0-9]+","regex":true,"context_before":9000,"max_matches":90]))
        guard case .grep(_, let options) = action else { return XCTFail("Expected grep") }
        XCTAssertFalse(action.isWrite)
        XCTAssertEqual(options.before, 2000)
        XCTAssertEqual(options.maxMatches, 30)
        let hits = try LongTextReader("# 测验\n👨‍👩‍👧‍👦考点25").search(options)
        XCTAssertEqual(hits.count, 1)
        XCTAssertTrue(hits[0].contains("第 2 行 · offset=6 · 测验"))
        XCTAssertFalse(try DriveAction(call("drive_cache_to_workspace", ["file_id":id])).isWrite)
        XCTAssertThrowsError(try DriveAction(call("drive_grep", ["file_id":id,"query":"[","regex":true])))
        let access = ProjectToolAccess(project: nil, provider: .deepSeek, driveDefault: true)
        for name in ["drive_grep","drive_cache_to_workspace","document_read","workspace_manage"] { XCTAssertNoThrow(try access.require(name)) }
        XCTAssertThrowsError(try ProjectToolAccess(project: nil, provider: .deepSeek).require("drive_grep"))
    }

    func testMarkdownOutlineFullSectionsAndHeadingSearch() throws {
        let root = try directory()
        let long = String(repeating: "甲", count: 35_000)
        let section = "## 真题\n\(long)\n### 解析\n考点第45题\n"
        let body = "# 政治\n" + section + "## 下章\n末行"
        try Data(body.utf8).write(to: root.appendingPathComponent("政治.md"))
        let outline = try run(root, "document_read", "toc", "政治.md").text
        XCTAssertTrue(outline.contains("## 真题 ｜ 第 2～5 行 ｜ \(section.count) 字"))
        let whole = try run(root, "document_read", "read_section", "政治.md", ["heading":"真题"]).text
        XCTAssertEqual(ToolLoop.output(whole, for: "document_read"), section)
        XCTAssertEqual(try run(root, "document_read", "read_section", "政治.md", ["start_line":4,"line_count":2]).text, "### 解析\n考点第45题\n")
        let hit = try run(root, "document_read", "search", "政治.md", ["query":"第[0-9]+题","regex":true,"context_before":2,"context_after":0]).text
        XCTAssertTrue(hit.contains("第 5 行"))
        XCTAssertTrue(hit.contains("解析\n考点第45题"))
        XCTAssertFalse(hit.contains("下章"))
        XCTAssertFalse(LongTextReader("~~~\n# 代码\n~~~\n# 正文").outline.contains("代码"))
    }

    func testDriveIndexReuseInvalidationAndLocalEdits() async throws {
        let root = try directory()
        let cache = DriveWorkspaceCache(workspaceRoot: root)
        let local = root.appendingPathComponent("temp")
        let body = "# 第一章\n" + String(repeating: "理", count: 32_000)
        try Data(body.utf8).write(to: local)
        var file = DriveFile(id: "abcde", name: "合订本.md", mimeType: "text/markdown", modifiedTime: "time1", version: "1")
        let entry = try await cache.install(file, temporary: local)
        XCTAssertEqual(entry.characters, body.count)
        XCTAssertEqual(entry.lines, 2)
        let cached = try await cache.cached(file)
        XCTAssertEqual(cached, entry)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("云盘缓存/.drive-cache-index.json").path))
        file.modifiedTime = "time2"
        let miss = try await cache.cached(file)
        XCTAssertNil(miss)
        try Data("新版".utf8).write(to: local)
        let updated = try await cache.install(file, temporary: local)
        XCTAssertEqual(updated.relativePath, entry.relativePath)
        let contents = try await cache.text(updated)
        XCTAssertEqual(contents, "新版")
        try Data("自改".utf8).write(to: root.appendingPathComponent(updated.relativePath))
        let changed = try await cache.cached(file)
        XCTAssertNil(changed)
        let redownload = try await cache.install(file, temporary: local)
        XCTAssertNotEqual(redownload.relativePath, entry.relativePath)
        file.version = "2"
        XCTAssertFalse(redownload.matches(file))
    }

    func testSpreadsheetRowsSlideNotesAndEbookChapters() throws {
        let root = try directory()
        let sheet = XlsxSheetSpec(name: "考点", headers: ["概念"], rows: [["实践"],["认识"]])
        let workbook = try DocumentStudioCompiler.compileXLSX(XlsxWorkbookSpec(sheets: [sheet]))
        try workbook.data.write(to: root.appendingPathComponent("表.xlsx"))
        XCTAssertTrue(try run(root, "document_read", "toc", "表.xlsx").text.contains("考点"))
        let row = try run(root, "document_read", "read_sheet", "表.xlsx", ["sheet":"考点","start_row":2,"end_row":2]).text
        XCTAssertTrue(row.contains("实践"))
        XCTAssertFalse(row.contains("认识"))
        XCTAssertTrue(try run(root, "document_read", "search", "表.xlsx", ["query":"认识"]).text.contains("A3"))
        let pptx = try SimpleZipWriter.archive([
            .init(path: "ppt/slides/slide1.xml", data: Data("<sld><p><t>第一页</t></p></sld>".utf8)),
            .init(path: "ppt/notesSlides/notesSlide1.xml", data: Data("<notes><p><t>讲义备注</t></p></notes>".utf8))
        ])
        try pptx.write(to: root.appendingPathComponent("课件.pptx"))
        let slide = try run(root, "document_read", "read_pages", "课件.pptx").text
        XCTAssertTrue(slide.contains("第一页"))
        XCTAssertTrue(slide.contains("讲义备注"))
        let epub = try SimpleZipWriter.archive([
            .init(path: "META-INF/container.xml", data: Data(#"<rootfile full-path="book.opf"/>"#.utf8)),
            .init(path: "book.opf", data: Data(#"<package><manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="c"/></spine></package>"#.utf8)),
            .init(path: "c.xhtml", data: Data("<html><body><h1>第一章</h1><p>章节正文</p></body></html>".utf8))
        ])
        try epub.write(to: root.appendingPathComponent("书.epub"))
        XCTAssertTrue(try run(root, "document_read", "toc", "书.epub").text.contains("第一章"))
        XCTAssertTrue(try run(root, "document_read", "read_pages", "书.epub").text.contains("章节正文"))
    }

    func testPickerStagingKeepsOriginalAndCleansOwnedFolder() throws {
        let source = try directory().appendingPathComponent("资料.md")
        let data = Data("完整内容".utf8)
        try data.write(to: source)
        let copy = try XCTUnwrap(IncomingFile.privateCopy(of: source))
        XCTAssertNotEqual(copy, source)
        XCTAssertEqual(try Data(contentsOf: copy), data)
        IncomingFile.cleanupTempCopy(copy)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(try Data(contentsOf: source), data)
    }

    func testBackgroundRequestOnlyWhenEnabled() throws {
        let request = ChatRequest(settings: AppSettings(), messages: [ChatMessage(role: .user, content: "测试")])
        let normal = SubscriptionRequest(request: request, model: "test")
        let background = SubscriptionRequest(request: request, model: "test", cloudBackground: true)
        XCTAssertFalse(normal.store)
        XCTAssertNil(normal.background)
        XCTAssertTrue(background.store)
        XCTAssertEqual(background.background, true)
        let client = CompatibleEndpointClient(baseURL: try XCTUnwrap(URL(string: "https://example.invalid/v1")), model: "test", key: "")
        let payload = client.responsesRequest(from: request, cloudBackground: true)
        XCTAssertTrue(payload.store)
        XCTAssertEqual(payload.background, true)
    }

    func testModelChoiceAndToolPolicy() throws {
        XCTAssertEqual(TurnRouterModel.resolvedSubscriptionModel(in: [
            SubscriptionModel(slug: "gpt-6.2-sol", displayName: "Sol"),
            SubscriptionModel(slug: "gpt-6.3", displayName: "GPT 6.3")]), "gpt-6.3")
        for name in WorkspaceReaderTools.names.union(SermoGovernanceTools.names) {
            XCTAssertThrowsError(try ProjectToolAccess(project: nil, provider: .deepSeek, permissionPolicy: .chatOnly).require(name))
            XCTAssertThrowsError(try ProjectToolAccess(project: nil, provider: .deepSeek, pureRoleplay: true).require(name))
        }
    }
}
