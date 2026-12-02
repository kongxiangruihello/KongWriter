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

        let footnoteThread = ReviewThread(target: .footnote(moving.id), excerpt: "验证脚注锚点",
                                          messages: [.init(author: "作者", text: "核对脚注")])
        guard let position = try ParagraphReviews.location(of: footnoteThread, in: savedNew), position.0 == 0,
              position.1.location > 8 else { throw CocoaError(.fileReadCorruptFile) }

        try verifyUpdateChannels()
        print("Named snapshots, three-chapter manuscript diff, footnote changes, persistent review anchors and update channels passed.")
    }

    nonisolated static func verifyPublicUpdate(metadata: URL) async throws {
        let release = try JSONDecoder().decode(WriterRelease.self, from: Data(contentsOf: metadata))
        guard let update = ReleaseUpdater.select(from: [release], installed: "v0.1.0-alpha.2",
                                                   includingPrerelease: true),
              update.tag_name == "v0.1.0-alpha.3", let asset = update.diskImage,
              ReleaseUpdater.select(from: [release], installed: "v0.1.0-alpha.2", includingPrerelease: false) == nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try await ReleaseUpdater.download(asset, tag: update.tag_name)
        // UDIF disk images end with a 512-byte trailer whose first four bytes are 'koly'.
        guard data.count > 512, data.suffix(512).prefix(4) == Data("koly".utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("Public GitHub update selected, transferred through the app downloader and verified as an intact DMG.")
    }

    private static func rich(_ text: String, note: UUID, tail: String) -> NSMutableAttributedString {
        let output = NSMutableAttributedString(string: text)
        output.append(FootnoteAnchors.symbol(note))
        output.append(NSAttributedString(string: tail))
        return output
    }

    private static func verifyUpdateChannels() throws {
        func release(_ tag: String, draft: Bool = false, pre: Bool = false) -> WriterRelease {
            WriterRelease(tag_name: tag, html_url: URL(string: "https://github.com/kongxiangruihello/KongWriter/releases/tag/" + tag)!,
                          draft: draft, prerelease: pre, assets: [])
        }
        let versions = [release("v0.1.1"), release("v0.1.2-alpha.10", pre: true), release("v0.1.2-alpha.2", pre: true),
                        release("v0.9.0", draft: true), release("v1.0.0-"), release("v1.0.0.1")]
        let asset = WriterRelease.Asset(
            name: "KongWriter-v0.1.1-macos-arm64.dmg", size: 3,
            digest: "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            browser_download_url: URL(string: "https://github.com/kongxiangruihello/KongWriter/releases/download/v0.1.1/KongWriter-v0.1.1-macos-arm64.dmg")!)
        guard ReleaseUpdater.select(from: versions, installed: "v0.1.0-alpha.4", includingPrerelease: false)?.tag_name == "v0.1.1",
              ReleaseUpdater.select(from: versions, installed: "v0.1.0-alpha.4", includingPrerelease: true)?.tag_name == "v0.1.2-alpha.10",
              ReleaseUpdater.validDownload(asset, tag: "v0.1.1"),
              !ReleaseUpdater.validDownload(asset, tag: "v0.1.2") else { throw CocoaError(.fileReadCorruptFile) }
        try ReleaseUpdater.validate(Data("abc".utf8), for: asset)
        do {
            try ReleaseUpdater.validate(Data("abd".utf8), for: asset)
            throw CocoaError(.fileWriteUnknown)
        } catch let error as URLError where error.code == .cannotDecodeContentData {}
    }
}
