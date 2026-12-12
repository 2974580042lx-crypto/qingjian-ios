import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Present from the requesting screen. A system picker never has to guess which
/// window is active or race the dismissal of another sheet.
@MainActor
final class DocumentPicker: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        let content: AnyView
    }
    @Published fileprivate var request: Request?
    @Published fileprivate var cameraRequest: Request?
    private var afterDismiss: (() -> Void)?
    private var mediaActive = false
    fileprivate weak var anchor: UIViewController?
    private var documentSession: DirectDocumentSession?
    private var active: Bool { mediaActive || documentSession != nil }

    private func open(onCancel: (() -> Void)?, onError: ((String) -> Void)?,
                      fullscreen: Bool = false, content: () -> AnyView) -> Bool {
        guard !active else { onError?("请先完成当前选择。"); return false }
        mediaActive = true
        afterDismiss = onCancel
        let next = Request(content: content())
        if fullscreen { cameraRequest = next } else { request = next }
        return true
    }

    private func finishMedia(_ action: (() -> Void)? = nil) {
        guard request != nil || cameraRequest != nil else { return }
        if let action { afterDismiss = action }
        request = nil
        cameraRequest = nil
    }

    fileprivate func mediaDismissed() {
        let action = afterDismiss
        afterDismiss = nil
        mediaActive = false
        action?()
    }

    @discardableResult
    func present(_ types: [UTType], asCopy: Bool = false,
                 onCancel: (() -> Void)? = nil, onError: ((String) -> Void)? = nil,
                 pick: @escaping (URL) -> Void) -> Bool {
        files(UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy),
              multiple: false, stagePickedFiles: asCopy, onCancel: onCancel, onError: onError) { urls in
            if let first = urls.first { pick(first) }
        }
    }

    @discardableResult
    func presentMany(_ types: [UTType], asCopy: Bool = false,
                     onCancel: (() -> Void)? = nil, onError: ((String) -> Void)? = nil,
                     pick: @escaping ([URL]) -> Void) -> Bool {
        files(UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: asCopy),
              multiple: true, stagePickedFiles: asCopy, onCancel: onCancel, onError: onError, pick: pick)
    }

    @discardableResult
    func presentFolder(onCancel: (() -> Void)? = nil, onError: ((String) -> Void)? = nil,
                       pick: @escaping (URL) -> Void) -> Bool {
        files(UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false),
              multiple: false, stagePickedFiles: false, onCancel: onCancel, onError: onError) { urls in
            if let first = urls.first { pick(first) }
        }
    }

    @discardableResult
    func presentExport(_ fileURL: URL, onCancel: (() -> Void)? = nil,
                       onError: ((String) -> Void)? = nil, onSaved: ((URL) -> Void)? = nil) -> Bool {
        files(UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true),
              multiple: false, stagePickedFiles: false, onCancel: onCancel, onError: onError) { urls in
            if let first = urls.first { onSaved?(first) }
        }
    }

    private func files(_ controller: UIDocumentPickerViewController, multiple: Bool,
                       stagePickedFiles: Bool,
                       onCancel: (() -> Void)?, onError: ((String) -> Void)?,
                       pick: @escaping ([URL]) -> Void) -> Bool {
        guard !active else { onError?("请先完成当前选择。"); return false }
        controller.allowsMultipleSelection = multiple
        controller.shouldShowFileExtensions = true
        let session = DirectDocumentSession(stage: stagePickedFiles) { [weak self] outcome in
            self?.documentSession = nil
            switch outcome {
            case .cancelled: onCancel?()
            case .selected(let urls, let failures):
                if !failures.isEmpty {
                    if let onError { onError(failures.joined(separator: "\n")) }
                    else if urls.isEmpty { onCancel?() }
                }
                if !urls.isEmpty { pick(urls) }
            }
        }
        documentSession = session
        controller.delegate = session
        Task { @MainActor in
            // The attachment menu may still be leaving this hierarchy. Never
            // present over another sheet, or search for a global key window.
            for attempt in 0...20 {
                guard documentSession === session else { return }
                if let host = readyAnchor {
                    host.present(controller, animated: true) {
                        #if DEBUG && targetEnvironment(simulator)
                        Self.simulateLateSelectionIfRequested(controller)
                        #endif
                    }
                    controller.presentationController?.delegate = session
                    if controller.presentingViewController != nil { return }
                }
                if attempt < 20 { try? await Task.sleep(for: .milliseconds(40)) }
            }
            session.presentationFailed()
        }
        return true
    }

    private var readyAnchor: UIViewController? {
        guard let anchor, anchor.viewIfLoaded?.window != nil else { return nil }
        var owner: UIViewController? = anchor
        while let current = owner {
            guard !current.isBeingDismissed, !current.isBeingPresented,
                  current.presentedViewController == nil, current.transitionCoordinator == nil else { return nil }
            owner = current.parent
        }
        return anchor
    }

    #if DEBUG && targetEnvironment(simulator)
    // Exercise the real picker, its weak delegate and the composer with the
    // dismissal-first ordering, independent of the simulator's Files contents.
    private static func simulateLateSelectionIfRequested(_ controller: UIDocumentPickerViewController) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--ui-preview"), args.contains("--preview-late-document") else { return }
        controller.dismiss(animated: true) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let file = folder.appendingPathComponent("LateSelection.txt")
            defer { try? FileManager.default.removeItem(at: folder) }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data("Sermo attachment".utf8).write(to: file)
            let missing = folder.appendingPathComponent("Missing.txt")
            controller.delegate?.documentPicker?(controller, didPickDocumentsAt: [file, missing])
            controller.delegate?.documentPickerWasCancelled?(controller)
        }
    }
    #endif

    @discardableResult
    func photos(limit: Int, onError: @escaping (String) -> Void,
                picked: @escaping ([PHPickerResult]) -> Void) -> Bool {
        open(onCancel: { picked([]) }, onError: onError) {
            AnyView(ChatPhotoLibrarySheet(limit: limit) { [weak self] results in
                self?.finishMedia { picked(results) }
            }.ignoresSafeArea())
        }
    }

    func camera(onError: @escaping (String) -> Void, picked: @escaping (UIImage) -> Void) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
            onError("当前设备没有可用相机，请选择照片。")
            return
        }
        _ = open(onCancel: nil, onError: onError, fullscreen: true) {
            AnyView(CameraSheet { [weak self] image in
                if let image { self?.finishMedia { picked(image) } } else { self?.finishMedia() }
            }.ignoresSafeArea())
        }
    }
}

private struct DocumentPickerAnchor: UIViewControllerRepresentable {
    let picker: DocumentPicker

    func makeUIViewController(context: Context) -> UIViewController {
        let host = UIViewController()
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        picker.anchor = host
        return host
    }

    func updateUIViewController(_ host: UIViewController, context: Context) {
        picker.anchor = host
    }
}

/// UIKit can remove the presenting relationship before it delivers URLs.
/// A sheet binding, view disappearance or a dismissal timer is not a result.
@MainActor
private final class DirectDocumentSession: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    enum Outcome {
        case cancelled
        case selected([URL], failures: [String])
    }

    private let stage: Bool
    private var completion: ((Outcome) -> Void)?

    init(stage: Bool, completion: @escaping (Outcome) -> Void) {
        self.stage = stage
        self.completion = completion
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let completion else { return }
        self.completion = nil
        var files: [URL] = []
        var failures: [String] = []
        if urls.isEmpty { failures.append("没有收到所选文件，请在「文件」中确认已下载后重试。") }
        for url in urls {
            do { files.append(stage ? try IncomingFile.stagePickerCopy(of: url) : url) }
            catch { failures.append("无法暂存「\(url.lastPathComponent)」：\(error.localizedDescription)") }
        }
        deliver(.selected(files, failures: failures), after: controller, to: completion)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard let completion else { return }
        self.completion = nil
        deliver(.cancelled, after: controller, to: completion)
    }

    // A swipe may not send documentPickerWasCancelled. Don't consume the
    // result just because the presentation ended: while the controller is
    // alive it can still call the selection delegate.
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        Task { @MainActor [weak self, weak controller = presentationController.presentedViewController] in
            while controller != nil {
                guard self?.completion != nil else { return }
                try? await Task.sleep(for: .milliseconds(40))
            }
            guard let completion = self?.completion else { return }
            self?.completion = nil
            completion(.cancelled)
        }
    }

    func presentationFailed() {
        guard let completion else { return }
        self.completion = nil
        completion(.selected([], failures: ["当前页面未能打开文件选择器，请稍后重试。"]))
    }

    private func deliver(_ result: Outcome, after controller: UIViewController, to action: @escaping (Outcome) -> Void) {
        Task { @MainActor in
            // UIKit owns dismissal. Only defer delivery of an already captured
            // result, never wait for a second dismiss(completion:) callback.
            for _ in 0..<20 {
                guard controller.presentingViewController != nil else { break }
                try? await Task.sleep(for: .milliseconds(40))
            }
            action(result)
        }
    }
}

private struct CameraSheet: UIViewControllerRepresentable {
    let selected: (UIImage?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(selected: selected) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.mediaTypes = ["public.image"]
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let selected: (UIImage?) -> Void
        init(selected: @escaping (UIImage?) -> Void) { self.selected = selected }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { selected(nil) }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            selected(info[.originalImage] as? UIImage)
        }
    }
}

private struct SystemPickerModifier: ViewModifier {
    @ObservedObject var picker: DocumentPicker
    func body(content: Content) -> some View {
        content
            .background { DocumentPickerAnchor(picker: picker).frame(width: 0, height: 0).allowsHitTesting(false) }
            .sheet(item: $picker.request, onDismiss: picker.mediaDismissed) { $0.content }
            .fullScreenCover(item: $picker.cameraRequest, onDismiss: picker.mediaDismissed) { $0.content }
    }
}

extension View {
    func systemPickerHost(_ picker: DocumentPicker) -> some View { modifier(SystemPickerModifier(picker: picker)) }
}
