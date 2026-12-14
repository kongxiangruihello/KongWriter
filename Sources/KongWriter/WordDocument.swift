import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@objc(KongWriterWordDocument)
final class KongWriterWordDocument: NSDocument {
    private let model = WordDocumentModel()
    private let recovery = WordRecovery()
    private nonisolated static let limit = 128 * 1024 * 1024

    override class var autosavesInPlace: Bool { true }
    override class var readableTypes: [String] { [UTType.wordOpenXML.identifier] }
    override class var writableTypes: [String] { readableTypes }

    nonisolated static func accepts(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == "docx"
    }

    @discardableResult
    static func create() throws -> KongWriterWordDocument {
        let document = KongWriterWordDocument()
        document.fileType = UTType.wordOpenXML.identifier
        try document.load(DocxTransfer.blankDocument())
        guard document.model.content?.canEdit == true else { throw WordTransferError.malformed }
        document.model.isEditing = true
        document.showDocument()
        return document
    }

    private func showDocument() {
        NSDocumentController.shared.addDocument(self)
        makeWindowControllers()
        showWindows()
    }

    override var fileURL: URL? {
        didSet {
            guard oldValue == nil, let url = fileURL else { return }
            // A new document only has a workspace entry after its first save.
            Task { @MainActor [weak self] in
                guard let self, self.fileURL == url, !self.windowControllers.isEmpty else { return }
                WriterWorkspace.shared.opened(url)
            }
        }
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
        document.showDocument()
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
        recovery.failed = { [weak model] error in model?.recoveryFailure = "恢复副本写入失败。" + error }
        model.notices = imported.unsupported
        model.content = original
        limitUndo(original)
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
        do { try content.baseline.checkAndStage(existing: existing, output: output) }
        catch {
            recovery.capture()
            model.recoveryFailure = error.localizedDescription
            throw error
        }
        return output
    }

    override func makeWindowControllers() {
        let view = WordDocumentWindow(model: model, save: { [weak self] in self?.save(nil) },
                                      edit: { [weak self] value, proposed in try self?.editText(value, proposed: proposed) },
                                      format: { [weak self] command, range in try self?.apply(command, to: range) },
                                      cite: { [weak self] source, range in try self?.insertCitation(source, at: range) },
                                      revise: { [weak self] number, source in try self?.editFootnote(number, source: source) })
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
        recovery.finish()
        super.close()
    }

    func editText(_ value: String, proposed: WordTextReplacement? = nil) throws {
        guard let content = model.content, content.text.string != value else { return }
        let current = content.text.string as NSString
        let change: WordTextReplacement
        if let proposed, proposed.range.location >= 0, proposed.range.location <= current.length,
           proposed.range.length >= 0, proposed.range.length <= current.length - proposed.range.location,
           current.replacingCharacters(in: proposed.range, with: proposed.value).utf16.elementsEqual(value.utf16) {
            change = proposed
        } else {
            let old = content.text.string
            let prefix = zip(old, value).prefix { $0 == $1 }.count
            let suffix = zip(old.dropFirst(prefix).reversed(), value.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
            change = WordTextReplacement(range: NSRange(location: old.prefix(prefix).utf16.count,
                length: old.dropFirst(prefix).dropLast(suffix).utf16.count),
                value: String(value.dropFirst(prefix).dropLast(suffix)))
        }
        recovery.begin(content.bytes, url: fileURL)
        if change.value.contains("\n") || current.substring(with: change.range).contains("\n") {
            model.content = try content.structuralEdit(change, expected: value)
        } else {
            do { _ = try content.updateText(value, proposed: change) }
            catch WordTransferError.incompatible {
                guard change.range.length == 0 || current.substring(with: change.range).contains("\u{2028}") else {
                    throw WordTransferError.incompatible("不能直接删除脚注标记或域，请分别编辑。")
                }
                model.content = try content.structuralEdit(change, expected: value)
            }
        }
        recordChange()
    }

    func apply(_ format: WordFormat, to selection: NSRange) throws {
        guard let original = model.content else { return }
        let revised = try original.applying(format, to: selection)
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

    func editFootnote(_ number: Int, source: String) throws {
        guard let original = model.content else { throw WordTransferError.malformed }
        guard original.footnotes[number] != source else { return }
        let revised = try original.editingFootnote(number, source: source)
        replaceContent(revised, actionName: "编辑脚注")
    }

    private func limitUndo(_ file: WordOriginalFile) {
        let limit = max(1, min(80, (96 * 1024 * 1024) / max(file.estimatedBytes, 1)))
        if undoManager?.levelsOfUndo != limit { undoManager?.levelsOfUndo = limit }
    }

    private func replaceContent(_ content: WordOriginalFile, actionName: String) {
        limitUndo(content)
        if let previous = model.content {
            recovery.begin(previous.bytes, url: fileURL)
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
        if let file = model.content { recovery.changed(file, url: fileURL) }
        if let fileURL { WriterWorkspace.shared.edited(fileURL, chapterName: nil, historyID: recovery.id) }
    }

    func verificationText() -> String? { model.content?.text.string }

    func verificationParagraphSettings(at location: Int) -> WordParagraphSettings? {
        model.content?.paragraphSettings(at: location)
    }

    func verificationFootnote(_ number: Int) -> String? { model.content?.footnotes[number] }

    func verifyFootnoteNavigation(_ number: Int) throws {
        let editor = try verifyEditorWindow()
        guard let content = model.content, let anchor = content.footnoteRange(for: number),
              editor.window != nil else {
            throw WordTransferError.incompatible("脚注标记未显示在编辑器中。")
        }
        editor.scrollRangeToVisible(anchor)
        let bounds = editor.firstRect(forCharacterRange: anchor, actualRange: nil).standardized
        guard !bounds.isEmpty else {
            throw WordTransferError.incompatible("无法定位脚注上标的单击位置。")
        }
        let point = NSPoint(x: bounds.midX, y: bounds.midY)
        let follow = editor.followFootnote
        defer { editor.followFootnote = follow }
        var clickedNumber: Int?
        var clickedAnchor: NSRange?
        editor.followFootnote = { number, range in
            clickedNumber = number
            clickedAnchor = range
            follow?(number, range)
        }
        guard editor.activateFootnote(atScreenPoint: point),
              clickedNumber == number, clickedAnchor == anchor else {
            throw WordTransferError.incompatible("单击正文上标未打开对应脚注。")
        }
        // Exercise the pane's return action with a different row, then switch back.
        let other = content.footnotes.keys.sorted().first { $0 != number }
        for target in [other, number].compactMap({ $0 }) {
            let preferred = target == number ? anchor : nil
            clickedNumber = nil
            clickedAnchor = nil
            guard let expected = content.footnoteRange(for: target, preferred: preferred),
                  editor.navigateToFootnote(target, in: content, preferred: preferred),
                  editor.selectedRange() == expected, clickedNumber == target, clickedAnchor == expected else {
                throw WordTransferError.incompatible("点击脚注后，列表高亮与正文上标未同步。")
            }
        }
    }

    func verificationPreview() throws -> Data? {
        try model.refreshPreview()
        return model.pdf
    }

    @discardableResult
    func verifyEditorWindow(enterEditing: Bool = true) throws -> WordBodyTextView {
        if enterEditing { model.isEditing = true }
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

private struct WordFootnoteJump: Equatable {
    let number: Int
    let anchor: NSRange?
    private let id = UUID()
}

@MainActor
private final class WordDocumentModel: ObservableObject {
    @Published var content: WordOriginalFile?
    @Published var recoveryFailure: String?
    @Published var notices: [String] = []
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
    let revise: (Int, String) throws -> Void
    @State private var showingFootnotes = true
    @State private var footnoteJump: WordFootnoteJump?
    @State private var citationRequest: CitationRequest?
    @State private var paragraphRequest: ParagraphRequest?
    @State private var editor: WordBodyTextView?
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var status = ""

    private var editing: Bool { model.isEditing }

    var body: some View {
        VStack(spacing: 0) {
            if editing {
                WordEditorToolbar(editor: editor, text: model.content?.text, selection: selection, save: save, preview: toggleEditor,
                                  citation: requestCitation, paragraph: requestParagraph, format: applyFormat)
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
            if let failure = model.recoveryFailure {
                HStack {
                    Text(failure).foregroundStyle(.red)
                    Button("另存副本…") {
                        let panel = NSSavePanel()
                        panel.allowedContentTypes = [.wordOpenXML]
                        panel.nameFieldStringValue = "恢复副本.docx"
                        guard panel.runModal() == .OK, let url = panel.url, let file = model.content else { return }
                        do {
                            try DocxTransfer.writeExclusive(file.encoded(), to: url)
                            model.recoveryFailure = nil
                        } catch { model.recoveryFailure = error.localizedDescription }
                    }
                }.padding(8)
            }
            if !model.notices.isEmpty {
                DisclosureGroup("部分 Word 内容可能无法完整预览或编辑（\(model.notices.count) 项）") {
                    ScrollView { Text(model.notices.joined(separator: "、")).textSelection(.enabled) }.frame(maxHeight: 90)
                }.font(.caption).padding(.horizontal, 14).padding(.vertical, 4)
            }
            if let content = model.content, editing || model.pdf == nil {
                WordBodyEditor(content: content, editing: editing, editorView: $editor,
                               selection: $selection, edit: edit, followFootnote: showFootnote) { status = $0 }
                if editing {
                    if !content.footnotes.isEmpty {
                        Divider()
                        WordFootnotesPane(notes: content.footnotes, expanded: $showingFootnotes,
                                          jump: footnoteJump, edit: { number in
                            guard editor?.hasMarkedText() != true, let text = content.footnotes[number] else { return }
                            if footnoteJump?.number != number { showFootnote(number, nil) }
                            citationRequest = .edit(number, text)
                        }) { number in
                            let anchor = footnoteJump?.number == number ? footnoteJump?.anchor : nil
                            editor?.navigateToFootnote(number, in: content, preferred: anchor)
                        }
                    }
                    Text(status.isEmpty ? "回车新建段落，Shift + 回车段内换行。" : status)
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
            } else if let pdf = model.pdf {
                PagePreview(data: pdf)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in KongWriterWordDocument.openDropped(urls) }
        .sheet(item: $paragraphRequest) { request in
            WordParagraphDialog(initial: request.initial, canSetDefault: model.content?.canSetParagraphDefaults == true,
                                sample: request.sample) { change in
                try format(.paragraph(change), request.range)
            }
        }
        .sheet(item: $citationRequest) { request in
            switch request {
            case .insert(let range):
                WordCitationSheet { source in
                    if let number = try cite(source, range) { showFootnote(number, nil) }
                }
            case .edit(let number, let text):
                WordCitationSheet(number: number, initial: text) { source in
                    try revise(number, source)
                    showFootnote(number, footnoteJump?.number == number ? footnoteJump?.anchor : nil)
                }
            }
        }
    }

    private struct ParagraphRequest: Identifiable {
        let id = UUID()
        let range: NSRange
        let initial: WordParagraphSettings
        let sample: String
    }

    private func requestParagraph() {
        guard let editor, !editor.hasMarkedText(), let content = model.content else { return }
        let range = editor.selectedRange()
        let text = content.text.string as NSString
        guard range.location <= text.length, range.length <= text.length - range.location else { return }
        let paragraph = text.paragraphRange(for: NSRange(location: range.location, length: 0))
        let sample = String(text.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        paragraphRequest = ParagraphRequest(range: range, initial: content.paragraphSettings(at: range.location), sample: sample)
    }

    private enum CitationRequest: Identifiable, Hashable {
        case insert(NSRange)
        case edit(Int, String)
        var id: Self { self }
    }

    private func requestCitation() {
        guard let editor, !editor.hasMarkedText() else { return }
        citationRequest = .insert(editor.selectedRange())
    }

    private func showFootnote(_ number: Int, _ anchor: NSRange?) {
        guard editing, model.content?.footnotes[number] != nil else { return }
        showingFootnotes = true
        footnoteJump = WordFootnoteJump(number: number, anchor: anchor)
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
    let jump: WordFootnoteJump?
    let edit: (Int) -> Void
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
                                    Button {
                                        navigate(number)
                                    } label: {
                                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                                            Text("\(number)")
                                                .foregroundStyle(Color.accentColor)
                                                .frame(minWidth: 18, alignment: .trailing)
                                            Text(notes[number, default: ""])
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .padding(.vertical, 2)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .background(jump?.number == number ? Color.accentColor.opacity(0.12) : .clear,
                                                in: RoundedRectangle(cornerRadius: 4))
                                    .help("返回正文脚注标记")
                                    .contextMenu {
                                        Button("编辑脚注") { edit(number) }
                                        Button("复制脚注正文") {
                                            NSPasteboard.general.clearContents()
                                            NSPasteboard.general.setString(notes[number, default: ""], forType: .string)
                                        }
                                    }
                                    Button("编辑") { edit(number) }
                                        .controlSize(.small)
                                        .accessibilityLabel("编辑脚注 \(number)")
                                }
                                .id(number)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 8)
                    }
                    .frame(maxHeight: 108)
                    .onChange(of: jump, initial: true) {
                        if let jump { proxy.scrollTo(jump.number, anchor: .center) }
                    }
                    .onChange(of: notes) {
                        if let jump { proxy.scrollTo(jump.number, anchor: .center) }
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
    @State private var source: String
    @State private var error: String?
    let number: Int?
    let submit: (String) throws -> Void

    init(number: Int? = nil, initial: String = "", submit: @escaping (String) throws -> Void) {
        self.number = number
        _source = State(initialValue: initial)
        self.submit = submit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(number.map { "编辑脚注 \($0)" } ?? "插入引用脚注").font(.headline)
            TextField("出处（作者、书名或篇名、出版信息、页码）", text: $source, axis: .vertical)
                .lineLimit(4...10)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(number == nil ? "插入脚注" : "保存修改") {
                    do {
                        try submit(source)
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
    let followFootnote: (Int, NSRange) -> Void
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
        view.followFootnote = { [weak coordinator = context.coordinator] number, range in
            coordinator?.editor.followFootnote(number, range)
        }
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
            if next.length == 0 { view.typingAttributes = WriterParagraphStyle.body.attributes() }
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
    var followFootnote: ((Int, NSRange) -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
           let window, activateFootnote(atScreenPoint: window.convertPoint(toScreen: event.locationInWindow)) {
            return
        }
        super.mouseDown(with: event)
    }

    func activateFootnote(atScreenPoint point: NSPoint) -> Bool {
        guard isEditable, !hasMarkedText(), let followFootnote,
              let anchor = footnote(atScreenPoint: point) else { return false }
        followFootnote(anchor.number, anchor.range)
        return true
    }

    private func footnote(atScreenPoint point: NSPoint) -> (number: Int, range: NSRange)? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let index = characterIndex(for: point)
        guard index != NSNotFound else { return nil }
        // The returned insertion position can be on either side of the clicked glyph.
        for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
            var range = NSRange()
            if let number = storage.attribute(.wordPreviewFootnote, at: candidate, effectiveRange: &range) as? Int,
               firstRect(forCharacterRange: range, actualRange: nil).standardized.contains(point) {
                return (number, range)
            }
        }
        return nil
    }

    @discardableResult
    func navigateToFootnote(_ number: Int, in content: WordOriginalFile, preferred: NSRange?) -> Bool {
        guard !hasMarkedText(), let range = content.footnoteRange(for: number, preferred: preferred),
              NSMaxRange(range) <= string.utf16.count,
              textStorage?.attribute(.wordPreviewFootnote, at: range.location, effectiveRange: nil) as? Int == number else {
            return false
        }
        window?.makeFirstResponder(self)
        setSelectedRange(range)
        scrollRangeToVisible(range)
        followFootnote?(number, range)
        return true
    }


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

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() { super.insertNewline(sender); return }
        insertText(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? "\u{2028}" : "\n",
                   replacementRange: selectedRange())
    }

    override func insertLineBreak(_ sender: Any?) {
        insertText("\u{2028}", replacementRange: selectedRange())
    }

    override func paste(_ sender: Any?) {
        guard let plain = NSPasteboard.general.string(forType: .string) else { pasteAsPlainText(sender); return }
        insertText(plain.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"),
                   replacementRange: selectedRange())
    }
}
