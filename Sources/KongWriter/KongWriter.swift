import AppKit
import Darwin
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct KongWriterLauncher {
    @MainActor
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--word-proof-worker"] {
            do { try WordProofWorker.serve() }
            catch { exit(1) }
            return
        }
        if arguments.first == "--verify-endurance", arguments.count == 2,
           let seconds = Int(arguments[1]), (1...86400).contains(seconds) {
            _ = NSApplication.shared
            try EnduranceVerification.run(seconds: seconds)
            return
        }
        if arguments.first == "--verify-stability", arguments.count == 2 {
            _ = NSApplication.shared
            try StabilityVerification.run(URL(fileURLWithPath: arguments[1]))
            return
        }
        if arguments.first == "--inspect-docx", arguments.count == 2 {
            _ = NSApplication.shared
            let result = try DocxTransfer.read(URL(fileURLWithPath: arguments[1]))
            let encoded = try JSONEncoder().encode(result.unsupported)
            print(String(decoding: encoded, as: UTF8.self))
            return
        }
        if arguments.first == "--verify-paper", arguments.count == 3 {
            _ = NSApplication.shared
            try PaperVerification.run(URL(fileURLWithPath: arguments[1]), key: arguments[2])
            return
        }
        if arguments.first == "--verify-word-columns", arguments.count == 2 {
            _ = NSApplication.shared
            try ProductionVerification.verifyWordColumns(at: URL(fileURLWithPath: arguments[1]))
            return
        }
        if arguments.first == "--verify-word-flow", arguments.count == 2 {
            _ = NSApplication.shared
            try ProductionVerification.verifyWordFlow(at: URL(fileURLWithPath: arguments[1]))
            return
        }
        if arguments.first == "--verify-docx-preview", arguments.count == 2 {
            _ = NSApplication.shared
            try ProductionVerification.verifyWordPreview(at: URL(fileURLWithPath: arguments[1]))
            return
        }
        if arguments.first == "--verify-word-edit", arguments.count == 2 {
            _ = NSApplication.shared
            let url = URL(fileURLWithPath: arguments[1])
            let document = try KongWriterWordDocument.open(url)
            defer { document.close() }
            let editor = try document.verifyEditorWindow()
            let type = UTType.wordOpenXML.identifier
            let original = try Data(contentsOf: url)
            guard try document.data(ofType: type) == original,
                  try KongWriterWordDocument.open(url) === document,
                  let text = document.verificationText(),
                  text.contains("论文标题\n摘要"), text.contains("Second page") else {
                throw WordTransferError.incompatible("DOCX did not open as its own document")
            }
            do {
                guard let anchor = text.firstIndex(of: "1") else { throw CocoaError(.fileReadCorruptFile) }
                var removedNote = text
                removedNote.remove(at: anchor)
                try document.editText(removedNote)
                throw CocoaError(.fileWriteUnknown)
            } catch WordTransferError.incompatible {}
            let newText = text.replacingOccurrences(of: "论文标题", with: "修改后的论文标题")
            try document.editText(newText)
            let edited = newText.replacingOccurrences(of: "Second page", with: "Second page\n另起一行")
            try document.editText(edited)
            let selected = (edited as NSString).range(of: "后的")
            let currentEditor = try document.verifyEditorWindow()
            guard currentEditor.window?.makeFirstResponder(currentEditor) == true,
                  currentEditor.window?.firstResponder === currentEditor, currentEditor.formatCommand != nil
            else { throw WordTransferError.incompatible("正文编辑器尚未接收键盘操作。") }
            currentEditor.setSelectedRange(selected)
            guard currentEditor.selectedRange() == selected, !currentEditor.hasMarkedText(),
                  let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: currentEditor.window?.windowNumber ?? 0, context: nil,
                characters: "u", charactersIgnoringModifiers: "u", isARepeat: false, keyCode: 32),
                currentEditor.performKeyEquivalent(with: key) else { throw WordTransferError.malformed }
            let deadline = Date().addingTimeInterval(4)
            while Date() < deadline {
                RunLoop.current.run(until: Date().addingTimeInterval(0.04))
                if let attributes = currentEditor.textStorage?.attributes(at: selected.location, effectiveRange: nil),
                   WordTextStyle.underline.active(attributes) { break }
            }
            guard let attributes = currentEditor.textStorage?.attributes(at: selected.location, effectiveRange: nil),
                  WordTextStyle.underline.active(attributes) else {
                throw WordTransferError.incompatible("下划线快捷键未写入正文。")
            }
            guard currentEditor.selectedRange() == selected else {
                throw WordTransferError.incompatible("下划线快捷键未保留选区。")
            }
            try document.apply(.size(18), to: selected)
            try document.apply(.ink("17365D"), to: selected)
            try document.apply(.highlight("yellow"), to: selected)
            RunLoop.current.run(until: Date().addingTimeInterval(0.12))
            let caret = NSRange(location: selected.location, length: 0)
            editor.setSelectedRange(caret)
            for alignment: NSTextAlignment in [.right, .left] {
                var result: Result<Void, Error>?
                editor.scheduleFormat(.alignment(alignment), apply: document.apply(_:to:)) { error in
                    result = error.map { .failure($0) } ?? .success(())
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.18))
                guard let result else { throw WordTransferError.incompatible("对齐命令未执行。") }
                try result.get()
                let displayed = editor.textStorage?.attribute(.paragraphStyle, at: caret.location, effectiveRange: nil) as? NSParagraphStyle
                guard displayed?.alignment == alignment, editor.selectedRange() == caret,
                      editor.string.hasPrefix("修改后的论文标题") else {
                    throw WordTransferError.incompatible("光标处的段落对齐或光标位置未正确更新。")
                }
            }
            try document.verifyPairedProof(editor)
            try document.writeSafely(to: url, ofType: type, for: .saveOperation)
            print("Saved the directly opened DOCX in its original package")
            return
        }
        if arguments.first == "--verify-word-citation", arguments.count == 2 {
            _ = NSApplication.shared
            let url = URL(fileURLWithPath: arguments[1])
            let document = try KongWriterWordDocument.open(url)
            guard let text = document.verificationText(), let first = text.first else {
                throw WordTransferError.malformed
            }
            try document.verifyEditorWindow()
            let source = "某某：《引文出处》，第 10 页。\n初版。"
            guard let number = try document.insertCitation(source, at: NSRange(location: 0, length: String(first).utf16.count)),
                  document.verificationFootnote(number) == source else {
                throw WordTransferError.incompatible("编辑状态未显示刚插入的脚注正文。")
            }
            try document.verifyFootnoteNavigation(number)
            let body = document.verificationText()
            try document.editFootnote(number, source: "某某：《引文出处》，第 20 页。")
            guard document.verificationFootnote(number) == "某某：《引文出处》，第 20 页。" else {
                throw WordTransferError.incompatible("首次修改脚注失败。")
            }
            try document.writeSafely(to: url, ofType: UTType.wordOpenXML.identifier, for: .saveOperation)
            document.close()
            let saved = try KongWriterWordDocument.open(url)
            guard saved !== document, saved.verificationFootnote(number) == "某某：《引文出处》，第 20 页。" else {
                throw WordTransferError.incompatible("未能重新读取修改后的脚注。")
            }
            defer { saved.close() }
            let revision = "某某：《引文出处》，第 29 页。\n版本说明。"
            try saved.editFootnote(number, source: revision)
            guard saved.verificationFootnote(number) == revision, saved.verificationText() == body else {
                throw WordTransferError.incompatible("重新打开后修改脚注失败。")
            }
            try saved.verifyFootnoteNavigation(number)
            guard let data = try saved.verificationPreview(), let pdf = PDFDocument(data: data),
                  let firstPage = pdf.page(at: 0), firstPage.string?.contains("版本说明") == true,
                  pdf.findString("29", withOptions: []).contains(where: { selection in
                      selection.pages.first == firstPage &&
                          selection.bounds(for: firstPage).midY < firstPage.bounds(for: .mediaBox).height / 3
                  }) else {
                throw WordTransferError.incompatible("新脚注未显示在引用页的页底。")
            }
            try saved.writeSafely(to: url, ofType: UTType.wordOpenXML.identifier, for: .saveOperation)
            let reopened = try DocxTransfer.read(url)
            guard reopened.notes.contains(where: { $0.text.contains("引文出处") && $0.text.contains("版本说明") }) else {
                throw WordTransferError.incompatible("新脚注未能重新读取。")
            }
            return
        }
        if arguments.first == "--verify-word-paragraph", arguments.count == 2 {
            _ = NSApplication.shared
            let url = URL(fileURLWithPath: arguments[1])
            let document = try KongWriterWordDocument.open(url)
            defer { document.close() }
            try document.verifyEditorWindow()
            let selection = NSRange(location: 0, length: 0)
            guard let initial = document.verificationParagraphSettings(at: 0), initial.alignment == "center" else {
                throw WordTransferError.incompatible("段落面板未读取文档的继承设置。")
            }
            var updated = initial
            updated.alignment = "right"
            updated.outline = 2
            updated.collapsed = true
            updated.left = .init(value: 2, relative: true)
            updated.right = .init(value: 12)
            updated.special = "hanging"
            updated.offset = .init(value: 1, relative: true)
            updated.before = .init(value: 0.5, relative: true)
            updated.lineMode = .exact
            updated.lineValue = 23
            updated.switches["keepNext"] = true
            updated.switches["autoSpaceDE"] = false
            updated.textAlignment = "baseline"
            updated.tabs = [.init(position: 36, alignment: "decimal", leader: "dot")]
            try document.apply(.paragraph(WordParagraphChange(initial: initial, current: updated, makeDefault: true)), to: selection)
            guard let revised = document.verificationParagraphSettings(at: 0),
                  revised.alignment == "right", revised.left == updated.left,
                  revised.before == updated.before, revised.lineValue == 23,
                  revised.tabs == updated.tabs else {
                throw WordTransferError.incompatible("保存后未能重新读取完整的段落设置。")
            }
            try document.writeSafely(to: url, ofType: UTType.wordOpenXML.identifier, for: .saveOperation)
            return
        }
        if arguments.first == "--roundtrip-docx", arguments.count == 3 {
            _ = NSApplication.shared
            let result = try DocxTransfer.read(URL(fileURLWithPath: arguments[1]))
            guard !result.readOnly else { throw WordTransferError.incompatible(result.unsupported.joined(separator: "、")) }
            try DocxTransfer.write(result.text, notes: result.notes, to: URL(fileURLWithPath: arguments[2]))
            return
        }
        if arguments.count == 2, arguments.first == "--journal-test" {
            _ = NSApplication.shared
            let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
            Task { @MainActor in
                do { try await StabilityVerification.journal(in: directory) }
                catch { NSLog("Journal test: %@", error.localizedDescription); exit(EXIT_FAILURE) }
            }
            dispatchMain()
        }
        if arguments.count == 2, arguments.first == "--check-journal" {
            _ = NSApplication.shared
            let directory = URL(fileURLWithPath: arguments[1], isDirectory: true)
            RecoveryCheckpoint.useTestDirectory(directory)
            guard let id = try RecoveryCheckpoint.entries().first?.id,
                  try RecoveryCheckpoint.load(id).chapters.first?.title.hasPrefix("连续写作") == true else {
                throw CocoaError(.fileReadCorruptFile)
            }
            print("Active typing journal replayed after forced termination.")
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
        NSLog("Checking transferSmokeTest()")
        try transferSmokeTest()
        NSLog("Checking manuscriptSmokeTest()")
        try manuscriptSmokeTest()
        NSLog("Checking ReviewVerification.run()")
        try ReviewVerification.run()
        NSLog("Checking WorkspaceVerification.run()")
        try WorkspaceVerification.run()
        NSLog("Checking ProductionVerification.run()")
        try ProductionVerification.run()
        NSLog("Checking SourceVerification.run()")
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
        try await SafetyVerification.run(in: directory.appending(path: "safety-" + UUID().uuidString))
        RecoveryCheckpoint.useTestDirectory(directory)
        let history = WritingHistory(root: directory.appending(path: "history"))
        for suffix in ["txt", "md", "html", "kongwriter"] {
            let id = UUID()
            for text in ["删除前𠮷", "删除后", "删除后"] {
                let data: Data
                if suffix == "kongwriter" {
                    var draft = DraftDocument()
                    draft.manuscriptID = id
                    try draft.chapters[0].update(from: NSAttributedString(string: text))
                    data = try JSONEncoder().encode(draft)
                } else { data = Data(text.utf8) }
                try await history.record(id: id, name: "讲稿", suffix: suffix, bytes: data)
            }
        }
        try Data().write(to: directory.appending(path: "history/.DS_Store"))
        try Data().write(to: directory.appending(path: "history/其他文件"))
        let extra = UUID()
        try await history.record(id: extra, name: "测", suffix: "txt", bytes: Data("原稿".utf8))
        let folder = directory.appending(path: "history").appending(path: extra.uuidString)
        try Data().write(to: folder.appending(path: ".DS_Store"))
        let keep = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles])[0].appending(path: ".keep")
        try Data().write(to: keep)
        for n in 0..<21 {
            try await history.record(id: extra, name: "测", suffix: "txt", bytes: Data("修订\(n)".utf8))
        }
        guard FileManager.default.fileExists(atPath: keep.path) else { throw CocoaError(.fileReadCorruptFile) }
        var long = DraftDocument()
        try long.chapters[0].update(from: NSAttributedString(string: String(repeating: "𠮷", count: 12_001) + "末尾"))
        let encoded = try long.verifiedBytes()
        guard try long.verifiedBytes() == encoded, try long.recoveryExcerpt().hasSuffix(DraftDocument.previewNotice),
              try DraftDocument.readNative(encoded).compiledText().string.hasSuffix("末尾") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let points = try await history.all()
        guard points.filter({ $0.url.pathExtension == "txt" }).count == 22,
              Set(points.map { $0.url.pathExtension }).count == 4 else { throw CocoaError(.fileReadCorruptFile) }
        for name in ["论语讲稿", "学术书稿"] {
            var manuscript = DraftDocument()
            let text = NSAttributedString(string: name + "尚未保存的正文")
            try manuscript.chapters[0].update(from: text)
            RecoveryCheckpoint.schedule(manuscript, name: name)
        }
        let visible = try await RecoveryCheckpoint.listing()
        guard visible.count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        let deadline = Date().addingTimeInterval(10)
        repeat {
            try await Task.sleep(for: .milliseconds(50))
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            if files.filter({ $0.hasSuffix(".json") }).count == 2 {
                for item in visible {
                    let url = directory.appendingPathComponent(item.id.uuidString + ".json")
                    guard RecoveryCheckpoint.cachedEntry(for: url)?.id == item.id,
                          try await RecoveryCheckpoint.open(item.id).manuscriptID == item.id else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                }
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
            let url = directory.appendingPathComponent(item.id.uuidString + ".json")
            let index = directory.appendingPathComponent(item.id.uuidString + ".index")
            try Data("坏索引".utf8).write(to: index, options: .atomic)
            guard RecoveryCheckpoint.cachedEntry(for: url) == nil, try RecoveryCheckpoint.entries().count == 2,
                  RecoveryCheckpoint.cachedEntry(for: url)?.id == item.id else { throw CocoaError(.fileReadCorruptFile) }
            let delta = directory.appendingPathComponent(item.id.uuidString + ".delta")
            try Data("损坏的增量".utf8).write(to: delta, options: .atomic)
            guard RecoveryCheckpoint.cachedEntry(for: url) == nil else { throw CocoaError(.fileReadCorruptFile) }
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
        }.defaultSize(width: 1040, height: 720)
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
        }.windowResizability(.contentSize).defaultPosition(.center)
    }
}
