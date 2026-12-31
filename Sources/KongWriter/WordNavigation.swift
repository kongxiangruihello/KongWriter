import SwiftUI
import UniformTypeIdentifiers

private struct ChapterDrag: Codable, Transferable {
    let session: UUID
    let revision: UInt64
    let index: Int
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "com.kongwriter.chapter"))
            .visibility(.ownProcess)
    }
}

@MainActor
struct WordChapterIndex {
    let items: [WordOutlineItem]
    let depths: [Int]
    let counts: [Int]
    let total: Int

    init(_ text: NSAttributedString) {
        let list = WordOutlineItem.read(text, proof: nil)
        let levels = list.map(\.depth)
        let source = text.string as NSString
        var sums = [0], start = 0
        for end in list.map(\.id) + [source.length] {
            let slice = source.substring(with: NSRange(location: start, length: end - start))
            sums.append((sums.last ?? 0) + WritingMetrics.measure(slice))
            start = end
        }
        total = sums.last ?? 0
        items = list
        depths = levels
        counts = list.indices.map { sums[WordChapter.end($0, in: levels) + 1] - sums[$0 + 1] }
    }

    func visible(_ collapsed: Set<Int>) -> [Int] {
        var i = 0, result = [Int]()
        while i < items.count {
            result.append(i)
            i = collapsed.contains(i) ? WordChapter.end(i, in: depths) : i + 1
        }
        return result
    }
}

struct WordNavigation: View {
    @ObservedObject var model: WordDocumentModel
    let editor: WordBodyTextView?
    let selection: NSRange
    let pages: Bool
    let apply: (WordFormat, NSRange) throws -> Void
    @State private var index: WordChapterIndex?
    @State private var revision: UInt64?
    @State private var collapsed = Set<Int>()
    @State private var session = UUID()
    @State private var warning = ""
    @State private var follow: Int?

    private var proof: WordProof? { model.previewNeedsRefresh ? nil : model.proof }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if pages {
                pageList
            } else if let index {
                outline(index).disabled(revision != model.searchRevision)
            } else {
                ProgressView().controlSize(.small)
            }
            if !warning.isEmpty { Text(warning).font(.caption).foregroundStyle(.red) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: model.searchRevision) {
            if index != nil && follow == nil {
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            }
            guard !Task.isCancelled, let text = model.content?.text else { return }
            let next = WordChapterIndex(text)
            if next.depths != index?.depths || follow != nil { collapsed.removeAll() }
            index = next
            revision = model.searchRevision
            if let follow, next.items.indices.contains(follow) { jump(next.items[follow].id) }
            follow = nil
        }
    }

    @ViewBuilder private var pageList: some View {
        if let proof, let file = model.content {
            let current = proof.line(at: selection.location)?.page
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(proof.pages.indices, id: \.self) { page in
                            let hit = proof.pages[page].first { line in
                                line.running == nil && line.note == nil && !line.picture &&
                                proof.line(at: line.range.location)?.page == page
                            }
                            Button {
                                if let hit { jump(hit.range.location) }
                            } label: {
                                HStack {
                                    Text("\(page + 1)").monospacedDigit().frame(minWidth: 32)
                                    Text(snippet(hit, file)).lineLimit(2).multilineTextAlignment(.leading)
                                    Spacer()
                                }.padding(8).background(tint(current == page), in: RoundedRectangle(cornerRadius: 6))
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(hit == nil)
                        }
                    }
                }.onChange(of: current, initial: true) { if let current { reader.scrollTo(current) } }
            }
            Text("共 \(proof.pages.count) 页").foregroundStyle(.secondary)
        } else {
            Text(model.previewFailure ?? "正在重新分页…").foregroundStyle(.secondary)
        }
    }

    private func snippet(_ hit: WordProof.Hit?, _ file: WordOriginalFile) -> String {
        guard let hit, NSMaxRange(hit.range) <= file.text.length else { return "本页无可定位正文" }
        let text = (file.text.string as NSString).substring(with: hit.range).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "段落起始" : text
    }

    private func tint(_ selected: Bool) -> Color { selected ? Color.accentColor.opacity(0.16) : Color.clear }

    @ViewBuilder private func outline(_ book: WordChapterIndex) -> some View {
        let visible = book.visible(collapsed)
        let current = visible.last { book.items[$0].id <= selection.location }
        HStack {
            Text("\(book.items.count) 个标题 · 全文 \(book.total) 字").monospacedDigit()
            Spacer()
            Button(collapsed.isEmpty ? "折叠全部" : "展开全部") {
                collapsed = collapsed.isEmpty ? Set(book.items.indices) : []
            }.disabled(book.items.isEmpty)
        }
        if book.items.isEmpty {
            Text("为段落设置“标题 1”至“标题 3”，即可在此浏览和整理章节。").foregroundStyle(.secondary)
        } else {
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(visible, id: \.self) { i in
                            row(book, i, current == i)
                        }
                    }
                }.onChange(of: current, initial: true) { if let current { reader.scrollTo(current) } }
            }
            Text("拖到同级标题调整顺序 · 右键调整层级").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func row(_ book: WordChapterIndex, _ i: Int, _ active: Bool) -> some View {
        let item = book.items[i]
        let end = WordChapter.end(i, in: book.depths)
        let previous = book.depths[..<i].lastIndex { $0 <= item.depth }
        let stamp = revision ?? 0
        return HStack(spacing: 4) {
            if end > i + 1 {
                Button {
                    if !collapsed.insert(i).inserted { collapsed.remove(i) }
                } label: {
                    Image(systemName: collapsed.contains(i) ? "chevron.right" : "chevron.down").frame(width: 15)
                }.accessibilityLabel(collapsed.contains(i) ? "展开" : "折叠")
            } else { Color.clear.frame(width: 15, height: 1) }
            Button { jump(item.id) } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title).font(.system(size: 13, weight: item.depth == 1 ? .semibold : .regular))
                        .lineLimit(2).multilineTextAlignment(.leading)
                    HStack {
                        Text("\(book.counts[i]) 字")
                        Spacer()
                        if let line = proof?.line(at: item.id) { Text("第 \(line.page + 1) 页") }
                    }.font(.caption).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }
        }.buttonStyle(.plain).padding(.leading, CGFloat(item.depth - 1) * 12).padding(6)
        .background(tint(active), in: RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            Button("上移整节") { if let previous { change(.move(i, previous), book, stamp) } }
                .disabled(previous.map { book.depths[$0] != item.depth } ?? true)
            Button("下移整节") { change(.move(i, end), book, stamp) }
                .disabled(!WordChapter.siblings(i, end, in: book.depths))
            Divider()
            Button("整节提升一级") { change(.level(i, -1), book, stamp) }.disabled(item.depth == 1)
            Button("整节降低一级") { change(.level(i, 1), book, stamp) }.disabled(book.depths[i..<end].contains(3))
        }
        .draggable(ChapterDrag(session: session, revision: stamp, index: i))
        .dropDestination(for: ChapterDrag.self) { values, _ in
            guard let value = values.first, value.session == session, value.revision == stamp else { return false }
            return change(.move(value.index, i), book, stamp)
        }
    }

    @discardableResult
    private func change(_ edit: WordChapter.Edit, _ book: WordChapterIndex, _ stamp: UInt64) -> Bool {
        guard stamp == model.searchRevision, let editor, editor.isEditable, !editor.hasMarkedText() else { return false }
        do {
            try apply(.structure(.chapter(WordChapter(depths: book.depths, edit: edit))), editor.selectedRange())
            switch edit {
            case let .level(i, _): follow = i
            case let .move(i, j):
                follow = i < j ? WordChapter.end(j, in: book.depths) - (WordChapter.end(i, in: book.depths) - i) : j
            }
            warning = ""
            return true
        } catch { warning = error.localizedDescription; return false }
    }

    private func jump(_ offset: Int) {
        guard let editor, !editor.hasMarkedText(), offset <= editor.string.utf16.count else { return }
        let range = NSRange(location: offset, length: 0)
        editor.window?.makeFirstResponder(editor)
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        warning = ""
    }
}
