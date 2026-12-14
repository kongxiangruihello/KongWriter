import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DraftWindow {
    func applyComparedChange(_ revised: DraftDocument, chapter: UUID?, range: NSRange?) {
        performDocumentEdit(revised, name: "采用旧稿改动")
        guard let chapter, let range, let index = document.chapters.firstIndex(where: { $0.id == chapter }) else { return }
        if index == currentIndex {
            Task { @MainActor in editor?.navigate(range) }
        } else {
            navigateOnChapterChange = range
            activeChapter = index
        }
    }

    func saveVersionCopy(_ copy: DraftDocument, name: String) throws {
        let data = try copy.verifiedBytes()
        let safeName = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        try export(type: .kongWriter, name: String(safeName.prefix(100)) + ".kongwriter") {
            try DocxTransfer.writeExclusive(data, to: $0)
        }
    }

    func openReviews(for target: ReviewThread.Target?) {
        reviewTarget = target
        reviewParagraphRange = nil
        showReviews = true
    }

    func openParagraphReview() {
        guard imported?.readOnly != true, let editor, !editor.hasMarkedText() else {
            report(WordTransferError.incompatible("请先关闭只读预览或完成输入法组词。"))
            return
        }
        let text = editor.string as NSString
        let caret = min(editor.selectedRange().location, text.length)
        let paragraph = text.paragraphRange(for: NSRange(location: caret, length: 0))
        guard paragraph.length > 0,
              !text.substring(with: paragraph).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            report(WordTransferError.incompatible("请把光标移到要批注的段落。"))
            return
        }
        reviewTarget = .paragraph(chapter: document.chapters[currentIndex].id)
        reviewParagraphRange = paragraph
        showReviews = true
    }

    func addReview(_ target: ReviewThread.Target, author: String, message: String) throws {
        guard (1...12_000).contains(message.count) else {
            throw WordTransferError.incompatible("请输入 1–12,000 字的批注。")
        }
        let id = UUID()
        var revised = document
        let excerpt: String
        switch target {
        case .paragraph(let chapter):
            guard let index = revised.chapters.firstIndex(where: { $0.id == chapter }), let range = reviewParagraphRange else {
                throw WordTransferError.incompatible("原段落已无法定位，请重新选择。")
            }
            let rich = NSMutableAttributedString(attributedString: try revised.chapters[index].attributedText())
            guard range.location < rich.length, range.length <= rich.length - range.location else {
                throw WordTransferError.incompatible("原段落已发生变化，请重新选择。")
            }
            excerpt = (rich.string as NSString).substring(with: range)
            ParagraphReviews.add(id, to: range, in: rich)
            try revised.chapters[index].update(from: rich)
        case .footnote(let note):
            guard let item = revised.notes.first(where: { $0.id == note }) else {
                throw WordTransferError.incompatible("找不到这条脚注。")
            }
            excerpt = "脚注：" + item.text
        }
        let thread = ReviewThread(id: id, target: target, excerpt: String(excerpt.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240)),
                                  messages: [.init(author: author, text: message)])
        revised.reviewThreads = (revised.reviewThreads ?? []) + [thread]
        revised.schemaVersion = max(3, revised.schemaVersion)
        performDocumentEdit(revised, name: "添加批注")
    }

    func replyToReview(_ id: UUID, author: String, message: String) throws {
        guard (1...12_000).contains(message.count) else {
            throw WordTransferError.incompatible("请输入 1–12,000 字的回复。")
        }
        var revised = document
        var threads = revised.reviewThreads ?? []
        guard let index = threads.firstIndex(where: { $0.id == id }), !threads[index].resolved else {
            throw WordTransferError.incompatible("请先重新打开这条批注。")
        }
        threads[index].messages.append(.init(author: author, text: message))
        revised.reviewThreads = threads
        performDocumentEdit(revised, name: "回复批注")
    }

    func toggleReview(_ id: UUID) throws {
        var revised = document
        var threads = revised.reviewThreads ?? []
        guard let index = threads.firstIndex(where: { $0.id == id }) else {
            throw WordTransferError.incompatible("找不到这条批注。")
        }
        threads[index].resolved.toggle()
        revised.reviewThreads = threads
        performDocumentEdit(revised, name: "变更批注状态")
    }

    func navigateReview(_ thread: ReviewThread) throws {
        guard let (index, range) = try ParagraphReviews.location(of: thread, in: document) else {
            throw WordTransferError.incompatible("这条批注的原文已移除或无法唯一定位。")
        }
        imported = nil
        showReviews = false
        if index == currentIndex {
            Task { @MainActor in editor?.navigate(range) }
        } else {
            navigateOnChapterChange = range
            activeChapter = index
        }
    }
}
