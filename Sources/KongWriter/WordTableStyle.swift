import AppKit
import CoreText

struct WordRule {
    let color: NSColor
    let width: CGFloat
    let kind: String

    @MainActor
    init(_ node: XMLElement?) {
        func value(_ name: String) -> String? { node.flatMap { DocxTransfer.attribute(name, of: $0) } }
        color = DocxTransfer.rgb(value("color")) ?? (node == nil ? .gray : .black)
        width = min(12, max(0.25, CGFloat(Int(value("sz") ?? "") ?? 4) / 8))
        kind = value("val") ?? "single"
    }

    func stroke(_ a: CGPoint, _ b: CGPoint, in context: CGContext) {
        guard !["nil", "none"].contains(kind) else { return }
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(kind == "double" ? width / 2 : width)
        switch kind {
        case "dashed", "dashSmallGap": context.setLineDash(phase: 0, lengths: [4 * width, 2 * width])
        case "dotted": context.setLineDash(phase: 0, lengths: [width, 2 * width])
        case "dotDash": context.setLineDash(phase: 0, lengths: [width, 2 * width, 4 * width, 2 * width])
        default: break
        }
        for delta in kind == "double" ? [-width * 0.65, width * 0.65] : [0] {
            let dx = a.x == b.x ? delta : 0
            let dy = a.y == b.y ? delta : 0
            context.move(to: CGPoint(x: a.x + dx, y: a.y + dy))
            context.addLine(to: CGPoint(x: b.x + dx, y: b.y + dy))
            context.strokePath()
        }
        context.restoreGState()
    }
}

struct WordTableStyle {
    let width: CGFloat?
    let percent: Bool
    let alignment: String
    let indent: CGFloat
    let edges: [String: WordRule]
    let fill: NSColor?

    @MainActor
    static func rules(_ group: XMLElement?) -> [String: WordRule] {
        var result: [String: WordRule] = [:]
        for item in DocxTransfer.elements(group) {
            guard let name = item.localName else { continue }
            result[["start": "left", "end": "right"][name] ?? name] = WordRule(item)
        }
        return result
    }

    @MainActor
    init(_ table: XMLElement) {
        let props = DocxTransfer.wordChildren(table, named: "tblPr").first
        func value(_ name: String, _ key: String) -> String? {
            DocxTransfer.wordChildren(props, named: name).first.flatMap { DocxTransfer.attribute(key, of: $0) }
        }
        let type = value("tblW", "type") ?? "dxa"
        percent = type == "pct"
        let raw = Int(value("tblW", "w") ?? "") ?? 0
        width = raw > 0 && ["pct", "dxa"].contains(type) ? CGFloat(raw) / (type == "pct" ? 5000 : 20) : nil
        alignment = value("jc", "val") ?? "left"
        indent = max(0, CGFloat(Int(value("tblInd", "w") ?? "") ?? 0) / 20)
        edges = Self.rules(DocxTransfer.wordChildren(props, named: "tblBorders").first)
        fill = DocxTransfer.rgb(value("shd", "fill"))
    }

    func bounds(in area: CGRect) -> CGRect {
        let left = ["left", "start"].contains(alignment) ? min(indent, area.width / 2) : 0
        let available = area.width - left
        let w = min(available, max(16, width.map { percent ? $0 * area.width : $0 } ?? available))
        let shift = alignment == "center" ? (area.width - w) / 2 :
            ["right", "end"].contains(alignment) ? area.width - w : left
        return CGRect(x: area.minX + shift, y: area.minY, width: w, height: area.height)
    }
}

struct WordCellStyle {
    var fill: NSColor?
    var vertical: String
    var merge: String?
    var edges: [String: WordRule]
    let column: Int

    @MainActor
    init(_ props: XMLElement?, table: WordTableStyle, column: Int, last: Bool, firstRow: Bool, lastRow: Bool) {
        self.column = column
        func value(_ name: String, _ key: String = "val") -> String? {
            DocxTransfer.wordChildren(props, named: name).first.flatMap { DocxTransfer.attribute(key, of: $0) }
        }
        fill = DocxTransfer.rgb(value("shd", "fill")) ?? table.fill
        vertical = value("vAlign") ?? "top"
        merge = DocxTransfer.wordChildren(props, named: "vMerge").first.map { DocxTransfer.attribute("val", of: $0) ?? "continue" }
        var rules = WordTableStyle.rules(DocxTransfer.wordChildren(props, named: "tcBorders").first)
        for (side, source) in [("left", column == 0 ? "left" : "insideV"), ("right", last ? "right" : "insideV"),
                               ("top", firstRow ? "top" : "insideH"), ("bottom", lastRow ? "bottom" : "insideH")] {
            if rules[side] == nil { rules[side] = table.edges[source] ?? (table.edges.isEmpty ? WordRule(nil) : nil) }
        }
        edges = rules
    }
}

struct WordPaintCell {
    let table: ObjectIdentifier
    var style: WordCellStyle
    var rect: CGRect
    let frame: CTFrame?
    let contentHeight: CGFloat
    let sourceOffset: Int
    var openTop = false
    var openBottom = false

    @MainActor
    static func draw(_ cells: [Self], in context: CGContext, labels: [Int: String], builder: WordProofBuilder?) {
        var merged: [Self] = []
        var active: [Int: Int] = [:]
        for cell in cells {
            let column = cell.style.column
            if cell.style.merge == "continue", cell.frame == nil, let index = active[column],
               merged[index].table == cell.table, abs(merged[index].rect.minY - cell.rect.maxY) < 0.1,
               abs(merged[index].rect.minX - cell.rect.minX) < 0.1, abs(merged[index].rect.width - cell.rect.width) < 0.1 {
                merged[index].rect = merged[index].rect.union(cell.rect)
                merged[index].style.edges["bottom"] = cell.style.edges["bottom"]
                merged[index].openBottom = cell.openBottom
            } else {
                active[column] = cell.style.merge != nil ? merged.count : nil
                merged.append(cell)
            }
        }
        context.saveGState()
        for cell in merged {
            if let fill = cell.style.fill {
                context.setFillColor(fill.cgColor)
                context.fill(cell.rect)
            }
        }
        context.restoreGState()
        for cell in merged {
            let r = cell.rect
            let a = CGPoint(x: r.minX, y: r.maxY), b = CGPoint(x: r.maxX, y: r.maxY)
            let c = CGPoint(x: r.minX, y: r.minY), d = CGPoint(x: r.maxX, y: r.minY)
            let edges = cell.style.edges
            if !cell.openTop { edges["top"]?.stroke(a, b, in: context) }
            if !cell.openBottom { edges["bottom"]?.stroke(c, d, in: context) }
            edges["left"]?.stroke(a, c, in: context)
            edges["right"]?.stroke(b, d, in: context)
            if let frame = cell.frame {
                let free = max(0, r.height - cell.contentHeight - 8)
                let dy = cell.style.vertical == "center" ? free / 2 : cell.style.vertical == "bottom" ? free : 0
                context.saveGState()
                builder?.record(frame, offset: cell.sourceOffset, shift: dy)
                context.translateBy(x: 0, y: -dy)
                WordInline.draw(frame, in: context, labels: labels)
                context.restoreGState()
            }
        }
    }
}
