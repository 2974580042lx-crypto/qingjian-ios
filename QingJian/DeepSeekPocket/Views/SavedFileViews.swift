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

    @MainActor static func url(of file: SavedFile, store: AppStore) -> URL? {
        guard store.canOpenSavedFile(file), let root = try? store.workspaceRoot(for: file.workspaceProjectID),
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
    @EnvironmentObject private var store: AppStore
    @Environment(\.fileWorkDisplay) private var fileWork
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var landingScale: CGFloat = 1
    @Environment(\.chatZoomSpace) private var zoomSpace
    let file: SavedFile
    let open: () -> Void

    var body: some View {
        let present = SavedFileLook.url(of: file, store: store) != nil
        Button {
            Haptic.tap()
            open()
        } label: {
            HStack(spacing: 14) {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Ink.seal.opacity(present ? 0.12 : 0.06))
                    .frame(width: 52, height: 52)
                    .overlay {
                        Image(systemName: SavedFileLook.icon(file.fileExtension))
                            .font(.system(size: SymbolSize.toolbar, weight: .regular))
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
            .background(Color.adaptive(light: 0xF6F6F5, dark: 0x202020), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(.pressFeedback)
        .zoomSource(ChatZoomSource.file(file.id), in: zoomSpace)
        .scaleEffect(reduced ? 1 : landingScale)
        .onAppear {
            guard !reduced, fileWork?.consumeLanding(file.id) == true else { return }
            withAnimation(Motion.quickFade, completionCriteria: .logicallyComplete) {
                landingScale = Motion.Work.landingScale
            } completion: { withAnimation(Motion.lively) { landingScale = 1 } }
        }
        .accessibilityLabel("\(file.name)，\(SavedFileLook.label(file.fileExtension))，点击打开")
    }
}

@MainActor
struct SavedFileRowList: View {
    let files: [SavedFile]
    let open: (SavedFile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            ForEach(files) { file in
                SavedFileRow(file: file) { open(file) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct SavedFileSheet: View {
    @EnvironmentObject private var store: AppStore
    let file: SavedFile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        let url = SavedFileLook.url(of: file, store: store)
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
                        if file.workspaceProjectID == nil, let folder = SavedFileLook.folderInFiles(url) {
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
                .font(.system(size: 46, weight: .regular))
                .foregroundStyle(Ink.seal)
                .padding(.bottom, Space.xs)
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
                    .padding(.vertical, Space.m)
                    .foregroundStyle(.white)
                    .background(Ink.seal, in: Capsule())
            }
            .padding(.top, 10)
            if file.workspaceProjectID == nil, let folder = SavedFileLook.folderInFiles(url) {
                Button("在「文件」中显示") { openURL(folder) }
                    .font(.system(size: 15))
                    .foregroundStyle(Ink.seal)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var gone: some View {
        VStack(spacing: Space.m) {
            Image(systemName: "questionmark.folder")
                .font(.system(size: 40, weight: .regular))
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

/// Presentation-only observations. Incoming bytes never publish the whole AppStore.
@MainActor @Observable
final class FileWorkDisplay {
    struct Job: Identifiable {
        let id: String
        let thread: UUID
        let message: UUID
        var title: String
        var fraction: Double?
        var sequence: Int64? = nil
    }
    private(set) var jobs: [String: Job] = [:]
    @ObservationIgnored private var landedAtByID: [UUID: Date] = [:]

    func begin(step: ToolActivity, thread: UUID, message: UUID) {
        withAnimation(Motion.fade) {
            jobs[step.id] = Job(id: step.id, thread: thread, message: message, title: step.title)
        }
    }
    func accept(_ update: FileJobUpdate, for id: String) -> Bool {
        guard var job = jobs[id] else { return true }
        if let sequence = update.sequence {
            guard sequence >= (job.sequence ?? 0) else { return false }
            job.sequence = sequence
        }
        if update.clearsFraction {
            job.fraction = nil
        } else if let fraction = update.fraction {
            guard fraction.isFinite, fraction >= (job.fraction ?? 0) else { return false }
            job.fraction = min(1, fraction)
        }
        job.title = update.text
        jobs[id] = job
        return true
    }
    func end(_ id: String) {
        withAnimation(Motion.fade) {
            _ = jobs.removeValue(forKey: id)
        }
    }
    func noteLanding(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        let now = Date()
        let window = Motion.Work.settle * 2
        landedAtByID = landedAtByID.filter { now.timeIntervalSince($0.value) < window }
        for id in ids { landedAtByID[id] = now }
    }
    func consumeLanding(_ id: UUID) -> Bool {
        guard let at = landedAtByID.removeValue(forKey: id) else { return false }
        return Date().timeIntervalSince(at) < Motion.Work.settle * 2
    }
}

struct WorkProgressLine: View {
    let fraction: Double?
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Rectangle().fill(Ink.line)
            .overlay(alignment: .leading) {
                if let fraction {
                    Rectangle().fill(Ink.ink3).scaleEffect(x: min(1, max(0, fraction)), anchor: .leading)
                        .animation(reduced ? nil : Motion.follow, value: fraction)
                }
            }
            .frame(height: Motion.Work.line)
            .accessibilityHidden(true)
    }
}

struct PendingSavedFiles: View {
    let threadID: UUID?
    let messageID: UUID
    @Environment(\.fileWorkDisplay) private var fileWork
    var body: some View {
        let active = (fileWork?.jobs.values.filter { $0.message == messageID && $0.thread == threadID } ?? [])
            .sorted { $0.id < $1.id }
        ForEach(active) { job in
            VStack(alignment: .leading, spacing: Space.s) {
                Label(job.title, systemImage: "doc").font(TypeScale.caption).lineLimit(2)
                WorkProgressLine(fraction: job.fraction)
            }
            .foregroundStyle(Ink.ink2).padding(.vertical, Space.s)
            .transition(.opacity)
        }
    }
}

struct FileImportFeedback {
    var fraction: Double?
    var receipt: String?
    mutating func completed(_ count: Int, of total: Int) {
        fraction = total > 0 ? Double(count) / Double(total) : nil
    }
}

struct ImportProgressLabel: View {
    let text: String
    let fraction: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(text).font(TypeScale.caption).foregroundStyle(Ink.ink2).lineLimit(2)
            WorkProgressLine(fraction: fraction)
        }
    }
}

struct CompletionTick: View {
    @State private var drawn = false
    var body: some View {
        StepOutcomeGlyph(status: drawn ? .done : .running) { Color.clear }
            .frame(width: SymbolSize.inline, height: SymbolSize.inline)
            .accessibilityLabel("已完成")
            .task {
                await Task.yield()
                guard !Task.isCancelled else { return }
                drawn = true
            }
    }
}
