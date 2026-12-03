import AppKit

@MainActor
enum ReviewVerification {
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try ManuscriptVersions(root: root)
        var original = DraftDocument()
        guard let id = original.manuscriptID else { throw CocoaError(.fileReadCorruptFile) }
        let first = WriterNote(number: 1, text: "仅更改编号")
        let moving = WriterNote(number: 2, text: "仅移动注号")
        let edited = WriterNote(number: 3, text: "旧注释")
        original.notes = [first, moving, edited]
        let firstText = rich("送审稿第一段", note: first.id, tail: "\n第二段原文")
        var opening = WriterChapter(title: "引言")
        let review = ReviewThread(target: .paragraph(chapter: opening.id), excerpt: "送审稿第一段",
                                  messages: [.init(author: "作者", text: "核对这一段")])
        ParagraphReviews.add(review.id, to: NSRange(location: 0, length: 6), in: firstText)
        try opening.update(from: firstText)
        var central = WriterChapter(title: "经与史")
        let centralText = rich("注号旧位置", note: moving.id, tail: "\n注号新位置\n注释校订")
        centralText.append(FootnoteAnchors.symbol(edited.id))
        try central.update(from: centralText)
        var closing = WriterChapter(title: "余论")
        try closing.update(from: NSAttributedString(string: "原结论"))
        original.chapters = [opening, central, closing]
        original.reviewThreads = [review]
        original.schemaVersion = 3
        let stored = try store.save(original, titled: "送审稿")

        var revised = original
        let moved = rich("注号旧位置\n注号新位置", note: moving.id, tail: "\n注释校订")
        moved.append(FootnoteAnchors.symbol(edited.id))
        try revised.chapters[1].update(from: moved)
        let revisedClosing = NSAttributedString(string: "新结论")
        try revised.chapters[2].update(from: revisedClosing)
        revised.notes[2].text = "校订后的注释"
        revised.chapters.swapAt(0, 1)
        revised.reviewThreads?[0].messages.append(.init(author: "审稿人", text: "已核对"))
        revised.reviewThreads?[0].resolved = true
        let latest = try store.save(revised, titled: "返修稿")

        let saved = try store.load(stored.id, manuscript: id)
        let savedNew = try store.load(latest.id, manuscript: id)
        let versionNames = try store.list(for: id).map(\.title)
        let change = try ManuscriptComparison.compare(earlier: saved, later: savedNew)
        let kinds = Set(change.map(\.kind))
        let required: Set<ManuscriptChange.Kind> = [.chapterMoved, .bodyEdited, .noteMoved, .noteEdited, .noteNumber]
        guard required.isSubset(of: kinds),
              change.filter({ $0.kind == .noteEdited }).count == 1,
              try ParagraphReviews.location(of: review, in: savedNew)?.0 == 1,
              savedNew.reviewThreads?.first?.messages.count == 2,
              savedNew.reviewThreads?.first?.resolved == true,
              saved.reviewThreads?.first?.resolved == false,
              versionNames == ["返修稿", "送审稿"] else {
            throw WordTransferError.incompatible("审阅回归验证失败：\(change.map { $0.kind.rawValue })")
        }

        guard let changeToRestore = change.first(where: { $0.kind == .noteEdited })?.restore,
              let paragraphToRestore = change.first(where: { $0.kind == .bodyEdited && $0.before == "原结论" })?.restore else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let (oldNote, target, range) = try ManuscriptComparison.restoring(changeToRestore, from: saved, into: savedNew)
        let (oldBody, bodyTarget, _) = try ManuscriptComparison.restoring(paragraphToRestore, from: saved, into: savedNew)
        guard oldNote.notes.last?.text == "旧注释", target == central.id, range != nil,
              bodyTarget == closing.id, try oldBody.chapters.last?.attributedText().string == "原结论",
              oldBody.reviewThreads == savedNew.reviewThreads else {
            throw WordTransferError.incompatible("采用旧稿差异后未能保留脚注或批注。")
        }

        let footnoteThread = ReviewThread(target: .footnote(moving.id), excerpt: "验证脚注锚点",
                                          messages: [.init(author: "作者", text: "核对脚注")])
        guard let position = try ParagraphReviews.location(of: footnoteThread, in: savedNew), position.0 == 0,
              position.1.location > 8 else { throw CocoaError(.fileReadCorruptFile) }

        try verifyUpdateChannels()
        print("Named snapshots, three-chapter manuscript diff, footnote changes, persistent review anchors and signed-update configuration passed.")
    }

    private static func rich(_ text: String, note: UUID, tail: String) -> NSMutableAttributedString {
        let output = NSMutableAttributedString(string: text)
        output.append(FootnoteAnchors.symbol(note))
        output.append(NSAttributedString(string: tail))
        return output
    }

    private static func verifyUpdateChannels() throws {
        let key = Data(repeating: 17, count: 32).base64EncodedString()
        let config: [String: Any] = [
            "SUFeedURL": InlineUpdateConfiguration.feed, "SUPublicEDKey": key,
            "SUVerifyUpdateBeforeExtraction": true, "SURequireSignedFeed": true
        ]
        guard InlineUpdateConfiguration.accepts(config) else { throw CocoaError(.fileReadCorruptFile) }
        for (field, invalid) in [
            ("SUFeedURL", "https://example.org/appcast.xml"),
            ("SUPublicEDKey", Data(repeating: 0, count: 32).base64EncodedString())
        ] {
            var rejected = config
            rejected[field] = invalid
            guard !InlineUpdateConfiguration.accepts(rejected) else { throw CocoaError(.fileReadCorruptFile) }
        }
        var unsigned = config
        unsigned["SURequireSignedFeed"] = false
        guard !InlineUpdateConfiguration.accepts(unsigned) else { throw CocoaError(.fileReadCorruptFile) }
    }
}
