import AppKit
import SwiftUI

/// Immutable recovery copies, separate from files the author is editing.
actor WritingHistory {
    static let shared = WritingHistory()
    struct Point: Identifiable {
        let url: URL
        let date: Date
        var id: URL { url }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    let root: URL
    init(root: URL = URL.applicationSupportDirectory.appending(path: "KongWriter/WritingHistory")) {
        self.root = root
    }

    func record(id: UUID, name: String, suffix: String, bytes: Data) throws {
        let directory = root.appending(path: id.uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let previous = try points(in: directory)
        if let last = previous.first, try Data(contentsOf: last.url, options: .mappedIfSafe) == bytes { return }
        let version = directory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: version, withIntermediateDirectories: false)
        let filename = String(name.replacingOccurrences(of: "/", with: "-").prefix(48))
        let target = version.appendingPathComponent(filename.isEmpty ? "未命名" : filename).appendingPathExtension(suffix)
        do { try bytes.write(to: target, options: .atomic) }
        catch { try? fm.removeItem(at: version); throw error }
        for old in previous.dropFirst(19) { try fm.removeItem(at: old.url.deletingLastPathComponent()) }
    }

    private func points(in directory: URL) throws -> [Point] {
        let fm = FileManager.default
        return try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).flatMap { version in
            try fm.contentsOfDirectory(at: version, includingPropertiesForKeys: [.contentModificationDateKey]).map {
                Point(url: $0, date: try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast)
            }
        }.sorted { $0.date > $1.date }
    }

    func all() throws -> [Point] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .flatMap { try points(in: $0) }.sorted { $0.date > $1.date }
    }
}

struct WritingHistorySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var points: [WritingHistory.Point] = []
    @State private var selected: URL?
    @State private var preview = ""
    @State private var bytes: Data?
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading) {
            Text("恢复历史").font(.headline)
            HSplitView {
                List(points, selection: $selected) { point in
                    VStack(alignment: .leading) {
                        Text(point.url.lastPathComponent)
                        Text(point.date.formatted()).font(.caption)
                    }.tag(point.url)
                }.frame(minWidth: 210)
                ScrollView { Text(preview).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(minWidth: 260)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Button("关闭") { dismiss() }
                Spacer()
                Button("恢复为副本…", action: restore).disabled(bytes == nil)
            }
        }.padding().frame(minWidth: 550, minHeight: 320)
        .task {
            do {
                points = try await WritingHistory.shared.all()
                selected = points.first?.url
                if points.isEmpty { preview = "暂无恢复点" }
            } catch { self.error = error.localizedDescription }
        }
        .onChange(of: selected) { load() }
    }

    private func load() {
        bytes = nil
        preview = ""
        error = ""
        guard let selected else { return }
        do {
            let data = try ManuscriptVersions.read(selected, limit: WriterLimits.document)
            if selected.pathExtension == "kongwriter" {
                var draft = try DraftDocument.readNative(data)
                preview = try draft.compiledText().string
                draft.manuscriptID = UUID()
                bytes = try draft.verifiedBytes()
            } else if selected.pathExtension == "docx" {
                guard let content = try DocxTransfer.openOriginal(data).original else { throw WordTransferError.malformed }
                preview = content.text.string
                bytes = data
            } else {
                preview = try SourceBytes.decode(data).0
                bytes = data
            }
        } catch { self.error = error.localizedDescription }
    }

    private func restore() {
        guard let selected, let bytes else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = selected.deletingPathExtension().lastPathComponent + "-恢复副本." + selected.pathExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try DocxTransfer.writeExclusive(bytes, to: url); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

struct WritingSaveStatus: View {
    let editor: NSTextView?
    let url: URL?
    let copy: () -> Void
    var quiet = false
    @State private var status = ""
    @State private var failed = false

    var body: some View {
        HStack {
            if !quiet || failed {
                Text(status).foregroundStyle(failed ? Color.red : Color.secondary)
                if failed { Button("另存副本…", action: copy) }
                Spacer()
            }
        }.font(.caption).padding(.horizontal, 14)
        .task(id: url) {
            failed = false
            while !Task.isCancelled {
                guard let url else { status = "尚未存入文件"; return }
                let owner = editor?.window?.windowController?.document as? NSDocument
                    ?? NSDocumentController.shared.document(for: url)
                if let owner {
                    if owner.isDocumentEdited {
                        if !failed {
                            status = "等待保存"
                            do { try await Task.sleep(for: .seconds(2)) } catch { return }
                            guard owner.fileURL == url, owner.isDocumentEdited else { continue }
                            status = "正在保存…"
                            let error: Error? = await withCheckedContinuation { continuation in
                                owner.autosave(withImplicitCancellability: false) { error in
                                    continuation.resume(returning: error)
                                }
                            }
                            guard !Task.isCancelled else { return }
                            if let error {
                                failed = true
                                status = "保存失败 · " + error.localizedDescription
                            }
                        }
                    } else {
                        failed = false
                        status = "已保存"
                    }
                }
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
            }
        }
    }
}
