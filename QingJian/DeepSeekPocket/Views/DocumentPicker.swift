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
    fileprivate let importer = DocumentImportSession()
    private var exportSession: ExportSession?
    private var active: Bool { mediaActive || importer.active || exportSession != nil }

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
        guard !active else { onError?("请先完成当前选择。"); return false }
        return importer.open(types, multiple: false, asCopy: asCopy, onCancel: onCancel, onError: onError) { urls in
            if let first = urls.first { pick(first) }
        }
    }

    @discardableResult
    func presentMany(_ types: [UTType], asCopy: Bool = false,
                     onCancel: (() -> Void)? = nil, onError: ((String) -> Void)? = nil,
                     pick: @escaping ([URL]) -> Void) -> Bool {
        guard !active else { onError?("请先完成当前选择。"); return false }
        let opened = importer.open(types, multiple: true, asCopy: asCopy, onCancel: onCancel, onError: onError, pick: pick)
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if opened, args.contains("--ui-preview"), args.contains("--preview-late-document") {
            // Simulate the documented fileImporter callback order with a real
            // file and a missing sibling. The normal UI test uses the system dialog.
            importer.isPresented = false
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let file = folder.appendingPathComponent("LateSelection.txt")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Data("Sermo attachment".utf8).write(to: file)
            importer.receive(.success([file, folder.appendingPathComponent("Missing.txt")]))
            importer.cancel()
        }
        #endif
        return opened
    }

    @discardableResult
    func presentFolder(onCancel: (() -> Void)? = nil, onError: ((String) -> Void)? = nil,
                       pick: @escaping (URL) -> Void) -> Bool {
        present([.folder], onCancel: onCancel, onError: onError, pick: pick)
    }

    @discardableResult
    func presentExport(_ fileURL: URL, onCancel: (() -> Void)? = nil,
                       onError: ((String) -> Void)? = nil, onSaved: ((URL) -> Void)? = nil) -> Bool {
        guard !active else { onError?("请先完成当前选择。"); return false }
        let controller = UIDocumentPickerViewController(forExporting: [fileURL], asCopy: true)
        controller.shouldShowFileExtensions = true
        let session = ExportSession { [weak self] result in
            self?.exportSession = nil
            switch result {
            case .success(let url): if let url { onSaved?(url) } else { onCancel?() }
            case .failure(let error):
                if let onError { onError(error.localizedDescription) } else { onCancel?() }
            }
        }
        exportSession = session
        controller.delegate = session
        Task { @MainActor in
            // Wait for the requesting sheet, without guessing a key window.
            for attempt in 0...20 {
                guard exportSession === session else { return }
                if let host = anchor, host.viewIfLoaded?.window != nil,
                   host.presentedViewController == nil, !host.isBeingDismissed, !host.isBeingPresented {
                    host.present(controller, animated: true) { session.appeared = true }
                    controller.presentationController?.delegate = session
                    // Remote pickers may attach asynchronously. Never retry a
                    // submitted presentation or time out a visible controller.
                    try? await Task.sleep(for: .seconds(8))
                    guard exportSession === session, !session.appeared,
                          controller.presentingViewController == nil, controller.viewIfLoaded?.window == nil else { return }
                    break
                }
                if attempt < 20 { try? await Task.sleep(for: .milliseconds(40)) }
            }
            session.finish(.failure(ImportFailure("当前页面未能打开文件保存窗口，请稍后重试。")))
        }
        return true
    }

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

@MainActor
private final class ExportSession: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    var appeared = false
    private var completion: ((Result<URL?, Error>) -> Void)?

    init(completion: @escaping (Result<URL?, Error>) -> Void) { self.completion = completion }

    func finish(_ result: Result<URL?, Error>) {
        let callback = completion
        completion = nil
        callback?(result)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first else {
            finish(.failure(ImportFailure("没有收到保存位置，请在「文件」中检查后重试。")))
            return
        }
        finish(.success(url))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(.success(nil)) }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish(.success(nil)) }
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
    @ObservedObject var importer: DocumentImportSession
    func body(content: Content) -> some View {
        content
            .background { DocumentPickerAnchor(picker: picker).frame(width: 0, height: 0).allowsHitTesting(false) }
            .fileImporter(isPresented: $importer.isPresented, allowedContentTypes: importer.types,
                          allowsMultipleSelection: importer.multiple,
                          onCompletion: importer.receive, onCancellation: importer.cancel)
            .sheet(item: $picker.request, onDismiss: picker.mediaDismissed) { $0.content }
            .fullScreenCover(item: $picker.cameraRequest, onDismiss: picker.mediaDismissed) { $0.content }
    }
}

extension View {
    func systemPickerHost(_ picker: DocumentPicker) -> some View { modifier(SystemPickerModifier(picker: picker, importer: picker.importer)) }
}
