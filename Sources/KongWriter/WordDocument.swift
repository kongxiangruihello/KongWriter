import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@objc(KongWriterWordDocument)
final class KongWriterWordDocument: NSDocument {
    private let model = WordDocumentModel()
    private nonisolated static let limit = 128 * 1024 * 1024

    override class var autosavesInPlace: Bool { true }
    override class var readableTypes: [String] { [UTType.wordOpenXML.identifier] }
    override class var writableTypes: [String] { readableTypes }

    nonisolated static func accepts(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "docx"
    }

    @discardableResult
    static func open(_ url: URL) throws -> KongWriterWordDocument {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        let controller = NSDocumentController.shared
        if let existing = controller.document(for: canonical) as? KongWriterWordDocument {
            existing.showWindows()
            return existing
        }
        let document = KongWriterWordDocument()
        document.fileType = UTType.wordOpenXML.identifier
        try document.read(from: canonical, ofType: UTType.wordOpenXML.identifier)
        document.fileURL = canonical
        controller.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        controller.noteNewRecentDocumentURL(canonical)
        return document
    }

    static func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wordOpenXML]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        _ = openDropped(panel.urls)
    }

    static func openDropped(_ urls: [URL]) -> Bool {
        let documents = urls.filter(accepts)
        for url in documents {
            do { try open(url) }
            catch { NSApp.presentError(error) }
        }
        return !documents.isEmpty
    }

    override func read(from url: URL, ofType typeName: String) throws {
        try read(from: ManuscriptVersions.read(url, limit: Self.limit), ofType: typeName)
    }

    override func read(from data: Data, ofType typeName: String) throws {
        // AppKit calls the synchronous read on the main thread by default.
        // Keep AppKit fonts and the observable window model on the main actor.
        if Thread.isMainThread {
            try MainActor.assumeIsolated { try load(data) }
        } else {
            try DispatchQueue.main.sync { try load(data) }
        }
    }

    private func load(_ data: Data) throws {
        let imported = try DocxTransfer.openOriginal(data)
        guard let original = imported.original, let preview = imported.preview else {
            throw WordTransferError.malformed
        }
        model.content = original
        model.pdf = try? PageComposer.pdf(for: preview)
        model.previewNeedsRefresh = false
    }

    override func data(ofType typeName: String) throws -> Data {
        guard typeName == UTType.wordOpenXML.identifier, let content = model.content else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try content.encoded()
        let existing: Data?
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            existing = try ManuscriptVersions.read(fileURL, limit: Self.limit)
        } else {
            existing = nil
        }
        try content.baseline.checkAndStage(existing: existing, output: output)
        return output
    }

    override func makeWindowControllers() {
        let view = WordDocumentWindow(model: model, save: { [weak self] in self?.save(nil) },
                                      edit: { [weak self] value, proposed in try self?.editText(value, proposed: proposed) },
                                      format: { [weak self] command, range in try self?.apply(command, to: range) },
                                      cite: { [weak self] source, range in try self?.insertCitation(source, at: range) })
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable])
        window.setContentSize(NSSize(width: 850, height: 680))
        window.minSize = NSSize(width: 420, height: 400)
        window.center()
        addWindowController(NSWindowController(window: window))
        if let fileURL { WriterWorkspace.shared.opened(fileURL) }
    }

    override func close() {
        if let fileURL { WriterWorkspace.shared.closed(fileURL) }
        super.close()
    }

    func editText(_ value: String, proposed: WordTextReplacement? = nil) throws {
        guard let content = model.content, try content.updateText(value, proposed: proposed) else { return }
        recordChange()
    }

    func apply(_ format: WordFormat, to selection: NSRange) throws {
        guard let original = model.content else { return }
        let output = try original.encoded(format: format, selection: selection)
        let imported = try DocxTransfer.openOriginal(output)
        guard let revised = imported.original else { throw WordTransferError.malformed }
        revised.inheritBaseline(from: original)
        replaceContent(revised, actionName: "Word 格式")
    }

    @discardableResult
    func insertCitation(_ source: String, at selection: NSRange) throws -> Int? {
        guard let original = model.content else { return nil }
        let output = try original.encoded(selection: selection, citation: source)
        let imported = try DocxTransfer.openOriginal(output)
        guard let revised = imported.original else { throw WordTransferError.malformed }
        revised.inheritBaseline(from: original)
        replaceContent(revised, actionName: "插入引用脚注")
        return revised.footnoteNumber(at: NSMaxRange(selection))
    }

    private func replaceContent(_ content: WordOriginalFile, actionName: String) {
        if let previous = model.content {
            undoManager?.registerUndo(withTarget: self) { document in
                MainActor.assumeIsolated { document.replaceContent(previous, actionName: actionName) }
            }
            undoManager?.setActionName(actionName)
        }
        model.content = content
        recordChange()
    }

    private func recordChange() {
        model.previewNeedsRefresh = true
        updateChangeCount(.changeDone)
        if let fileURL { WriterWorkspace.shared.edited(fileURL, chapterName: nil, historyID: nil) }
    }

    func verificationText() -> String? { model.content?.text.string }

    func verificationFootnote(_ number: Int) -> String? { model.content?.footnotes[number] }

    func verificationPreview() throws -> Data? {
        try model.refreshPreview()
        return model.pdf
    }

    @discardableResult
    func verifyEditorWindow() throws -> WordBodyTextView {
        model.isEditing = true
        RunLoop.current.run(until: Date().addingTimeInterval(0.12))
        func findEditor(in view: NSView) -> WordBodyTextView? {
            if let text = view as? WordBodyTextView, text.isEditable { return text }
            return view.subviews.lazy.compactMap(findEditor).first
        }
        guard let root = windowControllers.first?.window?.contentView, let editor = findEditor(in: root) else {
            throw WordTransferError.incompatible("DOCX 编辑窗口没有显示正文编辑器。")
        }
        return editor
    }
}

@MainActor
private final class WordDocumentModel: ObservableObject {
    @Published var content: WordOriginalFile?
    @Published var pdf: Data?
    @Published var isEditing = false
    var previewNeedsRefresh = false

    func refreshPreview() throws {
        guard previewNeedsRefresh, let content else { return }
        let refreshed = try DocxTransfer.openOriginal(content.encoded())
        guard let preview = refreshed.preview else { throw WordTransferError.malformed }
        pdf = try PageComposer.pdf(for: preview)
        previewNeedsRefresh = false
    }
}

private struct WordDocumentWindow: View {
    @ObservedObject var model: WordDocumentModel
    let save: () -> Void
    let edit: (String, WordTextReplacement?) throws -> Void
    let format: (WordFormat, NSRange) throws -> Void
    let cite: (String, NSRange) throws -> Int?
    @State private var showingFootnotes = true
    @State private var focusedFootnote: Int?
    @State private var citationRequest: CitationRequest?
    @State private var editor: WordBodyTextView?
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var status = ""

    private var editing: Bool { model.isEditing }

    var body: some View {
        VStack(spacing: 0) {
            if editing {
                WordEditorToolbar(editor: editor, text: model.content?.text, selection: selection, save: save, preview: toggleEditor,
                                  citation: requestCitation, format: applyFormat)
                Divider()
            } else {
                HStack {
                    Text("DOCX 分页预览").font(.headline)
                    Spacer()
                    Button("编辑文字", action: toggleEditor)
                        .disabled(model.content?.canEdit != true)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                Divider()
            }
            if let content = model.content, editing || model.pdf == nil {
                WordBodyEditor(content: content, editing: editing, editorView: $editor,
                               selection: $selection, edit: edit) { status = $0 }
                if editing {
                    if !content.footnotes.isEmpty {
                        Divider()
                        WordFootnotesPane(notes: content.footnotes, expanded: $showingFootnotes,
                                          focused: focusedFootnote) { number in
                            navigateToFootnote(number, in: content)
                        }
                    }
                    Text(status.isEmpty ? "直接保存回 DOCX。回车插入行内换行。" : status)
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
            } else if let pdf = model.pdf {
                PagePreview(data: pdf)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in KongWriterWordDocument.openDropped(urls) }
        .sheet(item: $citationRequest) { request in
            WordCitationSheet { source in
                focusedFootnote = try cite(source, request.range)
                showingFootnotes = true
            }
        }
    }

    private struct CitationRequest: Identifiable {
        let range: NSRange
        var id: NSRange { range }
    }

    private func requestCitation() {
        guard let editor, !editor.hasMarkedText() else { return }
        citationRequest = CitationRequest(range: editor.selectedRange())
    }

    private func navigateToFootnote(_ number: Int, in content: WordOriginalFile) {
        guard let editor, !editor.hasMarkedText(), let range = content.footnoteRange(for: number),
              NSMaxRange(range) <= editor.string.utf16.count else { return }
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        editor.window?.makeFirstResponder(editor)
    }

    private func toggleEditor() {
        if editing {
            do { try model.refreshPreview() }
            catch { status = error.localizedDescription; return }
        }
        status = ""
        model.isEditing.toggle()
    }

    private func applyFormat(_ command: WordFormat) {
        guard let editor, !editor.hasMarkedText() else { return }
        editor.scheduleFormat(command, apply: format) { error in
            status = error?.localizedDescription ?? ""
            if error != nil { NSSound.beep() }
        }
    }
}

private struct WordFootnotesPane: View {
    let notes: [Int: String]
    @Binding var expanded: Bool
    let focused: Int?
    let navigate: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                expanded.toggle()
            } label: {
                Label("脚注（\(notes.count)）", systemImage: expanded ? "chevron.down" : "chevron.right")
                    .font(.callout.weight(.semibold))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            if expanded {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(notes.keys.sorted(), id: \.self) { number in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Button("\(number)") { navigate(number) }
                                        .buttonStyle(.link)
                                        .help("转到正文脚注标记")
                                        .accessibilityLabel("转到脚注 \(number) 的正文位置")
                                        .frame(minWidth: 18, alignment: .trailing)
                                    Text(notes[number, default: ""]).textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .id(number)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                    }
                    .frame(maxHeight: 108)
                    .onChange(of: focused, initial: true) {
                        if let focused { proxy.scrollTo(focused, anchor: .center) }
                    }
                    .onChange(of: notes) {
                        if let focused { proxy.scrollTo(focused, anchor: .center) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
        .accessibilityIdentifier("word-editor-footnotes")
    }
}

private struct WordCitationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var source = ""
    @State private var error: String?
    let insert: (String) throws -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("插入引用脚注").font(.headline)
            TextField("出处（作者、书名或篇名、出版信息、页码）", text: $source, axis: .vertical)
                .lineLimit(4...10)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("插入脚注") {
                    do {
                        try insert(source)
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 465)
        .onAppear { focused = true }
    }
}

private struct WordBodyEditor: NSViewRepresentable {
    let content: WordOriginalFile
    let editing: Bool
    @Binding var editorView: WordBodyTextView?
    @Binding var selection: NSRange
    let edit: (String, WordTextReplacement?) throws -> Void
    let report: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.appearance = NSAppearance(named: .aqua)
        let view = WordBodyTextView(usingTextLayoutManager: true)
        view.isRichText = true
        view.usesFindBar = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 24, height: 18)
        view.frame = NSRect(origin: .zero, size: scroll.contentSize)
        view.setAccessibilityLabel("Word 正文")
        view.registerForDraggedTypes([.fileURL])
        view.delegate = context.coordinator
        scroll.documentView = view
        view.isEditable = editing
        context.coordinator.load(view, content: content)
        let binding = $editorView
        Task { @MainActor in
            guard view.isEditable else { return }
            binding.wrappedValue = view
            view.window?.makeFirstResponder(view)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.editor = self
        guard let view = scroll.documentView as? WordBodyTextView else { return }
        view.isEditable = editing
        context.coordinator.load(view, content: content)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: WordBodyEditor
        private weak var displayed: WordOriginalFile?
        private var restoring = false
        private var proposed: WordTextReplacement?

        init(_ editor: WordBodyEditor) { self.editor = editor }

        func load(_ view: NSTextView, content: WordOriginalFile) {
            guard displayed !== content, let storage = view.textStorage else { return }
            displayed = content
            restoring = true
            defer { restoring = false }

            let previous = view.selectedRange()
            let next = content.text
            if storage.string.utf16.elementsEqual(next.string.utf16) {
                // A format change leaves the text and selection in place. Replacing the whole
                // backing string here can invalidate the live layout while a menu is closing.
                storage.beginEditing()
                next.enumerateAttributes(in: NSRange(location: 0, length: next.length)) { attributes, range, _ in
                    storage.setAttributes(attributes, range: range)
                }
                storage.endEditing()
            } else {
                storage.setAttributedString(next)
            }
            let position = min(previous.location, next.length)
            let selection = NSRange(location: position, length: min(previous.length, next.length - position))
            if selection != view.selectedRange() { view.setSelectedRange(selection) }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !restoring, let view = notification.object as? WordBodyTextView else { return }
            let range = view.selectedRange()
            Task { @MainActor in editor.selection = range }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            proposed = replacementString.map { WordTextReplacement(range: range, value: $0) }
            return true
        }

        func textDidChange(_ notification: Notification) {
            let change = proposed
            proposed = nil
            guard !restoring, let view = notification.object as? WordBodyTextView, !view.hasMarkedText() else { return }
            do {
                try editor.edit(view.string, change)
                editor.report("")
            } catch {
                let caret = view.selectedRange().location
                restoring = true
                view.undoManager?.disableUndoRegistration()
                view.textStorage?.setAttributedString(editor.content.text)
                view.setSelectedRange(NSRange(location: min(caret, editor.content.text.length), length: 0))
                view.undoManager?.enableUndoRegistration()
                restoring = false
                editor.report(error.localizedDescription)
                NSSound.beep()
            }
        }
    }
}

@MainActor
class WordDropTextView: NSTextView {
    private func wordURLs(_ sender: any NSDraggingInfo) -> [URL] {
        let items = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (items as? [URL] ?? []).filter(KongWriterWordDocument.accepts)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        wordURLs(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        wordURLs(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !wordURLs(sender).isEmpty || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        KongWriterWordDocument.openDropped(wordURLs(sender)) || super.performDragOperation(sender)
    }
}

final class WordBodyTextView: WordDropTextView {
    func scheduleFormat(_ command: WordFormat, apply: @escaping (WordFormat, NSRange) throws -> Void,
                        completed: @escaping (Error?) -> Void) {
        let selection = selectedRange()
        let text = string
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditable, self.window != nil, !self.hasMarkedText(),
                  self.string == text else { return }
            do {
                try apply(command, selection)
                completed(nil)
            } catch {
                completed(error)
            }
        }
    }

    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}
