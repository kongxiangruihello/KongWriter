import AppKit

/// RTF preserves hyperlink fields through editing, undo and the native clipboard.
@MainActor
enum FootnoteAnchors {
    static let marker = "⁎"
    private static let scheme = "kongwriter-note"

    static func id(from value: Any?) -> UUID? {
        let url = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
        guard let url, url.scheme == scheme, url.host == "anchor" else { return nil }
        return UUID(uuidString: String(url.path.dropFirst()))
    }

    static func symbol(_ id: UUID, attributes: [NSAttributedString.Key: Any] = [:]) -> NSAttributedString {
        var style = attributes
        style[.link] = URL(string: "\(scheme)://anchor/\(id.uuidString)")!
        style[.superscript] = 1
        return NSAttributedString(string: marker, attributes: style)
    }

    static func locations(in text: NSAttributedString) -> [(UUID, NSRange)] {
        var result: [(UUID, NSRange)] = []
        let plain = text.string as NSString
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            guard let id = id(from: value) else { return }
            for offset in range.location..<NSMaxRange(range) where plain.character(at: offset) == 0x204E {
                result.append((id, NSRange(location: offset, length: 1)))
            }
        }
        return result
    }

    static func migrate(_ draft: inout DraftDocument) throws {
        guard draft.schemaVersion == 1 else { return }
        let pattern = try NSRegularExpression(pattern: "〔注([0-9]+)〕")
        let notes = Dictionary(uniqueKeysWithValues: draft.notes.map { ($0.number, $0.id) })
        var revised = draft
        for index in revised.chapters.indices {
            let rich = NSMutableAttributedString(attributedString: try revised.chapters[index].attributedText())
            let plain = rich.string as NSString
            let matches = pattern.matches(in: rich.string, range: NSRange(location: 0, length: rich.length))
            for match in matches.reversed() {
                guard let number = Int(plain.substring(with: match.range(at: 1))), let id = notes[number] else { continue }
                let attributes = rich.attributes(at: match.range.location, effectiveRange: nil)
                rich.replaceCharacters(in: match.range, with: symbol(id, attributes: attributes))
            }
            try revised.chapters[index].update(from: rich)
        }
        revised.schemaVersion = 2
        draft = revised
    }

    static func numbers(for draft: DraftDocument) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for chapter in draft.chapters {
            guard let text = try? chapter.attributedText() else { continue }
            for (id, _) in locations(in: text) where result[id] == nil { result[id] = result.count + 1 }
        }
        return result
    }

    static func numbers(in text: NSAttributedString) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        for (id, _) in locations(in: text) where result[id] == nil { result[id] = result.count + 1 }
        return result
    }

    static func printable(_ text: NSAttributedString, numbers: [UUID: Int]) -> NSAttributedString {
        let output = NSMutableAttributedString(attributedString: text)
        for (id, range) in locations(in: text).reversed() {
            guard let number = numbers[id] else { continue }
            var attributes = text.attributes(at: range.location, effectiveRange: nil)
            attributes[.link] = nil
            output.replaceCharacters(in: range, with: NSAttributedString(string: "〔注\(number)〕", attributes: attributes))
        }
        return output
    }
}
