import Foundation
import XCTest
import UniformTypeIdentifiers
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
        let result = try await DocumentTextImporter.load(source, workspaceRoot: root)
        let path = "导入附件/" + source.lastPathComponent
        let copy = root.appendingPathComponent(path)
        defer { try? FileManager.default.removeItem(at: copy) }
        XCTAssertTrue(result.text.contains(path))
        XCTAssertTrue(result.text.contains("5 字节"))
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        do {
            _ = try await DocumentTextImporter.load(source, maxCharacters: ChatProject.documentCharacterLimit + 1, workspaceRoot: root)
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
        let key = ["sk", ""].joined(separator: "-") + String(repeating: "x", count: 20)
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
        XCTAssertTrue(whole.contains("next_offset=12000"))
        let pages = try [0, 12_000, 24_000].map { offset in
            let result = try run(root, "document_read", "read_section", "政治.md", ["heading":"真题","offset":offset]).text
            XCTAssertLessThanOrEqual(result.count, 28_000)
            return String(result.drop(while: { $0 != "\n" }).dropFirst())
        }
        XCTAssertEqual(pages.joined(), section)
        XCTAssertLessThanOrEqual(ToolLoop.output(section, for: "document_read").count, 32_000)
        XCTAssertEqual(try run(root, "document_read", "read_section", "政治.md", ["start_line":4,"line_count":2]).text.components(separatedBy: "\n").dropFirst().joined(separator: "\n"), "### 解析\n考点第45题\n")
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

    func testDocumentPickerAcceptsRegularFilesAndExcludesFolders() {
        let types = DocumentTextImporter.allowedContentTypes
        for type in [UTType.plainText, .pdf, .zip, .jpeg, .data] {
            XCTAssertTrue(types.contains { type.conforms(to: $0) }, "\(type)")
        }
        XCTAssertFalse(types.contains { UTType.folder.conforms(to: $0) })
        XCTAssertFalse(types.contains { UTType.package.conforms(to: $0) })
    }

    @MainActor func testImporterDeliversOnceAfterBindingClearsAndDuringStaging() async throws {
        let root = try directory()
        let source = root.appendingPathComponent("原件.txt")
        try Data("附件正文".utf8).write(to: source)
        let session = DocumentImportSession()
        let done = expectation(description: "Delivered a private copy")
        var copies: [URL] = []
        var problems: [String] = []
        var cancellations = 0
        XCTAssertTrue(session.open([.data], multiple: true, asCopy: true,
                                   onCancel: { cancellations += 1 }, onError: { problems.append($0) }) { urls in
            copies += urls
            done.fulfill()
        })
        defer { copies.forEach { IncomingFile.cleanupTempCopy($0) } }
        session.isPresented = false
        XCTAssertTrue(session.active)
        session.receive(.success([source, root.appendingPathComponent("missing.txt")]))
        session.cancel()
        session.receive(.success([source]))
        await fulfillment(of: [done], timeout: 8)
        XCTAssertFalse(session.active)
        XCTAssertEqual(cancellations, 0)
        XCTAssertEqual(problems.count, 1)
        XCTAssertTrue(problems.first?.contains("missing.txt") == true)
        XCTAssertEqual(copies.count, 1)
        let staged = try XCTUnwrap(copies.first)
        XCTAssertEqual(staged.lastPathComponent, source.lastPathComponent)
        XCTAssertNotEqual(staged, source)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        try FileManager.default.removeItem(at: source)
        let imported = try await DocumentTextImporter.load(staged, workspaceRoot: root)
        XCTAssertTrue(imported.text.contains("附件正文"))
    }

    @MainActor func testImporterDistinguishesCancellationFromEmptyAndFailedResults() {
        let session = DocumentImportSession()
        var errors = [String]()
        var cancellations = 0
        for index in 0..<3 {
            XCTAssertTrue(session.open([.data], multiple: false, asCopy: true,
                                       onCancel: { cancellations += 1 }, onError: { errors.append($0) }) { _ in
                XCTFail("Unexpected selection")
            })
            session.isPresented = false
            if index == 0 { session.cancel() }
            if index == 1 { session.receive(.success([])) }
            if index == 2 { session.receive(.failure(ImportFailure("provider failed"))) }
            XCTAssertFalse(session.active)
        }
        XCTAssertEqual(cancellations, 1)
        XCTAssertEqual(errors.count, 2)
        XCTAssertTrue(errors.last?.contains("provider failed") == true)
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

    func testPrivateWorkspaceAndBinaryAppend() async throws {
        let root = try directory(), a = UUID(), b = UUID()
        func open(_ project: UUID, active: UUID, locked: Bool = false) throws -> URL {
            try SermoFiles.workspace(projectID: project, lockedProjectIDs: [a], activeProjectID: active,
                                     inaccessible: locked, support: root)
        }
        XCTAssertThrowsError(try open(a, active: b))
        XCTAssertThrowsError(try open(a, active: a, locked: true))
        let privateRoot = try open(a, active: a)
        let other = try open(b, active: b)
        let file = root.appendingPathComponent("secret.txt")
        try Data("private".utf8).write(to: file)
        _ = try await DocumentTextImporter.load(file, workspaceRoot: privateRoot)
        XCTAssertFalse(try run(other, "workspace_manage", "tree", "").text.contains("secret"))
        XCTAssertThrowsError(try run(other, "workspace_manage", "read_text", "导入附件/secret.txt"))
        XCTAssertTrue(try run(privateRoot, "workspace_manage", "read_text", "导入附件/secret.txt").text.hasSuffix("private"))
        for ext in ["PDF","zip","cbz","docx","xlsx","pptx","epub","png","jpeg","sqlite","db","bin","ipa","txt"] {
            let data = ext == "txt" ? Data([65,0,66]) : Data("test".utf8)
            let file = other.appendingPathComponent("a." + ext)
            try data.write(to: file)
            XCTAssertThrowsError(try run(other, "workspace_manage", "append_text", file.lastPathComponent, ["text":"bad"]))
            XCTAssertEqual(try Data(contentsOf: file), data)
        }
    }

    func testDeliverableOwnershipAndUnclippedSource() throws {
        let store = ProjectDeliverableStore(rootDirectory: try directory())
        let owner = UUID(), project = UUID()
        for pid: UUID? in [project, nil] {
            let body = String(repeating: "字", count: 35_000) + "末尾"
            let item = try store.saveDeliverable(projectID: pid, threadID: owner, messageID: UUID(), title: "草稿",
                format: .md, data: Data(body.utf8), sourcePreview: body, summary: "")
            let read = try call("document_read_deliverable", ["deliverable_id":item.id.uuidString,"offset":35_000])
            let valid = try DocumentStudioTools.execute(read, projectID: pid, threadID: pid == nil ? owner : UUID(), messageID: UUID(), store: store)
            XCTAssertTrue(valid.output.hasSuffix("末尾"))
            let other: UUID? = pid == nil ? nil : UUID()
            XCTAssertThrowsError(try DocumentStudioTools.execute(read, projectID: other, threadID: UUID(), messageID: UUID(), store: store))
            XCTAssertThrowsError(try store.saveDeliverable(projectID: other, threadID: UUID(), messageID: UUID(), title: "草稿",
                format: .md, data: Data([1]), sourcePreview: "x", summary: "", baseDeliverableID: item.id))
        }
    }

    func testFileParameterBoundariesAndRemotePagination() throws {
        for value in [1e100, -1e99, 0, 2.5, 1_000_001] {
            XCTAssertThrowsError(try FileAction(call("comic_epub", ["url":"https://www.webtoons.com/en/test/list?title_no=123","from":value])))
        }
        XCTAssertThrowsError(try FileAction(call("file_download", ["url":"https://example.com/" + String(repeating: "a", count: 8300)])))
        let root = try directory()
        let text = String(repeating: "汉", count: 28_000) + "👨‍👩‍👧‍👦尾"
        for tool in ["web_read", "github_read"] {
            let page = try ReaderPage.remote(text, call: call(tool, ["limit":99999,"save_to_workspace":true]), name: "example", root: root)
            XCTAssertTrue(page.contains("total_chars=28002"))
            XCTAssertTrue(page.contains("next_offset=28000"))
            let tail = try ReaderPage.remote(text, call: call(tool, ["offset":28000]), name: "example", root: root)
            XCTAssertTrue(tail.hasSuffix("👨‍👩‍👧‍👦尾"))
            let folder = tool == "web_read" ? "网页缓存" : "GitHub缓存"
            XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(folder + "/example.txt"), encoding: .utf8), text)
        }
    }

    func testBackupGlobalMemoryAndOldFormat() throws {
        let thread = ChatThread(title: "会话")
        let snapshot = AppSnapshot(settings: AppSettings(), threads: [thread], activeThreadID: thread.id)
        var payload = UnifiedBackupPayload(snapshot: snapshot, learning: StudyMemoryArchive(version: 1, rows: []), images: [])
        XCTAssertNil(try UnifiedBackupCodec.decode(UnifiedBackupCodec.encode(payload)).globalMemory)
        let before = try UnifiedBackupCodec.contentFingerprint(of: payload)
        payload.globalMemory = GlobalMemoryPayload(items: [ProjectMemoryItem(text: "简洁回答", sourceThreadID: thread.id)])
        let result = try UnifiedBackupCodec.decode(UnifiedBackupCodec.encode(payload))
        XCTAssertEqual(result.globalMemory?.items.first?.text, "简洁回答")
        XCTAssertEqual(result.globalMemory?.items.first?.sourceThreadID, thread.id)
        XCTAssertNotEqual(try UnifiedBackupCodec.contentFingerprint(of: payload), before)
    }

    func testBoundedRecoveryAndBackgroundRefusal() throws {
        let file = try directory().appendingPathComponent("pending.json")
        let now = Date()
        var state = ToolRoundState(remainingRounds: 3, expected: .pdf)
        state.record(try call("web_read", [:]), result: String(repeating: "x", count: 100_000), key: "3:test")
        state.steer("补上页码")
        let pending = PendingBackgroundResponse(responseID: "id", provider: .chatGPT, threadID: UUID(), messageID: UUID(),
            subscriptionModel: "model", createdAt: now, endpointFingerprint: "test", roundState: state)
        XCTAssertTrue(PendingBackgroundResponseStore.save(pending, to: file))
        XCTAssertEqual(PendingBackgroundResponseStore.load(from: file)?.roundState, state)
        XCTAssertLessThan(try Data(contentsOf: file).count, 3000)
        XCTAssertFalse(pending.isCurrent(fingerprint: "other"))
        XCTAssertFalse(pending.isCurrent(fingerprint: "test", now: now.addingTimeInterval(3601)))
        XCTAssertFalse(BackgroundExecutionSettings.refusesStorage("invalid max_output_tokens"))
        XCTAssertFalse(BackgroundExecutionSettings.refusesStorage("restore failed"))
        XCTAssertTrue(BackgroundExecutionSettings.refusesStorage("unsupported parameter: store"))
        XCTAssertTrue(BackgroundExecutionSettings.refusesStorage("Zero data retention is required"))
        XCTAssertEqual(
            SubscriptionError.response(Data(#"{"detail":"Store must be set to false"}"#.utf8), status: 400),
            .service("background_unsupported", 400)
        )
        XCTAssertEqual(
            SubscriptionError.response(Data(#"{"error":{"code":"invalid_value","message":"Your organization must be verified to generate reasoning summaries"}}"#.utf8), status: 400),
            .service("summary_unsupported", 400)
        )
        let custom400 = SubscriptionError.response(Data(#"{"error":{"code":"bad_param","message":"Custom rejection detail"}}"#.utf8), status: 400)
        XCTAssertTrue(custom400.localizedDescription.contains("Custom rejection detail"))
        XCTAssertTrue(ChatMessage(role: .assistant, reasoning: "思考", state: .failed).canResume)
        XCTAssertTrue(ChatMessage(role: .assistant, finishReason: "length").canResume)
    }

    func testSparseWorkbookRelationshipOrderAndInlineBudget() throws {
        let zip = try SimpleZipWriter.archive([
            .init(path: "xl/workbook.xml", data: Data(#"<workbook xmlns:r="rel"><sheet name="乙" r:id="r2"/><sheet name="甲" r:id="r1"/></workbook>"#.utf8)),
            .init(path: "xl/_rels/workbook.xml.rels", data: Data(#"<Relationships><Relationship Id="r1" Target="worksheets/sheet1.xml"/><Relationship Id="r2" Target="/xl/worksheets/sheet2.xml"/></Relationships>"#.utf8)),
            .init(path: "xl/worksheets/sheet1.xml", data: Data(#"<sheet><row><c r="A1"><v>甲</v></c></row></sheet>"#.utf8)),
            .init(path: "xl/worksheets/sheet2.xml", data: Data(#"<sheet><row><c r="A1"><v>A</v></c><c r="C1"><v>C</v></c></row></sheet>"#.utf8))
        ])
        let body = try OfficeAndDocumentExtractor.extractXLSX(zip)
        XCTAssertTrue(body.hasPrefix("## 乙\nA\t\tC"))
        let doc = PendingDocument(name: "a.md", fileExtension: "md", text: String(repeating: "甲", count: 100_000) + "导入附件/a.md")
        let encoded = PendingDocumentCodec.encode(userText: "总结一下", documents: Array(repeating: doc, count: 5))
        XCTAssertLessThan(encoded.count, 250_000)
        let docs = PendingDocumentCodec.decode(encoded).attachments
        XCTAssertEqual(docs.count, 5)
        XCTAssertTrue(docs.allSatisfy { $0.text.hasSuffix("导入附件/a.md") })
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
