import AppKit
import PDFKit

@MainActor
enum WorkspaceVerification {
    static func run() throws {
        let suite = "kongwriter.workspace.test.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.featureUnsupported) }
        defer { defaults.removePersistentDomain(forName: suite) }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }

        let url = root.appendingPathComponent("講稿.kongwriter")
        let workspace = WriterWorkspace(defaults: defaults)
        let chapter = UUID()
        workspace.opened(url)
        workspace.toggleFavorite(url)
        for caret in 0..<1000 { workspace.remember(url, chapter: chapter, caret: caret) }
        guard workspace.entry(for: url)?.caret == 999, workspace.entries.first?.caret == 0 else {
            throw WordTransferError.incompatible("工作区验证失败，行号 \(#line)")
        }
        workspace.remember(url, chapter: chapter, caret: 8)
        workspace.edited(url, chapterName: "第二章", historyID: nil)
        workspace.prepareForRelaunch()
        let reopened = WriterWorkspace(defaults: defaults)
        guard let saved = reopened.entry(for: url), saved.favorite, saved.opened != nil,
              saved.edited != nil, saved.chapterName == "第二章", saved.chapter == chapter, saved.caret == 8 else { throw WordTransferError.incompatible("工作区验证失败，行号 \(#line)") }
        reopened.organize([saved.id], group: "书稿")
        reopened.setTags(" 课程，論語、课程, Draft; draft ", for: saved.id)
        let moved = root.appendingPathComponent("移動後.kongwriter")
        try Data().write(to: moved)
        reopened.replaceMissing(saved.id, with: moved)
        guard reopened.entry(for: moved)?.group == "书稿", reopened.entry(for: moved)?.favorite == true else {
            throw WordTransferError.incompatible("工作区验证失败，行号 \(#line)")
        }
        reopened.clearRecent(moved)
        guard reopened.entry(for: moved)?.favorite == true, reopened.entry(for: moved)?.opened == nil else {
            throw WordTransferError.incompatible("工作区验证失败，行号 \(#line)")
        }
        reopened.removeFavorites([moved.standardizedFileURL.resolvingSymlinksInPath()])
        let tagged = WriterWorkspace(defaults: defaults)
        guard let entry = tagged.entry(for: moved), entry.tagNames == ["课程", "論語", "Draft"],
              !entry.favorite, entry.opened == nil, tagged.allTags.count == 3,
              HomeLocation.tag("课程").entries(tagged.entries, matching: "論語") == [entry],
              HomeLocation.tag("其他").entries(tagged.entries, matching: "").isEmpty else {
            throw WordTransferError.incompatible("文稿标签保存、重新定位或筛选失败。")
        }
        tagged.setTags("", for: moved)
        guard tagged.allTags.isEmpty else { throw CocoaError(.fileWriteUnknown) }
        let notes = root.appendingPathComponent("讲稿笔记.md")
        let outline = root.appendingPathComponent("讲稿提纲.txt")
        let entries = [
            WriterWorkspace.Entry(url: moved, favorite: true, group: "书稿"),
            WriterWorkspace.Entry(url: notes, opened: Date(timeIntervalSince1970: 10), group: "课程"),
            WriterWorkspace.Entry(url: outline, opened: Date(timeIntervalSince1970: 20), group: "书稿"),
        ]
        guard HomeLocation.home.entries(entries, matching: "书稿").map(\.url) == [outline, moved],
              HomeLocation.recent.entries(entries, matching: "").map(\.url) == [outline, notes],
              HomeLocation.favorites.entries(entries, matching: "").map(\.url) == [moved],
              HomeLocation.group("书稿").entries(entries, matching: " 讲稿 ").map(\.url) == [outline],
              HomeLocation.recovery.entries(entries, matching: "").isEmpty else {
            throw WordTransferError.incompatible("首页列表或搜索范围错误。")
        }
        let app = root.appendingPathComponent("KongWriter.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: false)
        guard InlineUpdateConfiguration.installationWritable(app) else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        guard !InlineUpdateConfiguration.installationWritable(app) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)

        let bib = """
        @book{analects,
            author = {孔子 and 何晏},
            title = {{論語}集解},
            year = 2026
        }
        """
        let ris = """
        TY  - JOUR
        TI  - 經學研究
        AU  - 張三
        SP  - 10
        EP  - 18
        ER  -
        """
        guard try CitationImport.read(bib, extension: "bib").first?.citation == "孔子、何晏，《論語集解》，2026",
              try CitationImport.read(ris, extension: "ris").first?.page == "10–18" else {
            throw WordTransferError.incompatible("工作区验证失败，行号 \(#line)")
        }

        var manuscript = DraftDocument()
        manuscript.restartFootnotesByChapter = true
        let longAnnotation = "首段史料。\n" + String(repeating: "跨頁註文。\n", count: 65) + "末段史料。"
        manuscript.notes = [WriterNote(number: 1, text: longAnnotation), WriterNote(number: 2, text: "第二章脚注。")]
        for (index, note) in manuscript.notes.enumerated() {
            var chapter = WriterChapter(title: "第\(index + 1)章")
            let rich = NSMutableAttributedString(string: "繁體《論語》𠮷。")
            rich.append(FootnoteAnchors.symbol(note.id))
            try chapter.update(from: rich)
            if index == 0 { manuscript.chapters[0] = chapter }
            else { manuscript.chapters.append(chapter) }
        }
        let cache = PageComposer.SectionCache()
        let pdf = try PageComposer.pdf(for: manuscript, cache: cache)
        var modified = manuscript
        modified.chapters[1].title = "第二章更新 KW2026"
        let cached = try PageComposer.pdf(for: modified, cache: cache)
        guard cache.reused == 1 else { throw WordTransferError.incompatible("修改一章后复用 \(cache.reused) 章") }
        guard let preview = PDFDocument(data: cached),
              let fresh = try PDFDocument(data: PageComposer.pdf(for: modified)),
              preview.pageCount == fresh.pageCount, preview.string == fresh.string else {
            throw WordTransferError.incompatible("复用后的章节正文与完整重排不一致。")
        }
        guard preview.string?.contains("KW2026") == true else {
            throw WordTransferError.incompatible("未看到新章节标题：\(preview.string?.suffix(140) ?? "")")
        }
        modified.notes[0].text = "修复后的脚注 Note2026"
        let changed = try PageComposer.pdf(for: modified, cache: cache)
        guard cache.reused == 0, PDFDocument(data: changed)?.string?.contains("Note2026") == true else {
            throw WordTransferError.incompatible("脚注修改后复用 \(cache.reused) 章，\(PDFDocument(data: changed)?.string?.prefix(120) ?? "")")
        }
        modified.margin += 10
        _ = try PageComposer.pdf(for: modified, cache: cache)
        guard cache.reused == 0 else { throw WordTransferError.incompatible("页边距修改后仍然复用了旧版面。") }
        guard let rendered = PDFDocument(data: pdf), rendered.pageCount > 2,
              rendered.string?.contains("末段史料") == true else {
            throw WordTransferError.incompatible("跨页脚注未完整渲染。")
        }
        let converted = root.appendingPathComponent("sections.docx")
        let sections = try manuscript.chapters.map { try $0.attributedText() }
        try DocxTransfer.writeSections(sections, notes: manuscript.notes, to: converted)
        let checked = try DocxTransfer.read(converted)
        guard !checked.readOnly, checked.notes.map(\.text) == manuscript.notes.map(\.text),
              checked.changes.filter({ $0.contains("按节编号") }).count == 2 else {
            throw WordTransferError.incompatible("Word 分节脚注往返未保留内容。")
        }
        print("Workspace persistence, write permissions, bibliography import, long PDF notes, and DOCX section notes passed.")
    }
}
