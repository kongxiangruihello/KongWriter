import AppKit

/// Structural edits are applied to a private XML copy. The caller also checks the
/// reconstructed UTF-16 text and notes before installing it in the editor.
@MainActor
enum WordParagraphEdit {
    private static var unsupported: WordTransferError {
        .incompatible("所选范围包含分节、域、脚注或复杂对象。已保留原文，请缩小选区。")
    }

    static func apply(_ edit: WordTextReplacement, to xml: XMLDocument, text: String,
                      noteIDs: [Int: Int], styled: NSAttributedString? = nil) throws {
        let ns = text as NSString
        let range = edit.range
        guard range.location >= 0, range.location <= ns.length, range.length >= 0,
              range.length <= ns.length - range.location,
              let body = DocxTransfer.wordChildren(xml.rootElement(), named: "body").first else { throw unsupported }
        let paragraphs = try body.nodes(forXPath: ".//*[local-name()='p']").compactMap { $0 as? XMLElement }
            .filter { $0.uri == DocxTransfer.wordNamespace && WordPreviewDocument.isVisible($0, in: body) }
        let before = ns.substring(to: range.location)
        let removed = ns.substring(with: range)
        let first = before.utf8.filter { $0 == 10 }.count
        let last = first + removed.utf8.filter { $0 == 10 }.count
        guard paragraphs.indices.contains(last), let parent = paragraphs[first].parent as? XMLElement,
              parent.localName == "body" || parent.localName == "tc" else { throw unsupported }
        let originals = Array(paragraphs[first...last])
        let slots = DocxTransfer.elements(parent)
        guard let base = slots.firstIndex(where: { $0 === originals[0] }) else { throw unsupported }
        var cursor = before.utf16.count - (before.components(separatedBy: "\n").last ?? "").utf16.count
        var left: [XMLElement] = [], right: [XMLElement] = []
        var typing: XMLElement?
        func node(_ name: String) -> XMLElement {
            XMLElement(name: "w:" + name, uri: DocxTransfer.wordNamespace)
        }
        func copy(_ element: XMLElement) throws -> XMLElement {
            guard let clone = element.copy() as? XMLElement else { throw unsupported }
            return clone
        }
        func run(_ value: String, style: XMLElement?) throws -> XMLElement {
            let r = node("r")
            if let style { r.addChild(try copy(style)) }
            let t = node("t")
            r.addChild(t)
            try WordOriginalFile.write(value, to: t)
            return r
        }
        for (index, p) in originals.enumerated() {
            guard slots.indices.contains(base + index), slots[base + index] === p,
                  (try p.nodes(forXPath: ".//*[local-name()='sectPr' or local-name()='pPrChange']")).isEmpty
            else { throw unsupported }
            if index > 0 { cursor += 1 }
            for r in DocxTransfer.elements(p) {
                guard r.uri == DocxTransfer.wordNamespace else { throw unsupported }
                if r.localName == "pPr" { continue }
                if WordStructure.tagged(r, WordStructure.prefixTag) {
                    let label = try r.nodes(forXPath: ".//*[local-name()='t']").compactMap { $0.stringValue }.joined()
                    guard index == 0, range.location >= cursor + label.utf16.count else { throw unsupported }
                    cursor += label.utf16.count
                    left.append(try copy(r))
                    continue
                }
                guard r.localName == "r" else { throw unsupported }
                let props = DocxTransfer.wordChildren(r, named: "rPr").first
                for item in DocxTransfer.elements(r) {
                    guard item.uri == DocxTransfer.wordNamespace else { throw unsupported }
                    let value: String
                    var marker = false
                    switch item.localName {
                    case "rPr": continue
                    case "t": value = item.stringValue ?? ""
                    case "br", "cr":
                        guard DocxTransfer.attribute("type", of: item) == nil else { throw unsupported }
                        value = "\u{2028}"
                    case "tab": value = "\t"
                    case "footnoteReference":
                        guard let raw = DocxTransfer.attribute("id", of: item), let id = Int(raw),
                              let number = noteIDs.first(where: { $0.value == id })?.key else { throw unsupported }
                        value = String(number)
                        marker = true
                    default: throw unsupported
                    }
                    let length = value.utf16.count
                    let a = min(length, max(0, range.location - cursor))
                    let b = min(length, max(0, NSMaxRange(range) - cursor))
                    if marker {
                        guard a == b, a == 0 || a == length else { throw unsupported }
                        let ref = node("r")
                        if let props { ref.addChild(try copy(props)) }
                        ref.addChild(try copy(item))
                        if a == length { left.append(ref) } else { right.append(ref) }
                    } else {
                        if cursor <= range.location { typing = props }
                        if a > 0 { left.append(try run((value as NSString).substring(to: a), style: props)) }
                        if b < length { right.append(try run((value as NSString).substring(from: b), style: props)) }
                    }
                    cursor += length
                }
            }
        }
        let lines = edit.value.components(separatedBy: "\n")
        let position = originals[0].index
        var offset = 0
        for (i, line) in lines.enumerated() {
            let paragraph = i == 0 ? try copy(originals[0]) : node("p")
            if i == 0 {
                for child in DocxTransfer.elements(paragraph) where child.localName != "pPr" { child.detach() }
                for run in left { paragraph.addChild(run) }
            } else if let props = DocxTransfer.wordChildren(originals[0], named: "pPr").first {
                let style = try copy(props)
                for flag in DocxTransfer.wordChildren(style, named: "pageBreakBefore") { flag.detach() }
                if WordStructure.level(originals[0]) > 0, right.isEmpty {
                    for name in ["pStyle", "outlineLvl", "keepNext", "keepLines"] {
                        for item in DocxTransfer.wordChildren(style, named: name) { item.detach() }
                    }
                }
                paragraph.addChild(style)
            }
            if let styled {
                let end = offset + line.utf16.count
                while offset < end {
                    var span = NSRange()
                    let attributes = styled.attributes(at: offset, effectiveRange: &span)
                    let stop = min(end, NSMaxRange(span))
                    guard stop > offset, attributes[.attachment] == nil, attributes[.link] == nil,
                          attributes[.wordPreviewFootnote] == nil else { throw unsupported }
                    let part = (styled.string as NSString).substring(with: NSRange(location: offset, length: stop - offset))
                    let element = try run(part, style: typing)
                    if let paint = WordBrush.paint(attributes) { try paint.apply(to: element) }
                    paragraph.addChild(element)
                    offset = stop
                }
                offset += 1
            } else if !line.isEmpty { paragraph.addChild(try run(line, style: typing)) }
            if i == lines.count - 1 { for run in right { paragraph.addChild(run) } }
            if DocxTransfer.wordChildren(paragraph, named: "r").isEmpty {
                paragraph.addChild(try run("", style: typing))
            }
            parent.insertChild(paragraph, at: position + i)
        }
        for original in originals { original.detach() }
    }
}
