import AppKit
import CoreText

struct WordNoteLayout {
    let restart: String
    let format: String
    let start: Int
    let columns: Int
    let firstID: Int
    let separator: Separator
    let continuation: Separator

    struct Separator {
        let rule: WordRule?
        let left: CGFloat
        let right: CGFloat?
        let gap: CGFloat
        let alignment: String

        @MainActor
        init(_ notes: XMLElement?, continued: Bool) {
            let type = continued ? "continuationSeparator" : "separator"
            let item = DocxTransfer.wordChildren(notes, named: "footnote").first { DocxTransfer.attribute("type", of: $0) == type }
            let paragraph = DocxTransfer.wordChildren(item, named: "p").first
            let props = DocxTransfer.wordChildren(paragraph, named: "pPr").first
            let line = DocxTransfer.wordChildren(props, named: "pBdr").first
            let edge = DocxTransfer.wordChildren(line, named: "bottom").first ?? DocxTransfer.wordChildren(line, named: "top").first
            let mark = DocxTransfer.wordChildren(paragraph, named: "r").contains { !DocxTransfer.wordChildren($0, named: type).isEmpty }
            rule = item == nil || mark || edge != nil ? WordRule(edge) : nil
            func points(_ group: String, _ key: String) -> CGFloat? {
                guard let node = DocxTransfer.wordChildren(props, named: group).first,
                      let raw = DocxTransfer.attribute(key, of: node), let n = Int(raw) else { return nil }
                return min(2880, max(0, CGFloat(n) / 20))
            }
            left = points("ind", "left") ?? points("ind", "start") ?? 0
            right = points("ind", "right") ?? points("ind", "end") ?? (continued || edge != nil ? 0 : nil)
            gap = min(32, points("spacing", "after") ?? 5)
            alignment = DocxTransfer.wordChildren(props, named: "jc").first.flatMap { DocxTransfer.attribute("val", of: $0) } ?? "left"
        }

        func draw(in box: CGRect, context: CGContext) {
            let available = max(0, box.width - left - (right ?? 0))
            let width = right == nil ? min(108, available) : available
            let offset = alignment == "center" ? (available - width) / 2 : alignment == "right" ? available - width : 0
            let start = CGPoint(x: box.minX + left + offset, y: box.maxY + gap)
            if width > 0 { rule?.stroke(start, CGPoint(x: start.x + width, y: start.y), in: context) }
        }
    }

    @MainActor
    init(settings: XMLElement?, section: XMLElement?, notes: XMLElement?, firstID: Int) {
        let layers = [settings, section].compactMap { DocxTransfer.wordChildren($0, named: "footnotePr").first }
        restart = WordPreviewStyles.value("numRestart", in: layers) ?? "continuous"
        format = WordPreviewStyles.value("numFmt", in: layers) ?? "decimal"
        let raw = WordPreviewStyles.value("numStart", in: layers)
        start = min(100000, max(1, Int(raw ?? "") ?? 1))
        self.firstID = firstID
        let count = DocxTransfer.elements(section).first { $0.localName == "footnoteColumns" }
            .flatMap { ($0.attributes ?? []).first { $0.localName == "val" }?.stringValue }
        columns = min(12, max(0, Int(count ?? "") ?? 1))
        separator = Separator(notes, continued: false)
        continuation = Separator(notes, continued: true)
    }

    var custom: Bool { restart != "continuous" || start != 1 || format != "decimal" }

    func label(_ id: Int, onPage ordinal: Int) -> String {
        let delta = restart == "eachPage" ? ordinal : restart == "eachSect" ? id - firstID : id - 1
        let number = max(1, start + delta)
        switch format {
        case "lowerLetter", "upperLetter":
            let base = format == "lowerLetter" ? 97 : 65
            let letter = UnicodeScalar(base + (number - 1) % 26)!
            return number > 416 ? String(number) : String(repeating: String(letter), count: (number - 1) / 26 + 1)
        case "lowerRoman": return WriterPageLayout.Numbering.roman.label(number)
        case "upperRoman": return WriterPageLayout.Numbering.roman.label(number).uppercased()
        case "decimalEnclosedCircle", "decimalEnclosedCircleChinese":
            let base = number <= 20 ? 0x245F : number <= 35 ? 0x323C : 0x328D
            if number <= 50, let scalar = UnicodeScalar(base + number) { return String(scalar) }
            return "(\(number))"
        default: return String(number)
        }
    }

    func geometry(area: CGRect, bodyColumns: Int) -> (count: Int, width: CGFloat, gap: CGFloat) {
        let count = min(max(1, Int(area.width / 66)), columns == 0 ? bodyColumns : columns)
        let gap: CGFloat = 12
        return (count, (area.width - gap * CGFloat(count - 1)) / CGFloat(count), gap)
    }

    func frames(_ setter: CTFramesetter, length: Int, area: CGRect, bodyColumns: Int) -> (parts: [CTFrame], used: Int) {
        let shape = geometry(area: area, bodyColumns: bodyColumns)
        var parts: [CTFrame] = []
        var used = 0
        for index in 0..<shape.count where used < length {
            let box = CGRect(x: area.minX + CGFloat(index) * (shape.width + shape.gap), y: area.minY,
                             width: shape.width, height: area.height)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: used, length: length - used),
                                                  CGPath(rect: box, transform: nil), nil)
            let count = CTFrameGetVisibleStringRange(frame).length
            guard count > 0 else { break }
            parts.append(frame)
            used += count
        }
        return (parts, used)
    }

    func height(_ text: NSAttributedString, area: CGRect, bodyColumns: Int, limit: CGFloat) -> CGFloat {
        guard text.length > 0, limit > 1 else { return 0 }
        let setter = CTFramesetterCreateWithAttributedString(text)
        var low: CGFloat = 0, high = limit
        // Measure actual breaks rather than dividing the single-column height.
        for _ in 0..<11 where high - low > 0.5 {
            let candidate = (low + high) / 2
            let rect = CGRect(x: 0, y: 0, width: area.width, height: candidate)
            if frames(setter, length: text.length, area: rect, bodyColumns: bodyColumns).used == text.length {
                high = candidate
            } else { low = candidate }
        }
        return min(limit, ceil(high) + 1)
    }
}
