import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@objc(KongWriterWordDocument)
final class KongWriterWordDocument: NSDocument {
    let model = WordDocumentModel()
    private let recovery = WordRecovery()
    private nonisolated let baseline = SaveBaseline()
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
            Task { @MainActor [weak self] in
                if let self { self.model.location = self.fileURL }
            }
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
        baseline.accept(data)
        model.notices = imported.unsupported
        model.content = original
        limitUndo(original)
        model.loadPreview(preview)
    }

    override func writeSafely(to url: URL, ofType typeName: String,
                              for saveOperation: NSDocument.SaveOperationType) throws {
        do {
            try FileSafety.preflight(url, bytes: 0)
            let separate = saveOperation == .saveAsOperation || saveOperation == .saveToOperation
            baseline.setIndependentDestination(separate ? url : nil)
            defer { baseline.setIndependentDestination(nil) }
            try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
            if saveOperation == .saveOperation || separate ||
                saveOperation == .autosaveInPlaceOperation {
                let actual = try ManuscriptVersions.read(url, limit: Self.limit)
                guard baseline.confirm(actual, commit: saveOperation != .saveToOperation) else {
                    throw WordTransferError.incompatible("保存后磁盘内容未通过校验，请另存副本。")
                }
            }
        } catch {
            baseline.discardPending()
            let message = error.localizedDescription
            Task { @MainActor [weak self] in
                self?.recovery.capture()
                self?.model.recoveryFailure = message
            }
            throw error
        }
    }

    override func data(ofType typeName: String) throws -> Data {
        guard typeName == UTType.wordOpenXML.identifier, let content = model.content else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try WriterLimits.checked(content.encoded())
        if let destination = baseline.independentDestination,
           destination.standardizedFileURL.resolvingSymlinksInPath() != fileURL?.standardizedFileURL.resolvingSymlinksInPath() {
            try FileSafety.preflight(destination, bytes: output.count)
            try baseline.checkAndStage(existing: nil, output: output)
            return output
        }
        if let fileURL { try FileSafety.preflight(fileURL, bytes: output.count) }
        let existing: Data?
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            existing = try ManuscriptVersions.read(fileURL, limit: Self.limit)
        } else {
            existing = nil
        }
        do { try baseline.checkAndStage(existing: existing, output: output) }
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
                                      replace: { [weak self] output, index in
                                          guard let self else { throw WordTransferError.malformed }
                                          return try self.replaceMatches(output, index: index)
                                      },
                                      transfer: { [weak self] request in
                                          guard let self else { throw WordTransferError.malformed }
                                          return try self.transferText(request)
                                      },
                                      format: { [weak self] command, range in try self?.apply(command, to: range) },
                                      cite: { [weak self] source, range in try self?.insertCitation(source, at: range) },
                                      pageEdit: { [weak self] hit, revision, value in
                                          guard let self else { throw WordTransferError.malformed }
                                          try self.editOnPage(hit, revision: revision, value: value)
                                      },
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
        model.stopPreview()
        recovery.finish()
        super.close()
    }

    @discardableResult
    func editText(_ value: String, proposed: WordTextReplacement? = nil) throws -> WordTextReplacement? {
        guard let content = model.content else { return nil }
        let old = content.text.string
        guard let change = WordTextReplacement.resolve(from: old, to: value, proposed: proposed) else { return nil }
        let current = old as NSString
        guard change.value.unicodeScalars.allSatisfy({ ($0.value >= 0x20 && $0.value != 0xfffe && $0.value != 0xffff)
            || [9,10,13].contains($0.value) }) else { throw WordTransferError.malformed }
        if model.tracking {
            let revised = try WordReview(content,author:model.author).tracked(change,expected:value)
            replaceContent(revised,actionName:"文字修订")
            return change
        }
        recovery.begin(content.bytes, url: fileURL)
        if change.value.contains("\n") || current.substring(with: change.range).contains("\n") {
            model.content = try content.structuralEdit(change, expected: value)
        } else {
            do { try content.replaceValidated(change) }
            catch WordTransferError.incompatible {
                guard change.range.length == 0 || current.substring(with: change.range).contains("\u{2028}") else {
                    throw WordTransferError.incompatible("不能直接删除脚注标记或域，请分别编辑。")
                }
                model.content = try content.structuralEdit(change, expected: value)
            }
        }
        recordChange()
        return change
    }

    func replaceMatches(_ result: WordFindResult, index: Int?) throws -> Int {
        guard !model.tracking else { throw WordTransferError.incompatible("此操作不记录修订，请先停止修订。") }
        guard let original = model.content, original.canEdit,
              model.searchRevision == result.revision else {
            throw WordTransferError.incompatible("文稿已更新，请重新查找。")
        }
        let (next, count) = try result.applying(to: original, index: index)
        if count > 0 { replaceContent(next, actionName: index == nil ? "全部替换" : "替换") }
        return count
    }

    func transferText(_ request: WordSelectionTransfer) throws -> NSRange {
        guard !model.tracking else { throw WordTransferError.incompatible("此操作不记录修订，请先停止修订。") }
        guard let original = model.content, original.canEdit else { throw WordTransferError.malformed }
        let (revised, range) = try request.apply(to: original)
        let name: String
        switch request.source {
        case .paste: name = "保留源格式粘贴"
        case .selection(_, let copy): name = copy ? "复制选区" : "移动选区"
        }
        replaceContent(revised, actionName: name)
        return range
    }

    func apply(_ format: WordFormat, to selection: NSRange) throws {
        guard let original = model.content else { return }
        let revised = try original.applying(format, to: selection)
        if case .notes = format { replaceContent(revised,actionName:"脚注与尾注") }
        else if case .review = format { replaceContent(revised,actionName:"文稿审阅") }
        else if case .setup = format { replaceContent(revised,actionName:"页面布局") }
        else if case .figure = format { replaceContent(revised,actionName:"编辑图片") }
        else if case .table = format { replaceContent(revised, actionName: "编辑表格") }
        else { replaceContent(revised, actionName: "Word 格式") }
    }

    @discardableResult
    func insertCitation(_ source: String, at selection: NSRange) throws -> Int? {
        guard let original = model.content else { return nil }
        let output = try original.encoded(selection: selection, citation: source)
        let imported = try DocxTransfer.openOriginal(output)
        guard let revised = imported.original else { throw WordTransferError.malformed }
        replaceContent(revised, actionName: "插入引用脚注")
        return revised.footnoteNumber(at: NSMaxRange(selection))
    }

    func editOnPage(_ hit: WordProof.Hit, revision: UUID, value: String) throws {
        guard !model.tracking else { throw WordTransferError.incompatible("此操作不记录修订，请先停止修订。") }
        guard model.proof?.id == revision, !model.previewNeedsRefresh, let original = model.content,
              original.canEdit else { throw WordTransferError.incompatible("文稿已更新，请重新打开页面上的文字。") }
        if let kind = hit.running {
            let revised = try original.editingRunning(kind, value: value)
            if revised !== original { replaceContent(revised, actionName: kind == "header" ? "编辑页眉" : "编辑页脚") }
            return
        }
        if let note = hit.note { try editFootnote(note, source: value); return }
        guard let range = Range(hit.range, in: original.text.string),
              value.unicodeScalars.allSatisfy({ $0.value >= 32 || [9, 10, 13].contains($0.value) }) else {
            throw WordTransferError.malformed
        }
        let old = original.text.string
        let fragment = String(old[range])
        let changes = try WordTextReplacement.pageChanges(from: fragment, to: value, base: hit.range.location)
        guard !changes.isEmpty else { return }
        let expected = old.replacingCharacters(in: range, with: value)
        let snapshot = try original.snapshot()
        let copy = try DocxTransfer.openOriginal(snapshot.original, replacing: snapshot.replacements)
        guard var revised = copy.original else { throw WordTransferError.malformed }
        // Right to left, on a private copy. Reject the entire edit if any protected span fails.
        for change in changes {
            let current = revised.text.string as NSString
            if change.value.contains("\n") || current.substring(with: change.range).contains("\n") {
                let next = current.replacingCharacters(in: change.range, with: change.value)
                revised = try revised.structuralEdit(change, expected: next)
            } else {
                try revised.replaceValidated(change)
            }
        }
        guard revised.text.string.utf16.elementsEqual(expected.utf16),
              revised.footnotes == original.footnotes else { throw WordTransferError.malformed }
        replaceContent(revised, actionName: "页面编辑")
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
            previous.discardSnapshotCache()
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
        model.invalidatePreview()
        updateChangeCount(.changeDone)
        if let file = model.content { recovery.changed(file, url: fileURL) }
        if let fileURL { WriterWorkspace.shared.edited(fileURL, chapterName: nil, historyID: recovery.id) }
    }


}

private struct WordFootnoteJump: Equatable {
    let number: Int
    let anchor: NSRange?
    var match: NSRange? = nil
    private let id = UUID()
}

@MainActor
final class WordDocumentModel: ObservableObject {
    @Published var tracking = false
    @Published var reviewAuthor = "KongWriter"
    var author: String {
        let name = reviewAuthor.trimmingCharacters(in:.whitespacesAndNewlines)
        return name.isEmpty ? "KongWriter" : String(name.prefix(80))
    }
    @Published var location: URL?
    @Published var content: WordOriginalFile?
    @Published var recoveryFailure: String?
    @Published var notices: [String] = []
    @Published private(set) var proof: WordProof?
    @Published var isEditing = false {
        didSet { updateScheduling() }
    }
    @Published var paired = false {
        didSet { updateScheduling() }
    }
    @Published private(set) var previewNeedsRefresh = false
    @Published private(set) var previewFailure: String?
    @Published private(set) var searchRevision: UInt64 = 0
    private var generation: UInt64 = 0
    private var delay: Task<Void, Never>?
    private var rendering = false
    private var closed = false
    var pdf: Data? { proof?.data }
    private var live: Bool { !closed }

    func loadPreview(_ preview: WordPreviewDocument) {
        searchRevision &+= 1
        generation &+= 1
        delay?.cancel()
        closed = false
        do {
            proof = try PageComposer.proof(for: preview)
            previewFailure = nil
            previewNeedsRefresh = false
        } catch {
            proof = nil
            previewNeedsRefresh = true
            previewFailure = error.localizedDescription
            isEditing = content?.canEdit == true
        }
    }

    func stopPreview() {
        closed = true
        generation &+= 1
        delay?.cancel()
        delay = nil
    }

    func invalidatePreview() {
        searchRevision &+= 1
        generation &+= 1
        if !previewNeedsRefresh { previewNeedsRefresh = true }
        if previewFailure != nil { previewFailure = nil }
        updateScheduling()
    }

    private func updateScheduling() {
        delay?.cancel()
        delay = nil
        guard live, previewNeedsRefresh, !rendering, previewFailure == nil else { return }
        let long = (content?.text.length ?? 0) > 100_000
        delay = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(long ? 1600 : 450)) }
            catch { return }
            self?.startPreview()
        }
    }

    private func startPreview() {
        guard live, previewNeedsRefresh, !rendering, let content else { return }
        let snapshot: WordSnapshot
        do { snapshot = try content.snapshot() }
        catch { previewFailure = error.localizedDescription; return }
        guard let executable = Bundle.main.executableURL else {
            previewFailure = "无法启动分页预览，请手动刷新。"
            return
        }
        let revision = generation
        rendering = true
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                try WordProofWorker.generate(snapshot, using: executable)
            }.result
            guard let self else { return }
            rendering = false
            guard !closed else { return }
            guard revision == generation, previewNeedsRefresh else {
                updateScheduling()
                return
            }
            switch result {
            case .success(let output):
                proof = output
                previewFailure = nil
                previewNeedsRefresh = false
            case .failure:
                previewFailure = "自动分页未完成，请手动刷新。"
            }
        }
    }

    /// Explicit preview and export always use the latest revision. A renderer
    /// finishing later cannot replace it with a stale result.
    func refreshPreview() throws {
        guard previewNeedsRefresh, let content else { return }
        generation &+= 1
        delay?.cancel()
        let snapshot = try content.snapshot()
        let preview = try DocxTransfer.previewOnly(snapshot)
        proof = try PageComposer.proof(for: preview)
        previewFailure = nil
        previewNeedsRefresh = false
    }

    func exportPDF(to url: URL) throws {
        try refreshPreview()
        guard let pdf, !previewNeedsRefresh else { throw WordTransferError.malformed }
        try DocxTransfer.writeExclusive(pdf, to: url)
    }
}

private struct WordDocumentWindow: View {
    @ObservedObject var model: WordDocumentModel
    let save: () -> Void
    let edit: (String, WordTextReplacement?) throws -> WordTextReplacement?
    let replace: (WordFindResult, Int?) throws -> Int
    let transfer: (WordSelectionTransfer) throws -> NSRange
    let format: (WordFormat, NSRange) throws -> Void
    let cite: (String, NSRange) throws -> Int?
    let pageEdit: (WordProof.Hit, UUID, String) throws -> Void
    let revise: (Int, String) throws -> Void
    @State private var reviewing = false
    @State private var findID: UUID?
    @State private var navigationTab = 0
    @State private var showingFootnotes = true
    @State private var footnoteJump: WordFootnoteJump?
    @State private var citationRequest: CitationRequest?
    @State private var noteRequest: WordNoteRequest?
    @State private var setup: WordPageSetup?
    @State private var figure: WordFigure?
    @State private var tableDraft: WordTableDraft?
    @State private var paragraphRequest: ParagraphRequest?
    @State private var editor: WordBodyTextView?
    @State private var selection = NSRange(location: 0, length: 0)
    @State private var status = ""

    @AppStorage("word.continuousPaper") private var paper = true
    @State private var fraction: CGFloat = 0.46
    @GestureState private var drag: CGFloat = 0
    @State private var destination: WordProof.Hit?

    private var editing: Bool { model.isEditing }

    var body: some View {
        VStack(spacing: 0) {
            if editing {
                WordEditorToolbar(editor: editor, text: model.content?.text, selection: selection, save: save, preview: toggleEditor,
                                  citation: requestCitation, paragraph: requestParagraph, format: applyFormat,
                                  notes: {
                                      guard let editor, !editor.hasMarkedText(), let file = model.content else { return }
                                      editor.hideSelectionBar()
                                      noteRequest = WordNoteRequest(revision:model.searchRevision,range:editor.selectedRange(),
                                          notes:file.footnotes,labels:model.previewNeedsRefresh ? [:] : model.proof?.labels ?? [:])
                                  }, review: {
                                      guard editor?.hasMarkedText() != true else { return }
                                      findID = nil
                                      reviewing.toggle()
                                  }, tracking:model.tracking, layout: requestLayout, table: requestTable, figureCount: model.content?.figures.count ?? 0, figure: requestFigure, paired: model.paired, togglePair: { model.paired.toggle() })
                if let content = model.content {
                    WordStructureBar(content: content, editor: editor, selection: selection,
                                     navigate: {
                                         guard editor?.hasMarkedText() != true else { return }
                                         reviewing = false
                                         if findID != nil && navigationTab == 0 { closeFind() }
                                         else { navigationTab = 0; findID = UUID() }
                                     }, apply: applyFormat)
                }
                Divider()
            } else {
                HStack {
                    Text("DOCX 纸张视图").font(.headline)
                    Spacer()
                    Button("查找") { model.isEditing = true; openFind() }
                        .disabled(model.content?.canEdit != true).keyboardShortcut("f", modifiers: .command)
                    Button("同步编辑") { model.paired = true; toggleEditor() }
                        .disabled(model.content?.canEdit != true)
                    Button("连续编辑") { model.paired = false; paper = true; toggleEditor() }
                        .disabled(model.content?.canEdit != true)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                Divider()
            }
            StorageNotice(url: model.location)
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
            GeometryReader { geometry in
                let available = geometry.size.width
                let compact = available < 665
                let searching = editing && findID != nil
                let paneWidth: CGFloat = searching && !compact ? 275 : 0
                let paneHeight: CGFloat = searching && compact ? min(230, geometry.size.height * 0.60) : 0
                let reviewWidth:CGFloat = reviewing && editing && !compact ? 280 : 0
                let reviewHeight:CGFloat = reviewing && editing && compact ? min(275,geometry.size.height*0.58) : 0
                let width = available - paneWidth - reviewWidth
                let paired = editing && model.paired && width >= 720
                let side = max(326, min(width - 372, width * fraction - drag))
                ZStack(alignment: .trailing) {
                    if let content = model.content, editing || editor != nil || model.pdf == nil {
                        let visible = editing || model.pdf == nil
                        bodyPane(content, narrow: editing && model.paired && !paired)
                            .padding(.trailing, paired ? side + 7 : 0)
                            .opacity(visible ? 1 : 0)
                            .accessibilityHidden(!visible)
                            .allowsHitTesting(visible)
                    }
                    if paired || !editing && model.pdf != nil {
                        HStack(spacing: 0) {
                            if paired {
                                Divider().frame(width: 7).contentShape(Rectangle())
                                    .gesture(DragGesture(coordinateSpace: .global)
                                        .updating($drag) { value, state, _ in state = value.translation.width }
                                        .onEnded { value in
                                            fraction = max(326, min(width - 372, width * fraction - value.translation.width)) / width
                                        })
                                    .help("拖动调整同步预览宽度")
                            }
                            WordProofPane(model: model, selection: selection, jump: jumpBack, export: exportPDF, apply: pageEdit)
                                .frame(width: paired ? side : width)
                        }
                    }
                }
                .frame(width: width, height: max(0, geometry.size.height - paneHeight - reviewHeight))
                .clipped()
                .padding(.leading, paneWidth).padding(.top, paneHeight)
                .padding(.trailing,reviewWidth).padding(.bottom,reviewHeight)
                .overlay(alignment:.bottomTrailing) {
                    if reviewing && editing {
                        WordReviewPane(model:model,editor:editor,selection:selection,format:format,close:{ reviewing = false })
                            .frame(width:compact ? available : reviewWidth,height:compact ? reviewHeight : geometry.size.height)
                            .clipped()
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let findID, editing {
                        WordFindPane(model: model, editor: editor, focus: findID, compact: compact,
                                     tab: $navigationTab, selection: selection, apply: format,
                                     jump: showMatch, replace: replace, close: closeFind)
                            .frame(width: compact ? available : paneWidth,
                                   height: compact ? paneHeight : geometry.size.height)
                            .clipped()
                    }
                }
            }
            .onChange(of: editing) {
                if !editing {
                    findID = nil
                    if let editor, editor.window?.firstResponder === editor { editor.window?.makeFirstResponder(nil) }
                } else {
                    Task { @MainActor in
                        guard editing, let editor, editor.isEditable else { return }
                        if findID == nil { editor.window?.makeFirstResponder(editor) }
                        editor.scrollRangeToVisible(editor.selectedRange())
                        finishJump()
                    }
                }
            }
            .onChange(of: editor != nil) {
                finishJump()
                if editor != nil && findID != nil { findID = UUID() }
            }
            .onChange(of: model.searchRevision) {
                if footnoteJump?.match != nil { footnoteJump = nil }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in KongWriterWordDocument.openDropped(urls) }
        .sheet(item: $noteRequest) { request in
            WordNotesSheet(request:request,save:{ command in
                guard request.revision == model.searchRevision else { throw WordTransferError.incompatible("文稿已改变，请重新打开注释面板。") }
                try format(.notes(command),request.range)
            },jump:{ number in
                if let file = model.content, request.revision == model.searchRevision {
                    editor?.navigateToFootnote(number,in:file,preferred:nil)
                }
            })
        }
        .sheet(item: $setup) { draft in
            WordSetupSheet(draft:draft) {
                guard model.searchRevision == draft.revision else { throw WordTransferError.incompatible("文稿已改变，请重新打开页面设置。") }
                try format(.setup(draft,.layout),selection)
                model.paired = true
            }
        }
        .sheet(item: $figure) { draft in
            WordFigureSheet(figure:draft) {
                guard draft.revision == model.searchRevision else {
                    throw WordTransferError.incompatible("文稿已改变，请重新打开图片。")
                }
                try format(.figure(draft),selection)
                model.paired = true
            }
        }
        .sheet(item: $tableDraft) { draft in
            WordTableSheet(draft:draft) {
                guard draft.revision == model.searchRevision else {
                    throw WordTransferError.incompatible("文稿已改变，请重新打开表格。")
                }
                try format(.table(draft), selection)
            }
        }
        .sheet(item: $paragraphRequest) { request in
            WordParagraphDialog(initial: request.initial, canSetDefault: model.content?.canSetParagraphDefaults == true,
                                sample: request.sample, em: request.em) { change in
                try format(.paragraph(change), request.range)
            }
        }
        .sheet(item: $citationRequest) { request in
            switch request {
            case .insert(let range):
                WordCitationSheet { source in
                    if let number = try cite(source, range) {
                        let start = NSMaxRange(range)
                        editor?.afterCitation = NSRange(location: start, length: String(number).utf16.count)
                        showFootnote(number, nil)
                    }
                }
            case .edit(let number, let text):
                WordCitationSheet(number: number, initial: text) { source in
                    try revise(number, source)
                    showFootnote(number, footnoteJump?.number == number ? footnoteJump?.anchor : nil)
                }
            }
        }
    }

    private func openFind() {
        guard editor?.hasMarkedText() != true else { return }
        editor?.hideSelectionBar()
        reviewing = false
        navigationTab = 2
        findID = UUID()
    }

    private func closeFind() {
        findID = nil
        if footnoteJump?.match != nil { footnoteJump = nil }
        if let editor { editor.window?.makeFirstResponder(editor) }
    }

    private func showMatch(_ hit: WordFindHit) {
        guard let editor, let file = model.content, !editor.hasMarkedText(),
              editor.string.utf8.elementsEqual(file.text.string.utf8) else { return }
        if let number = hit.note {
            guard let anchor = file.footnoteRange(for: number) else { return }
            showingFootnotes = true
            footnoteJump = WordFootnoteJump(number: number, anchor: anchor, match: hit.range)
            editor.setSelectedRange(anchor)
            editor.scrollRangeToVisible(anchor)
            editor.showFindIndicator(for: anchor)
        } else {
            if footnoteJump?.match != nil { footnoteJump = nil }
            guard NSMaxRange(hit.range) <= file.text.length else { return }
            editor.setSelectedRange(hit.range)
            editor.scrollRangeToVisible(hit.range)
            editor.showFindIndicator(for: hit.range)
        }
    }

    private func bodyPane(_ content: WordOriginalFile, narrow: Bool) -> some View {
        let hint = paper && !model.paired ? "左侧选行 · 拖动移动 · ⌥ 拖动复制" : narrow ? "加宽窗口即可显示同步预览，或从“更多”打开分页预览。" : "回车新建段落，Shift + 回车段内换行。"
        return VStack(spacing: 0) {
            WordBodyEditor(content: content, tracking:model.tracking, currentContent: { model.content }, editing: editing, paper: paper && !model.paired, editorView: $editor,
                           selection: $selection, find: openFind, pasteFigure: { requestFigure(-2) }, edit: edit, transfer: transfer, followFootnote: showFootnote,
                           format: format, citation: { citationRequest = .insert($0) }) { status = $0 }
            if editing {
                if !content.footnotes.isEmpty {
                    Divider()
                    WordFootnotesPane(notes: content.footnotes,
                                      labels: model.previewNeedsRefresh ? [:] : model.proof?.labels ?? [:],
                                      expanded: $showingFootnotes,
                                      jump: footnoteJump, edit: { number in
                        guard editor?.hasMarkedText() != true, let text = content.footnotes[number] else { return }
                        if footnoteJump?.number != number { showFootnote(number, nil) }
                        citationRequest = .edit(number, text)
                    }) { number in
                        let anchor = footnoteJump?.number == number ? footnoteJump?.anchor : nil
                        editor?.navigateToFootnote(number, in: content, preferred: anchor)
                    }
                }
                HStack {
                    if model.tracking {
                        Button("停止修订") { model.tracking = false }.controlSize(.small).foregroundStyle(.red)
                    }
                    if !model.paired, content.paper != nil {
                        Toggle("纸张", isOn: $paper).toggleStyle(.button).controlSize(.small)
                            .disabled(editor?.hasMarkedText() == true)
                            .help("切换连续纸张与普通文本视图")
                    }
                    if !model.previewNeedsRefresh, let proof = model.proof {
                        Text("预览 \((proof.line(at: selection.location)?.page ?? 0) + 1) / \(proof.pages.count) 页 · \(proof.count) 字")
                            .monospacedDigit().fixedSize()
                    } else {
                        Text(model.previewFailure == nil ? "分页中…" : "分页失败").foregroundStyle(.orange)
                    }
                    Text(status.isEmpty ? hint : status).lineLimit(1).help(status.isEmpty ? hint : status)
                }
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
        }
    }

    private func exportPDF() {
        guard editor?.hasMarkedText() != true else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (model.location?.deletingPathExtension().lastPathComponent ?? "文稿") + ".pdf"
        panel.message = "请选择新文件名，已有文件将受到保护。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try model.exportPDF(to: url) }
        catch { NSAlert(error: error).runModal() }
    }

    private func jumpBack(_ hit: WordProof.Hit) {
        guard model.content?.canEdit == true, !model.previewNeedsRefresh,
              editor?.hasMarkedText() != true else { return }
        destination = hit
        if !editing { model.isEditing = true }
        Task { @MainActor in finishJump() }
    }

    private func finishJump() {
        guard let hit = destination, let editor, editing, editor.isEditable, let content = model.content else { return }
        destination = nil
        guard !model.previewNeedsRefresh, !editor.hasMarkedText() else { return }
        editor.window?.makeFirstResponder(editor)
        if let note = hit.note, editor.navigateToFootnote(note, in: content, preferred: hit.range) { return }
        let length = editor.textStorage?.length ?? 0
        let start = min(length, hit.range.location)
        let line = NSRange(location: start, length: min(hit.range.length, length - start))
        editor.setSelectedRange(NSRange(location: start, length: 0))
        editor.scrollRangeToVisible(line)
        if line.length > 0 { editor.showFindIndicator(for: line) }
    }

    private struct ParagraphRequest: Identifiable {
        let id = UUID()
        let range: NSRange
        let initial: WordParagraphSettings
        let sample: String
        let em: Double
    }

    private func requestLayout(_ action: WordPageSetup.Action) {
        guard let editor, !editor.hasMarkedText(), let content = model.content else { return }
        editor.hideSelectionBar()
        do {
            let range = editor.selectedRange()
            let draft = try WordPageSetup(file:content,position:range.location,revision:model.searchRevision)
            if action == .layout { setup = draft }
            else {
                try format(.setup(draft,action),range)
                model.paired = true
            }
        } catch { NSAlert(error:error).runModal() }
    }

    private func requestFigure(_ index: Int) {
        guard let editor, !editor.hasMarkedText(), let content = model.content else { return }
        editor.hideSelectionBar()
        editor.brush.cancel()
        let revision = model.searchRevision
        do {
            if index >= 0 {
                guard content.figures.indices.contains(index) else { return }
                let target = content.figures[index]
                figure = try WordFigure.load(file:content,block:target.block,index:target.index,
                                             revision:revision,area:content.figureWidth)
            } else {
                let block = try content.figureBlock(at:editor.selectedRange().location)
                let data: Data
                if index == -2 {
                    guard let image = NSPasteboard.general.data(forType:.png) ?? NSPasteboard.general.data(forType:.tiff)
                    else { throw WordTransferError.incompatible("剪贴板中没有可读取的图片。") }
                    data = image
                } else {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.png,.jpeg,.heic,.tiff]
                    guard panel.runModal() == .OK, let url = panel.url else { return }
                    data = try ManuscriptVersions.read(url,limit:16*1024*1024)
                }
                figure = try WordFigure(data:data,revision:revision,block:block,area:content.figureWidth)
            }
            status = ""
        } catch { status = error.localizedDescription; NSAlert(error:error).runModal() }
    }

    private func requestTable() {
        guard let editor, !editor.hasMarkedText(), let content = model.content else { return }
        editor.hideSelectionBar()
        editor.brush.cancel()
        do {
            tableDraft = try content.tableDraft(at:editor.selectedRange().location, revision:model.searchRevision)
            status = ""
        } catch { status = error.localizedDescription; NSSound.beep() }
    }

    private func requestParagraph() {
        guard let editor, !editor.hasMarkedText(), let content = model.content else { return }
        let range = editor.selectedRange()
        let text = content.text.string as NSString
        guard range.location <= text.length, range.length <= text.length - range.location else { return }
        let paragraph = text.paragraphRange(for: NSRange(location: range.location, length: 0))
        let sample = String(text.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
        let position = min(range.location, content.text.length - 1)
        let size = position < 0 ? nil : content.text.attribute(.wordSourceSize, at: position, effectiveRange: nil) as? NSNumber
        paragraphRequest = ParagraphRequest(range: range, initial: content.paragraphSettings(at: range.location),
                                            sample: sample, em: size?.doubleValue ?? 12)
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
        guard editor?.hasMarkedText() != true else { NSSound.beep(); return }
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
    let labels: [Int: String]
    @Binding var expanded: Bool
    let jump: WordFootnoteJump?
    let edit: (Int) -> Void
    let navigate: (Int) -> Void

    private func highlighted(_ number: Int) -> AttributedString {
        let source = notes[number, default: ""]
        var result = AttributedString(source)
        if jump?.number == number, let range = jump?.match, let span = Range(range, in: result) {
            result[span].backgroundColor = .yellow
            result[span].foregroundColor = .black
        }
        return result
    }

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
                                            Text(labels[number] ?? String(number))
                                                .foregroundStyle(Color.accentColor)
                                                .frame(minWidth: 18, alignment: .trailing)
                                            Text(highlighted(number))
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
