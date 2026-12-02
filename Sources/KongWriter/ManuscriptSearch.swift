import Foundation

struct ManuscriptHit: Identifiable, Equatable {
    let chapter: Int
    let range: NSRange
    var id: String { "\(chapter):\(range.location):\(range.length)" }
}

@MainActor
enum ManuscriptSearch {
    static func find(_ query: String, in draft: DraftDocument, only chapter: Int?) -> [ManuscriptHit] {
        guard !query.isEmpty else { return [] }
        let chapters = chapter.map { [$0] } ?? Array(draft.chapters.indices)
        return chapters.flatMap { index -> [ManuscriptHit] in
            guard draft.chapters.indices.contains(index), let text = try? draft.chapters[index].attributedText() else {
                return []
            }
            let value = text.string as NSString
            var results: [ManuscriptHit] = []
            var offset = 0
            while offset < value.length {
                let remaining = NSRange(location: offset, length: value.length - offset)
                let match = value.range(of: query, options: .caseInsensitive, range: remaining)
                guard match.location != NSNotFound, match.length > 0 else { break }
                results.append(ManuscriptHit(chapter: index, range: match))
                offset = NSMaxRange(match)
            }
            return results
        }
    }

    static func replacing(_ hits: [ManuscriptHit], with replacement: String, in draft: DraftDocument) throws -> DraftDocument {
        var output = draft
        for (index, hits) in Dictionary(grouping: hits, by: \.chapter) {
            let text = NSMutableAttributedString(attributedString: try draft.chapters[index].attributedText())
            for hit in hits.sorted(by: { $0.range.location > $1.range.location }) {
                text.replaceCharacters(in: hit.range, with: replacement)
            }
            try output.chapters[index].update(from: text)
        }
        return output
    }
}
