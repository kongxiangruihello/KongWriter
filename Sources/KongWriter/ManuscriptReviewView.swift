import AppKit
import SwiftUI

struct ManuscriptReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var draft: DraftDocument
    let suggestedName: String
    let saveCopy: (DraftDocument, String) throws -> Void
    let applyChange: (DraftDocument, UUID?, NSRange?) -> Void

    @State private var versions: [ManuscriptVersion] = []
    @State private var firstVersion: UUID?
    @State private var secondVersion: UUID?
    @State private var snapshotName = ""
    @State private var comparison: [ManuscriptChange]?
    @State private var comparisonName = ""
    @State private var previousDraft: DraftDocument?
    @State private var comparisonBaseline: DraftDocument?
    @State private var footnotesOnly = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("版本快照与两稿对照").font(.headline)
                Spacer()
                Button("关闭") { dismiss() }
            }
            HStack {
                TextField("版本名，例如送审稿", text: $snapshotName).onSubmit(save)
                Button("保存当前快照", action: save).disabled(snapshotName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("选取旧稿文件…", action: compareFile)
            }
            HSplitView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("本机版本历史").font(.subheadline)
                    List(versions, selection: $firstVersion) { version in
                        VStack(alignment: .leading) {
                            Text(version.title)
                            Text("\(version.chapters) 章 · \(version.date.formatted(date: .numeric, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }.tag(version.id)
                    }
                    Picker("对照的新稿", selection: $secondVersion) {
                        Text("当前稿件").tag(nil as UUID?)
                        ForEach(versions) { version in Text(version.title).tag(Optional(version.id)) }
                    }
                    Button("对照所选旧稿", action: compareSnapshot)
                        .disabled(firstVersion == nil || firstVersion == secondVersion)
                    Button("恢复所选版本为副本…", action: restore).disabled(firstVersion == nil)
                }.frame(minWidth: 230, idealWidth: 260)
                results.frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
            }
            if let failure {
                Text(failure).foregroundStyle(.red).textSelection(.enabled)
            }
        }.padding(14).frame(minWidth: 780, minHeight: 520)
        .onAppear(perform: refresh)
    }

    @ViewBuilder
    private var results: some View {
        if let comparison {
            VStack(alignment: .leading) {
                HStack {
                    Text(comparisonName).font(.subheadline).textSelection(.enabled)
                    Spacer()
                    Toggle("只看脚注", isOn: $footnotesOnly).toggleStyle(.checkbox)
                }.padding(.horizontal, 6)
                let visible = footnotesOnly ? comparison.filter { $0.kind.isNote } : comparison
                if visible.isEmpty {
                    ContentUnavailableView("未发现此范围的变化", systemImage: "equal")
                } else {
                    List(visible) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(row.kind.rawValue) · \(row.location)").font(.headline)
                            HStack(alignment: .top, spacing: 12) {
                                excerpt("旧稿", row.before)
                                excerpt("新稿", row.after)
                            }
                            if comparisonBaseline != nil, let operation = row.restore {
                                Button("采用旧稿这处改动") { apply(operation) }
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }
        } else {
            ContentUnavailableView("选择旧稿或已保存的快照", systemImage: "doc.on.doc")
        }
    }

    private func excerpt(_ title: String, _ text: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text ?? "—").textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func refresh() {
        do {
            let store = try ManuscriptVersions()
            versions = try draft.manuscriptID.map { try store.list(for: $0) } ?? []
        } catch { failure = error.localizedDescription }
    }

    private func save() {
        do {
            let version = try ManuscriptVersions().save(draft, titled: snapshotName)
            snapshotName = ""
            failure = nil
            refresh()
            firstVersion = version.id
        } catch { failure = error.localizedDescription }
    }

    private func stored(_ id: UUID) throws -> DraftDocument {
        guard let manuscript = draft.manuscriptID else { throw CocoaError(.fileReadCorruptFile) }
        var version = try ManuscriptVersions().load(id, manuscript: manuscript)
        try FootnoteAnchors.migrate(&version)
        return version
    }

    private func compareSnapshot() {
        guard let firstVersion else { return }
        do {
            let first = try stored(firstVersion)
            try compare(first, name: versions.first { $0.id == firstVersion }?.title ?? "旧快照")
        } catch { failure = error.localizedDescription }
    }

    private func compareFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.kongWriter, .wordOpenXML]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var older: DraftDocument
            if url.pathExtension.lowercased() == "docx" {
                let imported = try DocxTransfer.read(url)
                guard !imported.readOnly else {
                    throw WordTransferError.incompatible("此 DOCX 的结构超出对照范围：" + imported.unsupported.joined(separator: "、"))
                }
                let target = try secondVersion.map { try stored($0) } ?? draft
                older = try draftForComparison(imported, against: target)
            } else {
                let data = try ManuscriptVersions.read(url, limit: 128 * 1024 * 1024)
                older = try DraftDocument.readNative(data)
                try FootnoteAnchors.migrate(&older)
            }
            try compare(older, name: url.deletingPathExtension().lastPathComponent)
        } catch { failure = error.localizedDescription }
    }

    private func draftForComparison(_ imported: DocxImport, against target: DraftDocument) throws -> DraftDocument {
        var result = DraftDocument()
        result.notes = imported.notes
        if target.chapters.count == 1 {
            result.chapters[0].title = target.chapters[0].title
            try result.chapters[0].update(from: imported.text)
            return result
        }
        let text = imported.text.string as NSString
        var sections: [(start: Int, title: String, contents: Int)] = []
        var offset = 0
        while offset < text.length {
            let paragraph = text.paragraphRange(for: NSRange(location: offset, length: 0))
            if DocxTransfer.semanticStyle(in: imported.text, at: offset) == .heading1 {
                let title = text.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty {
                    sections.append((offset, title, NSMaxRange(paragraph)))
                }
            }
            offset = NSMaxRange(paragraph)
        }
        if sections.isEmpty {
            try result.chapters[0].update(from: imported.text)
            return result
        }
        if let first = sections.first, first.start > 0 {
            sections.insert((0, "正文", 0), at: 0)
        }
        result.chapters = try sections.enumerated().map { index, item in
            let limit = index + 1 < sections.count ? sections[index + 1].start : text.length
            var chapter = WriterChapter(title: item.title)
            try chapter.update(from: imported.text.attributedSubstring(from: NSRange(location: item.contents, length: limit - item.contents)))
            return chapter
        }
        return result
    }

    private func compare(_ older: DraftDocument, name: String) throws {
        let newer = try secondVersion.map { try stored($0) } ?? draft
        let newName = secondVersion.flatMap { id in versions.first { $0.id == id }?.title } ?? "当前稿件"
        comparison = try ManuscriptComparison.compare(earlier: older, later: newer)
        previousDraft = older
        comparisonBaseline = secondVersion == nil ? newer : nil
        comparisonName = "\(name) → \(newName)"
        failure = nil
    }

    private func apply(_ operation: ManuscriptChange.Restore) {
        guard let previousDraft, let comparisonBaseline, draft == comparisonBaseline else {
            failure = "当前稿件已变化，请重新对照。"
            return
        }
        do {
            let (revised, chapter, range) = try ManuscriptComparison.restoring(operation, from: previousDraft, into: draft)
            dismiss()
            applyChange(revised, chapter, range)
        } catch { failure = error.localizedDescription }
    }

    private func restore() {
        guard let firstVersion else { return }
        do {
            var copy = try stored(firstVersion)
            copy.manuscriptID = UUID()
            let name = versions.first { $0.id == firstVersion }?.title ?? "快照"
            try saveCopy(copy, "\(suggestedName)-\(name)-恢复副本")
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

struct ReviewThreadsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("writerReviewAuthor") private var author = ""
    @Binding var document: DraftDocument
    let initialTarget: ReviewThread.Target?
    let add: (ReviewThread.Target, String, String) throws -> Void
    let reply: (UUID, String, String) throws -> Void
    let toggleResolved: (UUID) throws -> Void
    let navigate: (ReviewThread) throws -> Void

    @State private var selected: UUID?
    @State private var reviewFilter: ReviewFilter = .open
    @State private var selectedChapter: UUID?

    private enum ReviewFilter: String, CaseIterable {
        case open = "待处理"
        case resolved = "已解决"
        case all = "全部"
    }
    @State private var message = ""
    @State private var failure: String?

    private var visible: [ReviewThread] {
        (document.reviewThreads ?? []).filter { thread in
            let matchesStatus = reviewFilter == .all || thread.resolved == (reviewFilter == .resolved)
            return matchesStatus && (selectedChapter == nil || chapterID(thread) == selectedChapter)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("批注").font(.headline)
                Spacer()
                Picker("章节", selection: $selectedChapter) {
                    Text("全稿").tag(nil as UUID?)
                    ForEach(document.chapters) { Text($0.title).tag(Optional($0.id)) }
                }.frame(maxWidth: 220)
                Picker("状态", selection: $reviewFilter) {
                    ForEach(ReviewFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).frame(maxWidth: 190)
                Button("关闭") { dismiss() }
            }
            HSplitView {
                List(visible, selection: $selected) { thread in
                    VStack(alignment: .leading) {
                        Text(thread.excerpt.isEmpty ? "原文" : thread.excerpt).lineLimit(2)
                        Text((document.chapters.first { $0.id == chapterID(thread) }?.title ?? "位置待确认")
                             + " · " + (thread.resolved ? "已解决" : "\(thread.messages.count) 条消息"))
                            .font(.caption).foregroundStyle(.secondary)
                    }.tag(thread.id)
                }.frame(minWidth: 220)
                VStack(alignment: .leading, spacing: 8) {
                    if let thread = visible.first(where: { $0.id == selected }) {
                        HStack {
                            Button("定位原文") { execute { try navigate(thread) } }
                            Button(thread.resolved ? "重新打开" : "解决批注") {
                                execute { try toggleResolved(thread.id); selected = nil }
                            }
                        }
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(thread.messages) { item in
                                    VStack(alignment: .leading) {
                                        Text("\(item.author) · \(item.date.formatted(date: .numeric, time: .shortened))")
                                            .font(.caption).foregroundStyle(.secondary)
                                        Text(item.text).textSelection(.enabled)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }
                    } else {
                        Spacer()
                        Text(initialTarget == nil ? "选择一条批注查看。" : "新批注将附到打开面板时所在的段落或脚注。")
                            .foregroundStyle(.secondary)
                    }
                    if initialTarget != nil || selected != nil {
                        TextField("作者", text: $author, prompt: Text("未署名"))
                        TextField(selected == nil ? "新增批注" : "回复批注", text: $message, axis: .vertical)
                            .lineLimit(2...6)
                        HStack {
                            if selected != nil && initialTarget != nil {
                                Button("新建批注") { selected = nil }
                            }
                            Spacer()
                            Button(selected == nil ? "添加批注" : "回复") {
                                execute {
                                    let signature = author.trimmingCharacters(in: .whitespacesAndNewlines)
                                    let name = signature.isEmpty ? "未署名" : String(signature.prefix(120))
                                    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
                                    if let selected { try reply(selected, name, text) }
                                    else if let initialTarget { try add(initialTarget, name, text) }
                                    message = ""
                                }
                            }.disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }.frame(minWidth: 360, maxWidth: .infinity).padding(8)
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        }.padding(14).frame(minWidth: 620, minHeight: 440)
        .onChange(of: selectedChapter) { _, _ in selected = nil }
        .onChange(of: reviewFilter) { _, _ in selected = nil }
    }

    private func chapterID(_ thread: ReviewThread) -> UUID? {
        if case .paragraph(let chapter) = thread.target { return chapter }
        guard let (index, _) = try? ParagraphReviews.location(of: thread, in: document),
              document.chapters.indices.contains(index) else { return nil }
        return document.chapters[index].id
    }

    private func execute(_ action: () throws -> Void) {
        do { try action(); failure = nil }
        catch { failure = error.localizedDescription }
    }
}
