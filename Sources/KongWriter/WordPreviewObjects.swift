import AppKit
import ImageIO
import ZIPFoundation

/// Offsets always refer to the unmodified UTF-16 editor string.
struct WordTableRow {
    struct Cell {
        var range: NSRange
        let weight: CGFloat
        let style: WordCellStyle
    }
    let table: ObjectIdentifier
    let header: Bool
    let style: WordTableStyle
    let minHeight: CGFloat
    let cells: [Cell]
    let range: NSRange

    func shifted(by offset: Int) -> Self {
        func move(_ value: NSRange) -> NSRange { NSRange(location: value.location + offset, length: value.length) }
        return Self(table: table, header: header, style: style, minHeight: minHeight,
                    cells: cells.map { Cell(range: move($0.range), weight: $0.weight, style: $0.style) },
                    range: move(range))
    }
}

@MainActor
struct WordTableCollector {
    private var row: XMLElement?
    private var cell: XMLElement?
    private var cells: [WordTableRow.Cell] = []
    private var end: XMLElement?
    private var grid: [CGFloat] = []
    private var currentTable: XMLElement?
    private var column = 0
    private var header = false
    private var style: WordTableStyle?
    private var firstRow: XMLElement?
    private var lastRow: XMLElement?
    private var minHeight: CGFloat = 0

    mutating func collect(_ paragraph: XMLElement, range: NSRange) -> WordTableRow? {
        guard let tc = paragraph.parent as? XMLElement, tc.localName == "tc",
              let tr = tc.parent as? XMLElement, tr.localName == "tr",
              let tbl = tr.parent as? XMLElement, tbl.localName == "tbl", tbl.parent?.localName == "body" else { return nil }
        if currentTable !== tbl {
            currentTable = tbl
            style = WordTableStyle(tbl)
            let rows = DocxTransfer.wordChildren(tbl, named: "tr")
            firstRow = rows.first
            lastRow = rows.last
            let definition = DocxTransfer.wordChildren(tbl, named: "tblGrid").first
            grid = DocxTransfer.wordChildren(definition, named: "gridCol").map {
                CGFloat(min(57600, max(1, Int(DocxTransfer.attribute("w", of: $0) ?? "") ?? 1)))
            }
            header = true
        }
        if row !== tr {
            row = tr
            cells = []
            column = 0
            end = nil
            let props = DocxTransfer.wordChildren(tr, named: "trPr").first
            let height = DocxTransfer.wordChildren(props, named: "trHeight").first.flatMap { DocxTransfer.attribute("val", of: $0) }
            minHeight = min(2880, max(0, CGFloat(Int(height ?? "") ?? 0) / 20))
            let mark = DocxTransfer.wordChildren(props, named: "tblHeader").first
            header = header && mark.map { !["0", "false", "off"].contains(DocxTransfer.attribute("val", of: $0) ?? "1") } == true
            let members = DocxTransfer.wordChildren(tr, named: "tc")
            // Nested and wrapped structures stay in the lossless sequential text flow.
            guard members.count <= 64, members.allSatisfy({ member in
                DocxTransfer.elements(member).allSatisfy { ["tcPr", "p"].contains($0.localName ?? "") }
            }) else { return nil }
            end = DocxTransfer.wordChildren(members.last, named: "p").last
        }
        guard let end, let style else { return nil }
        if cell !== tc {
            cell = tc
            let props = DocxTransfer.wordChildren(tc, named: "tcPr").first
            let raw = DocxTransfer.wordChildren(props, named: "gridSpan").first.flatMap { DocxTransfer.attribute("val", of: $0) }
            let span = min(64, max(1, Int(raw ?? "") ?? 1))
            let weight = column + span <= grid.count ? grid[column..<(column + span)].reduce(0, +) : CGFloat(span)
            let paint = WordCellStyle(props, table: style, column: column, last: end.parent === tc,
                                       firstRow: firstRow === tr, lastRow: lastRow === tr)
            cells.append(.init(range: range, weight: weight, style: paint))
            column += span
        } else if !cells.isEmpty {
            cells[cells.count - 1].range.length += range.length
        }
        guard end === paragraph, let first = cells.first else { return nil }
        let extent = NSRange(location: first.range.location, length: NSMaxRange(range) - first.range.location)
        guard cells.reduce(0, { $0 + $1.range.length }) == extent.length else { return nil }
        return WordTableRow(table: ObjectIdentifier(tbl), header: header, style: style, minHeight: minHeight, cells: cells, range: extent)
    }
}

@MainActor
final class WordImageCache {
    private var loaded: [String: CGImage] = [:]
    private var tried = Set<String>()
    private var remaining = 48 * 1024 * 1024
    private var pixels = 16_000_000

    func image(_ path: String, archive: Archive, entry: Entry) -> CGImage? {
        if let cached = loaded[path] { return cached }
        guard tried.insert(path).inserted, entry.type == .file,
              entry.uncompressedSize <= UInt64(min(remaining, 16 * 1024 * 1024)), pixels > 0 else { return nil }
        remaining -= Int(entry.uncompressedSize)
        var bytes = Data()
        let crc = try? archive.extract(entry) { part in
            guard bytes.count + part.count <= Int(entry.uncompressedSize) else { throw WordTransferError.tooLarge }
            bytes.append(part)
        }
        guard crc == entry.checksum, bytes.count == Int(entry.uncompressedSize),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, ["public.png", "public.jpeg"].contains(type),
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = meta[kCGImagePropertyPixelWidth] as? Int, let h = meta[kCGImagePropertyPixelHeight] as? Int,
              (1...24000).contains(w), (1...24000).contains(h), w * h <= 60_000_000 else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(2048, Int(Double(pixels).squareRoot()))
        ]
        guard let result = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        pixels -= result.width * result.height
        loaded[path] = result
        return result
    }
}

struct WordPicture {
    let image: CGImage
    let size: CGSize
    let fitted: CGSize
    let alignment: String
    let offset: CGFloat?
    let wrap: Bool
    let inline: Bool
    let verticalOffset: CGFloat
    let horizontalBase: String
    let verticalBase: String
    let distances: NSEdgeInsets
    let wrapSide: String

    @MainActor
    init?(_ drawing: XMLElement, load: (String) -> CGImage?) {
        guard let box = DocxTransfer.elements(drawing).first(where: { ["anchor", "inline"].contains($0.localName ?? "") }),
              let blip = (try? box.nodes(forXPath: ".//*[local-name()='blip']"))?.first as? XMLElement,
              let id = blip.attribute(forLocalName: "embed", uri: DocxTransfer.officeRelationships)?.stringValue,
              let image = load(id) else { return nil }
        let crop = WordCrop((try? box.nodes(forXPath:".//*[local-name()='srcRect']"))?.first as? XMLElement)
        let rendered = crop.apply(image)
        self.image = rendered
        let parts = DocxTransfer.elements(box)
        let extent = parts.first { $0.localName == "extent" }
        func points(_ raw: String?) -> CGFloat? {
            guard let value = Int(raw ?? ""), (-100_000_000...100_000_000).contains(value) else { return nil }
            return CGFloat(value) / 12700
        }
        let w = max(1, points(extent?.attribute(forName: "cx")?.stringValue) ?? CGFloat(image.width))
        let h = max(1, points(extent?.attribute(forName: "cy")?.stringValue) ?? CGFloat(image.height))
        let ratio = CGFloat(rendered.width) / CGFloat(rendered.height)
        size = CGSize(width: w, height: h)
        fitted = CGSize(width: min(w, h * ratio), height: min(h, w / ratio))
        inline = box.localName == "inline"
        let position = parts.first { $0.localName == "positionH" }
        let horizontal = DocxTransfer.elements(position)
        let vertical = parts.first { $0.localName == "positionV" }
        horizontalBase = position?.attribute(forName: "relativeFrom")?.stringValue ?? "column"
        verticalBase = vertical?.attribute(forName: "relativeFrom")?.stringValue ?? "paragraph"
        verticalOffset = points(DocxTransfer.elements(vertical).first { $0.localName == "posOffset" }?.stringValue) ?? 0
        alignment = horizontal.first { $0.localName == "align" }?.stringValue ?? "left"
        offset = points(horizontal.first { $0.localName == "posOffset" }?.stringValue)
        wrap = box.localName == "anchor" && parts.contains { ["wrapSquare", "wrapTight", "wrapThrough"].contains($0.localName ?? "") }
        let wrapping = parts.first { $0.localName?.hasPrefix("wrap") == true }
        wrapSide = wrapping?.attribute(forName: "wrapText")?.stringValue ?? "bothSides"
        func distance(_ key: String, _ fallback: CGFloat) -> CGFloat {
            let value = wrapping?.attribute(forName: key)?.stringValue ?? box.attribute(forName: key)?.stringValue
            return max(0, min(144, points(value) ?? fallback))
        }
        distances = NSEdgeInsets(top: distance("distT", 0), left: distance("distL", 3),
                                 bottom: distance("distB", 4), right: distance("distR", 3))
    }
}
