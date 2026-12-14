import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import os

extension UTType {
    static let writerMarkdown = UTType(importedAs: "net.daringfireball.markdown", conformingTo: .plainText)
}

enum WriterSourceKind: String, CaseIterable, Identifiable, Sendable {
    case plain, markdown, html

    var id: Self { self }
    var title: String {
        switch self {
        case .plain: "纯文本"
        case .markdown: "Markdown"
        case .html: "HTML"
        }
    }
    var suffix: String {
        switch self {
        case .plain: "txt"
        case .markdown: "md"
        case .html: "html"
        }
    }
    var type: UTType {
        switch self {
        case .plain: .plainText
        case .markdown: .writerMarkdown
        case .html: .html
        }
    }
    var initialText: String {
        switch self {
        case .plain, .markdown: ""
        case .html: """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="utf-8">
          <title>文档</title>
        </head>
        <body>

        </body>
        </html>
        """
        }
    }

    static let openTypes = DraftDocument.readableContentTypes + [.wordOpenXML, .writerMarkdown, .html, .plainText]
}

@MainActor
@objc(KongWriterSourceDocument)
final class KongWriterSourceDocument: NSDocument {
    private struct State: Sendable {
        var source = SourceFile(.plain)
        var kind = WriterSourceKind.plain
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let model = SourceWindowModel()

    override class var autosavesInPlace: Bool { true }
    override class var readableTypes: [String] { WriterSourceKind.allCases.map { $0.type.identifier } }
    override class var writableTypes: [String] { readableTypes }

    override var fileURL: URL? {
        didSet {
            Task { @MainActor [weak self] in
                if let self { self.model.url = self.fileURL }
            }
        }
    }

    nonisolated static func kind(for filename: URL) -> WriterSourceKind? {
        switch filename.pathExtension.lowercased() {
        case "txt": .plain
        case "md", "markdown": .markdown
        case "html", "htm": .html
        default: nil
        }
    }

    @discardableResult
    static func create(_ kind: WriterSourceKind) -> KongWriterSourceDocument {
        let document = KongWriterSourceDocument()
        document.state.withLock { $0 = State(source: SourceFile(kind), kind: kind) }
        document.fileType = kind.type.identifier
        document.showInEditor()
        return document
    }

    @discardableResult
    static func open(_ url: URL, as kind: WriterSourceKind) throws -> KongWriterSourceDocument {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        let controller = NSDocumentController.shared
        if let active = controller.document(for: canonical) as? KongWriterSourceDocument {
            active.showWindows()
            return active
        }
        let document = KongWriterSourceDocument()
        document.fileType = kind.type.identifier
        try document.read(from: canonical, ofType: kind.type.identifier)
        document.fileURL = canonical
        document.showInEditor()
        controller.noteNewRecentDocumentURL(canonical)
        return document
    }

    func verifyVisibleEditor() throws -> WriterSourceKind {
        guard let window = windowControllers.first?.window, window.isVisible,
              let content = window.contentView, containsSourceEditor(content) else {
            throw CocoaError(.fileReadUnknown)
        }
        return state.withLock { $0.kind }
    }

    func verificationEditor() throws -> NSTextView {
        func find(_ view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView, editor.isEditable, !editor.isRichText { return editor }
            return view.subviews.lazy.compactMap(find).first
        }
        guard let content = windowControllers.first?.window?.contentView, let editor = find(content) else {
            throw CocoaError(.fileReadUnknown)
        }
        return editor
    }

    private func containsSourceEditor(_ view: NSView) -> Bool {
        if let editor = view as? NSTextView { return editor.isEditable && !editor.isRichText }
        return view.subviews.contains { containsSourceEditor($0) }
    }

    private func showInEditor() {
        NSDocumentController.shared.addDocument(self)
        makeWindowControllers()
        showWindows()
    }

    override func read(from data: Data, ofType typeName: String) throws {
        let kind = WriterSourceKind.allCases.first { $0.type.identifier == typeName }
            ?? fileURL.flatMap(Self.kind(for:)) ?? .plain
        let source = try SourceFile(FileWrapper(regularFileWithContents: data))
        state.withLock { $0 = State(source: source, kind: kind) }
        Task { @MainActor [weak self] in self?.refreshWindowModel() }
    }

    override func writeSafely(to url: URL, ofType typeName: String,
                              for saveOperation: NSDocument.SaveOperationType) throws {
        let baseline = state.withLock { $0.source.saveBaseline }
        do {
            try FileSafety.preflight(url, bytes: 0)
            try super.writeSafely(to: url, ofType: typeName, for: saveOperation)
            if saveOperation == .saveOperation || saveOperation == .saveAsOperation ||
                saveOperation == .autosaveInPlaceOperation {
                let actual = try ManuscriptVersions.read(url, limit: SourceBytes.limit)
                guard baseline.confirm(actual) else {
                    throw WordTransferError.incompatible("保存后磁盘内容未通过校验，请另存副本。")
                }
            }
        } catch {
            baseline.discardPending()
            throw error
        }
    }

    override func data(ofType typeName: String) throws -> Data {
        let diskFile: FileWrapper?
        if let fileURL, FileManager.default.fileExists(atPath: fileURL.path) {
            diskFile = FileWrapper(regularFileWithContents: try ManuscriptVersions.read(fileURL, limit: SourceBytes.limit))
        } else { diskFile = nil }
        let source = state.withLock { $0.source }
        guard let data = try source.write(existing: diskFile).regularFileContents else {
            throw CocoaError(.fileWriteUnknown)
        }
        if let fileURL { try FileSafety.preflight(fileURL, bytes: data.count) }
        return data
    }

    private func refreshWindowModel() {
        let value = state.withLock { $0 }
        model.source = value.source
        model.kind = value.kind
        model.url = fileURL
    }

    override func makeWindowControllers() {
        refreshWindowModel()
        let view = SourceDocumentWindow(model: model, save: { [weak self] in self?.save(nil) }) { [weak self] source in
            guard let self else { return }
            self.state.withLock { $0.source = source }
            self.model.source = source
            self.updateChangeCount(.changeDone)
        }
        let window = SourceDocumentNSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask.insert([.titled, .closable, .miniaturizable, .resizable])
        if model.kind != .html { window.collectionBehavior.insert(.fullScreenPrimary) }
        window.setContentSize(NSSize(width: 880, height: 580))
        window.minSize = NSSize(width: 420, height: 420)
        window.center()
        addWindowController(NSWindowController(window: window))
    }
}

@MainActor
private final class SourceWindowModel: ObservableObject {
    @Published var source = SourceFile(.plain)
    @Published var kind = WriterSourceKind.plain
    @Published var url: URL?
}

private struct SourceDocumentWindow: View {
    @ObservedObject var model: SourceWindowModel
    let save: () -> Void
    let edit: @MainActor @Sendable (SourceFile) -> Void

    var body: some View {
        SourceEditor(document: Binding(get: { model.source }, set: { edit($0) }), kind: model.kind, fileURL: model.url, save: save)
    }
}

struct SourceFile: Sendable {
    var text: String
    private var encoding = SourceBytes.Encoding.utf8
    let saveBaseline = SaveBaseline()

    init(_ kind: WriterSourceKind) { text = kind.initialText }

    init(_ file: FileWrapper) throws {
        guard let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        (text, encoding) = try SourceBytes.decode(data)
        saveBaseline.accept(data)
    }

    func write(existing: FileWrapper?) throws -> FileWrapper {
        let data = try copyData()
        try saveBaseline.checkAndStage(existing: existing?.regularFileContents, output: data)
        return FileWrapper(regularFileWithContents: data)
    }

    func copyData() throws -> Data {
        let data = try SourceBytes.encode(text, as: encoding)
        let (readback, _) = try SourceBytes.decode(data)
        guard readback.utf8.elementsEqual(text.utf8) else { throw FileSafety.mismatch }
        return data
    }
}

enum SourceBytes {
    static let limit = 32 * 1024 * 1024
    enum Encoding: CaseIterable, Sendable {
        case utf8, utf8BOM, utf16LE, utf16BE
        var bom: Data {
            switch self {
            case .utf8: Data()
            case .utf8BOM: Data([0xEF, 0xBB, 0xBF])
            case .utf16LE: Data([0xFF, 0xFE])
            case .utf16BE: Data([0xFE, 0xFF])
            }
        }
        var characterEncoding: String.Encoding {
            switch self {
            case .utf8, .utf8BOM: .utf8
            case .utf16LE: .utf16LittleEndian
            case .utf16BE: .utf16BigEndian
            }
        }
    }

    static func decode(_ data: Data) throws -> (String, Encoding) {
        guard data.count <= limit else { throw WordTransferError.tooLarge }
        let encoding = Encoding.allCases.first { !$0.bom.isEmpty && data.starts(with: $0.bom) } ?? .utf8
        if data.starts(with: [0xFF, 0xFE, 0, 0]) || data.starts(with: [0, 0, 0xFE, 0xFF]) {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        guard let text = String(data: data.dropFirst(encoding.bom.count), encoding: encoding.characterEncoding),
              !text.utf8.contains(0) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
        return (text, encoding)
    }

    static func encode(_ text: String, as encoding: Encoding) throws -> Data {
        guard let bytes = text.data(using: encoding.characterEncoding),
              bytes.count + encoding.bom.count <= limit else { throw WordTransferError.tooLarge }
        return encoding.bom + bytes
    }
}
