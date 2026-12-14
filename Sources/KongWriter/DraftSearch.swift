import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DraftWindow {
    var headingItems: [(offset: Int, title: String, level: Int)] {
        guard let text = try? document.chapters[currentIndex].attributedText() else { return [] }
        return headings(in: text)
    }

    var statistics: String {
        guard let storage = editor?.textStorage else { return "0 字" }
        let range = selection
        if range.length > 0 && range.location <= storage.length && range.length <= storage.length - range.location {
            return "选区 \(WritingMetrics.measure((storage.string as NSString).substring(with: range))) 字"
        }
        return "本章 \(editor?.metrics.count ?? 0) 字"
    }

    var replacementSummary: String {
        let groups = Dictionary(grouping: searchHits, by: \.chapter)
        return groups.keys.sorted().compactMap { index in
            guard document.chapters.indices.contains(index) else { return nil }
            return "\(document.chapters[index].title)：\(groups[index]?.count ?? 0) 处"
        }.joined(separator: "\n")
    }

    func scheduleSearch() {
        searchRefresh?.cancel()
        if query.isEmpty { searchHits = []; return }
        searchRefresh = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            guard editor?.hasMarkedText() != true else { return }
            refreshSearch()
        }
    }

    func refreshSearch() {
        searchHits = ManuscriptSearch.find(query, in: document, only: searchWholeManuscript ? nil : currentIndex)
    }

    private func fontTrait(_ trait: NSFontTraitMask) -> Bool {
        guard let font = editor?.typingAttributes[.font] as? NSFont else { return false }
        return NSFontManager.shared.traits(of: font).contains(trait)
    }

    func headings(in text: NSAttributedString) -> [(offset: Int, title: String, level: Int)] {
        let value = text.string as NSString
        var results: [(Int, String, Int)] = []
        var location = 0
        while location < value.length {
            let span = value.paragraphRange(for: NSRange(location: location, length: 0))
            let level = DocxTransfer.semanticStyle(in: text, at: location).headingLevel
            if level > 0 {
                let title = value.substring(with: span).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { results.append((location, title, level)) }
            }
            location = NSMaxRange(span)
        }
        return results
    }

    func navigate(_ hit: ManuscriptHit) {
        guard document.chapters.indices.contains(hit.chapter) else { return }
        if hit.chapter == currentIndex {
            editor?.navigate(hit.range)
        } else {
            navigateOnChapterChange = hit.range
            activeChapter = hit.chapter
        }
    }

    func nextMatch() {
        if let hit = searchHits.first(where: { $0.chapter > currentIndex ||
            ($0.chapter == currentIndex && $0.range.location >= NSMaxRange(selection)) }) ?? searchHits.first {
            navigate(hit)
        }
    }

    func replaceMatch() {
        guard imported?.readOnly != true, let editor, !editor.hasMarkedText() else { return }
        let range = editor.selectedRange()
        guard searchHits.contains(where: { $0.chapter == currentIndex && $0.range == range }) else { nextMatch(); return }
        editor.insertText(replacement, replacementRange: range)
    }

    func replaceAll() {
        guard imported?.readOnly != true, editor?.hasMarkedText() != true else { return }
        do {
            let verified = ManuscriptSearch.find(query, in: document, only: searchWholeManuscript ? nil : currentIndex)
            guard verified == searchHits else {
                searchHits = verified
                throw WordTransferError.incompatible("文稿内容已变动，请重新确认替换范围。")
            }
            let revised = try ManuscriptSearch.replacing(verified, with: replacement, in: document)
            performDocumentEdit(revised, name: "全部替换")
        } catch { report(error) }
    }
}
