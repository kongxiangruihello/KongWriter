import AppKit
import CoreText

/// The PDF and its source map are one revision. Ranges refer to the editor's
/// UTF-16 projection, excluding inline objects and retaining stable note IDs.
struct WordProof: Codable, Sendable {
    struct Hit: Codable, Sendable, Equatable {
        let page: Int
        let range: NSRange
        let rect: CGRect
        let note: Int?
        let picture: Bool
        var running: String? = nil
    }

    let count: Int
    let id: UUID
    let data: Data
    let pages: [[Hit]]
    let labels: [Int: String]
    private let lines: [Hit]

    init(data: Data, pages: [[Hit]], labels: [Int: String], count: Int) {
        self.count = count
        id = UUID()
        self.data = data
        self.pages = pages
        self.labels = labels
        // The first occurrence of a repeated table header owns the source.
        var starts = Set<Int>()
        lines = pages.joined().filter {
            $0.running == nil && $0.note == nil && !$0.picture && starts.insert($0.range.location).inserted
        }.sorted { $0.range.location < $1.range.location }
    }

    func line(at offset: Int) -> Hit? {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].range.location <= offset { low = mid + 1 } else { high = mid }
        }
        return low == 0 ? lines.first : lines[low - 1]
    }

    func hit(page: Int, point: CGPoint) -> Hit? {
        guard pages.indices.contains(page) else { return nil }
        return pages[page].filter { $0.running == nil && $0.rect.insetBy(dx: -2, dy: -2).contains(point) }
            .min { abs($0.rect.midY - point.y) < abs($1.rect.midY - point.y) }
    }
}

extension NSAttributedString.Key {
    static let wordNoteBodyID = NSAttributedString.Key("KongWriter.WordNoteBodyID")
}

/// Record the frames actually drawn, never tentative footnote or balancing passes.
@MainActor
final class WordProofBuilder {
    private var pages: [[WordProof.Hit]] = []
    private var labels: [Int: String] = [:]
    private var notes: [Int: NSRange] = [:]
    private var images: [Int] = []
    private var count = 0
    private var base = 0
    private var nextBase = 0

    func begin(_ section: WordPreviewDocument.Section, padding: Bool) {
        if padding { pages.append([]) }
        count += WritingMetrics.measure(section.text.string)
        base = nextBase
        images.removeAll(keepingCapacity: true)
        let range = NSRange(location: 0, length: section.text.length)
        section.text.enumerateAttribute(.wordInlineImage, in: range) { value, range, _ in
            if value != nil { images.append(contentsOf: range.location..<NSMaxRange(range)) }
        }
        section.text.enumerateAttribute(.wordPreviewFootnote, in: range) { value, range, _ in
            if let id = value as? Int, notes[id] == nil {
                notes[id] = NSRange(location: project(range.location), length: range.length)
            }
        }
        nextBase += section.text.length - images.count
    }

    private func project(_ index: Int) -> Int {
        var low = 0, high = images.count
        while low < high {
            let mid = (low + high) / 2
            if images[mid] < index { low = mid + 1 } else { high = mid }
        }
        return base + index - low
    }

    func page(_ section: WordPreviewDocument.Section?) {
        pages.append([])
        guard let section else { return }
        for kind in ["header", "footer"] {
            let y = kind == "header" ? section.page.maxY - section.headerDistance - 7 : section.footerDistance + 7
            let rect = CGRect(x: section.area(on:pages.count).minX, y: y - 20, width: section.textArea.width, height: 40)
            let index = pages.count - 1
            pages[index].append(.init(page: index, range: NSRange(location: 0, length: 0), rect: rect,
                                      note: nil, picture: false, running: kind))
        }
    }

    func picture(at offset: Int, rect: CGRect) {
        append(range: NSRange(location: project(offset), length: 0), rect: rect, picture: true)
    }

    private func append(range: NSRange, rect: CGRect, note: Int? = nil, picture: Bool = false) {
        let page = pages.count - 1
        guard page >= 0 else { return }
        pages[page].append(.init(page: page, range: range, rect: rect, note: note, picture: picture))
    }

    func record(_ frame: CTFrame, offset: Int = 0, shift: CGFloat = 0, footnotes: NSAttributedString? = nil) {
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: lines.count), &origins)
        let box = CTFrameGetPath(frame).boundingBox
        for (i, line) in lines.enumerated() {
            let r = CTLineGetStringRange(line)
            guard r.location >= 0, r.length > 0 else { continue }
            var up: CGFloat = 0, down: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &up, &down, nil))
            let bounds = CGRect(x: box.minX + origins[i].x, y: box.minY + origins[i].y - down - shift,
                                width: max(4, width), height: max(4, up + down))
            if let footnotes {
                if r.location < footnotes.length,
                   let id = footnotes.attribute(.wordNoteBodyID, at: r.location, effectiveRange: nil) as? Int,
                   let anchor = notes[id] {
                    append(range: anchor, rect: bounds, note: id)
                }
            } else {
                let start = project(offset + r.location)
                let end = project(offset + r.location + r.length)
                append(range: NSRange(location: start, length: end - start), rect: bounds)
            }
        }
    }

    func remember(_ values: [Int: String]) { labels.merge(values) { first, _ in first } }

    func finish(_ data: Data) -> WordProof { WordProof(data: data, pages: pages, labels: labels, count: count) }
}
