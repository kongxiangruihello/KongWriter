import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SourceEditor: View {
    @Binding var document: SourceFile
    let kind: WriterSourceKind
    let fileURL: URL?
    @ObservedObject private var workspace = WriterWorkspace.shared
    @Environment(\.scenePhase) private var phase
    @State private var editor: NSTextView?
    @State private var preview: [SourcePreviewBlock] = []
    @State private var showPreview = false
    @State private var trackedURL: URL?
    @State private var originalChanged = false
    @State private var failure = ""

    var body: some View {
        VStack(spacing: 0) {
            if originalChanged { conflictNotice }
            HSplitView {
                SourceTextView(text: $document.text, view: $editor)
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
        .toolbar { sourceToolbar }
        .onAppear {
            track(fileURL)
            showPreview = kind != .plain
            let args = CommandLine.arguments
            if args.count == 4, args[1] == "--source-window-test" {
                try? Data(kind.rawValue.utf8).write(to: URL(fileURLWithPath: args[3]), options: .atomic)
            }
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
            Button { editor?.performTextFinderAction(findSender()) } label: { Label("查找", systemImage: "magnifyingglass") }
            if let fileURL {
                Button { workspace.toggleFavorite(fileURL) } label: {
                    Label("收藏", systemImage: workspace.entry(for: fileURL)?.favorite == true ? "star.fill" : "star")
                }
            }
        }
    }

    private var conflictNotice: some View {
        HStack {
            Label("磁盘上的文件已改变，当前编辑仍保留。", systemImage: "exclamationmark.triangle")
            Spacer()
            Button("另存副本…", action: saveCopy)
        }.font(.callout).padding(10).background(.yellow.opacity(0.17))
    }

    private func findSender() -> NSMenuItem {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        return item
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
        do { try DocxTransfer.writeExclusive(SourceBytes.encode(document.text, as: .utf8), to: url) }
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

private struct SourceTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var view: NSTextView?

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
        editor.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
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
        guard let editor = scroll.documentView as? NSTextView,
              editor.string != text, !editor.hasMarkedText() else { return }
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
