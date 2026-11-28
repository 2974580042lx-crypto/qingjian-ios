import QuickLook
import SwiftUI
import UIKit

// 1.48: the files an answer downloaded or made, as cards under it. A card opens the file:
// a preview where iOS has one, and for an EPUB a page that hands it to 图书; from there it
// can be shared or shown in the Files app (文件 → 我的 iPhone → Sermo → 下载).

enum SavedFileLook {
    static func icon(_ ext: String) -> String {
        switch ext {
        case "epub": return "book.closed"
        case "pdf": return "doc.richtext"
        case "zip": return "doc.zipper"
        case "mp4", "mov", "m4v": return "film"
        case "mp3", "m4a", "wav", "aac": return "waveform"
        case "html", "htm": return "globe"
        case "txt", "md", "markdown", "csv", "json": return "doc.plaintext"
        case "doc", "docx": return "doc.text"
        case "xls", "xlsx": return "tablecells"
        default: return SermoFiles.imageExtensions.contains(ext) ? "photo" : "doc"
        }
    }

    static func label(_ ext: String) -> String { ext.isEmpty ? "文件" : ext.uppercased() }

    static func url(of file: SavedFile) -> URL? {
        guard let root = try? SermoFiles.root(),
              let url = SermoFiles.resolve(file.relativePath, in: root),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The Files app, opened at the folder that holds `url`.
    static func folderInFiles(_ url: URL) -> URL? {
        let folder = url.deletingLastPathComponent().path
        guard let encoded = folder.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return URL(string: "shareddocuments://" + encoded)
    }
}

@MainActor
struct SavedFileRow: View {
    let file: SavedFile
    let open: () -> Void

    var body: some View {
        let present = SavedFileLook.url(of: file) != nil
        Button {
            Haptic.tap()
            open()
        } label: {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Ink.seal.opacity(present ? 0.12 : 0.06))
                    .frame(width: 52, height: 52)
                    .overlay {
                        Image(systemName: SavedFileLook.icon(file.fileExtension))
                            .font(.system(size: 20, weight: .regular))
                            .foregroundStyle(Ink.seal.opacity(present ? 1 : 0.45))
                    }
                VStack(alignment: .leading, spacing: 2.5) {
                    Text(file.name)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(present ? Ink.ink : Ink.ink3)
                        .lineSpacing(3)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(present ? "文件 · \(SavedFileLook.label(file.fileExtension)) · \(SermoFiles.sizeText(file.byteCount))"
                                 : "已不在「下载」文件夹里")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(Ink.ink3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
            .padding(7)
            .padding(.trailing, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.adaptive(light: 0xF6F6F5, dark: 0x202020), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Ink.line, lineWidth: 0.8))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.pressFeedback)
        .accessibilityLabel("\(file.name)，\(SavedFileLook.label(file.fileExtension))，点击打开")
    }
}

@MainActor
struct SavedFileRowList: View {
    let files: [SavedFile]
    let open: (SavedFile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(files) { file in
                SavedFileRow(file: file) { open(file) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct SavedFileSheet: View {
    let file: SavedFile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        let url = SavedFileLook.url(of: file)
        NavigationStack {
            Group {
                if let url {
                    if file.fileExtension != "epub", QLPreviewController.canPreview(url as NSURL) {
                        QuickLookFilePreview(url: url)
                            .ignoresSafeArea(edges: .bottom)
                    } else {
                        handOff(url)
                    }
                } else {
                    gone
                }
            }
            .navigationTitle(file.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("完成") { dismiss() }
                }
                if let url {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if let folder = SavedFileLook.folderInFiles(url) {
                            Button { openURL(folder) } label: { Image(systemName: "folder") }
                                .accessibilityLabel("在「文件」中显示")
                        }
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("分享")
                    }
                }
            }
        }
    }

    /// For files iOS cannot preview here (an EPUB above all): what it is, and where it can go.
    private func handOff(_ url: URL) -> some View {
        let isBook = file.fileExtension == "epub"
        return VStack(spacing: 14) {
            Image(systemName: SavedFileLook.icon(file.fileExtension))
                .font(.system(size: 46, weight: .light))
                .foregroundStyle(Ink.seal)
                .padding(.bottom, 4)
            Text(file.name)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Ink.ink)
                .multilineTextAlignment(.center)
            Text("\(SavedFileLook.label(file.fileExtension)) · \(SermoFiles.sizeText(SermoFiles.size(of: url)))")
                .font(.system(size: 14))
                .foregroundStyle(Ink.ink3)
            Text(isBook ? "点下面的按钮，选「图书」就能打开阅读。" : "这个文件在这里预览不了，可以用其他 App 打开。")
                .font(.system(size: 14))
                .foregroundStyle(Ink.ink3)
                .multilineTextAlignment(.center)
                .padding(.top, 2)
            ShareLink(item: url) {
                Label(isBook ? "用「图书」等 App 打开" : "用其他 App 打开", systemImage: "square.and.arrow.up")
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .foregroundStyle(.white)
                    .background(Ink.seal, in: Capsule())
            }
            .padding(.top, 10)
            if let folder = SavedFileLook.folderInFiles(url) {
                Button("在「文件」中显示") { openURL(folder) }
                    .font(.system(size: 15))
                    .foregroundStyle(Ink.seal)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gone: some View {
        VStack(spacing: 12) {
            Image(systemName: "questionmark.folder")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(Ink.ink3)
            Text("这个文件已经不在「下载」文件夹里了")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Ink.ink)
            Text("可能在「文件」App 里被删除或移走了。")
                .font(.system(size: 14))
                .foregroundStyle(Ink.ink3)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
