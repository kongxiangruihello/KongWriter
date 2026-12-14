import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SourceEditor: View {
    static let toolbarHeight: CGFloat = 40
    @Binding var document: SourceFile
    let kind: WriterSourceKind
    let fileURL: URL?
    let save: () -> Void
    @State private var sessionID = UUID()
    @ObservedObject private var workspace = WriterWorkspace.shared
    @Environment(\.scenePhase) private var phase
    @State private var editor: NSTextView?
    @State private var preview = ""
    @State private var showPreview = false
    @State private var openingBrowser = false
    @StateObject private var writing = ImmersiveWriting()
    @AppStorage("markdownFocusParagraph") private var focusParagraph = false
    private var immersive: Bool { writing.active }
    @State private var showTags = false
    @State private var trackedURL: URL?
    @State private var originalChanged = false
    @State private var failure = ""
    @AppStorage("writerPlainTextPointSize") private var plainTextPointSize = 14
    @State private var pasteReview: PasteReview?
    @State private var showSyntax = false
    @State private var showOutline = false
    @AppStorage("writerMarkupPointSize") private var markupPointSize = 14

    private var pointSize: Binding<Int> {
        kind == .plain ? $plainTextPointSize : $markupPointSize
    }

    var body: some View {
        VStack(spacing: 0) {
            if !immersive { sourceToolbar }
            StorageNotice(url: fileURL)
            if originalChanged { conflictNotice }
            HSplitView {
                SourceTextView(text: $document.text, view: $editor, pointSize: CGFloat(pointSize.wrappedValue),
                               kind: kind, immersive: immersive, focusParagraph: focusParagraph, toggleFocus: toggleFocus,
                               initialCaret: fileURL.flatMap { workspace.entry(for: $0)?.caret } ?? (fileURL == nil && kind == .html ? MarkupTools.bodyStart(in: document.text) : nil),
                               selectionChanged: { caret in
                                   if let fileURL { workspace.remember(fileURL, chapter: nil, caret: caret) }
                               })
                    .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel(kind == .html ? "HTML 源码" : "\(kind.title) 正文")
                if showPreview && kind == .html {
                    HTMLPreviewPane(source: preview).frame(minWidth: 162, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .overlay(alignment: .topTrailing) {
                if immersive {
                    ImmersiveWritingControls(focusParagraph: $focusParagraph, exit: toggleFocus)
                }
            }
            if !immersive { Divider() }
            // Keep the autosave task mounted and surface save failures even in focus mode.
            WritingSaveStatus(editor: editor, url: fileURL, copy: saveCopy, quiet: immersive)
            if !immersive {
                HStack {
                    Text("\(kind.title) · .\(kind.suffix)")
                    if let fileURL {
                        let tags = workspace.entry(for: fileURL)?.tagNames ?? []
                        Button { showTags = true } label: {
                            Label(tags.isEmpty ? "标签" : tags.joined(separator: " · "), systemImage: "tag")
                                .lineLimit(1)
                        }.buttonStyle(.plain).help("编辑标签…")
                    }
                    Spacer()
                    Text("\(document.text.count) 字符").monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
        .frame(minWidth: 400, minHeight: 380)
        .onAppear {
            track(fileURL)
            showPreview = kind == .html
        }
        .onChange(of: document.text) { old, _ in
            if let fileURL { workspace.edited(fileURL, chapterName: kind.title, historyID: sessionID) }
            if historyTask == nil {
                RecoverySession.begin(sessionID)
                var before = document
                before.text = old
                record(before)
            }
            if periodicHistory == nil {
                periodicHistory = Task {
                    do { try await Task.sleep(for: .seconds(10)) } catch { return }
                    periodicHistory = nil
                    record(document)
                }
            }
            historyTask?.cancel()
            historyTask = Task {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                periodicHistory?.cancel()
                periodicHistory = nil
                record(document)
            }
        }
        .onChange(of: fileURL) { track(fileURL) }
        .onChange(of: phase) { if phase == .active { inspectOriginal() } }
        .onDisappear {
            periodicHistory?.cancel()
            periodicHistory = nil
            if historyTask != nil {
                historyTask?.cancel()
                historyTask = nil
                record(document, finishing: true)
            }
            workspace.persist()
            if let trackedURL { workspace.closed(trackedURL) }
        }
        .task(id: PreviewRequest(text: document.text, enabled: showPreview)) {
            guard showPreview, kind == .html else { return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            if !Task.isCancelled { preview = document.text }
        }
        .alert("文件操作未完成", isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })) {
            Button("关闭", role: .cancel) { failure = "" }
        } message: { Text(failure) }
        .sheet(item: $pasteReview) { review in
            PlainTextPasteSheet(text: review.text, allowLineJoining: kind != .html) { applyPaste($0, review: review) }
        }
        .sheet(isPresented: $showTags) { if let fileURL { FileTagSheet(url: fileURL) } }
        .sheet(isPresented: $showSyntax) { syntaxReference }
    }

    private func toggleFocus() {
        guard let md = editor as? WritingTextView else { return }
        writing.toggle(md)
    }

    private struct PreviewRequest: Hashable {
        let text: String
        let enabled: Bool
    }

    private enum ToolbarCommand: Hashable {
        case fontSize, replace, redo, paragraph, paste, pdf, word, heading, bold, italic, insert
    }

    private var optionalCommands: [ToolbarCommand] {
        if kind == .plain { [.paragraph, .fontSize, .replace, .redo, .paste, .pdf, .word] }
        else { [.heading, .insert, .bold, .italic, .replace, .redo, .fontSize] }
    }

    var sourceToolbar: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((0...optionalCommands.count).reversed(), id: \.self) { count in
                toolbarRow(visibleCount: count)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Self.toolbarHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityIdentifier(kind == .plain ? "writer-plain-text-toolbar" : "writer-markup-toolbar")
        .popover(isPresented: $showOutline, arrowEdge: .bottom) { outline }
    }

    private func toolbarRow(visibleCount: Int) -> some View {
        let visible = Set(optionalCommands.prefix(visibleCount))
        let formatCommands: [ToolbarCommand] = kind == .plain ? [.paragraph, .paste, .pdf, .word] : [.heading, .bold, .italic, .insert]
        return ToolbarItems {
            tool("保存（⌘S）", symbol: "square.and.arrow.down", action: save)
            if visible.contains(.fontSize) { toolbarCommand(.fontSize, inMenu: false) }
            tool("查找（⌘F）", symbol: "magnifyingglass") { find(.showFindInterface) }
            if visible.contains(.replace) { toolbarCommand(.replace, inMenu: false) }
            tool("撤销（⌘Z）", symbol: "arrow.uturn.backward") { replayUndo() }
            if visible.contains(.redo) { toolbarCommand(.redo, inMenu: false) }
            ForEach(formatCommands.filter(visible.contains), id: \.self) { command in
                toolbarCommand(command, inMenu: false)
            }
            if kind == .html {
                previewButton
                browserPreviewButton
            }
            if kind != .html {
                tool("沉浸式写作（⌘D）", symbol: "arrow.up.left.and.arrow.down.right", action: toggleFocus)
            }
            moreMenu(hidden: optionalCommands.dropFirst(visibleCount))
        }
    }

    @ViewBuilder private func toolbarCommand(_ command: ToolbarCommand, inMenu: Bool) -> some View {
        switch command {
        case .fontSize: fontSizeMenu(iconOnly: !inMenu)
        case .replace: commandButton("查找并替换", "arrow.left.arrow.right", inMenu: inMenu) { find(.showReplaceInterface) }
        case .redo: commandButton("重做（⇧⌘Z）", "arrow.uturn.forward", inMenu: inMenu) { replayUndo(redo: true) }
        case .paragraph: paragraphMenu
        case .paste: commandButton("整理粘贴…", "doc.on.clipboard", inMenu: inMenu, action: preparePaste)
        case .pdf: commandButton("导出 PDF…", "doc.richtext", inMenu: inMenu) { exportSource(.pdf) }
        case .word: commandButton("导出 Word…", "doc.text", inMenu: inMenu) { exportSource(.word) }
        case .heading: headingMenu
        case .bold: commandButton("粗体", "bold", inMenu: inMenu) { insertMarkup(.bold) }
        case .italic: commandButton("斜体", "italic", inMenu: inMenu) { insertMarkup(.italic) }
        case .insert: insertionMenu
        }
    }

    @ViewBuilder private func commandButton(_ title: String, _ symbol: String, inMenu: Bool,
                                            action: @escaping () -> Void) -> some View {
        if inMenu { Button(title, action: action) }
        else { tool(title, symbol: symbol, action: action) }
    }

    private func moreMenu(hidden: ArraySlice<ToolbarCommand>) -> some View {
        Menu {
            if !hidden.isEmpty {
                ForEach(hidden, id: \.self) { command in toolbarCommand(command, inMenu: true) }
                Divider()
            }
            if kind != .html {
                Button("沉浸式写作（⌘D）", action: toggleFocus)
                Toggle("沉浸式写作时聚焦当前段落", isOn: $focusParagraph)
                Divider()
            } else {
                Button("代码补全（⌥Esc）") { (editor as? HTMLTextView)?.requestCompletion() }
                Divider()
            }
            if kind == .markdown {
                Button("文章大纲…") { showOutline = true }
                paragraphMenu
            }
            if kind != .plain {
                Button("整理粘贴…", action: preparePaste)
                Button("导出 PDF…") { exportSource(.pdf) }
                Button("导出 Word…") { exportSource(.word) }
                Button(kind == .markdown ? "快捷键与语法参考…" : "语法参考…") { showSyntax = true }
                Divider()
            }
            Button("另存副本…", action: saveCopy)
            if let fileURL {
                Button(workspace.entry(for: fileURL)?.favorite == true ? "取消收藏" : "收藏文件") {
                    workspace.toggleFavorite(fileURL)
                }
            }
        } label: { Label("更多", systemImage: "ellipsis.circle") }
        .help("更多编辑操作")
    }

    private func fontSizeMenu(iconOnly: Bool) -> some View {
        Menu {
            Picker("显示字号", selection: pointSize) {
                ForEach([11, 12, 14, 16, 18, 20, 24], id: \.self) { Text("\($0) 点").tag($0) }
            }
        } label: {
            if iconOnly { Label("显示字号", systemImage: "textformat.size").labelStyle(.iconOnly) }
            else { Text("显示字号") }
        }.help("调整屏幕显示字号")
    }

    private var paragraphMenu: some View {
        Menu("段落") {
            ForEach(PlainTextTools.ParagraphAction.allCases, id: \.self) { action in
                Button(action.rawValue) { editParagraph(action) }
            }
        }
    }

    private var headingMenu: some View {
        Menu("标题") {
            if kind == .markdown { Button("正文（⌘0）") { insertMarkup(.heading(0)) } }
            ForEach(1...6, id: \.self) { level in
                Button("标题 \(level)") { insertMarkup(.heading(level)) }
            }
        }
    }

    private var insertionMenu: some View {
        Menu("插入") {
            if kind == .html {
                Button("CSS 样式表") {
                    guard let editor, !editor.hasMarkedText() else { return }
                    let edit = CSSSyntax.styleInsertion(in: editor.string)
                    editor.breakUndoCoalescing()
                    editor.insertText(edit.text, replacementRange: edit.range)
                    editor.setSelectedRange(edit.selection)
                    editor.scrollRangeToVisible(edit.selection)
                    editor.breakUndoCoalescing()
                    editor.window?.makeFirstResponder(editor)
                }
            }
            ForEach(MarkupTools.Command.insertionItems(for: kind), id: \.self) { command in
                Button(command.title) { insertMarkup(command) }
            }
        }
    }

    private var previewButton: some View {
        Button { showPreview.toggle() } label: {
            Label("分栏预览", systemImage: "rectangle.split.2x1")
                .labelStyle(.iconOnly).frame(width: 24, height: 24)
                .foregroundStyle(showPreview ? Color.accentColor : Color.primary)
        }
        .help(showPreview ? "隐藏右侧预览" : "显示右侧预览")
        .accessibilityAddTraits(showPreview ? .isSelected : [])
    }

    private var browserPreviewButton: some View {
        Button {
            guard !openingBrowser, let html = editor as? HTMLTextView else { return }
            openingBrowser = true
            Task { @MainActor in
                defer { openingBrowser = false }
                do {
                    try await html.openBrowserPreview { message in
                        failure = "无法打开浏览器预览。\n" + message
                    }
                }
                catch { failure = "无法打开浏览器预览。\n" + error.localizedDescription }
            }
        } label: {
            Label("预览", systemImage: "safari")
                .labelStyle(.titleAndIcon).fixedSize().frame(height: 24)
        }
        .disabled(openingBrowser)
        .accessibilityLabel("在默认浏览器中预览")
        .accessibilityIdentifier("writer-html-browser-preview")
        .help("在默认浏览器中预览当前页面。浏览器可运行脚本并加载外部资源，请只预览可信页面。")
    }

    private var outline: some View {
        let headings = MarkupTools.markdownHeadings(in: document.text)
        return ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                if headings.isEmpty { Text("添加标题后，可从这里跳转。").foregroundStyle(.secondary) }
                ForEach(headings) { heading in
                    Button {
                        showOutline = false
                        guard let editor, !editor.hasMarkedText(), editor.string == document.text else { return }
                        editor.setSelectedRange(NSRange(location: heading.id, length: 0))
                        editor.scrollRangeToVisible(editor.selectedRange())
                        editor.window?.makeFirstResponder(editor)
                    } label: {
                        Text(heading.title).lineLimit(1).padding(.leading, CGFloat(heading.level - 1) * 8)
                    }.buttonStyle(.plain)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }.frame(width: 280, height: 190)
        .accessibilityLabel("Markdown 文章大纲")
    }

    private var syntaxReference: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(kind.title) 语法参考").font(.headline)
            if kind == .markdown {
                Text("⌘B 粗体　⌘I 斜体　⌘K 链接　⇧⌘C 行内代码\n⌘1–6 标题　⌘0 正文　⇧⌘J 引用\n⇧⌘U 无序列表　⇧⌘O 有序列表　⇧⌘T 任务\n⌘D 沉浸式写作　Esc 退出沉浸式写作\n移到右上角可切换段落聚焦或退出全屏写作")
                    .lineSpacing(5)
                Divider()
            }
            if kind == .html {
                Text("""
                HTML 输入 < 或属性名前缀可查看建议，输入 > 自动配对。
                CSS 可用「插入」添加 <style>，也可在 style="" 内编写。输入属性名或值的开头即可补全。
                JavaScript 在 <script> 或 onclick 等事件中输入 document.、console. 或变量名前缀即可补全。
                ⌥Esc 手动唤出，↑ ↓ 选择，Tab 或回车确认，Esc 关闭。
                分栏预览仅显示文稿内的样式，不运行脚本或加载外部资源。
                点「预览」用默认浏览器打开当前页面。浏览器可运行脚本并加载外部资源，请只预览可信页面。
                """)
                    .lineSpacing(5)
                Divider()
            }
            Text(verbatim: MarkupTools.syntaxExample(for: kind))
                .font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Spacer()
                Button("完成") { showSyntax = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 440)
    }

    private func tool(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).frame(width: 24, height: 24)
        }.help(title)
    }

    private func find(_ action: NSTextFinder.Action) {
        guard let editor else { return }
        let item = NSMenuItem()
        item.tag = action.rawValue
        editor.window?.makeFirstResponder(editor)
        editor.performTextFinderAction(item)
    }

    private func replayUndo(redo: Bool = false) {
        guard let editor, !editor.hasMarkedText(), let manager = editor.undoManager else { return }
        if redo, manager.canRedo { manager.redo() }
        if !redo, manager.canUndo { manager.undo() }
        editor.window?.makeFirstResponder(editor)
    }

    private func editParagraph(_ action: PlainTextTools.ParagraphAction) {
        guard let editor, !editor.hasMarkedText(),
              let edit = PlainTextTools.paragraph(action, text: editor.string, selection: editor.selectedRange()) else { return }
        editor.breakUndoCoalescing()
        editor.insertText(edit.text, replacementRange: edit.range)
        editor.setSelectedRange(edit.selection)
        editor.window?.makeFirstResponder(editor)
    }

    private func preparePaste() {
        guard let editor, !editor.hasMarkedText() else { return }
        let range = editor.selectedRange()
        let original = editor.string
        let value = range.length > 0 ? (original as NSString).substring(with: range)
            : NSPasteboard.general.string(forType: .string) ?? ""
        guard !value.isEmpty else { return }
        pasteReview = PasteReview(text: value, original: original, range: range)
    }

    private func applyPaste(_ value: String, review: PasteReview) {
        guard let editor, !editor.hasMarkedText(), editor.string == review.original else {
            failure = "正文已变化，请重新打开整理粘贴。"
            return
        }
        editor.breakUndoCoalescing()
        editor.insertText(value, replacementRange: review.range)
        editor.breakUndoCoalescing()
    }

    private struct PasteReview: Identifiable {
        let id = UUID()
        let text: String
        let original: String
        let range: NSRange
    }

    private func exportSource(_ format: PlainTextTools.ExportFormat) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "文稿") + "." + format.suffix
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if kind == .plain {
                try format.write(document.text, to: url)
            } else {
                try format.write(MarkupTools.exportText(document.text, kind: kind), to: url)
            }
        }
        catch { failure = error.localizedDescription }
    }

    private var conflictNotice: some View {
        HStack {
            Label("磁盘上的文件已改变，当前编辑仍保留。", systemImage: "exclamationmark.triangle")
            Spacer()
            Button("另存副本…", action: saveCopy)
        }.font(.callout).padding(10).background(.yellow.opacity(0.17))
    }

    @State private var historyTask: Task<Void, Never>?

    @State private var periodicHistory: Task<Void, Never>?

    private func record(_ source: SourceFile, finishing: Bool = false) {
        let id = sessionID
        let name = fileURL?.deletingPathExtension().lastPathComponent ?? "未命名"
        let suffix = kind.suffix
        Task {
            do {
                try await WritingHistory.shared.record(id: id, name: name, suffix: suffix, bytes: source.copyData())
                if finishing { RecoverySession.end(id) }
            }
            catch { failure = error.localizedDescription }
        }
    }

    private func track(_ url: URL?) {
        guard trackedURL != url else { return }
        if let trackedURL { workspace.closed(trackedURL) }
        trackedURL = url
        if let url {
            workspace.opened(url)
            if historyTask == nil, let previous = workspace.entry(for: url)?.historyID { sessionID = previous }
            if historyTask != nil { workspace.edited(url, chapterName: kind.title, historyID: sessionID) }
        }
        inspectOriginal()
    }

    private func inspectOriginal() {
        guard let fileURL else { originalChanged = false; return }
        let data = try? ManuscriptVersions.read(fileURL, limit: SourceBytes.limit)
        originalChanged = data.map { !document.saveBaseline.accepts($0) } ?? true
        document.saveBaseline.markExternalChange(originalChanged)
    }

    private func saveCopy() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [kind.type]
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "文稿") + "-副本." + kind.suffix
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try DocxTransfer.writeExclusive(document.copyData(), to: url) }
        catch { failure = error.localizedDescription }
    }

    private func insertMarkup(_ command: MarkupTools.Command) {
        if let editor = editor as? MarkdownTextView { editor.applyMarkdown(command); return }
        guard let editor, !editor.hasMarkedText(),
              let edit = MarkupTools.edit(command, kind: kind, source: editor.string,
                                          selection: editor.selectedRange()) else { return }
        editor.breakUndoCoalescing()
        editor.insertText(edit.text, replacementRange: edit.range)
        editor.setSelectedRange(edit.selection)
        editor.breakUndoCoalescing()
        editor.window?.makeFirstResponder(editor)
    }
}

private struct PlainTextPasteSheet: View {
    let text: String
    let allowLineJoining: Bool
    let insert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var joinLines = false
    @State private var dehyphenate = false
    @State private var compactSpaces = false

    var body: some View {
        let prepared = joinLines ? PlainTextTools.joinLines(text, dehyphenate: dehyphenate, compactSpaces: compactSpaces) : text
        VStack(alignment: .leading, spacing: 12) {
            Text("整理粘贴").font(.headline)
            if allowLineJoining {
                Picker("粘贴方式", selection: $joinLines) {
                    Text("原样").tag(false)
                    Text("合并段内断行").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            if joinLines {
                HStack {
                    Toggle("合并英文行末断字", isOn: $dehyphenate)
                    Toggle("清理多余空格", isOn: $compactSpaces)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                preview("原始文字", text)
                preview("整理结果", prepared)
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("采用整理结果") { insert(prepared); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 580)
    }

    private func preview(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(verbatim: text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 160)
        }
    }
}

private struct SourceTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var view: NSTextView?
    let pointSize: CGFloat
    let kind: WriterSourceKind
    let immersive: Bool
    let focusParagraph: Bool
    let toggleFocus: () -> Void
    let initialCaret: Int?
    let selectionChanged: (Int) -> Void

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor: WordDropTextView
        switch kind {
        case .markdown: editor = MarkdownTextView(usingTextLayoutManager: true)
        case .plain: editor = WritingTextView(usingTextLayoutManager: true)
        case .html: editor = HTMLTextView(usingTextLayoutManager: true)
        }
        editor.registerForDraggedTypes([.fileURL])
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.usesFindBar = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.font = .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        editor.textContainerInset = NSSize(width: 20, height: 18)
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.frame = NSRect(origin: .zero, size: scroll.contentSize)
        editor.string = text
        if let initialCaret {
            let range = NSRange(location: min(max(0, initialCaret), text.utf16.count), length: 0)
            editor.setSelectedRange(range)
            editor.scrollRangeToVisible(range)
        }
        editor.delegate = context.coordinator
        scroll.documentView = editor
        if let md = editor as? WritingTextView {
            md.toggleFocus = toggleFocus
            md.presentation.configure(md, size: pointSize, immersive: immersive, focusParagraph: focusParagraph)
        }
        if let html = editor as? HTMLTextView { html.scheduleColors() }
        let output = $view
        Task { @MainActor in
            output.wrappedValue = editor
            if let window = editor.window, !(window.firstResponder is NSTextView) {
                window.makeFirstResponder(editor)
            }
        }
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        (scroll.documentView as? HTMLTextView)?.stopEditingHTML()
        if let md = scroll.documentView as? WritingTextView { md.toggleFocus = nil }
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.selectionChanged = selectionChanged
        guard let editor = scroll.documentView as? NSTextView, !editor.hasMarkedText() else { return }
        if let md = editor as? WritingTextView {
            md.toggleFocus = toggleFocus
            md.presentation.configure(md, size: pointSize, immersive: immersive, focusParagraph: focusParagraph)
        } else if editor.font?.pointSize != pointSize {
            editor.font = .monospacedSystemFont(ofSize: pointSize, weight: .regular)
            (editor as? HTMLTextView)?.scheduleColors()
        }
        guard editor.string != text else { return }
        let old = editor.selectedRange().location
        editor.string = text
        (editor as? HTMLTextView)?.scheduleColors()
        editor.setSelectedRange(NSRange(location: min(old, text.utf16.count), length: 0))
        if let md = editor as? WritingTextView {
            md.presentation.configure(md, size: pointSize, immersive: immersive, focusParagraph: focusParagraph, reset: true)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var selectionChanged: ((Int) -> Void)?
        func textViewDidChangeSelection(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, editor.selectedRange().location != NSNotFound else { return }
            if let md = editor as? WritingTextView { md.presentation.schedule(md) }
            (editor as? HTMLTextView)?.checkCompletionPosition()
            selectionChanged?(editor.selectedRange().location)
        }
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            (textView as? WritingTextView)?.presentation.willEdit(range, replacement: replacementString)
            return true
        }

        func textDidChange(_ notification: Notification) {
            (notification.object as? HTMLTextView)?.scheduleColors()
            if let md = notification.object as? WritingTextView { md.presentation.schedule(md, changed: true) }
            guard let editor = notification.object as? NSTextView, !editor.hasMarkedText(),
                  text.wrappedValue != editor.string else { return }
            text.wrappedValue = editor.string
        }
    }
}
