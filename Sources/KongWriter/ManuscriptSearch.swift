import Foundation

struct ManuscriptHit: Identifiable, Equatable, Sendable {
    let chapter: Int
    let range: NSRange
    var id: String { "\(chapter):\(range.location):\(range.length)" }
}

struct SearchResult: Sendable {
    struct Group: Sendable {
        let first: ManuscriptHit
        let count: Int
    }

    let query: String
    let only: Int?
    let revisions: [UUID]
    let hits: [ManuscriptHit]
    let groups: [Group]

    func matches(_ value: String, in draft: DraftDocument, only index: Int?) -> Bool {
        guard only == index, query.utf16.elementsEqual(value.utf16) else { return false }
        if let index {
            return draft.chapters.indices.contains(index) && revisions.first == draft.chapters[index].rtf.revision
        }
        return revisions.elementsEqual(draft.chapters.lazy.map { $0.rtf.revision })
    }

    private func lowerBound(chapter: Int, offset: Int) -> Int {
        var low = 0, high = hits.count
        while low < high {
            let mid = low + (high - low) / 2
            let hit = hits[mid]
            if hit.chapter < chapter || (hit.chapter == chapter && hit.range.location < offset) {
                low = mid + 1
            } else { high = mid }
        }
        return low
    }

    func ordinal(chapter: Int, selection: NSRange) -> Int? {
        guard selection.length > 0 else { return nil }
        let i = lowerBound(chapter: chapter, offset: selection.location)
        guard i < hits.count, hits[i].chapter == chapter, hits[i].range == selection else { return nil }
        return i + 1
    }

    func previous(chapter: Int, offset: Int) -> ManuscriptHit? {
        let i = lowerBound(chapter: chapter, offset: offset)
        return i > 0 ? hits[i - 1] : hits.last
    }

    func next(chapter: Int, offset: Int) -> ManuscriptHit? {
        let low = lowerBound(chapter: chapter, offset: offset)
        return low < hits.count ? hits[low] : hits.first
    }
}

/// One worker per window. Reuse decoded plain text by immutable revision across queries.
actor ManuscriptSearch {
    private struct Matches {
        let revision: UUID
        let query: String
        let hits: [ManuscriptHit]
    }
    private var cache: [Int: Matches] = [:]

    private let plainText = NSCache<NSUUID, NSString>()

    init() {
        plainText.countLimit = 64
        plainText.totalCostLimit = 8 * 1024 * 1024
    }

    private func decoded(_ snapshot: ChapterSnapshot) throws -> NSString {
        let key = snapshot.revision as NSUUID
        if let saved = plainText.object(forKey: key) { return saved }
        let value = try autoreleasepool { try snapshot.searchText() as NSString }
        try Task.checkCancellation()
        if value.length <= plainText.totalCostLimit / 2 {
            plainText.setObject(value, forKey: key, cost: value.length * 2)
        }
        return value
    }

    func run(_ query: String, in draft: DraftDocument, only index: Int?) throws -> SearchResult {
        var hits: [ManuscriptHit] = []
        var groups: [SearchResult.Group] = []
        var revisions: [UUID] = []
        let chapters = index.map { [$0] } ?? Array(draft.chapters.indices)
        for i in chapters where draft.chapters.indices.contains(i) {
            try Task.checkCancellation()
            let snapshot = draft.chapters[i].rtf
            revisions.append(snapshot.revision)
            let matches: [ManuscriptHit]
            if let saved = cache[i], saved.revision == snapshot.revision, saved.query.utf16.elementsEqual(query.utf16) {
                matches = saved.hits
            } else {
                matches = try Self.scan(query, value: decoded(snapshot), chapter: i)
                cache[i] = nil
                if i < 64, matches.count <= 2000, query.utf8.count <= 1024 {
                    cache[i] = Matches(revision: snapshot.revision, query: query, hits: matches)
                }
            }
            if let first = matches.first {
                groups.append(.init(first: first, count: matches.count))
                hits.append(contentsOf: matches)
            }
        }
        try Task.checkCancellation()
        return SearchResult(query: query, only: index, revisions: revisions, hits: hits, groups: groups)
    }

    private static func scan(_ query: String, value: @autoclosure () throws -> NSString, chapter: Int) throws -> [ManuscriptHit] {
        guard !query.isEmpty else { return [] }
        return try autoreleasepool {
            let value = try value()
            var results: [ManuscriptHit] = []
            var offset = 0
            while offset < value.length {
                if results.count.isMultiple(of: 256) { try Task.checkCancellation() }
                let remaining = NSRange(location: offset, length: value.length - offset)
                let match = value.range(of: query, options: .caseInsensitive, range: remaining)
                guard match.location != NSNotFound, match.length > 0 else { break }
                results.append(ManuscriptHit(chapter: chapter, range: match))
                offset = NSMaxRange(match)
            }
            return results
        }
    }

    static func find(_ query: String, in draft: DraftDocument, only chapter: Int?) -> [ManuscriptHit] {
        let indices = chapter.map { [$0] } ?? Array(draft.chapters.indices)
        return indices.flatMap { i -> [ManuscriptHit] in
            guard draft.chapters.indices.contains(i) else { return [] }
            return (try? scan(query, value: draft.chapters[i].rtf.searchText() as NSString, chapter: i)) ?? []
        }
    }

    @MainActor
    static func replacing(_ hits: [ManuscriptHit], with replacement: String, in draft: DraftDocument) throws -> DraftDocument {
        var output = draft
        for (index, hits) in Dictionary(grouping: hits, by: \.chapter) {
            guard draft.chapters.indices.contains(index) else { throw CocoaError(.fileReadCorruptFile) }
            let text = NSMutableAttributedString(attributedString: try draft.chapters[index].attributedText())
            var boundary = text.length
            for hit in hits.sorted(by: { $0.range.location > $1.range.location }) {
                guard hit.range.location >= 0, hit.range.location <= boundary, hit.range.length > 0,
                      hit.range.length <= boundary - hit.range.location else { throw CocoaError(.fileReadCorruptFile) }
                boundary = hit.range.location
                text.replaceCharacters(in: hit.range, with: replacement)
            }
            try output.chapters[index].update(from: text)
        }
        return output
    }
}
