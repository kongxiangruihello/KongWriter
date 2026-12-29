import AppKit
import UniformTypeIdentifiers

@MainActor
enum StabilityVerification {
    static func journal(in directory: URL) async throws {
        RecoveryCheckpoint.useTestDirectory(directory)
        let worker = ManuscriptSearch()
        var book = DraftDocument()
        book.chapters = [WriterChapter(), WriterChapter()]
        try book.chapters[0].update(from: NSAttributedString(string: "𠮷孔子孔子"))
        try book.chapters[1].update(from: NSAttributedString(string: String(repeating: "孔子", count: 20_000)))
        book = try DraftDocument.readNative(book.verifiedBytes())
        let result = try await worker.run("孔子", in: book, only: nil)
        guard result.hits.count == 20_002, result.groups.count == 2,
              result.next(chapter: 0, offset: 3)?.range.location == 4,
              result.next(chapter: 1, offset: 40_000)?.range.location == 2,
              result.matches("孔子", in: book, only: nil), !result.matches("孔子", in: book, only: 0)
        else { throw CocoaError(.fileReadCorruptFile) }
        try await verifySearchNavigation(worker, book, result)
        book.chapters.swapAt(0, 1)
        let limited = try await worker.run("孔子", in: book, only: 1)
        guard limited.hits.count == 2, !result.matches("孔子", in: book, only: nil) else { throw CocoaError(.fileReadCorruptFile) }
        try book.chapters[1].update(from: NSAttributedString(string: "孟子"))
        guard !limited.matches("孔子", in: book, only: 1) else { throw CocoaError(.fileReadCorruptFile) }
        var draft = DraftDocument()
        guard let id = draft.manuscriptID else { throw CocoaError(.fileReadCorruptFile) }
        try draft.chapters[0].update(from: NSAttributedString(string: String(repeating: "古籍", count: 2000)))
        RecoveryCheckpoint.schedule(draft, name: "测试")
        try RecoveryCheckpoint.flush(id)
        for n in 0..<240 {
            draft.chapters[0].title = "连续写作\(n)"
            RecoveryCheckpoint.schedule(draft, name: "测试")
            try await Task.sleep(for: .milliseconds(120))
        }
        throw CocoaError(.fileWriteUnknown)
    }

    private static func verifySearchNavigation(_ worker: ManuscriptSearch, _ book: DraftDocument,
                                               _ result: SearchResult) async throws {
        let other = try await worker.run("𠮷", in: book, only: nil)
        let missing = try await worker.run("孟子", in: book, only: nil)
        guard result.previous(chapter: 0, offset: 2) == result.hits.last,
              result.previous(chapter: 1, offset: 0) == result.hits[1],
              result.previous(chapter: 0, offset: 4) == result.hits.first,
              result.ordinal(chapter: 1, selection: NSRange(location: 0, length: 2)) == 3,
              result.ordinal(chapter: 0, selection: NSRange(location: 2, length: 1)) == nil,
              other.hits == [ManuscriptHit(chapter: 0, range: NSRange(location: 0, length: 2))],
              missing.previous(chapter: 0, offset: 0) == nil, missing.hits.isEmpty
        else { throw CocoaError(.fileReadCorruptFile) }
        var edited = book
        try edited.chapters[0].update(from: NSAttributedString(string: "孟子"))
        let fresh = try await worker.run("孟子", in: edited, only: 0)
        guard fresh.hits.count == 1, fresh.previous(chapter: 0, offset: 0) == fresh.hits.first
        else { throw CocoaError(.fileReadCorruptFile) }
    }

    static func run(_ url: URL) throws {
        let invalid = CocoaError(.fileReadCorruptFile)
        let a = Data("A".utf8), b = Data("B".utf8), c = Data("C".utf8)
        let baseline = SaveBaseline()
        baseline.accept(a)
        try baseline.checkAndStage(existing: a, output: b)
        try baseline.checkAndStage(existing: b, output: c)
        guard baseline.accepts(c), !baseline.accepts(a), !baseline.accepts(b) else { throw invalid }
        let journal = RecoveryJournal(old: a, new: c)
        guard try journal.replay(a) == c, (try? journal.replay(b)) == nil else { throw invalid }
        let pad = Data(repeating: 65, count: 8193)
        func checkJournal(_ old: Data, _ new: Data) throws {
            let change = RecoveryJournal(old: old, new: new)
            guard try change.replay(old) == new else { throw invalid }
        }
        try checkJournal(pad, Data())
        try checkJournal(Data(), pad)
        try checkJournal(pad, pad)
        try checkJournal(pad + a + pad, pad + b + c + pad)
        try checkJournal(pad + b + pad, pad + pad)
        try checkJournal(pad.dropFirst(), pad.dropFirst(5))
        let metrics = WritingMetrics()
        var sample = "𠮷学，孔子"
        metrics.reset(sample)
        for i in 0..<1000 {
            let value = i % 2 == 0 ? "读" : "书。"
            let at = NSRange(location: 2, length: 0)
            metrics.prepare(sample as NSString, range: at, replacement: value)
            sample = (sample as NSString).replacingCharacters(in: at, with: value)
            metrics.commit(sample as NSString)
        }
        guard metrics.count == WritingMetrics.measure(sample) else { throw invalid }
        let proposal = WordTextReplacement(range: NSRange(location: 2, length: 1), value: "甲")
        for (before, after) in [("𠮷子曰", "𠮷甲曰"), ("𠮷子曰", "𠮷孔子曰"), ("經學", "經"),
                                ("e\u{301}篇", "é篇"), ("一👩‍💻二", "一𠮷二"), ("", "𠮷")] {
            guard let change = WordTextReplacement.resolve(from: before, to: after, proposed: proposal),
                  (before as NSString).replacingCharacters(in: change.range, with: change.value).utf8.elementsEqual(after.utf8)
            else { throw WordTransferError.incompatible("文字变更范围验证失败。") }
        }
        let word = try KongWriterWordDocument.open(url)
        defer { word.close() }
        try word.editText("甲乙")
        guard try word.insertCitation("出处一", at: NSRange(location: 1, length: 0)) == 1,
              word.verificationText() == "甲1乙" else { throw invalid }
        guard try word.insertCitation("出处二", at: NSRange(location: 3, length: 0)) == 2 else { throw invalid }
        try word.editText("甲1乙2续")
        try word.editText("甲1乙2续\n第二行\n末行")
        try word.editText("甲1乙2续\n第二末行")
        try word.editText("甲1乙2续\n第二\u{2028}末行")
        try word.apply(.bold(true), to: NSRange(location: 0, length: 1))
        try word.apply(.alignment(.right), to: NSRange(location: 6, length: 0))
        try word.writeSafely(to: url, ofType: UTType.wordOpenXML.identifier, for: .saveOperation)
        let saved = try DocxTransfer.openOriginal(Data(contentsOf: url))
        guard saved.original?.text.string == "甲1乙2续\n第二\u{2028}末行",
              saved.original?.footnotes.count == 2 else { throw invalid }

        var draft = DraftDocument()
        let full = String(repeating: "学而时习之不亦说乎也", count: 100_000)
        try draft.chapters[0].update(from: NSAttributedString(string: full))
        let reopened = try DraftDocument.readNative(draft.verifiedBytes())
        guard try reopened.chapters[0].attributedText().string == full else { throw invalid }
        guard full.utf16.count == 1_000_000 else { throw invalid }
        let storage = NSTextStorage(string: full)
        metrics.reset(full)
        var times: [Double] = []
        for step in 0..<120 {
            try autoreleasepool {
                let start = ProcessInfo.processInfo.systemUptime
                let at = NSRange(location: (step * 7853) % storage.length, length: 0)
                metrics.prepare(storage.string as NSString, range: at, replacement: "𠮷")
                storage.replaceCharacters(in: at, with: "𠮷")
                metrics.commit(storage.string as NSString)
                try draft.chapters[0].update(from: storage)
                times.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
            }
        }
        guard metrics.count == 1_000_120, try draft.chapters[0].attributedText().string == storage.string else { throw invalid }
        print("Million-character storage edit + count + snapshot P95 (120 edits, ms): \(times.sorted()[113])")
        var offsets = WordSpanIndex(count: 10_000)
        for n in 0..<1000 { offsets.shift(after: n, by: 1) }
        guard offsets.offset(0) == 0, offsets.offset(50) == 50, offsets.offset(9999) == 1000 else { throw invalid }
        try exerciseWord(in: url.deletingLastPathComponent())
        print("1000000-character manuscript, incremental counts, stale rollback, journal replay, paragraph split/merge and two citations passed.")
    }

    private static func exerciseWord(in directory: URL) throws {
        let invalid = CocoaError(.fileReadCorruptFile)
        let started = Date()
        let scratch = directory.appendingPathComponent("long-notes.docx")
        var notes: [WriterNote] = []
        let body = NSMutableAttributedString(string: "")
        for i in 1...10000 {
            let note = WriterNote(number: i, text: "史料出处第\(i)页")
            notes.append(note)
            body.append(NSAttributedString(string: "参见"))
            body.append(FootnoteAnchors.symbol(note.id))
            body.append(NSAttributedString(string: "\n"))
        }
        try DocxTransfer.write(body, notes: notes, to: scratch)
        guard let imported = try DocxTransfer.openOriginal(Data(contentsOf: scratch)).original,
              imported.footnotes.count == 10000, imported.footnotes[10000] == notes.last?.text else { throw invalid }
        var word = try DocxTransfer.openOriginal(DocxTransfer.blankDocument()).original
        guard let first = word else { throw invalid }
        try first.updateText("论语𠮷")
        let selection = NSRange(location: 0, length: 2)
        for i in 0..<10_000 {
            word = try autoreleasepool {
                guard let active = word else { throw invalid }
                let updated = try active.applying(.bold(i.isMultiple(of: 2)), to: selection)
                guard updated.text.string == "论语𠮷" else { throw invalid }
                if i % 10 != 9 { return updated }
                let bytes = try updated.encoded()
                let url = directory.appendingPathComponent("roundtrip.docx")
                try bytes.write(to: url, options: .atomic)
                guard let reopened = try DocxTransfer.openOriginal(Data(contentsOf: url)).original,
                      reopened.text.string == updated.text.string else { throw invalid }
                return reopened
            }
        }
        print("10000 DOCX notes, 10000 formatting operations and 1000 file round trips passed in \(Date().timeIntervalSince(started)) s.")
    }
}
