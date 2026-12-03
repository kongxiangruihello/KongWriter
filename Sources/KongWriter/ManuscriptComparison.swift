import AppKit

struct ManuscriptChange: Identifiable {
    enum Kind: String, CaseIterable {
        case chapterMoved = "章节移动"
        case chapterRenamed = "章节更名"
        case chapterAdded = "新增章节"
        case chapterRemoved = "删除章节"
        case bodyEdited = "改写段落"
        case bodyAdded = "新增段落"
        case bodyRemoved = "删除段落"
        case noteEdited = "脚注正文变化"
        case noteMoved = "脚注引用位置变化"
        case noteNumber = "脚注重新编号"
        case noteAdded = "新增脚注"
        case noteRemoved = "删除脚注"

        var isNote: Bool {
            switch self {
            case .noteEdited, .noteMoved, .noteNumber, .noteAdded, .noteRemoved: true
            default: false
            }
        }
    }

    enum Restore {
        case paragraphs(oldChapter: UUID, old: Range<Int>, chapter: UUID, current: Range<Int>)
        case note(old: UUID, current: UUID)
    }

    var id = UUID()
    let kind: Kind
    let location: String
    let before: String?
    let after: String?
    var restore: Restore?
}

@MainActor
enum ManuscriptComparison {
    private struct Position {
        let chapter: Int
        let paragraph: Int
        let offset: Int
    }

    private struct Chapter {
        let id: UUID
        let title: String
        let paragraphs: [String]
    }

    private struct Note {
        let id: UUID
        let text: String
        let number: Int?
        let positions: [Position]
    }

    @MainActor
    private struct Edition {
        let chapters: [Chapter]
        let notes: [Note]

        init(_ draft: DraftDocument) throws {
            var bodies: [Chapter] = []
            var positions: [UUID: [Position]] = [:]
            var numbers: [UUID: Int] = [:]
            var paragraphCount = 0
            var textLength = 0
            for (chapterIndex, item) in draft.chapters.enumerated() {
                let rich = try item.attributedText()
                let plain = rich.string as NSString
                textLength += plain.length
                guard textLength <= 4_000_000 else {
                    throw WordTransferError.incompatible("两稿对照目前每份稿件最多支持四百万 UTF-16 代码单元。")
                }
                let anchors = FootnoteAnchors.locations(in: rich)
                var nextAnchor = 0
                var paragraphs: [String] = []
                var cursor = 0
                while cursor < plain.length {
                    let range = plain.paragraphRange(for: NSRange(location: cursor, length: 0))
                    var body = ""
                    var start = range.location
                    var removed = 0
                    while nextAnchor < anchors.count, anchors[nextAnchor].1.location < NSMaxRange(range) {
                        let (id, span) = anchors[nextAnchor]
                        body += plain.substring(with: NSRange(location: start, length: span.location - start))
                        let offset = span.location - range.location - removed
                        positions[id, default: []].append(Position(chapter: chapterIndex,
                                                                    paragraph: paragraphs.count, offset: offset))
                        if numbers[id] == nil { numbers[id] = numbers.count + 1 }
                        removed += span.length
                        start = NSMaxRange(span)
                        nextAnchor += 1
                    }
                    body += plain.substring(with: NSRange(location: start, length: NSMaxRange(range) - start))
                    while body.last?.isNewline == true { body.removeLast() }
                    paragraphs.append(body)
                    paragraphCount += 1
                    guard paragraphCount <= 24_000 else {
                        throw WordTransferError.incompatible("两稿对照目前每份稿件最多支持 24,000 段。")
                    }
                    cursor = NSMaxRange(range)
                }
                bodies.append(Chapter(id: item.id, title: item.title, paragraphs: paragraphs))
            }
            chapters = bodies
            notes = draft.notes.map { Note(id: $0.id, text: $0.text, number: numbers[$0.id], positions: positions[$0.id] ?? []) }
        }

        func label(_ note: Note) -> String {
            guard let anchor = note.positions.first else { return "未引用脚注" }
            let chapter = chapters[anchor.chapter]
            let paragraph = chapter.paragraphs[anchor.paragraph] as NSString
            let prefix = paragraph.substring(to: min(anchor.offset, paragraph.length)).count
            let more = note.positions.count > 1 ? "等 \(note.positions.count) 处" : ""
            return "\(chapter.title) · 第 \(anchor.paragraph + 1) 段 · 字符 \(prefix + 1) 前\(more)"
        }
    }

    static func compare(earlier: DraftDocument, later: DraftDocument) throws -> [ManuscriptChange] {
        let old = try Edition(earlier)
        let new = try Edition(later)
        let chapterPairs = chapters(from: old.chapters, to: new.chapters)
        let inverse = Dictionary(uniqueKeysWithValues: chapterPairs.map { ($0.value, $0.key) })
        let originalOrder = old.chapters.indices.filter { chapterPairs[$0] != nil }
        let newOrder = new.chapters.indices.compactMap { inverse[$0] }
        let moves = Set(newOrder.difference(from: originalOrder).inferringMoves().removals.compactMap { change -> Int? in
            guard case .remove(_, let original, let destination) = change, destination != nil else { return nil }
            return original
        })

        var result: [ManuscriptChange] = []
        var paragraphPairs: [Int: [Int: Int]] = [:]
        for i in old.chapters.indices {
            let first = old.chapters[i]
            guard let j = chapterPairs[i] else {
                result.append(change(.chapterRemoved, at: first.title, before: "\(first.paragraphs.count) 段"))
                continue
            }
            let last = new.chapters[j]
            if moves.contains(i) {
                result.append(change(.chapterMoved, at: last.title, before: "第 \(i + 1) 章", after: "第 \(j + 1) 章"))
            }
            if first.title != last.title {
                result.append(change(.chapterRenamed, at: last.title, before: first.title, after: last.title))
            }

            var pairs: [Int: Int] = [:]
            let matching = align(first.paragraphs, last.paragraphs)
            var x = 0
            var y = 0
            for (left, right) in matching + [(first.paragraphs.count, last.paragraphs.count)] {
                let oldBlock = first.paragraphs[x..<left]
                let newBlock = last.paragraphs[y..<right]
                if !oldBlock.isEmpty || !newBlock.isEmpty {
                    let kind: ManuscriptChange.Kind = oldBlock.isEmpty ? .bodyAdded : (newBlock.isEmpty ? .bodyRemoved : .bodyEdited)
                    let address = kind == .bodyRemoved ? "旧稿第 \(x + 1) 段" : "新稿第 \(y + 1) 段"
                    var row = change(kind, at: last.title + " · " + address,
                                     before: oldBlock.isEmpty ? nil : oldBlock.joined(separator: "\n\n"),
                                     after: newBlock.isEmpty ? nil : newBlock.joined(separator: "\n\n"))
                    row.restore = .paragraphs(oldChapter: first.id, old: x..<left, chapter: last.id, current: y..<right)
                    result.append(row)
                    if oldBlock.count == newBlock.count {
                        for k in 0..<oldBlock.count { pairs[x + k] = y + k }
                    }
                }
                if left < first.paragraphs.count { pairs[left] = right }
                x = left + 1
                y = right + 1
            }
            paragraphPairs[i] = pairs
        }
        for j in new.chapters.indices where inverse[j] == nil {
            let chapter = new.chapters[j]
            result.append(change(.chapterAdded, at: chapter.title, after: "\(chapter.paragraphs.count) 段"))
        }

        func samePosition(_ a: Position, _ b: Position) -> Bool {
            guard chapterPairs[a.chapter] == b.chapter, paragraphPairs[a.chapter]?[a.paragraph] == b.paragraph else { return false }
            let first = old.chapters[a.chapter].paragraphs[a.paragraph]
            let last = new.chapters[b.chapter].paragraphs[b.paragraph]
            if first == last { return a.offset == b.offset }
            let left = Array(first.utf16)
            let right = Array(last.utf16)
            let prefix = zip(left, right).prefix { $0 == $1 }.count
            let suffix = zip(left.reversed(), right.reversed()).prefix { $0 == $1 }.count
            return (a.offset <= prefix && b.offset == a.offset)
                || (a.offset >= left.count - suffix && b.offset == a.offset + right.count - left.count)
        }
        func sameReference(_ a: Note, _ b: Note) -> Bool {
            guard a.positions.count == b.positions.count else { return false }
            let previous = a.positions.sorted {
                (chapterPairs[$0.chapter] ?? -1, paragraphPairs[$0.chapter]?[$0.paragraph] ?? -1, $0.offset) <
                    (chapterPairs[$1.chapter] ?? -1, paragraphPairs[$1.chapter]?[$1.paragraph] ?? -1, $1.offset)
            }
            return zip(previous, b.positions).allSatisfy { samePosition($0, $1) }
        }
        let byID = Dictionary(uniqueKeysWithValues: new.notes.map { ($0.id, $0) })
        var matches = [UUID: Note]()
        var used = Set<UUID>()
        for note in old.notes {
            if let other = byID[note.id] {
                matches[note.id] = other
                used.insert(other.id)
            }
        }
        // DOCX files get fresh UUIDs on import. Only pair unmatched notes with unique evidence.
        let oldTexts = Dictionary(grouping: old.notes.filter { matches[$0.id] == nil }, by: \.text)
        let newTexts = Dictionary(grouping: new.notes.filter { !used.contains($0.id) }, by: \.text)
        for note in old.notes where matches[note.id] == nil {
            if oldTexts[note.text]?.count == 1, let candidates = newTexts[note.text], candidates.count == 1,
               let other = candidates.first, used.insert(other.id).inserted {
                matches[note.id] = other
            }
        }
        let unmatched = new.notes.filter { !used.contains($0.id) }
        let byParagraph = Dictionary(grouping: unmatched) { note in
            note.positions.first.map { "\($0.chapter):\($0.paragraph)" }
        }
        for note in old.notes where matches[note.id] == nil {
            guard let first = note.positions.first, let newChapter = chapterPairs[first.chapter],
                  let newParagraph = paragraphPairs[first.chapter]?[first.paragraph],
                  let candidates = byParagraph["\(newChapter):\(newParagraph)"] else { continue }
            let possible = candidates.filter { !used.contains($0.id) && sameReference(note, $0) }
            if possible.count == 1, let other = possible.first {
                matches[note.id] = other
                used.insert(other.id)
            }
        }

        for note in old.notes {
            guard let other = matches[note.id] else {
                result.append(change(.noteRemoved, at: old.label(note), before: note.text))
                continue
            }
            let sameText = note.text == other.text
            let sameAnchor = sameReference(note, other)
            if !sameText {
                var row = change(.noteEdited, at: new.label(other), before: note.text, after: other.text)
                row.restore = .note(old: note.id, current: other.id)
                result.append(row)
            }
            if !sameAnchor {
                result.append(change(.noteMoved, at: new.label(other), before: old.label(note), after: new.label(other)))
            }
            if sameText && sameAnchor, let before = note.number, let after = other.number, before != after {
                result.append(change(.noteNumber, at: new.label(other), before: "注 \(before)", after: "注 \(after)"))
            }
        }
        for other in new.notes where !used.contains(other.id) {
            result.append(change(.noteAdded, at: new.label(other), after: other.text))
        }
        return result
    }

    static func restoring(_ operation: ManuscriptChange.Restore, from previous: DraftDocument,
                          into current: DraftDocument) throws -> (DraftDocument, UUID?, NSRange?) {
        var result = current
        let unavailable = WordTransferError.incompatible("这处差异的原文无法定位，请重新对照。")
        switch operation {
        case .paragraphs(let oldID, let oldRange, let chapter, let range):
            guard let source = previous.chapters.first(where: { $0.id == oldID }),
                  let index = result.chapters.firstIndex(where: { $0.id == chapter }) else { throw unavailable }
            let oldText = try source.attributedText()
            let currentText = NSMutableAttributedString(attributedString: try result.chapters[index].attributedText())
            guard let sourceSpan = paragraphSpan(oldRange, in: oldText.string),
                  let affected = paragraphSpan(range, in: currentText.string) else { throw unavailable }
            let replacement = NSMutableAttributedString(attributedString: oldText.attributedSubstring(from: sourceSpan))
            if replacement.length > 0 {
                replacement.removeAttribute(.reviewThreads, range: NSRange(location: 0, length: replacement.length))
                let anchored = Set(FootnoteAnchors.locations(in: replacement).map { $0.0 })
                var known = Set(result.notes.map(\.id))
                var number = (result.notes.map(\.number).max() ?? 0) + 1
                for var note in previous.notes where anchored.contains(note.id) && known.insert(note.id).inserted {
                    note.number = number
                    if !result.sources.contains(where: { $0.id == note.sourceID }) { note.sourceID = nil }
                    result.notes.append(note)
                    number += 1
                }
                guard anchored.isSubset(of: known) else { throw unavailable }
                if NSMaxRange(affected) < currentText.length && replacement.string.last?.isNewline != true {
                    replacement.append(NSAttributedString(string: "\n"))
                }
                if affected.length == 0 && affected.location == currentText.length,
                   currentText.length > 0 && currentText.string.last?.isNewline != true {
                    replacement.insert(NSAttributedString(string: "\n"), at: 0)
                }
            }
            currentText.replaceCharacters(in: affected, with: replacement)
            try result.chapters[index].update(from: currentText)
            return (result, chapter, NSRange(location: affected.location, length: replacement.length))
        case .note(let previousID, let currentID):
            guard let oldNote = previous.notes.first(where: { $0.id == previousID }),
                  let index = result.notes.firstIndex(where: { $0.id == currentID }) else { throw unavailable }
            result.notes[index].text = oldNote.text
            result.notes[index].sourceURL = oldNote.sourceURL
            result.notes[index].sourceLinks = oldNote.sourceLinks
            result.notes[index].sourceID = result.sources.contains(where: { $0.id == oldNote.sourceID }) ? oldNote.sourceID : nil
            for chapter in result.chapters {
                if let location = FootnoteAnchors.locations(in: try chapter.attributedText()).first(where: { $0.0 == currentID }) {
                    return (result, chapter.id, location.1)
                }
            }
            return (result, nil, nil)
        }
    }

    private static func paragraphSpan(_ indices: Range<Int>, in string: String) -> NSRange? {
        let text = string as NSString
        var offsets = [0]
        while let last = offsets.last, last < text.length {
            offsets.append(NSMaxRange(text.paragraphRange(for: NSRange(location: last, length: 0))))
        }
        guard indices.lowerBound >= 0, indices.upperBound < offsets.count else { return nil }
        return NSRange(location: offsets[indices.lowerBound], length: offsets[indices.upperBound] - offsets[indices.lowerBound])
    }

    private static func chapters(from old: [Chapter], to new: [Chapter]) -> [Int: Int] {
        let ids = Dictionary(uniqueKeysWithValues: new.indices.map { (new[$0].id, $0) })
        var result = Dictionary(uniqueKeysWithValues: old.indices.compactMap { i in ids[old[i].id].map { (i, $0) } })
        let used = Set(result.values)
        let titles = Dictionary(grouping: new.indices.filter { !used.contains($0) }, by: { new[$0].title })
        let oldTitles = Dictionary(grouping: old.indices.filter { result[$0] == nil }, by: { old[$0].title })
        for i in old.indices where result[i] == nil {
            let title = old[i].title
            if oldTitles[title]?.count == 1, let matches = titles[title], matches.count == 1 {
                result[i] = matches[0]
            }
        }
        if old.count == 1, new.count == 1, result.isEmpty { result[0] = 0 }
        return result
    }

    private static func align(_ old: [String], _ new: [String]) -> [(Int, Int)] {
        if old.count <= 0 || new.count <= 0 { return [] }
        if old.count <= 4_000_000 / new.count {
            let difference = new.difference(from: old)
            let removed = Set(difference.removals.compactMap { change -> Int? in
                guard case .remove(let offset, _, _) = change else { return nil }
                return offset
            })
            let inserted = Set(difference.insertions.compactMap { change -> Int? in
                guard case .insert(let offset, _, _) = change else { return nil }
                return offset
            })
            return Array(zip(old.indices.filter { !removed.contains($0) }, new.indices.filter { !inserted.contains($0) }))
        }
        // Keep common edges and unique unchanged paragraphs as anchors for unusually long chapters.
        let prefix = zip(old, new).prefix { $0 == $1 }.count
        let suffix = zip(old.dropFirst(prefix).reversed(), new.dropFirst(prefix).reversed()).prefix { $0 == $1 }.count
        let left = prefix..<(old.count - suffix)
        let right = prefix..<(new.count - suffix)
        let leftKeys = Dictionary(grouping: left, by: { old[$0] })
        let rightKeys = Dictionary(grouping: right, by: { new[$0] })
        var matches = (0..<prefix).map { ($0, $0) }
        var high = prefix - 1
        for i in left {
            guard leftKeys[old[i]]?.count == 1, let matchesInNew = rightKeys[old[i]], matchesInNew.count == 1,
                  let j = matchesInNew.first, j > high else { continue }
            matches.append((i, j))
            high = j
        }
        for i in 0..<suffix { matches.append((old.count - suffix + i, new.count - suffix + i)) }
        return matches
    }

    private static func change(_ kind: ManuscriptChange.Kind, at location: String, before: String? = nil,
                               after: String? = nil) -> ManuscriptChange {
        ManuscriptChange(kind: kind, location: location, before: before, after: after)
    }
}
