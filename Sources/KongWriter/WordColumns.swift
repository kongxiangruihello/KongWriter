import AppKit

struct WordFlowBreak {
    let offset: Int
    let column: Bool
    let paragraph: Bool
}

struct WordColumnBand {
    let start: Int
    let layout: WordColumns
}

/// Horizontal geometry is computed once per section. Both footnote passes
/// use identical widths, even if the available height changes.
struct WordColumns: Equatable {
    let widths: [CGFloat]
    let gaps: [CGFloat]
    let separator: Bool
    let uniform: Bool

    @MainActor
    init(_ node: XMLElement?, width: CGFloat) {
        func value(_ name: String) -> String? {
            node.flatMap { DocxTransfer.attribute(name, of: $0) }
        }
        func measure(_ element: XMLElement?, _ name: String) -> CGFloat? {
            guard let element, let raw = DocxTransfer.attribute(name, of: element),
                  let twips = Int(raw), (0...57600).contains(twips) else { return nil }
            return CGFloat(twips) / 20
        }
        let children = DocxTransfer.wordChildren(node, named: "col")
        let custom = ["0", "false", "off"].contains(value("equalWidth") ?? "1")
        let count = Int(value("num") ?? "") ?? (custom ? children.count : 1)
        let gap = measure(node, "space") ?? 36
        var spaces: [CGFloat] = []
        var sizes: [CGFloat] = []
        if (2...12).contains(count) {
            if custom, children.count == count {
                spaces = children.dropLast().map { measure($0, "space") ?? gap }
                let raw = children.compactMap { measure($0, "w") }
                let total = raw.reduce(0, +)
                if raw.count == count, total > 0 {
                    let scale = (width - spaces.reduce(0, +)) / total
                    sizes = raw.map { $0 * scale }
                }
            } else if !custom {
                spaces = Array(repeating: gap, count: count - 1)
                sizes = Array(repeating: (width - gap * CGFloat(count - 1)) / CGFloat(count), count: count)
            }
        }
        // Reject the whole definition if even one column cannot hold readable text.
        let valid = !sizes.isEmpty && sizes.allSatisfy { $0 >= 36 }
        widths = valid ? sizes : [width]
        gaps = valid ? spaces : []
        separator = valid && ["1", "on", "true"].contains(value("sep") ?? "")
        uniform = !custom
    }
}
