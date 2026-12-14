import AppKit
import CoreText

/// Builds a page twice when necessary (before and after reserving footnotes).
/// Neither pass mutates the source or consumes a break.
@MainActor
final class WordPageFlow {
    struct Body {
        var length = 0
        var frames: [CTFrame] = []
        var borders: [CGRect] = []
        var pictures: [(CGImage, CGRect)] = []
        var paragraphFrames: [CTFrame] = []
        var separators: [CGRect] = []
        var usedHeight: CGFloat = 0
        var consumedBreaks = 0
        var endsPage = false

        mutating func append(_ other: Body) {
            length += other.length
            frames += other.frames
            borders += other.borders
            pictures += other.pictures
            paragraphFrames += other.paragraphFrames
            separators += other.separators
            consumedBreaks += other.consumedBreaks
        }

        func draw(in context: CGContext) {
            for (image, rect) in pictures { context.draw(image, in: rect) }
            context.saveGState()
            context.setStrokeColor(NSColor.gray.cgColor)
            context.setLineWidth(0.5)
            for rect in borders { context.stroke(rect) }
            context.setFillColor(NSColor.darkGray.cgColor)
            for rect in separators { context.fill(rect) }
            context.restoreGState()
            for frame in frames {
                context.textMatrix = .identity
                CTFrameDraw(frame, context)
            }
        }
    }

    private let section: WordPreviewDocument.Section
    private let text: NSAttributedString
    private let stops: [Int]
    private var headers: [ObjectIdentifier: [WordTableRow]] = [:]
    private var heights: [Int: [CGFloat: CGFloat]] = [:]

    init(_ section: WordPreviewDocument.Section, text: NSAttributedString) {
        self.section = section
        self.text = text
        stops = Set(section.rows.keys).union(section.images.keys).sorted()
        for key in section.rows.keys.sorted() {
            if let row = section.rows[key], row.header { headers[row.table, default: []].append(row) }
        }
    }

    // Row layout is all-or-nothing. For an oversized row the caller reflows
    // the original paragraphs across pages instead of clipping cell text.
    private func place(_ row: WordTableRow, in area: CGRect, body: inout Body) -> CGFloat? {
        guard area.height > 8 else { return nil }
        let total = row.cells.reduce(CGFloat.zero) { $0 + $1.weight }
        var cells: [(CTFramesetter, CGFloat, Int)] = []
        var height = heights[row.range.location]?[area.width] ?? 0
        for cell in row.cells {
            let width = area.width * cell.weight / total
            guard width >= 16 else { return nil }
            let range = NSRange(location: cell.range.location, length: cell.range.length - 1)
            let content = text.attributedSubstring(from: range)
            let setter = CTFramesetterCreateWithAttributedString(content)
            cells.append((setter, width, content.length))
            if heights[row.range.location]?[area.width] == nil {
                let size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                    CGSize(width: width - 8, height: section.textArea.height + 10), nil)
                height = max(height, ceil(size.height) + 8, 20)
            }
        }
        heights[row.range.location, default: [:]][area.width] = height
        guard height <= area.height else { return nil }
        var x = area.minX
        var frames: [CTFrame] = []
        var borders: [CGRect] = []
        for (setter, width, count) in cells {
            let rect = CGRect(x: x, y: area.maxY - height, width: width, height: height)
            if count > 0 {
                let path = CGPath(rect: rect.insetBy(dx: 4, dy: 3), transform: nil)
                let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
                guard CTFrameGetVisibleStringRange(frame).length == count else { return nil }
                frames.append(frame)
            }
            borders.append(rect)
            x += width
        }
        body.frames += frames
        body.borders += borders
        return height
    }

    typealias MakeFrame = (Int, Int, CGPath) -> CTFrame

    func page(start: Int, breakIndex: Int, area: CGRect, makeFrame: MakeFrame) -> Body {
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
                if let height = place(row, in: available, body: &repeated) {
                    body.frames += repeated.frames
                    body.borders += repeated.borders
                    rect.size.height = available.height - height
                    cursor = next
                    continue
                }
                if cursor > start { break }
                if available != rect, let height = place(row, in: rect, body: &body) {
                    rect.size.height -= height
                    cursor = next
                    continue
                }
            }
            var path = CGPath(rect: rect, transform: nil)
            var bottom = rect.maxY
            var images: [(CGImage, CGRect)] = []
            if let pictures = section.images[cursor] {
                let total = pictures.reduce(CGFloat.zero) { $0 + $1.size.height + 4 }
                let budget = max(1, area.height * 0.75)
                let scale = min(1, budget / total)
                if cursor > start && rect.height < total * scale + 28 { break }
                for picture in pictures {
                    let factor = min(scale, rect.width / picture.size.width)
                    let w = picture.size.width * factor, h = picture.size.height * factor
                    let space = rect.width - w
                    let x = picture.offset ?? (picture.alignment == "right" ? space : picture.alignment == "center" ? space / 2 : 0)
                    let box = CGRect(x: rect.minX + min(space, max(0, x)), y: bottom - h, width: w, height: h)
                    images.append((picture.image, box))
                    bottom = box.minY - 4 * scale
                }
                let box = images[0].1
                let gap = pictures[0].gap
                let left = box.minX - rect.minX, right = rect.maxX - box.maxX
                var side = CGRect(x: rect.minX, y: bottom, width: rect.width, height: rect.maxY - bottom)
                if pictures.count == 1, pictures[0].wrap, max(left, right) - gap >= 60 {
                    side.size.width = max(left, right) - gap
                    if right >= left { side.origin.x = box.maxX + gap }
                } else {
                    side.size.width = 0
                }
                let shape = CGMutablePath()
                shape.addRect(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: bottom - rect.minY))
                if side.width > 0 { shape.addRect(side) }
                path = shape
            }
            var frame = makeFrame(cursor, next, path)
            if CTFrameGetVisibleStringRange(frame).length == 0, !images.isEmpty, cursor == start {
                // Guarantee forward progress on very small pages with large type.
                images.removeAll()
                bottom = rect.maxY
                frame = makeFrame(cursor, next, CGPath(rect: rect, transform: nil))
            }
            let used = CTFrameGetVisibleStringRange(frame).length
            guard used > 0 else { break }
            body.pictures += images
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
