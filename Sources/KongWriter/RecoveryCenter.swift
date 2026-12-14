import AppKit
import UniformTypeIdentifiers
import SwiftUI

struct RecoveryItem: Identifiable, Sendable {
    enum ID: Hashable, Sendable {
        case checkpoint(UUID)
        case history(URL)
    }

    let id: ID
    let manuscript: UUID?
    let name: String
    let date: Date
    let suffix: String
    let detail: String

    init(_ point: WritingHistory.Point) {
        id = .history(point.url)
        manuscript = point.manuscript
        name = point.name
        date = point.date
        suffix = point.url.pathExtension.lowercased()
        detail = suffix.uppercased() + " · " + ByteCountFormatter.string(fromByteCount: Int64(point.size), countStyle: .file)
    }

    init(_ checkpoint: RecoveryCheckpoint.Entry) {
        id = .checkpoint(checkpoint.id)
        manuscript = checkpoint.id
        name = checkpoint.name
        date = checkpoint.recordedAt
        suffix = "kongwriter"
        detail = "检查点 · \(checkpoint.chapterCount) 章"
    }

    func canCompare(with other: Self) -> Bool {
        manuscript != nil && manuscript == other.manuscript && suffix == other.suffix && id != other.id
    }

    @MainActor
    func read() async throws -> Data {
        switch id {
        case .history(let url):
            return try await Task.detached(priority: .userInitiated) { try WritingHistory.read(url) }.value
        case .checkpoint(let uuid):
            let draft = try await RecoveryCheckpoint.open(uuid)
            return try await Task.detached(priority: .userInitiated) { try draft.verifiedBytes() }.value
        }
    }

    @MainActor
    static func copyBytes(_ data: Data, suffix: String) throws -> Data {
        guard suffix == "kongwriter" else { return data }
        var restored = try draft(data, suffix: suffix)
        restored.manuscriptID = UUID()
        return try restored.verifiedBytes()
    }

    @MainActor
    static func draft(_ data: Data, suffix: String) throws -> DraftDocument {
        var draft = DraftDocument()
        if suffix == "kongwriter" {
            draft = try DraftDocument.readNative(data)
            try FootnoteAnchors.migrate(&draft)
        } else if suffix == "docx" {
            guard let word = try DocxTransfer.openOriginal(data).original else { throw WordTransferError.malformed }
            let notes = word.footnotes.keys.sorted().map { "[\($0)] " + (word.footnotes[$0] ?? "") }
            let list = notes.isEmpty ? "" : "\n\n脚注\n" + notes.joined(separator: "\n")
            draft.chapters[0].rtf = ChapterSnapshot(text: NSAttributedString(string: word.text.string + list))
        } else {
            let text = try SourceBytes.decode(data).0
            draft.chapters[0].rtf = ChapterSnapshot(text: NSAttributedString(string: text))
        }
        return draft
    }
}

struct RecoveryCenter: View {
    @Environment(\.dismiss) private var dismiss
    @State private var items: [RecoveryItem] = []
    @State private var selected: RecoveryItem.ID?
    @State private var loaded: RecoveryItem.ID?
    @State private var bytes: Data?
    @State private var preview = ""
    @State private var error = ""
    @State private var loadWarning = ""
    @State private var comparing = false
    @State private var loading = true
    @State private var interruptedOnly = false
    @State private var query = ""
    private let interrupted = RecoverySession.interruptedIDs

    private func wasInterrupted(_ item: RecoveryItem) -> Bool {
        item.manuscript.map { interrupted.contains($0) } ?? false
    }

    private var visible: [RecoveryItem] {
        items.filter { (!interruptedOnly || wasInterrupted($0)) &&
            (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)) }
    }

    private var current: RecoveryItem? { visible.first { $0.id == selected } }

    private func earlier(_ item: RecoveryItem) -> [RecoveryItem] {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return [] }
        return items.dropFirst(index + 1).filter { item.canCompare(with: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("恢复中心", systemImage: "clock.arrow.circlepath").font(.title2.bold())
                Spacer()
                if !interrupted.isEmpty { Toggle("仅看上次中断", isOn: $interruptedOnly).toggleStyle(.checkbox) }
                TextField("搜索文稿名", text: $query).frame(width: 175)
            }
            Text("按记录时间倒序排列。恢复会另存完整副本，原文件保持不变。")
                .font(.callout).foregroundStyle(.secondary)
            HSplitView {
                List(visible, selection: $selected) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            if wasInterrupted(item) {
                                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                                    .accessibilityLabel("上次中断")
                            }
                            Text(item.name).lineLimit(1).font(.headline)
                        }
                        Text(item.date.formatted(date: .abbreviated, time: .standard))
                        Text(item.detail).font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4).tag(item.id)
                }.frame(minWidth: 230, idealWidth: 260)
                VStack(alignment: .leading) {
                    if loading { ProgressView("读取恢复记录…") }
                    else if let current {
                        Text(current.name).font(.headline)
                        Text(current.detail + " · " + current.date.formatted(date: .numeric, time: .standard))
                            .font(.caption).foregroundStyle(.secondary)
                        Divider()
                        ScrollView {
                            Text(loaded == selected ? preview : (error.isEmpty ? "正在读取…" : "无法预览这份记录。"))
                                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else { Text(visible.isEmpty ? "没有匹配的恢复记录。" : "选择一份记录查看正文。") }
                    Spacer(minLength: 0)
                }.padding(10).frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
            }
            if !loadWarning.isEmpty { Text(loadWarning).foregroundStyle(.orange) }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let current {
                    Button("与旧版对照…") { comparing = true }
                        .disabled(earlier(current).isEmpty || loaded != current.id)
                    Button("恢复为副本…") { restore(current) }
                        .disabled(loaded != current.id || bytes == nil).buttonStyle(.borderedProminent)
                }
            }
        }.padding(18).frame(minWidth: 690, idealWidth: 820, minHeight: 440, idealHeight: 550)
        .task { await refresh() }
        .onChange(of: query) { selectVisible() }
        .onChange(of: interruptedOnly) { selectVisible() }
        .task(id: selected) { await load(current) }
        .sheet(isPresented: $comparing) {
            if let current, let bytes, current.id == loaded {
                HistoryComparison(current: current, bytes: bytes, versions: earlier(current))
            }
        }
    }

    private func selectVisible() {
        if current == nil { selected = visible.first?.id }
    }

    private func refresh() async {
        var records: [RecoveryItem] = []
        var failures: [String] = []
        do { records += try await WritingHistory.shared.all().map(RecoveryItem.init) }
        catch { failures.append("历史副本读取失败。" + error.localizedDescription) }
        do { records += try await RecoveryCheckpoint.listing().map(RecoveryItem.init) }
        catch { failures.append("检查点读取失败。" + error.localizedDescription) }
        guard !Task.isCancelled else { return }
        items = records.sorted { $0.date > $1.date }
        interruptedOnly = !interrupted.isEmpty && items.contains(where: wasInterrupted)
        selected = visible.first?.id
        loading = false
        if failures.isEmpty { RecoverySession.acknowledge() }
        else { loadWarning = failures.joined(separator: "\n") }
    }

    private func load(_ item: RecoveryItem?) async {
        loaded = nil
        bytes = nil
        preview = ""
        guard let item else { return }
        error = ""
        do {
            try await Task.sleep(for: .milliseconds(120))
            let data = try await item.read()
            guard !Task.isCancelled, item.id == selected else { return }
            if item.suffix == "kongwriter" {
                let draft = try await Task.detached(priority: .userInitiated) { try DraftDocument.readNative(data) }.value
                guard !Task.isCancelled, item.id == selected else { return }
                preview = try draft.recoveryExcerpt()
            } else {
                preview = try RecoveryItem.draft(data, suffix: item.suffix).recoveryExcerpt()
            }
            bytes = data
            loaded = item.id
        } catch is CancellationError {} catch {
            guard !Task.isCancelled, item.id == selected else { return }
            self.error = error.localizedDescription
        }
    }

    private func restore(_ item: RecoveryItem) {
        guard let bytes, selected == item.id, loaded == item.id else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: item.suffix) ?? .data]
        panel.nameFieldStringValue = item.name.replacingOccurrences(of: "/", with: "-") + "-恢复副本." + item.suffix
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try DocxTransfer.writeExclusive(RecoveryItem.copyBytes(bytes, suffix: item.suffix), to: url)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct HistoryComparison: View {
    @Environment(\.dismiss) private var dismiss
    let current: RecoveryItem
    let bytes: Data
    let versions: [RecoveryItem]
    @State private var selected: RecoveryItem.ID?
    @State private var changes: [ManuscriptChange] = []
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("版本对照 · " + current.name).font(.title2.bold())
            Text("所选版本  " + current.date.formatted(date: .numeric, time: .standard))
            Picker("对照旧版", selection: $selected) {
                ForEach(versions) { version in
                    Text(version.date.formatted(date: .numeric, time: .standard) + " · " + version.detail)
                        .tag(Optional(version.id))
                }
            }
            Text("只对照文字和可读取的脚注。排版、图片及其他对象请另存副本核对。")
                .font(.caption).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(changes) { row in
                        Text(row.kind.rawValue + " · " + row.location).font(.headline)
                        if let before = row.before {
                            Text("旧版　" + before).foregroundStyle(.red).textSelection(.enabled)
                        }
                        if let after = row.after {
                            Text("所选　" + after).foregroundStyle(.green).textSelection(.enabled)
                        }
                        Divider()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("\(changes.count) 处差异").foregroundStyle(.secondary)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding(18).frame(minWidth: 580, minHeight: 400)
        .onAppear { selected = versions.first?.id }
        .task(id: selected) {
            guard let earlier = versions.first(where: { $0.id == selected }) else { return }
            changes = []
            message = "正在对照…"
            do {
                let older = try await earlier.read()
                guard !Task.isCancelled, selected == earlier.id else { return }
                let old = try RecoveryItem.draft(older, suffix: earlier.suffix)
                let new = try RecoveryItem.draft(bytes, suffix: current.suffix)
                changes = try ManuscriptComparison.compare(earlier: old, later: new)
                message = changes.isEmpty ? "未发现文字差异。" : ""
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}
