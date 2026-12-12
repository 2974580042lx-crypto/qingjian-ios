import Combine
import Foundation
import UniformTypeIdentifiers

/// SwiftUI sets isPresented to false *before* onCompletion or onCancellation.
/// Keep the request alive independently, and consume exactly one terminal event.
@MainActor
final class DocumentImportSession: ObservableObject {
    @Published var isPresented = false
    private(set) var types: [UTType] = [.data]
    private(set) var multiple = false
    private var stageFiles = false
    private var staging = false
    private var completion: (([URL], [String]) -> Void)?
    var active: Bool { completion != nil || staging }

    @discardableResult
    func open(_ types: [UTType], multiple: Bool, asCopy: Bool,
              onCancel: (() -> Void)?, onError: ((String) -> Void)?,
              pick: @escaping ([URL]) -> Void) -> Bool {
        guard !active else { onError?("请先完成当前选择。"); return false }
        self.types = types
        self.multiple = multiple
        stageFiles = asCopy
        completion = { files, failures in
            if !failures.isEmpty { onError?(failures.joined(separator: "\n")) }
            if !files.isEmpty { pick(files) }
            else if failures.isEmpty || onError == nil { onCancel?() }
        }
        isPresented = true
        return true
    }

    func cancel() {
        guard let finish = takeCompletion() else { return }
        finish([], [])
    }

    func receive(_ result: Result<[URL], Error>) {
        guard let finish = takeCompletion() else { return }
        switch result {
        case .failure(let error):
            finish([], ["未能打开所选文件：\(error.localizedDescription)"])
        case .success(let urls):
            guard !urls.isEmpty else {
                finish([], ["没有收到所选文件，请在「文件」中确认已下载后重试。"])
                return
            }
            // Folder selection returns the original URL for bookmarking.
            guard stageFiles else { finish(urls, []); return }
            staging = true
            let grants = urls.filter { $0.startAccessingSecurityScopedResource() }
            Task { @MainActor in
                let (files, failures) = await Task.detached(priority: .userInitiated) {
                    defer { grants.forEach { $0.stopAccessingSecurityScopedResource() } }
                    var files: [URL] = []
                    var failures: [String] = []
                    for url in urls {
                        do { files.append(try IncomingFile.copySelection(of: url)) }
                        catch { failures.append("无法暂存「\(url.lastPathComponent)」：\(error.localizedDescription)") }
                    }
                    return (files, failures)
                }.value
                staging = false
                finish(files, failures)
            }
        }
    }

    private func takeCompletion() -> (([URL], [String]) -> Void)? {
        guard let finish = completion else { return nil }
        completion = nil
        isPresented = false
        return finish
    }
}
