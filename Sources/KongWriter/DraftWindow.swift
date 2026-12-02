import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct DraftWindow: View {
    @Binding var document: DraftDocument
    @State private var activeChapter = 0
    @State private var editor: WriterTextView?
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var showOutline = true
    @State private var showInspector = false
    @State private var showSearch = false
    @State private var query = ""
    @State private var replacement = ""
    @State private var failure: String?
    @State private var notice: String?
    @State private var imported: DocxImport?
    @State private var importedName: String?
    @State private var preview: Data?
    @State private var showPreview = false
    @State private var fontName = ""
    @State private var size = 15.0
    @State private var lineSpace = 0.0
    @State private var paragraphSpace = 5.0
    @State private var showLibrary = false
    @State private var source = WriterSource()
    @State private var note = ""
    @State private var onlineRelease: WriterRelease?
    @State private var updateDialog = false
    @State private var checkingUpdates = false
    @State private var sourceURL: URL?
    @State private var showTransferConfirmation = false
    @AppStorage("writerIncludePrereleases") private var includePrereleases = true

    private var currentIndex: Int { min(activeChapter, document.chapters.count - 1) }
    private var chapter: Binding<WriterChapter> {
        let index = currentIndex
        return Binding(get: { document.chapters[index] }, set: { changed in
            guard document.chapters.indices.contains(index), document.chapters[index].id == changed.id else { return }
            document.chapters[index] = changed
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                if showOutline { outline.frame(minWidth: 160, idealWidth: 210, maxWidth: 340) }
                VStack(spacing: 0) {
                    if showSearch { searchBar }
                    if let imported, imported.readOnly {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("DOCX 兼容预览 · 只读").font(.headline)
                            Text(imported.unsupported.joined(separator: "、")).font(.callout)
                            Button("关闭预览") { self.imported = nil }
                            ScrollView(.vertical) {
                                Text(imported.text.string).frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                        }.padding()
                    } else {
                        EditorView(chapter: chapter, editorView: $editor, didSelect: { selection = $0 }) {
                            error in report(error)
                        }
                    }
                }.frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                if showInspector { inspector.frame(minWidth: 200, idealWidth: 245, maxWidth: 350) }
            }
            Divider()
            HStack {
                Text("第 \(currentIndex + 1) / \(document.chapters.count) 章")
                Spacer()
                Text(statistics).monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6)
        }
        .frame(minWidth: 600, minHeight: 430)
        .toolbar {
            ToolbarItemGroup {
                Button { showOutline.toggle() } label: { Label("大纲", systemImage: "sidebar.left") }
                    .foregroundStyle(showOutline ? Color.accentColor : .primary)
                Menu {
                    Button("导入 DOCX 或 TXT…", action: openTransfer)
                    Button("导入 KongFolio 摘录…", action: importExcerpt)
                } label: { Label("导入", systemImage: "square.and.arrow.down") }
                Menu {
                    Button("导出 Word 副本…") { showTransferConfirmation = true }
                    Button("导出 TXT…", action: exportText)
                    Button("导出 PDF…", action: exportPDF)
                    Button("保存 KongWriter 副本…", action: exportNative)
                } label: { Label("导出", systemImage: "square.and.arrow.up") }
                Menu {
                    ForEach(WriterParagraphStyle.allCases) { style in
                        Button(style.title) { editor?.useStyle(style) }
                    }
                    Divider()
                    Button("清除格式") { editor?.resetFormatting() }
                    Button("粘贴纯文本") { editor?.pasteAsPlainText(nil) }
                } label: { Label("段落样式", systemImage: "textformat") }
                Button { editor?.toggleWriterBold(nil) } label: { Label("粗体", systemImage: "bold") }
                    .foregroundStyle(fontTrait(.boldFontMask) ? Color.accentColor : .primary)
                Button { editor?.toggleWriterItalic(nil) } label: { Label("斜体", systemImage: "italic") }
                    .foregroundStyle(fontTrait(.italicFontMask) ? Color.accentColor : .primary)
                Button { showSearch.toggle() } label: { Label("查找与替换", systemImage: "magnifyingglass") }
                Button { presentPages() } label: { Label("分页预览", systemImage: "doc.richtext") }
                Button { showLibrary = true } label: { Label("脚注与文献", systemImage: "books.vertical") }
                Button { showInspector.toggle() } label: { Label("检查器", systemImage: "sidebar.right") }
                    .foregroundStyle(showInspector ? Color.accentColor : .primary)
                Menu {
                    Button(checkingUpdates ? "正在检查…" : "检查更新…", action: checkUpdates)
                        .disabled(checkingUpdates)
                    Toggle("包含预发行版", isOn: $includePrereleases)
                    Button("恢复最近检查点…", action: restoreCheckpoint)
                } label: { Label("更多", systemImage: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $showPreview) {
            if let preview {
                VStack {
                    HStack {
                        Text("A4 分页预览").font(.headline)
                        Spacer()
                        Button("关闭") { showPreview = false }
                    }.padding(.horizontal, 12).padding(.top, 12)
                    PagePreview(data: preview)
                }.frame(minWidth: 650, minHeight: 640)
            }
        }
        .sheet(isPresented: $showLibrary) { library }
        .confirmationDialog("导出 Word 副本", isPresented: $showTransferConfirmation, titleVisibility: .visible) {
            Button("继续选择新文件…", action: exportWord)
        } message: {
            Text("DOCX 副本支持基本段落样式、粗体和斜体。原生排版与学术资料请保存在 KongWriter 文稿中。")
        }
        .alert("检查更新", isPresented: $updateDialog) {
            if let onlineRelease {
                Button("打开 GitHub 下载页") { NSWorkspace.shared.open(onlineRelease.html_url) }
            }
            Button("关闭", role: .cancel) {}
        } message: {
            Text(onlineRelease.map { "发现新版本 \($0.tag_name)。请从 GitHub 下载。" } ?? "此更新渠道暂时没有更高版本。")
        }
        .alert("无法完成操作", isPresented: $failure.valuePresent) {
            Button("关闭") { failure = nil }
            Button("保存副本") { failure = nil; exportNative() }
        } message: { Text(failure ?? "") }
        .alert("KongWriter", isPresented: $notice.valuePresent) {
            Button("确定") { notice = nil }
        } message: { Text(notice ?? "") }
        .onChange(of: document) { _, changed in
            RecoveryCheckpoint.schedule(changed)
        }
        .onDisappear { RecoveryCheckpoint.flush() }
    }

    private var outline: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("章节与大纲").font(.headline)
                Spacer()
                Button { showOutline = false } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    .accessibilityLabel("关闭大纲")
            }.padding(10)
            List {
                Section("章节") {
                    ForEach(Array(document.chapters.enumerated()), id: \.element.id) { index, item in
                        Button(item.title) {
                            imported = nil
                            activeChapter = index
                        }.buttonStyle(.plain)
                            .foregroundStyle(index == currentIndex ? Color.accentColor : .primary)
                    }
                }
                Section("本章标题") {
                    ForEach(headingItems, id: \.offset) { item in
                        Button(item.title) { editor?.navigate(NSRange(location: item.offset, length: 0)) }
                            .buttonStyle(.plain).padding(.leading, CGFloat(max(0, item.level - 1)) * 8)
                    }
                }
            }.listStyle(.sidebar)
            HStack {
                Button { addChapter() } label: { Image(systemName: "plus") }.help("添加章节")
                Button { moveChapter(-1) } label: { Image(systemName: "arrow.up") }.disabled(currentIndex == 0).help("上移章节")
                Button { moveChapter(1) } label: { Image(systemName: "arrow.down") }
                    .disabled(currentIndex + 1 >= document.chapters.count).help("下移章节")
                Spacer()
                Button("目录", action: insertTOC)
            }.padding(8)
        }
    }

    private var inspector: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("格式与页面").font(.headline)
                Spacer()
                Button { showInspector = false } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
                    .accessibilityLabel("关闭检查器")
            }
            Form {
                TextField("章名", text: chapter.title)
                TextField("字体名称", text: $fontName, prompt: Text("系统字体"))
                Stepper("字号 \(Int(size)) pt", value: $size, in: 8...72)
                Stepper("行间距 \(Int(lineSpace)) pt", value: $lineSpace, in: 0...36)
                Stepper("段后间距 \(Int(paragraphSpace)) pt", value: $paragraphSpace, in: 0...48)
                Button("应用格式") {
                    editor?.updateFormatting(font: NSFont(name: fontName, size: size) ?? .systemFont(ofSize: size),
                                             lineSpacing: lineSpace, paragraphSpacing: paragraphSpace)
                }
                Stepper("A4 页边距 \(Int(document.margin)) pt", value: $document.margin, in: 36...144, step: 4)
            }
            Spacer()
        }.padding(10)
    }

    private var searchBar: some View {
        HStack {
            TextField("查找", text: $query).onSubmit { nextMatch() }
            Text("\(matches.count) 处").font(.caption)
            Button("下一处", action: nextMatch).disabled(matches.isEmpty)
            TextField("替换为", text: $replacement)
            Button("替换") { replaceMatch() }.disabled(matches.isEmpty)
            Button("全部替换") { replaceAll() }.disabled(matches.isEmpty)
            Button { showSearch = false } label: { Image(systemName: "xmark") }.accessibilityLabel("关闭查找")
        }.padding(7)
    }

    private var library: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("脚注与文献").font(.headline)
                Spacer()
                Button("关闭") { showLibrary = false }
            }
            HSplitView {
                VStack(alignment: .leading) {
                    TextField("脚注内容", text: $note, axis: .vertical)
                    Button("在光标处插入脚注", action: addNote).disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    List {
                        ForEach($document.notes) { $item in
                            HStack {
                                Button("注 \(item.number)") { navigateNote(item.number) }.buttonStyle(.plain)
                                TextField("注释", text: $item.text, axis: .vertical)
                            }
                        }
                    }
                }.frame(minWidth: 270)
                VStack(alignment: .leading) {
                    TextField("作者", text: $source.author)
                    TextField("书名或篇名", text: $source.title)
                    TextField("卷次", text: $source.volume)
                    TextField("版本或出版信息", text: $source.edition)
                    TextField("页码", text: $source.page)
                    Button("加入文献") {
                        document.sources.append(source)
                        source = WriterSource()
                    }.disabled(source.title.isEmpty)
                    List(document.sources) { item in
                        Button(item.citation) { insertText(item.citation); showLibrary = false }
                            .help("将引文插入正文")
                    }
                }.frame(minWidth: 270)
            }
        }.padding().frame(minWidth: 620, minHeight: 380)
    }

    private var headingItems: [(offset: Int, title: String, level: Int)] {
        guard let text = try? document.chapters[currentIndex].attributedText() else { return [] }
        return headings(in: text)
    }

    private var statistics: String {
        guard let storage = editor?.textStorage else { return "0 字" }
        let range = selection
        let text = selection.length > 0 && NSMaxRange(range) <= storage.length
            ? storage.attributedSubstring(from: range).string : storage.string
        let count = text.filter { !$0.isWhitespace && !$0.isPunctuation }.count
        return selection.length > 0 ? "选区 \(count) 字" : "本章 \(count) 字"
    }

    private var matches: [NSRange] {
        guard !query.isEmpty, let value = editor?.string as NSString? else { return [] }
        var results: [NSRange] = []
        var current = NSRange(location: 0, length: value.length)
        while current.length > 0 {
            let match = value.range(of: query, options: .caseInsensitive, range: current)
            guard match.location != NSNotFound, match.length > 0 else { break }
            results.append(match)
            current = NSRange(location: NSMaxRange(match), length: value.length - NSMaxRange(match))
        }
        return results
    }

    private func fontTrait(_ trait: NSFontTraitMask) -> Bool {
        guard let font = editor?.typingAttributes[.font] as? NSFont else { return false }
        return NSFontManager.shared.traits(of: font).contains(trait)
    }

    private func headings(in text: NSAttributedString) -> [(offset: Int, title: String, level: Int)] {
        let value = text.string as NSString
        var results: [(Int, String, Int)] = []
        var location = 0
        while location < value.length {
            let span = value.paragraphRange(for: NSRange(location: location, length: 0))
            let level = DocxTransfer.semanticStyle(in: text, at: location).headingLevel
            let title = value.substring(with: span).trimmingCharacters(in: .whitespacesAndNewlines)
            if level > 0 && !title.isEmpty { results.append((location, title, level)) }
            location = NSMaxRange(span)
        }
        return results
    }

    private func nextMatch() {
        guard let target = matches.first(where: { $0.location >= NSMaxRange(selection) }) ?? matches.first else { return }
        editor?.navigate(target)
    }

    private func replaceMatch() {
        guard let editor else { return }
        let range = editor.selectedRange()
        guard matches.contains(range) else { nextMatch(); return }
        editor.insertText(replacement, replacementRange: range)
    }

    private func replaceAll() {
        guard let editor else { return }
        let all = matches.reversed()
        editor.undoManager?.beginUndoGrouping()
        defer { editor.undoManager?.endUndoGrouping() }
        for range in all { editor.insertText(replacement, replacementRange: range) }
    }

    private func addChapter() {
        var item = WriterChapter()
        item.title = "第 \(document.chapters.count + 1) 章"
        document.chapters.append(item)
        activeChapter = document.chapters.count - 1
    }

    private func moveChapter(_ delta: Int) {
        let index = currentIndex
        let next = index + delta
        guard document.chapters.indices.contains(next) else { return }
        document.chapters.swapAt(index, next)
        activeChapter = next
    }

    private func insertTOC() {
        do {
            let items = headings(in: try document.compiledText())
            guard !items.isEmpty else {
                throw WordTransferError.incompatible("先为相应段落设置标题样式。")
            }
            let lines = items.map { String(repeating: "　", count: $0.level - 1) + $0.title }
            insertText("目录\n" + lines.joined(separator: "\n") + "\n\n")
        } catch { report(error) }
    }

    private func insertText(_ text: String) {
        guard let editor, imported?.readOnly != true else { return }
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    private func addNote() {
        guard editor != nil, imported?.readOnly != true else { return }
        let number = (document.notes.map(\.number).max() ?? 0) + 1
        document.notes.append(WriterNote(number: number, text: note))
        insertText("〔注\(number)〕")
        note = ""
        showLibrary = false
    }

    private func navigateNote(_ number: Int) {
        let marker = "〔注\(number)〕"
        for (index, chapter) in document.chapters.enumerated() {
            guard let contents = try? chapter.attributedText() else { continue }
            let range = (contents.string as NSString).range(of: marker)
            guard range.location != NSNotFound else { continue }
            activeChapter = index
            showLibrary = false
            Task { @MainActor in editor?.navigate(range) }
            return
        }
    }

    private func openTransfer() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wordOpenXML, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if url.pathExtension.lowercased() == "docx" {
                let result = try DocxTransfer.read(url)
                if result.readOnly {
                    imported = result
                } else {
                    try installImport(result.text, name: url.deletingPathExtension().lastPathComponent)
                    sourceURL = url
                }
            } else {
                let text = try String(contentsOf: url, encoding: .utf8)
                try installImport(NSAttributedString(string: text), name: url.deletingPathExtension().lastPathComponent)
            }
        } catch { report(error) }
    }

    private func installImport(_ text: NSAttributedString, name: String) throws {
        var next = WriterChapter()
        try next.update(from: text)
        next.title = name
        // Always add content independently rather than replacing an open user's draft.
        if document.chapters.count == 1 && (try? document.chapters[0].attributedText().length) == 0
            && document.notes.isEmpty && document.sources.isEmpty {
            document.chapters[0] = next
            activeChapter = 0
        } else {
            document.chapters.append(next)
            activeChapter = document.chapters.count - 1
        }
        importedName = name
        imported = nil
    }

    private func importExcerpt() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            struct Excerpt: Decodable {
                let text: String
                let source: String
                let page: Int
            }
            let excerpt = try JSONDecoder().decode(Excerpt.self, from: Data(contentsOf: url))
            guard !excerpt.text.isEmpty, !excerpt.source.isEmpty, excerpt.page > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            document.sources.append(WriterSource(title: excerpt.source, page: "第 \(excerpt.page) 页"))
            insertText(excerpt.text + "\n（\(excerpt.source)，第 \(excerpt.page) 页）")
        } catch { report(error) }
    }

    private func exportWord() {
        do {
            guard imported?.readOnly != true else {
                throw WordTransferError.incompatible("请关闭只读预览，再导出当前文稿。")
            }
            guard document.notes.isEmpty else {
                throw WordTransferError.incompatible("原生脚注尚不能写入 DOCX。请保存原生文稿或导出 PDF。")
            }
            let text = try document.compiledText()
            try export(type: .wordOpenXML, name: (importedName ?? "文稿") + "-编辑稿.docx") {
                try DocxTransfer.write(text, to: $0)
            }
        } catch { report(error) }
    }

    private func exportText() {
        do {
            let text = try document.compiledText().string + document.notes.map { "\n[\($0.number)] \($0.text)" }.joined()
            try export(type: .plainText, name: "文稿.txt") { try DocxTransfer.writeExclusive(Data(text.utf8), to: $0) }
        } catch { report(error) }
    }

    private func exportNative() {
        do {
            let data = try JSONEncoder().encode(document)
            try export(type: .kongWriter, name: (importedName ?? "文稿") + "-副本.kongwriter") {
                try DocxTransfer.writeExclusive(data, to: $0)
            }
        } catch { report(error) }
    }

    private func exportPDF() {
        do {
            let data = try PageComposer.pdf(for: document)
            try export(type: .pdf, name: "文稿.pdf") { try DocxTransfer.writeExclusive(data, to: $0) }
        } catch { report(error) }
    }

    private func export(type: UTType, name: String, writer: (URL) throws -> Void) throws {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if url.resolvingSymlinksInPath().standardizedFileURL == sourceURL?.resolvingSymlinksInPath().standardizedFileURL {
            throw WordTransferError.cannotOverwrite
        }
        try writer(url)
    }

    private func presentPages() {
        do {
            preview = try PageComposer.pdf(for: document)
            showPreview = true
        } catch { report(error) }
    }

    private func checkUpdates() {
        checkingUpdates = true
        Task { @MainActor in
            defer { checkingUpdates = false }
            do {
                onlineRelease = try await ReleaseUpdater.available(includingPrerelease: includePrereleases)
                updateDialog = true
            } catch { report(error) }
        }
    }

    private func restoreCheckpoint() {
        do {
            let checkpoint = try RecoveryCheckpoint.load()
            let restored = try checkpoint.compiledText()
            try installImport(restored, name: "恢复副本")
            let oldNotes = Set(document.notes.map(\.number))
            document.notes += checkpoint.notes.filter { !oldNotes.contains($0.number) }
            let oldSources = Set(document.sources.map(\.id))
            document.sources += checkpoint.sources.filter { !oldSources.contains($0.id) }
            notice = "已将最近检查点恢复为独立章节。"
        } catch { report(error) }
    }

    private func report(_ error: Error) {
        let message = error.localizedDescription
        Task { @MainActor in failure = message }
    }
}

private extension Optional where Wrapped == String {
    var valuePresent: Bool {
        get { self != nil }
        set { if !newValue { self = nil } }
    }
}
