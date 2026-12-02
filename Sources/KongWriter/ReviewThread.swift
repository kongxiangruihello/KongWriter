import AppKit

struct ReviewAnchorSpan: Codable, Sendable, Equatable {
    let offset: Int
    let length: Int
    let threads: [UUID]
}

struct ReviewThread: Identifiable, Codable, Sendable, Equatable {
    enum Target: Codable, Sendable, Equatable {
        case paragraph(chapter: UUID)
        case footnote(UUID)
    }

    struct Message: Identifiable, Codable, Sendable, Equatable {
        var id = UUID()
        let author: String
        let text: String
        var date = Date()
    }

    var id = UUID()
    let target: Target
    let excerpt: String
    var messages: [Message]
    var resolved = false
}

extension NSAttributedString.Key {
    static let reviewThreads = NSAttributedString.Key("KongWriter.ReviewThreads")
}

@MainActor
enum ParagraphReviews {
    static func add(_ thread: UUID, to range: NSRange, in text: NSMutableAttributedString) {
        let original = NSAttributedString(attributedString: text)
        original.enumerateAttribute(.reviewThreads, in: range) { value, span, _ in
            let existing = (value as? [String]) ?? []
            if !existing.contains(thread.uuidString) {
                text.addAttribute(.reviewThreads, value: existing + [thread.uuidString], range: span)
            }
        }
    }

    static func location(of thread: ReviewThread, in draft: DraftDocument) throws -> (Int, NSRange)? {
        switch thread.target {
        case .paragraph(let chapterID):
            var other: (Int, NSRange)?
            var multipleOthers = false
            for (index, chapter) in draft.chapters.enumerated() {
                let text = try chapter.attributedText()
                var first: NSRange?
                text.enumerateAttribute(.reviewThreads, in: NSRange(location: 0, length: text.length)) { value, span, stop in
                    if (value as? [String])?.contains(thread.id.uuidString) == true {
                        first = span
                        stop.pointee = true
                    }
                }
                guard let first else { continue }
                let paragraph = (text.string as NSString).paragraphRange(for: NSRange(location: first.location, length: 0))
                if chapter.id == chapterID { return (index, paragraph) }
                if other == nil { other = (index, paragraph) } else { multipleOthers = true }
            }
            return multipleOthers ? nil : other
        case .footnote(let id):
            for (index, chapter) in draft.chapters.enumerated() {
                let text = try chapter.attributedText()
                if let match = FootnoteAnchors.locations(in: text).first(where: { $0.0 == id }) {
                    return (index, match.1)
                }
            }
            return nil
        }
    }
}
