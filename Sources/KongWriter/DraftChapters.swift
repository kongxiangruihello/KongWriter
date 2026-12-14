import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DraftWindow {
    func addChapter() {
        var item = WriterChapter()
        item.title = "第 \(document.chapters.count + 1) 章"
        document.chapters.append(item)
        activeChapter = document.chapters.count - 1
    }

    func moveChapter(_ delta: Int) {
        let index = currentIndex
        let next = index + delta
        guard document.chapters.indices.contains(next) else { return }
        _ = reorderChapter(from: index, to: next)
    }

    func reorderChapter(from: Int, to: Int) -> Bool {
        guard document.chapters.indices.contains(from), document.chapters.indices.contains(to), from != to else {
            return false
        }
        let chapter = document.chapters.remove(at: from)
        document.chapters.insert(chapter, at: to)
        activeChapter = to
        return true
    }

    func splitChapter() {
        do {
            let source = try document.chapters[currentIndex].attributedText()
            let offset = selection.location
            guard offset > 0, offset < source.length else {
                throw WordTransferError.incompatible("请把光标放在本章正文内部。")
            }
            var head = document.chapters[currentIndex]
            var tail = WriterChapter(title: head.title + "（续）")
            try head.update(from: source.attributedSubstring(from: NSRange(location: 0, length: offset)))
            try tail.update(from: source.attributedSubstring(from: NSRange(location: offset, length: source.length - offset)))
            document.chapters[currentIndex] = head
            document.chapters.insert(tail, at: currentIndex + 1)
            activeChapter = currentIndex + 1
        } catch { report(error) }
    }

    func insertTOC() {
        do {
            let content = document.chapters.filter { $0.isGeneratedContents != true }
            var lines: [String] = []
            for chapter in content {
                if content.count > 1 { lines.append(chapter.title) }
                let items = headings(in: try chapter.attributedText())
                lines += items.map { entry in
                    String(repeating: "　", count: entry.level - 1 + (content.count > 1 ? 1 : 0)) + entry.title
                }
            }
            guard !lines.isEmpty else {
                throw WordTransferError.incompatible("先为相应段落设置标题样式。")
            }
            var revised = document
            let existing = revised.chapters.firstIndex { $0.isGeneratedContents == true }
            var contents = existing.map { revised.chapters[$0] } ?? WriterChapter(title: "目录")
            contents.isGeneratedContents = true
            try contents.update(from: NSAttributedString(string: lines.joined(separator: "\n"),
                                                        attributes: WriterParagraphStyle.body.attributes()))
            let index = existing ?? 0
            if existing == nil { revised.chapters.insert(contents, at: index) }
            else { revised.chapters[index] = contents }
            performDocumentEdit(revised, name: "刷新目录")
            activeChapter = index
        } catch { report(error) }
    }
}
