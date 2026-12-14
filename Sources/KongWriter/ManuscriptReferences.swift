import AppKit

extension NSAttributedString.Key {
    static let writerHeadingReference = Self("KongWriterHeadingReference")
}

struct HeadingReferenceAnchor: Codable, Equatable, Sendable {
    let id: UUID
    let offset: Int
    let length: Int
}

@MainActor
enum ManuscriptReferences {
    struct Target: Identifiable {
        var id: UUID
        let chapter: UUID
        let range: NSRange?
        let label: String
    }

    static func targets(in draft: DraftDocument) throws -> [Target] {
        var targets: [Target] = []
        for (index, chapter) in draft.chapters.enumerated() where chapter.isGeneratedContents != true {
            let chapterLabel = "第\(index + 1)章《\(chapter.title)》"
            targets.append(.init(id: chapter.id, chapter: chapter.id, range: nil, label: chapterLabel))
            let text = try chapter.attributedText()
            let plain = text.string as NSString
            var offset = 0
            var section = 0
            while offset < text.length {
                let range = plain.paragraphRange(for: NSRange(location: offset, length: 0))
                let level = DocxTransfer.semanticStyle(in: text, at: offset).headingLevel
                if level > 0 {
                    let title = plain.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !title.isEmpty {
                        section += 1
                        var identifier: UUID?
                        text.enumerateAttribute(.writerHeadingReference, in: range) { value, _, stop in
                            if let raw = value as? String, let id = UUID(uuidString: raw) {
                                identifier = id
                                stop.pointee = true
                            }
                        }
                        targets.append(.init(id: identifier ?? UUID(), chapter: chapter.id, range: range,
                                             label: "第\(index + 1)章 第\(section)节《\(title)》"))
                    }
                }
                offset = NSMaxRange(range)
            }
        }
        return targets
    }

    static func url(for id: UUID) -> URL {
        URL(string: "kongwriter-reference://target/\(id.uuidString)")!
    }

    static func id(from value: Any?) -> UUID? {
        let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
        guard let url, url.scheme == "kongwriter-reference", url.host == "target" else { return nil }
        return UUID(uuidString: String(url.path.dropFirst()))
    }

    static func updated(_ text: NSAttributedString, using targets: [UUID: String]) -> NSAttributedString {
        var changes: [(NSRange, String)] = []
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let id = id(from: value) else { return }
            let label = targets[id].map { "见" + $0 } ?? "【交叉引用目标缺失】"
            if (text.string as NSString).substring(with: range) != label { changes.append((range, label)) }
        }
        guard !changes.isEmpty else { return text }
        let revised = NSMutableAttributedString(attributedString: text)
        for (range, label) in changes.reversed() {
            revised.replaceCharacters(in: range, with: NSAttributedString(
                string: label, attributes: text.attributes(at: range.location, effectiveRange: nil)
            ))
        }
        return revised
    }

    static func refresh(_ draft: DraftDocument) throws -> DraftDocument {
        guard draft.chapters.contains(where: { $0.containsCrossReferences == true }) else { return draft }
        var result = draft
        let labels = Dictionary(try targets(in: draft).map { ($0.id, $0.label) }, uniquingKeysWith: { first, _ in first })
        for index in draft.chapters.indices where draft.chapters[index].containsCrossReferences == true {
            let text = try draft.chapters[index].attributedText()
            let revised = updated(text, using: labels)
            if revised != text { try result.chapters[index].update(from: revised) }
        }
        return result
    }

    static func missing(in draft: DraftDocument) throws -> [String] {
        let targets = Set(try targets(in: draft).map(\.id))
        return try draft.chapters.compactMap { chapter in
            let text = try chapter.attributedText()
            var found = false
            text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, stop in
                if let id = id(from: value), !targets.contains(id) { found = true; stop.pointee = true }
            }
            return found ? chapter.title : nil
        }
    }
}
