import SwiftUI
import AppKit

struct WordFindPane: View {
    @ObservedObject var model: WordDocumentModel
    let editor: WordBodyTextView?
    let focus: UUID
    let compact: Bool
    @Binding var tab: Int
    let selection: NSRange
    let apply: (WordFormat, NSRange) throws -> Void
    let jump: (WordFindHit) -> Void
    let replace: (WordFindResult, Int?) throws -> Int
    let close: () -> Void
    @State private var query = WordFindQuery()
    @State private var result: WordFindResult?
    @State private var selected: Int?
    @State private var resume: (Int, Int)?
    @State private var error: String?
    @State private var message = ""
    @State private var confirm = false
    @FocusState private var focused: Bool

    private struct Request: Equatable {
        let query: WordFindQuery
        let revision: UInt64
    }

    private var current: WordFindResult? {
        guard let result, result.query == query, result.revision == model.searchRevision else { return nil }
        return result
    }

    @ViewBuilder private var searchFields: some View {
        HStack {
            TextField("查找", text: $query.text).focused($focused).onSubmit { advance(1) }
            Button { advance(-1) } label: { Image(systemName: "chevron.up") }
                .help("上一处").disabled(current?.hits.isEmpty != false)
            Button { advance(1) } label: { Image(systemName: "chevron.down") }
                .help("下一处").disabled(current?.hits.isEmpty != false)
        }
        HStack {
            TextField(query.regex ? "替换为（分组用 $1）" : "替换为", text: $query.replacement)
            Button("替换") { perform(all: false) }.disabled(current?.hits.isEmpty != false)
            Button("全部替换") { confirm = true }.disabled(current?.hits.isEmpty != false)
        }
        HStack {
            Picker("范围", selection: $query.notes) {
                Text("正文").tag(false)
                Text("脚注").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            Button("Aa") { query.exactCase.toggle() }
                .help("区分大小写").accessibilityLabel("区分大小写").tint(query.exactCase ? .accentColor : .secondary)
                .buttonStyle(.borderedProminent)
            Toggle("全字", isOn: $query.whole).toggleStyle(.button).help("只匹配完整单词")
            Toggle("正则", isOn: $query.regex).toggleStyle(.button).help("使用正则表达式")
        }
        if let error {
            Text(error).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        } else if let current {
            HStack {
                Text(selected.map { "第 \($0 + 1) / \(current.hits.count) 处" } ?? "共 \(current.hits.count) 处")
                Spacer()
                Text(message)
            }.font(.caption).foregroundStyle(.secondary)
        } else if !query.text.isEmpty {
            Text("正在查找…").font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        if let current {
            results(current)
        } else {
            Spacer(minLength: 0)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Picker("文稿导航", selection: $tab) {
                    Text("标题").tag(0)
                    Text("页面").tag(1)
                    Text("查找替换").tag(2)
                }.labelsHidden().pickerStyle(.segmented)
                Button { close() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).accessibilityLabel("关闭导航").keyboardShortcut(.cancelAction)
            }
            if tab == 2 {
                searchFields
            } else {
                WordNavigation(model: model, editor: editor, selection: selection, pages: tab == 1, apply: apply)
            }
        }
        .controlSize(.small).textFieldStyle(.roundedBorder)
        .padding(10).background(.bar).accessibilityIdentifier("word-find-pane")
        .onChange(of: focus, initial: true) {
            Task { @MainActor in
                await Task.yield()
                focused = tab == 2
            }
        }
        .onChange(of: tab) { focused = tab == 2 }
        .onChange(of: query) { previous, next in
            var normalized = previous
            normalized.replacement = next.replacement
            if normalized != next { selected = nil }
            message = ""
            resume = nil
        }
        .onChange(of: model.searchRevision) { selected = nil }
        .task(id: Request(query: query, revision: model.searchRevision)) { await refresh() }
        .alert("替换\(query.notes ? "脚注" : "正文")中的全部 \(current?.hits.count ?? 0) 处匹配？", isPresented: $confirm) {
            Button("取消", role: .cancel) {}
            Button("全部替换") { perform(all: true) }
        } message: {
            Text(query.replacement.isEmpty ? "替换内容为空，将删除匹配文字。操作可一次撤销。" : "操作可一次撤销。")
        }
    }

    private func results(_ output: WordFindResult) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(output.hits.indices, id: \.self) { index in
                        let hit = output.hits[index]
                        Button { select(index) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(label(hit, index)).font(.caption).foregroundStyle(.secondary)
                                Text(context(hit, in: output)).lineLimit(compact ? 1 : 2)
                                    .multilineTextAlignment(.leading)
                            }.padding(7).frame(maxWidth: .infinity, alignment: .leading)
                                .background(selected == index ? Color.accentColor.opacity(0.14) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(index)
                    }
                }
            }.onChange(of: selected, initial: true) {
                if let selected { proxy.scrollTo(selected, anchor: .center) }
            }
        }
    }

    private func label(_ hit: WordFindHit, _ index: Int) -> String {
        if let n = hit.note { return "\(index + 1) · 脚注 \(n)" }
        if !model.previewNeedsRefresh, let line = model.proof?.line(at: hit.range.location) {
            return "\(index + 1) · 第 \(line.page + 1) 页"
        }
        return "\(index + 1) · 正文"
    }

    private func context(_ hit: WordFindHit, in output: WordFindResult) -> AttributedString {
        let source = (output.sources[hit.note ?? 0] ?? "") as NSString
        let start = max(0, hit.range.location - 13)
        let end = min(source.length, NSMaxRange(hit.range) + 20)
        func part(_ pos: Int, _ length: Int) -> AttributedString {
            guard length > 0 else { return AttributedString("") }
            let range = source.rangeOfComposedCharacterSequences(for: NSRange(location: pos, length: length))
            return AttributedString(source.substring(with: range).replacingOccurrences(of: "\n", with: " "))
        }
        var run = part(hit.range.location, min(hit.range.length, 42))
        run.backgroundColor = .yellow
        run.foregroundColor = .black
        return part(start, hit.range.location - start) + run + part(NSMaxRange(hit.range), end - NSMaxRange(hit.range))
    }

    private func refresh() async {
        let request = query, revision = model.searchRevision
        result = nil
        error = nil
        guard !request.text.isEmpty else { selected = nil; return }
        do {
            try await Task.sleep(for: .milliseconds(190))
            guard let file = model.content else { return }
            let sources = request.notes ? file.footnotes : [0: file.text.string]
            let task = Task.detached(priority: .userInitiated) {
                try WordFindResult.search(request, revision: revision, sources: sources)
            }
            let output = try await withTaskCancellationHandler(operation: { try await task.value },
                                                                onCancel: { task.cancel() })
            try Task.checkCancellation()
            guard revision == model.searchRevision, request == query else { return }
            result = output
            if let resume {
                self.resume = nil
                selected = nil
                if let next = output.hits.firstIndex(where: {
                    let key = $0.note ?? 0
                    return key > resume.0 || (key == resume.0 && $0.range.location >= resume.1)
                }) { select(next) }
            } else if let selected, !output.hits.indices.contains(selected) { self.selected = nil }
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func advance(_ step: Int) {
        guard let count = current?.hits.count, count > 0 else { return }
        select(((selected ?? (step > 0 ? -1 : 0)) + step + count) % count)
    }

    private func select(_ index: Int) {
        guard let current, current.hits.indices.contains(index), editor?.hasMarkedText() != true else { return }
        selected = index
        jump(current.hits[index])
    }

    private func perform(all: Bool) {
        guard let current, !current.hits.isEmpty, editor?.hasMarkedText() != true else { return }
        let index = all ? nil : (selected ?? 0)
        do {
            editor?.breakUndoCoalescing()
            let count = try replace(current, index)
            error = nil
            message = "已替换 \(count) 处"
            if let index, count > 0 {
                let hit = current.hits[index]
                resume = (hit.note ?? 0, hit.range.location + hit.replacement.utf16.count)
            } else if all { selected = nil }
            else { advance(1) }
        } catch { self.error = error.localizedDescription }
    }
}
