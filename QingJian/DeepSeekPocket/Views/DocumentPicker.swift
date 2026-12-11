import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Documents own a UIKit delegate until selection or cancellation. Photos and camera
/// retain the SwiftUI presentation flow and invoke callbacks after dismissal.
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
    private var activeDocumentSession: DirectDocumentSession?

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
        guard !active else { onError?("请先完成当前选择。"); return false }
        active = true
        controller.allowsMultipleSelection = multiple
        controller.shouldShowFileExtensions = true
        let session = DirectDocumentSession(stage: stagePickedFiles) { [weak self] picker, urls in
            self?.activeDocumentSession = nil
            self?.active = false
            Task { @MainActor in
                for _ in 0..<12 {
                    if picker?.presentingViewController == nil { break }
                    try? await Task.sleep(for: .milliseconds(35))
                }
                if urls.isEmpty { onCancel?() } else { pick(urls) }
            }
        }
        activeDocumentSession = session
        controller.delegate = session
        Task { @MainActor [weak self] in
            for attempt in 0...15 {
                guard self?.activeDocumentSession === session else { return }
                if let presenter = Self.topPresenter() {
                    presenter.present(controller, animated: true)
                    controller.presentationController?.delegate = session
                    return
                }
                if attempt < 15 { try? await Task.sleep(for: .milliseconds(40)) }
            }
            self?.activeDocumentSession = nil
            self?.active = false
            if let onError { onError("当前窗口尚未就绪，请重试。") } else { onCancel?() }
        }
        return true
    }

    private static func topPresenter() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard var top = scenes.first(where: { $0.activationState == .foregroundActive && $0.keyWindow != nil })?.keyWindow?.rootViewController else { return nil }
        while let next = top.presentedViewController {
            guard !top.isBeingDismissed, !next.isBeingDismissed else { return nil }
            top = next
        }
        guard !top.isBeingDismissed, !top.isBeingPresented, top.viewIfLoaded?.window != nil else { return nil }
        return top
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

@MainActor
private final class DirectDocumentSession: NSObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    private var completed = false
    private let stage: Bool
    private let finish: (UIViewController?, [URL]) -> Void

    init(stage: Bool, finish: @escaping (UIViewController?, [URL]) -> Void) {
        self.stage = stage
        self.finish = finish
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard !completed else { return }
        completed = true
        let staged = stage ? urls.map { IncomingFile.privateCopy(of: $0) ?? $0 } : urls
        finish(controller, staged)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        documentPicker(controller, didPickDocumentsAt: [])
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        // UIKit may send its dismissal notification before the selection delegate.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            guard !completed else { return }
            completed = true
            finish(nil, [])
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
            .sheet(item: $picker.request, onDismiss: picker.dismissed) { $0.content }
            .fullScreenCover(item: $picker.cameraRequest, onDismiss: picker.dismissed) { $0.content }
    }
}

extension View {
    func systemPickerHost(_ picker: DocumentPicker) -> some View { modifier(SystemPickerModifier(picker: picker)) }
}
