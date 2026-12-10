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
        let view = WordDocumentWindow(model: model, save: { [weak self] in self?.save(nil) }) { [weak self] value, proposed in
            try self?.editText(value, proposed: proposed)
        }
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
        model.previewNeedsRefresh = true
        updateChangeCount(.changeDone)
        if let fileURL { WriterWorkspace.shared.edited(fileURL, chapterName: nil, historyID: nil) }
    }

    func verificationText() -> String? { model.content?.text.string }
}

@MainActor
private final class WordDocumentModel: ObservableObject {
    @Published var content: WordOriginalFile?
    @Published var pdf: Data?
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
    @State private var editing = false
    @State private var status = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(editing ? "DOCX 文字编辑" : "DOCX 分页预览").font(.headline)
                Spacer()
                if editing { Button("保存 DOCX", action: save) }
                Button(editing ? "分页预览" : "编辑文字") { toggleEditor() }
                    .disabled(!editing && model.content?.canEdit != true)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            Divider()
            if let content = model.content, editing || model.pdf == nil {
                WordBodyEditor(content: content, editing: editing, edit: edit) { status = $0 }
                if editing {
                    Text(status.isEmpty ? "直接保存回 DOCX。回车插入行内换行，脚注和 Word 域在预览中查看。" : status)
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
            } else if let pdf = model.pdf {
                PagePreview(data: pdf)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in KongWriterWordDocument.openDropped(urls) }
    }

    private func toggleEditor() {
        if editing {
            do { try model.refreshPreview() }
            catch { status = error.localizedDescription; return }
        }
        status = ""
        editing.toggle()
    }
}

private struct WordBodyEditor: NSViewRepresentable {
    let content: WordOriginalFile
    let editing: Bool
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
        context.coordinator.load(view, content: content)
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
            guard displayed !== content else { return }
            displayed = content
            view.textStorage?.setAttributedString(content.text)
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

private final class WordBodyTextView: WordDropTextView {
    override func paste(_ sender: Any?) { pasteAsPlainText(sender) }
}
