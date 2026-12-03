import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SourceEditor: View {
    @Binding var document: SourceFile
    let kind: WriterSourceKind
    let fileURL: URL?
    let save: () -> Void
    @ObservedObject private var workspace = WriterWorkspace.shared
    @Environment(\.scenePhase) private var phase
    @State private var editor: NSTextView?
    @State private var preview: [SourcePreviewBlock] = []
    @State private var showPreview = false
    @State private var trackedURL: URL?
    @State private var originalChanged = false
    @State private var failure = ""
    @AppStorage("writerPlainTextPointSize") private var plainTextPointSize = 14
    @State private var pasteReview: PasteReview?

    var body: some View {
        VStack(spacing: 0) {
            if kind == .plain { plainTextToolbar }
            if originalChanged { conflictNotice }
            HSplitView {
                SourceTextView(text: $document.text, view: $editor, pointSize: kind == .plain ? CGFloat(plainTextPointSize) : 14)
                    .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("\(kind.title) 源码")
                if showPreview && kind != .plain {
                    SourcePreviewPane(blocks: preview).frame(minWidth: 250, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Text("\(kind.title) · .\(kind.suffix)")
                Spacer()
                Text("\(document.text.count) 字符").monospacedDigit()
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.vertical, 6)
        }
        .frame(minWidth: 540, minHeight: 380)
        .toolbar { if kind != .plain { sourceToolbar } }
        .onAppear {
            track(fileURL)
            showPreview = kind != .plain
        }
        .onChange(of: fileURL) { track(fileURL) }
        .onChange(of: phase) { if phase == .active { inspectOriginal() } }
        .onDisappear { if let trackedURL { workspace.closed(trackedURL) } }
        .task(id: PreviewRequest(text: document.text, enabled: showPreview)) {
            guard showPreview, kind != .plain else { return }
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            let source = document.text
            let format = kind
            let rendered = await Task.detached(priority: .userInitiated) {
                SourceMarkup.blocks(source, kind: format)
            }.value
            if !Task.isCancelled { preview = rendered }
        }
        .alert("文件操作未完成", isPresented: Binding(get: { !failure.isEmpty }, set: { if !$0 { failure = "" } })) {
            Button("关闭", role: .cancel) { failure = "" }
        } message: { Text(failure) }
        .sheet(item: $pasteReview) { review in
            PlainTextPasteSheet(text: review.text) { applyPaste($0, review: review) }
        }
    }

    private struct PreviewRequest: Hashable {
        let text: String
        let enabled: Bool
    }

    @ToolbarContentBuilder
    private var sourceToolbar: some ToolbarContent {
        ToolbarItemGroup {
            if kind != .plain {
                Menu {
                    Button("标题") { line(markdown: "# ", html: ("<h1>", "</h1>")) }
                    Button("粗体") { wrap(markdown: "**", html: ("<strong>", "</strong>"), placeholder: "文字") }
                    Button("斜体") { wrap(markdown: "*", html: ("<em>", "</em>"), placeholder: "文字") }
                    Button("链接") { wrap(markdown: "[", suffix: "](https://)", html: ("<a href=\"https://\">", "</a>"), placeholder: "链接文字") }
                    Button("项目符号") { line(markdown: "- ", html: ("<ul>\n  <li>", "</li>\n</ul>")) }
                    Button("代码块") { wrap(markdown: "\n```\n", suffix: "\n```\n", html: ("<pre><code>", "</code></pre>"), placeholder: "代码") }
                } label: { Label("插入格式", systemImage: "textformat") }
                Button { showPreview.toggle() } label: { Label("预览", systemImage: "rectangle.split.2x1") }
                    .foregroundStyle(showPreview ? Color.accentColor : Color.primary)
            }
            Button { find(.showFindInterface) } label: { Label("查找", systemImage: "magnifyingglass") }
            if let fileURL {
                Button { workspace.toggleFavorite(fileURL) } label: {
                    Label("收藏", systemImage: workspace.entry(for: fileURL)?.favorite == true ? "star.fill" : "star")
                }
            }
        }
    }

    private var plainTextToolbar: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                tool("保存（⌘S）", symbol: "square.and.arrow.down", action: save)
                Menu {
                    Picker("显示字号", selection: $plainTextPointSize) {
                        ForEach([11, 12, 14, 16, 18, 20, 24], id: \.self) { Text("\($0) 点").tag($0) }
                    }
                } label: { Label("字号", systemImage: "textformat.size").labelStyle(.iconOnly) }
                .help("调整屏幕显示字号")
                Divider().frame(height: 18).padding(.horizontal, 3)
                tool("查找（⌘F）", symbol: "magnifyingglass") { find(.showFindInterface) }
                tool("查找并替换", symbol: "arrow.left.arrow.right") { find(.showReplaceInterface) }
                tool("撤销（⌘Z）", symbol: "arrow.uturn.backward") { replayUndo() }
                tool("重做（⇧⌘Z）", symbol: "arrow.uturn.forward") { replayUndo(redo: true) }
                Menu("段落") {
                    ForEach(PlainTextTools.ParagraphAction.allCases, id: \.self) { action in
                        Button(action.rawValue) { editParagraph(action) }
                    }
                }
                tool("整理粘贴…", symbol: "doc.on.clipboard", action: preparePaste)
                Divider().frame(height: 18).padding(.horizontal, 3)
                tool("导出 PDF…", symbol: "doc.richtext") { exportPlainText(.pdf) }
                tool("导出 Word…", symbol: "doc.text") { exportPlainText(.word) }
                Menu {
                    Button("另存副本…", action: saveCopy)
                    if let fileURL {
                        Button(workspace.entry(for: fileURL)?.favorite == true ? "取消收藏" : "收藏文件") {
                            workspace.toggleFavorite(fileURL)
                        }
                    }
                } label: { Label("更多操作", systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
                .help("更多操作")
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12).padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
        .frame(height: 40)
        .frame(maxWidth: .infinity, alignment: .leading)
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityIdentifier("writer-plain-text-toolbar")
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

    private func exportPlainText(_ format: PlainTextTools.ExportFormat) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.type]
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.nameFieldStringValue = (fileURL?.deletingPathExtension().lastPathComponent ?? "文稿") + "." + format.suffix
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try format.write(document.text, to: url) }
        catch { failure = error.localizedDescription }
    }

    private var conflictNotice: some View {
        HStack {
            Label("磁盘上的文件已改变，当前编辑仍保留。", systemImage: "exclamationmark.triangle")
            Spacer()
            Button("另存副本…", action: saveCopy)
        }.font(.callout).padding(10).background(.yellow.opacity(0.17))
    }

    private func track(_ url: URL?) {
        guard trackedURL != url else { return }
        if let trackedURL { workspace.closed(trackedURL) }
        trackedURL = url
        if let url { workspace.opened(url) }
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

    private func wrap(markdown: String, suffix: String? = nil, html: (String, String), placeholder: String) {
        guard let editor, !editor.hasMarkedText() else { return }
        let range = editor.selectedRange()
        let content = (editor.string as NSString).substring(with: range)
        let pair = kind == .html ? html : (markdown, suffix ?? markdown)
        let value = content.isEmpty ? placeholder : content
        editor.insertText(pair.0 + value + pair.1, replacementRange: range)
        editor.setSelectedRange(NSRange(location: range.location + pair.0.utf16.count, length: value.utf16.count))
    }

    private func line(markdown: String, html: (String, String)) {
        guard let editor, !editor.hasMarkedText() else { return }
        if kind == .html { wrap(markdown: "", html: html, placeholder: "文字"); return }
        let range = (editor.string as NSString).lineRange(for: editor.selectedRange())
        let original = (editor.string as NSString).substring(with: range)
        let ending = original.hasSuffix("\n")
        let body = ending ? String(original.dropLast()) : original
        let revised = body.components(separatedBy: "\n").map { markdown + $0 }.joined(separator: "\n") + (ending ? "\n" : "")
        editor.insertText(revised, replacementRange: range)
    }
}

private struct PlainTextPasteSheet: View {
    let text: String
    let insert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var joinLines = false
    @State private var dehyphenate = false
    @State private var compactSpaces = false

    var body: some View {
        let prepared = joinLines ? PlainTextTools.joinLines(text, dehyphenate: dehyphenate, compactSpaces: compactSpaces) : text
        VStack(alignment: .leading, spacing: 12) {
            Text("整理粘贴").font(.headline)
            Picker("粘贴方式", selection: $joinLines) {
                Text("原样").tag(false)
                Text("合并段内断行").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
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

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let editor = NSTextView(usingTextLayoutManager: true)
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
        editor.delegate = context.coordinator
        scroll.documentView = editor
        let output = $view
        Task { @MainActor in output.wrappedValue = editor }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let editor = scroll.documentView as? NSTextView, !editor.hasMarkedText() else { return }
        if editor.font?.pointSize != pointSize {
            editor.font = .monospacedSystemFont(ofSize: pointSize, weight: .regular)
        }
        guard editor.string != text else { return }
        let old = editor.selectedRange().location
        editor.string = text
        editor.setSelectedRange(NSRange(location: min(old, text.utf16.count), length: 0))
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? NSTextView, !editor.hasMarkedText(),
                  text.wrappedValue != editor.string else { return }
            text.wrappedValue = editor.string
        }
    }
}
