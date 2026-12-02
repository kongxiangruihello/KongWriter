import AppKit
import PDFKit
import SwiftUI

@main
struct KongWriterLauncher {
    @MainActor
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--inspect-docx", arguments.count == 2 {
            _ = NSApplication.shared
            let result = try DocxTransfer.read(URL(fileURLWithPath: arguments[1]))
            let encoded = try JSONEncoder().encode(result.unsupported)
            print(String(decoding: encoded, as: UTF8.self))
            return
        }
        if arguments.first == "--roundtrip-docx", arguments.count == 3 {
            _ = NSApplication.shared
            let result = try DocxTransfer.read(URL(fileURLWithPath: arguments[1]))
            guard !result.readOnly else { throw WordTransferError.incompatible(result.unsupported.joined(separator: "、")) }
            try DocxTransfer.write(result.text, notes: result.notes, to: URL(fileURLWithPath: arguments[2]))
            return
        }
        if arguments.first == "--smoke-test" {
            _ = NSApplication.shared
            try smokeTest()
            return
        }
        KongWriterApp.main()
    }

    @MainActor
    private static func smokeTest() throws {
        let view = WriterTextView(usingTextLayoutManager: true)
        let mixedText = "《論語》\n中文 English 𠮷 e\u{301}"
        view.string = mixedText
        let selection = NSRange(location: 0, length: 4)
        view.setSelectedRange(selection)
        view.toggleWriterBold(nil)
        guard let contents = view.textStorage, view.textLayoutManager != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let decoded = try DraftDocument.decode(DraftDocument.encode(contents))
        guard decoded.string == mixedText,
              let font = decoded.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
              NSFontManager.shared.traits(of: font).contains(.boldFontMask),
              try DraftDocument.decode(WriterChapter.emptyRTF).length == 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try transferSmokeTest()
        try manuscriptSmokeTest()
        let composition = WriterTextView(usingTextLayoutManager: true)
        composition.string = "《論語》"
        composition.setSelectedRange(NSRange(location: (composition.string as NSString).length, length: 0))
        let explicit = NSRange(location: NSNotFound, length: 0)
        composition.setMarkedText("zhong", selectedRange: NSRange(location: 5, length: 0), replacementRange: explicit)
        guard composition.hasMarkedText() else { throw CocoaError(.fileWriteUnknown) }
        composition.insertText("中", replacementRange: explicit)
        guard !composition.hasMarkedText(), composition.string == "《論語》中" else {
            throw CocoaError(.fileWriteUnknown)
        }
        print("AppKit marked-text composition and commit passed.")
        print("AppKit editor and RTF round trip passed: Chinese, Unicode and bold selection.")
    }
    @MainActor
    private static func manuscriptSmokeTest() throws {
        var manuscript = DraftDocument()
        let first = WriterNote(number: 1, text: "First source\nSecond paragraph")
        let second = WriterNote(number: 2, text: "Another source")
        manuscript.notes = [first, second]
        let body = NSMutableAttributedString(string: "論語", attributes: WriterParagraphStyle.body.attributes())
        body.append(FootnoteAnchors.symbol(first.id, attributes: WriterParagraphStyle.body.attributes()))
        body.append(NSAttributedString(string: "原文"))
        try manuscript.chapters[0].update(from: body)
        let next = NSMutableAttributedString(string: "論語", attributes: WriterParagraphStyle.body.attributes())
        next.append(FootnoteAnchors.symbol(second.id, attributes: WriterParagraphStyle.body.attributes()))
        var chapter = WriterChapter(title: "第二章", restartPageNumber: 4)
        try chapter.update(from: next)
        manuscript.chapters.append(chapter)
        manuscript.includeContentsInPDF = true
        let encoded = try JSONEncoder().encode(manuscript)
        var decoded = try DraftDocument.readNative(encoded)
        decoded.chapters.swapAt(0, 1)
        let numbers = FootnoteAnchors.numbers(for: decoded)
        guard numbers[second.id] == 1, numbers[first.id] == 2 else {
            throw WordTransferError.incompatible("脚注锚点未能随章节重排。")
        }
        let hits = ManuscriptSearch.find("論語", in: decoded, only: nil)
        let replaced = try ManuscriptSearch.replacing(hits, with: "经典", in: decoded)
        guard hits.count == 2, FootnoteAnchors.numbers(for: replaced) == numbers else {
            throw WordTransferError.incompatible("全文替换应保留脚注锚点。")
        }
        guard let pdf = PDFDocument(data: try PageComposer.pdf(for: replaced)), pdf.pageCount >= 3,
              pdf.page(at: 0)?.annotations.contains(where: { $0.destination?.page != nil }) == true else {
            throw WordTransferError.incompatible("PDF 目录页未产生跳转链接。")
        }

        var undoable = decoded
        let undo = UndoManager()
        undo.groupsByEvent = false
        undo.beginUndoGrouping()
        let binding = Binding(get: { undoable }, set: { undoable = $0 })
        DocumentEditUndo(binding: binding, undo: undo, name: "全部替换").apply(replaced)
        undo.endUndoGrouping()
        guard ManuscriptSearch.find("经典", in: undoable, only: nil).count == 2, undo.canUndo else {
            throw WordTransferError.incompatible("全稿替换的撤销操作未注册。")
        }
        undo.undo()
        guard ManuscriptSearch.find("論語", in: undoable, only: nil).count == 2 else {
            throw WordTransferError.incompatible("一次撤销应恢复全稿。")
        }

        let guardrail = SaveBaseline()
        let original = Data("current saved file".utf8)
        guardrail.accept(original)
        try guardrail.checkAndStage(existing: original, output: Data("next version".utf8))
        do {
            try guardrail.checkAndStage(existing: Data("externally edited".utf8), output: Data("new write".utf8))
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}
        guard guardrail.accepts(original) else { throw CocoaError(.fileReadCorruptFile) }
        print("Stable RTF anchors, search across chapters, clickable PDF contents and disk-baseline guard passed.")
    }

    @MainActor
    private static func transferSmokeTest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("fixture.docx")
        let source = NSMutableAttributedString(string: "論語\n",
                                               attributes: WriterParagraphStyle.heading1.attributes())
        source.append(NSAttributedString(string: "正文 & < > 🖋\n\n末段",
                                        attributes: WriterParagraphStyle.body.attributes()))
        try DocxTransfer.write(source, to: url)
        let first = try Data(contentsOf: url)
        let read = try DocxTransfer.read(url)
        guard !read.readOnly, read.text.string == source.string,
              DocxTransfer.semanticStyle(in: read.text, at: 0) == .heading1,
              ReleaseUpdater.precedes("v0.1.0-alpha.2", "v0.1.0-alpha.10"),
              ReleaseUpdater.precedes("v0.1.0-alpha.10", "v0.1.0") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        do {
            try DocxTransfer.write(source, to: url)
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.cannotOverwrite {}
        guard try Data(contentsOf: url) == first else { throw CocoaError(.fileWriteUnknown) }
        var draft = DraftDocument()
        try draft.chapters[0].update(from: source)
        let restored = try DraftDocument.readNative(JSONEncoder().encode(draft))
        let text = try restored.compiledText()
        guard text.string == source.string, DocxTransfer.semanticStyle(in: text, at: 0) == .heading1,
              try PageComposer.pdf(for: restored).starts(with: Data("%PDF".utf8)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("Native document, DOCX round trip, exclusive save and A4 PDF passed.")
    }
}

struct KongWriterApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: DraftDocument()) { file in
            DraftWindow(document: file.$document, fileURL: file.fileURL)
        }
        .commands {
            CommandMenu("格式") {
                Button("粗体") {
                    NSApp.sendAction(#selector(WriterTextView.toggleWriterBold(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("b")
                Button("斜体") {
                    NSApp.sendAction(#selector(WriterTextView.toggleWriterItalic(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("i")
            }
        }
    }
}
