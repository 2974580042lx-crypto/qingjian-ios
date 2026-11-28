import Foundation

// 1.48: one file from the web to a temporary place, with progress and a size limit, from
// public addresses only (redirects included). The caller moves it where it belongs.

enum DownloadError: LocalizedError {
    case tooLarge(Int64)
    var errorDescription: String? {
        switch self {
        case .tooLarge(let limit): return "文件超过 \(SermoFiles.sizeText(limit)) 的上限，没有下载。"
        }
    }
}

final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    struct Downloaded: Sendable {
        let file: URL
        let suggestedName: String?
        let mimeType: String?
        let bytes: Int64
    }

    static let defaultLimit: Int64 = 500 * 1_048_576

    private let limit: Int64
    private let progress: @Sendable (Int64, Int64?) -> Void
    private let redirects: PublicRedirectsOnly
    private let resolver: PublicWebAddress.Resolver
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Downloaded, Error>?
    private var staged: Downloaded?
    private var failure: Error?

    init(limit: Int64 = FileDownloader.defaultLimit,
         resolver: @escaping PublicWebAddress.Resolver = PublicWebAddress.resolve,
         progress: @escaping @Sendable (Int64, Int64?) -> Void = { _, _ in }) {
        self.limit = limit
        self.progress = progress
        self.resolver = resolver
        self.redirects = PublicRedirectsOnly(resolver: resolver)
        super.init()
    }

    func download(_ request: URLRequest) async throws -> Downloaded {
        guard let url = request.url, WebText.isFetchable(url) else { throw WebPageError.notAllowed }
        try await PublicWebAddress.validate(url, resolver: resolver)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60 * 30
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Downloaded, Error>) in
                lock.lock()
                self.continuation = continuation
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        if totalBytesWritten > limit || (expected ?? 0) > limit {
            lock.lock()
            failure = DownloadError.tooLarge(limit)
            lock.unlock()
            downloadTask.cancel()
            return
        }
        progress(totalBytesWritten, expected)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // The system removes `location` as soon as this returns: it is moved somewhere of ours now.
        var outcome: Downloaded?
        var problem: Error?
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            problem = WebPageError.http(http.statusCode)
        } else {
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("SermoDownload-\(UUID().uuidString)")
            do {
                try FileManager.default.moveItem(at: location, to: target)
                let bytes = SermoFiles.size(of: target)
                if bytes > limit {
                    try? FileManager.default.removeItem(at: target)
                    problem = DownloadError.tooLarge(limit)
                } else {
                    outcome = Downloaded(file: target, suggestedName: downloadTask.response?.suggestedFilename,
                                         mimeType: downloadTask.response?.mimeType, bytes: bytes)
                }
            } catch {
                problem = error
            }
        }
        lock.lock()
        if let problem { failure = problem }
        staged = outcome
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let waiting = continuation
        continuation = nil
        let outcome = staged
        let problem = failure
        lock.unlock()
        guard let waiting else { return }
        if let problem {
            if let outcome { try? FileManager.default.removeItem(at: outcome.file) }
            waiting.resume(throwing: problem)
        } else if let error {
            waiting.resume(throwing: WebPageError.from(error))
        } else if let outcome {
            waiting.resume(returning: outcome)
        } else {
            waiting.resume(throwing: WebPageError.empty)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        redirects.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: request,
                             completionHandler: completionHandler)
    }
}
