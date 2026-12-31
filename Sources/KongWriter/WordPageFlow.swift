import AppKit
import CoreText

/// Builds a page twice when necessary (before and after reserving footnotes).
/// Neither pass mutates the source or consumes a break.
@MainActor
final class WordPageFlow {
    struct Body {
        var length = 0
        var frames: [CTFrame] = []
        var cells: [WordPaintCell] = []
        var carry: [Int]?
        var partialNotes: [Int] = []
        var pictures: [(CGImage, CGRect, Int)] = []
        var paragraphFrames: [CTFrame] = []
        var separators: [CGRect] = []
        var usedHeight: CGFloat = 0
        var consumedBreaks = 0
        var endsPage = false

        mutating func append(_ other: Body) {
            length += other.length
            frames += other.frames
            cells += other.cells
            carry = other.carry
            partialNotes += other.partialNotes
            pictures += other.pictures
            paragraphFrames += other.paragraphFrames
            separators += other.separators
            consumedBreaks += other.consumedBreaks
        }

        @MainActor
        func draw(in context: CGContext, labels: [Int: String], index: WordProofBuilder?) {
            context.saveGState()
            context.interpolationQuality = .high
            for (image, rect, location) in pictures {
                index?.picture(at: location, rect: rect)
                context.draw(image, in: rect)
            }
            WordPaintCell.draw(cells, in: context, labels: labels, builder: index)
            context.setFillColor(NSColor.darkGray.cgColor)
            for rect in separators { context.fill(rect) }
            context.restoreGState()
            for frame in frames {
                WordInline.draw(frame, in: context, labels: labels)
            }
        }
    }

    private let section: WordPreviewDocument.Section
    private let text: NSAttributedString
    private let stops: [Int]
    private var headers: [ObjectIdentifier: [WordTableRow]] = [:]
    private var marginX: CGFloat = 0
    private var continuation: (at: Int, offsets: [Int])?

    func commit(_ body: Body, at offset: Int) {
        continuation = body.carry.map { (offset, $0) }
    }

    init(_ section: WordPreviewDocument.Section, text: NSAttributedString) {
        self.section = section
        self.text = text
        stops = Set(section.rows.keys).union(section.images.keys).sorted()
        for key in section.rows.keys.sorted() {
            if let row = section.rows[key], row.header { headers[row.table, default: []].append(row) }
        }
    }

    /// Keep normal rows intact. Only split at complete Core Text line boundaries
    /// on a fresh column. Commit offsets after the footnote reservation pass.
    private func place(_ row: WordTableRow, in area: CGRect, body: inout Body,
                       allowSplit: Bool = false) -> CGFloat? {
        let bounds = row.style.bounds(in: area)
        guard bounds.height >= 20 else { return nil }
        let total = row.cells.reduce(CGFloat.zero) { $0 + $1.weight }
        let previous = continuation?.at == row.range.location ? continuation?.offsets : nil
        var offsets = previous ?? Array(repeating: 0, count: row.cells.count)
        var height = min(bounds.height, max(20, row.minHeight))
        var x = bounds.minX
        var staged: [WordPaintCell] = []
        var finished = true
        var markers: [Int] = []
        for (index, cell) in row.cells.enumerated() {
            let width = bounds.width * cell.weight / total
            guard width >= 16 else { return nil }
            let length = cell.range.length - 1
            let rect = CGRect(x: x, y: bounds.minY, width: width, height: bounds.height)
            var frame: CTFrame?
            var usedHeight: CGFloat = 0
            if offsets[index] < length {
                let content = text.attributedSubstring(from: NSRange(location: cell.range.location, length: length))
                let setter = CTFramesetterCreateWithAttributedString(content)
                let path = CGPath(rect: rect.insetBy(dx: 4, dy: 4), transform: nil)
                let part = CTFramesetterCreateFrame(setter, CFRange(location: offsets[index], length: 0), path, nil)
                let used = CTFrameGetVisibleStringRange(part).length
                guard used > 0, let lines = CTFrameGetLines(part) as? [CTLine], let last = lines.last else { return nil }
                content.enumerateAttribute(.wordPreviewFootnote, in: NSRange(location: offsets[index], length: used)) { id, _, _ in
                    if let id = id as? Int { markers.append(id) }
                }
                offsets[index] += used
                if offsets[index] < length { finished = false }
                var origin = CGPoint.zero
                CTFrameGetLineOrigins(part, CFRange(location: lines.count - 1, length: 1), &origin)
                var descent: CGFloat = 0
                CTLineGetTypographicBounds(last, nil, &descent, nil)
                usedHeight = ceil(rect.height - 8 - origin.y + descent)
                height = max(height, min(rect.height, usedHeight + 8))
                frame = part
            }
            staged.append(WordPaintCell(table: row.table, style: cell.style, rect: rect,
                                        frame: frame, contentHeight: usedHeight, sourceOffset: cell.range.location))
            x += width
        }
        if !finished {
            guard allowSplit else { return nil }
            body.carry = offsets
            body.partialNotes = markers
            height = bounds.height
        }
        for var cell in staged {
            cell.rect.origin.y = bounds.maxY - height
            cell.rect.size.height = height
            cell.openTop = previous != nil
            cell.openBottom = !finished
            if !finished || previous != nil { cell.style.vertical = "top" }
            body.cells.append(cell)
        }
        return height
    }

    typealias MakeFrame = (Int, Int, CGPath) -> CTFrame

    func page(start: Int, breakIndex: Int, area: CGRect, makeFrame: MakeFrame) -> Body {
        marginX = area.minX
        var page = Body()
        var available = area
        var index = section.bands.lastIndex(where: { $0.start <= start }) ?? 0
        while index < section.bands.count && available.height > 0 {
            let columns = section.bands[index].layout
            let limit = index + 1 < section.bands.count ? section.bands[index + 1].start : text.length
            let cursor = start + page.length
            let nextBreak = breakIndex + page.consumedBreaks
            func layout(height: CGFloat) -> Body {
                let bounds = CGRect(x: available.minX, y: available.maxY - height, width: available.width, height: height)
                return band(columns, start: cursor, limit: limit, breakIndex: nextBreak, area: bounds, makeFrame: makeFrame)
            }
            var result = layout(height: available.height)
            // Only balance a completed, unconstrained band. Never move a manual
            // break, table or drawing while searching for the shortest fit.
            if columns.uniform, columns.widths.count > 1, cursor + result.length == limit,
               result.consumedBreaks == 0, section.rows.isEmpty, section.images.isEmpty, result.length > 0 {
                var low: CGFloat = 0
                var high = available.height
                for _ in 0..<10 where high - low > 1 {
                    let height = (low + high) / 2
                    let test = layout(height: height)
                    if cursor + test.length == limit {
                        result = test
                        high = height
                    } else {
                        low = height
                    }
                }
            }
            page.append(result)
            guard !result.endsPage, cursor + result.length == limit else { break }
            available.size.height -= min(available.height, result.usedHeight)
            index += 1
        }
        return page
    }

    private func band(_ columns: WordColumns, start: Int, limit: Int, breakIndex: Int,
                      area: CGRect, makeFrame: MakeFrame) -> Body {
        var band = Body()
        var x = area.minX
        var rules: [CGFloat] = []
        for (index, width) in columns.widths.enumerated() {
            let cursor = start + band.length
            guard cursor < limit else { break }
            let next = breakIndex + band.consumedBreaks
            let boundary = next < section.breaks.count ? section.breaks[next] : nil
            let stop = min(limit, boundary?.offset ?? limit)
            let rect = CGRect(x: x, y: area.minY, width: width, height: area.height)
            let part = column(start: cursor, limit: stop, area: rect, makeFrame: makeFrame)
            band.append(part)
            band.usedHeight = max(band.usedHeight, part.usedHeight)
            if part.carry != nil { band.endsPage = true; break }
            if let boundary, cursor + part.length == boundary.offset,
               boundary.offset < limit || !boundary.column {
                band.consumedBreaks += 1
                if !boundary.column || index == columns.widths.count - 1 {
                    band.endsPage = true
                    break
                }
            }
            if index < columns.gaps.count {
                let gap = columns.gaps[index]
                if columns.separator, gap >= 1 { rules.append(rect.maxX + gap / 2) }
                x += width + gap
            }
        }
        if band.length > 0 {
            let height = start + band.length < limit ? area.height : min(area.height, band.usedHeight)
            band.separators = rules.map { CGRect(x: $0 - 0.25, y: area.maxY - height, width: 0.5, height: height) }
        }
        return band
    }

    private func column(start: Int, limit: Int, area: CGRect, makeFrame: MakeFrame) -> Body {
        var body = Body()
        var rect = area
        var cursor = start
        var low = 0, high = stops.count
        while low < high {
            let mid = (low + high) / 2
            if stops[mid] <= start { low = mid + 1 } else { high = mid }
        }
        while cursor < limit && rect.height > 0 {
            while low < stops.count && stops[low] <= cursor { low += 1 }
            let next = low < stops.count ? min(stops[low], limit) : limit
            if let row = section.rows[cursor], NSMaxRange(row.range) == next, section.images[cursor] == nil {
                var available = rect
                var repeated = Body()
                if cursor == start, !row.header, let titles = headers[row.table] {
                    for title in titles {
                        guard let height = place(title, in: available, body: &repeated) else {
                            repeated = Body()
                            available = rect
                            break
                        }
                        available.size.height -= height
                    }
                }
                if let height = place(row, in: available, body: &repeated, allowSplit: cursor == start) {
                    body.append(repeated)
                    if body.carry != nil { break }
                    rect.size.height = available.height - height
                    cursor = next
                    continue
                }
                if cursor > start { break }
                if available != rect, let height = place(row, in: rect, body: &body, allowSplit: true) {
                    if body.carry != nil { break }
                    rect.size.height -= height
                    cursor = next
                    continue
                }
            }
            var path = CGPath(rect: rect, transform: nil)
            var bottom = rect.maxY
            var images: [(CGImage, CGRect)] = []
            if let pictures = section.images[cursor] {
                // Stack intersecting anchors in reading order. A common scale preserves
                // the aspect ratio and leaves room for at least one body line.
                let total = pictures.reduce(CGFloat.zero) {
                    $0 + $1.fitted.height + $1.distances.top + $1.distances.bottom
                }
                let budget = max(1, area.height * 0.72)
                let scale = min(1, budget / max(1, total))
                if cursor > start && rect.height < total * scale + 28 { break }
                let shape = CGMutablePath()
                func add(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
                    if width > 0 && height > 0 {
                        shape.addRect(CGRect(x: x, y: y, width: width, height: height))
                    }
                }
                var slack = max(0, min(budget, rect.height - 28) - total * scale)
                for picture in pictures {
                    let factor = min(scale, rect.width / picture.fitted.width)
                    let w = picture.fitted.width * factor, h = picture.fitted.height * factor
                    let space = rect.width - w
                    let baseX = picture.horizontalBase == "page" ? 0 :
                        picture.horizontalBase == "margin" ? marginX : rect.minX
                    let x = picture.offset.map { baseX - rect.minX + $0 } ??
                        (picture.alignment == "right" ? space : picture.alignment == "center" ? space / 2 : 0)
                    let baseY = picture.verticalBase == "page" ? section.page.maxY :
                        picture.verticalBase == "margin" ? section.textArea.maxY : rect.maxY
                    let shift = min(slack, max(0, bottom - baseY + picture.verticalOffset))
                    slack -= shift
                    add(rect.minX, bottom - shift, rect.width, shift)
                    bottom -= shift
                    let d = picture.distances
                    let box = CGRect(x: rect.minX + min(space, max(0, x)), y: bottom - d.top * scale - h, width: w, height: h)
                    images.append((picture.image, box))
                    let edge = box.minY - d.bottom * scale
                    if picture.wrap {
                        let left = box.minX - rect.minX - d.left
                        let right = rect.maxX - box.maxX - d.right
                        let side = picture.wrapSide
                        if left >= 48 && side != "right" && (side != "largest" || left >= right) {
                            add(rect.minX, edge, left, bottom - edge)
                        }
                        if right >= 48 && side != "left" && (side != "largest" || right > left) {
                            add(box.maxX + d.right, edge, right, bottom - edge)
                        }
                    }
                    bottom = edge
                }
                add(rect.minX, rect.minY, rect.width, bottom - rect.minY)
                path = shape
            }
            var frame = makeFrame(cursor, next, path)
            if CTFrameGetVisibleStringRange(frame).length == 0, !images.isEmpty, cursor == start {
                // Guarantee forward progress on very small pages with large type.
                images.removeAll()
                bottom = rect.maxY
                frame = makeFrame(cursor, next, CGPath(rect: rect, transform: nil))
            }
            var used = CTFrameGetVisibleStringRange(frame).length
            if cursor + used == next, next < limit, used > 0, let row = section.rows[next],
               text.attribute(.wordKeepNext, at: next - 1, effectiveRange: nil) as? Bool == true,
               let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty {
                // Headings and tables live in separate frames. Move the heading
                // with the table if even its first row won't fit in this column.
                var origin = CGPoint.zero
                CTFrameGetLineOrigins(frame, CFRange(location: lines.count - 1, length: 1), &origin)
                let style = text.attribute(.paragraphStyle, at: next - 1, effectiveRange: nil) as? NSParagraphStyle
                var available = rect
                available.size.height = max(0, min(origin.y - (style?.paragraphSpacing ?? 0) - 5, bottom - rect.minY))
                var check = Body()
                if place(row, in: available, body: &check) == nil {
                    let plain = text.string as NSString
                    var boundary = next
                    while boundary > cursor, text.attribute(.wordKeepNext, at: boundary - 1, effectiveRange: nil) as? Bool == true {
                        let previous = plain.paragraphRange(for: NSRange(location: boundary - 1, length: 0))
                        guard previous.location > cursor, previous.location < boundary else { break }
                        boundary = previous.location
                    }
                    if boundary < next {
                        frame = makeFrame(cursor, boundary, path)
                        used = CTFrameGetVisibleStringRange(frame).length
                    }
                }
            }
            guard used > 0 else { break }
            body.pictures += images.map { ($0.0, $0.1, cursor) }
            body.frames.append(frame)
            body.paragraphFrames.append(frame)
            cursor += used
            guard let lines = CTFrameGetLines(frame) as? [CTLine],
                  let last = lines.last else { break }
            var origin = CGPoint.zero
            CTFrameGetLineOrigins(frame, CFRange(location: lines.count - 1, length: 1), &origin)
            var descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(last, nil, &descent, &leading)
            let style = text.attribute(.paragraphStyle, at: cursor - 1, effectiveRange: nil) as? NSParagraphStyle
            let y = CTFrameGetPath(frame).boundingBox.minY + origin.y - descent - max(0, leading) - (style?.paragraphSpacing ?? 0)
            rect.size.height = max(0, min(bottom, y) - rect.minY)
            if cursor < next { break }
        }
        body.usedHeight = area.height - rect.height
        body.length = cursor - start
        return body
    }
}
