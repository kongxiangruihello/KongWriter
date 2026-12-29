import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DraftWindow {
    var statistics: String {
        guard let storage = editor?.textStorage else { return "0 字" }
        let range = selection
        if range.length > 0 && range.location <= storage.length && range.length <= storage.length - range.location {
            return "选区 \(WritingMetrics.measure((storage.string as NSString).substring(with: range))) 字"
        }
        return "本章 \(editor?.metrics.count ?? 0) 字"
    }

    var replacementSummary: String {
        (searchResult?.groups ?? []).compactMap { group in
            let index = group.first.chapter
            guard document.chapters.indices.contains(index) else { return nil }
            return "\(document.chapters[index].title)：\(group.count) 处"
        }.joined(separator: "\n")
    }

    private var scope: Int? { searchWholeManuscript ? nil : currentIndex }

    func scheduleSearch() {
        searchRefresh?.cancel()
        searchResult = nil
        guard showSearch, !query.isEmpty else { searching = false; return }
        searching = true
        searchRefresh = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(220))
                while editor?.hasMarkedText() == true { try await Task.sleep(for: .milliseconds(120)) }
                let result = try await searchWorker.run(query, in: document, only: scope)
                try Task.checkCancellation()
                searching = false
                guard showSearch, result.matches(query, in: document, only: scope) else { return }
                searchResult = result
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                searching = false
                report(error)
            }
        }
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

    var matchStatus: String {
        if searching { return "查找中…" }
        if let n = searchResult?.ordinal(chapter: currentIndex, selection: selection) {
            return "\(n) / \(searchHits.count)"
        }
        return "\(searchHits.count) 处"
    }

    func previousMatch() {
        guard let result = searchResult, result.matches(query, in: document, only: scope),
              let hit = result.previous(chapter: currentIndex, offset: selection.location) else { return }
        navigate(hit)
    }

    func nextMatch() {
        guard let result = searchResult, result.matches(query, in: document, only: scope),
              let hit = result.next(chapter: currentIndex, offset: NSMaxRange(selection)) else { return }
        navigate(hit)
    }

    func replaceMatch() {
        guard imported?.readOnly != true, let editor, !editor.hasMarkedText() else { return }
        let range = editor.selectedRange()
        guard let result = searchResult, result.matches(query, in: document, only: scope),
              let hit = result.next(chapter: currentIndex, offset: range.location),
              hit.chapter == currentIndex, hit.range == range,
              NSMaxRange(range) <= (editor.string as NSString).length,
              (editor.string as NSString).range(of: query, options: .caseInsensitive, range: range) == range
        else { nextMatch(); return }
        editor.insertText(replacement, replacementRange: range)
    }

    func replaceAll() {
        guard imported?.readOnly != true, editor?.hasMarkedText() != true else { return }
        do {
            guard let result = searchResult, result.matches(query, in: document, only: scope) else {
                scheduleSearch()
                throw WordTransferError.incompatible("文稿内容已变动，请重新确认替换范围。")
            }
            let revised = try ManuscriptSearch.replacing(result.hits, with: replacement, in: document)
            performDocumentEdit(revised, name: "全部替换")
        } catch { report(error) }
    }
}
