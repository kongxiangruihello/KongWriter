import AppKit
import Darwin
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
        if arguments.count == 2, arguments.first == "--write-recovery-test" {
            _ = NSApplication.shared
            let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
            Task { @MainActor in
                do { try await writeRecoveryTest(in: directory) }
                catch {
                    FileHandle.standardError.write(Data(error.localizedDescription.utf8))
                    exit(EXIT_FAILURE)
                }
            }
            dispatchMain()
        }
        if arguments.count == 2, arguments.first == "--read-recovery-test" {
            _ = NSApplication.shared
            try readRecoveryTest(in: URL(fileURLWithPath: arguments[1], isDirectory: true))
            return
        }
        if arguments == ["--smoke-inline-updater"] {
            _ = NSApplication.shared
            InlineUpdater.shared.startIfConfigured()
            guard InlineUpdater.shared.ready else { throw CocoaError(.featureUnsupported) }
            print("Signed-feed configuration accepted and Sparkle updater started from the app bundle.")
            return
        }
        if arguments.count == 3, arguments.first == "--source-window-test" {
            let request = arguments[1]
            let receipt = URL(fileURLWithPath: arguments[2])
            let application = NSApplication.shared
            application.setActivationPolicy(.regular)
            FileHandle.standardError.write(Data("Source window request: \(request)\n".utf8))
            application.finishLaunching()
            do {
                let document: KongWriterSourceDocument
                if request.hasPrefix("new-"), let kind = WriterSourceKind(rawValue: String(request.dropFirst(4))) {
                    document = KongWriterSourceDocument.create(kind)
                } else {
                    let url = URL(fileURLWithPath: request)
                    guard let kind = KongWriterSourceDocument.kind(for: url) else { throw CocoaError(.fileReadUnknown) }
                    document = try KongWriterSourceDocument.open(url, as: kind)
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                let kind = try document.verifyVisibleEditor()
                try Data(kind.rawValue.utf8).write(to: receipt, options: .atomic)
            } catch {
                try Data(error.localizedDescription.utf8).write(to: receipt, options: .atomic)
            }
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
        try ReviewVerification.run()
        try WorkspaceVerification.run()
        try ProductionVerification.run()
        try SourceVerification.run()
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
        composition.insertText("，𠮷。e\u{301}", replacementRange: explicit)
        guard composition.string == "《論語》中，𠮷。e\u{301}" else { throw CocoaError(.fileWriteUnknown) }
        composition.setSelectedRange(NSRange(location: 0, length: 0))
        composition.setMarkedText("jing", selectedRange: NSRange(location: 4, length: 0), replacementRange: explicit)
        guard composition.hasMarkedText() else { throw CocoaError(.fileWriteUnknown) }
        composition.insertText("經", replacementRange: explicit)
        guard composition.string == "經《論語》中，𠮷。e\u{301}" else { throw CocoaError(.fileWriteUnknown) }
        print("AppKit marked text and Unicode composition passed.")
        print("AppKit editor and RTF round trip passed: Chinese, Unicode and bold selection.")
    }
    @MainActor
    private static func writeRecoveryTest(in directory: URL) async throws {
        RecoveryCheckpoint.useTestDirectory(directory)
        for name in ["论语讲稿", "学术书稿"] {
            var manuscript = DraftDocument()
            let text = NSAttributedString(string: name + "尚未保存的正文")
            try manuscript.chapters[0].update(from: text)
            RecoveryCheckpoint.schedule(manuscript, name: name)
        }
        let deadline = Date().addingTimeInterval(10)
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            if files.filter({ $0.hasSuffix(".json") }).count == 2 {
                try Data().write(to: directory.appendingPathComponent("ready"), options: .atomic)
                return
            }
        } while Date() < deadline
        throw WordTransferError.incompatible("两份文稿的自动检查点未及时写入。")
    }

    @MainActor
    private static func readRecoveryTest(in directory: URL) throws {
        RecoveryCheckpoint.useTestDirectory(directory)
        let entries = try RecoveryCheckpoint.entries()
        guard Set(entries.map(\.name)) == ["论语讲稿", "学术书稿"],
              Set(entries.map(\.id)).count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        for item in entries {
            let recovered = try RecoveryCheckpoint.load(item.id)
            let contents = try recovered.compiledText()
            guard contents.string == item.name + "尚未保存的正文" else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        print("Two independent manuscript checkpoints survived process termination.")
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
        let location = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: location) }
        let original = Data("current saved file".utf8)
        try original.write(to: location, options: .atomic)
        guardrail.accept(try Data(contentsOf: location))
        try guardrail.checkAndStage(existing: Data(contentsOf: location), output: Data("next version".utf8))
        let external = Data("externally edited".utf8)
        try external.write(to: location, options: .atomic)
        do {
            try guardrail.checkAndStage(existing: Data(contentsOf: location), output: Data("new write".utf8))
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}
        guard try Data(contentsOf: location) == external else { throw CocoaError(.fileReadCorruptFile) }
        guardrail.markExternalChange(true)
        do {
            try guardrail.checkAndStage(existing: original, output: Data("cached write".utf8))
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}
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
              DocxTransfer.semanticStyle(in: read.text, at: 0) == .heading1 else {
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
    init() { InlineUpdater.shared.startIfConfigured() }

    var body: some Scene {
        Window("KongWriter", id: WriterHome.windowID) {
            WriterHome()
        }.defaultSize(width: 780, height: 530)
        DocumentGroup(newDocument: DraftDocument()) { file in
            DraftWindow(document: file.$document, fileURL: file.fileURL)
        }
        .commands {
            WriterUpdateCommands()
            WriterHomeCommands()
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
        Window("KongWriter 软件更新", id: WriterUpdateSheet.windowID) {
            WriterUpdateSheet()
        }.defaultPosition(.center)
    }
}
