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
    private var active = false
    private var awaitingPresentation: UUID?

    private func open(onCancel: (() -> Void)?, onError: ((String) -> Void)?,
                      fullscreen: Bool = false, content: () -> AnyView) -> Bool {
        guard !active else { onError?("请先完成当前选择。"); return false }
        active = true
        afterDismiss = onCancel
        let next = Request(content: content())
        if fullscreen { cameraRequest = next } else { request = next }
        return true
    }

    private func finish(_ action: (() -> Void)? = nil) {
        guard request != nil || cameraRequest != nil else { return }
        if let action { afterDismiss = action }
        request = nil
        cameraRequest = nil
    }

    fileprivate func dismissed() {
        awaitingPresentation = nil
        let action = afterDismiss
        afterDismiss = nil
        active = false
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
        let shown = open(onCancel: onCancel, onError: onError) {
            controller.allowsMultipleSelection = multiple
            controller.shouldShowFileExtensions = true
            return AnyView(FileSheet(controller: controller) { [weak self] urls in
                guard let self else { return }
                guard !urls.isEmpty else { self.finish(); return }
                guard stagePickedFiles else { self.finish { pick(urls) }; return }

                // Retain grants and start copying before the delegate returns. Present
                // the result only after SwiftUI has dismissed the picker.
                let grants = urls.filter { $0.startAccessingSecurityScopedResource() }
                let staging = Task.detached(priority: .userInitiated) {
                    defer { grants.forEach { $0.stopAccessingSecurityScopedResource() } }
                    var copies: [URL] = []
                    var failed: [String] = []
                    for url in urls {
                        if let copy = IncomingFile.privateCopy(of: url) { copies.append(copy) }
                        else { failed.append(url.lastPathComponent) }
                    }
                    return (copies, failed)
                }
                self.finish {
                    Task { @MainActor in
                        let (copies, failed) = await staging.value
                        if !failed.isEmpty {
                            onError?("以下文件未能暂存，请确认已下载并检查可用空间。\n" + failed.joined(separator: "\n"))
                        }
                        if !copies.isEmpty { pick(copies) }
                        else if onError == nil { onCancel?() }
                    }
                }
            }.ignoresSafeArea())
        }
        guard shown, let id = request?.id else { return false }
        awaitingPresentation = id
        // Only handles an absent host. Once onAppear fires, no deadline can
        // dismiss a picker, infer cancellation, or race the delegate.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard let self, self.awaitingPresentation == id, self.request?.id == id else { return }
            self.awaitingPresentation = nil
            self.request = nil
            self.afterDismiss = nil
            self.active = false
            if let onError { onError("当前窗口未能显示文件选择器，请重试。") } else { onCancel?() }
        }
        return true
    }

    fileprivate func appeared(_ id: UUID) {
        if awaitingPresentation == id { awaitingPresentation = nil }
    }

    @discardableResult
    func photos(limit: Int, onError: @escaping (String) -> Void,
                picked: @escaping ([PHPickerResult]) -> Void) -> Bool {
        open(onCancel: { picked([]) }, onError: onError) {
            AnyView(ChatPhotoLibrarySheet(limit: limit) { [weak self] results in
                self?.finish { picked(results) }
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
                if let image { self?.finish { picked(image) } } else { self?.finish() }
            }.ignoresSafeArea())
        }
    }
}

private struct FileSheet: UIViewControllerRepresentable {
    let controller: UIDocumentPickerViewController
    let selected: ([URL]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(selected: selected) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
        private var selected: (([URL]) -> Void)?
        init(selected: @escaping ([URL]) -> Void) { self.selected = selected }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            let callback = selected
            selected = nil
            callback?(urls)
        }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            documentPicker(controller, didPickDocumentsAt: [])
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
            .sheet(item: $picker.request, onDismiss: picker.dismissed) { request in
                request.content.onAppear { picker.appeared(request.id) }
            }
            .fullScreenCover(item: $picker.cameraRequest, onDismiss: picker.dismissed) { $0.content }
    }
}

extension View {
    func systemPickerHost(_ picker: DocumentPicker) -> some View { modifier(SystemPickerModifier(picker: picker)) }
}
