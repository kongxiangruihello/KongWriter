import AppKit

extension NSAttributedString.Key {
    static let wordWidowControl = NSAttributedString.Key("KongWriter.WordWidowControl")
    static let wordPreviewKeepLines = NSAttributedString.Key("KongWriter.WordPreviewKeepLines")
    static let wordPreviewFootnote = NSAttributedString.Key("KongWriter.WordPreviewFootnote")
    static let wordPreviewBottomBorder = NSAttributedString.Key("KongWriter.WordPreviewBottomBorder")
}

struct WordPreviewBorder {
    let width: CGFloat
    let distance: CGFloat
    let color: NSColor
}

struct WordPreviewDocument {
    struct Section {
        let text: NSAttributedString
        let page: CGRect
        let textArea: CGRect
        let breaks: [Int]
        let header: String
        let footer: String
        let headerSize: CGFloat
        let footerSize: CGFloat
        let headerDistance: CGFloat
        let footerDistance: CGFloat
        let firstPage: Int?
    }

    let sections: [Section]
    let notes: [Int: NSAttributedString]
    let footnoteIDs: [Int: Int]
    let editableSpans: [WordEditableSpan]

    @MainActor
    init(body: XMLElement, styles: XMLElement?, theme: XMLElement?, settings: XMLElement?,
         footnotes: XMLElement?, endnotes: XMLElement?, recordEdits: Bool,
         runningPart: (String, String) -> XMLElement?) {
        let formatter = WordPreviewStyles(styles: styles, theme: theme, settings: settings)
        var sections: [Section] = []
        var source = NSMutableAttributedString(string: "")
        var sectionOffset = 0
        var fieldDepth = 0
        var spans: [WordEditableSpan] = []
        var breaks: [Int] = []
        var orderedNotes: [Int: NSAttributedString] = [:]
        var noteParts: [Int: XMLElement] = [:]
        for note in DocxTransfer.wordChildren(footnotes, named: "footnote") {
            let type = DocxTransfer.attribute("type", of: note) ?? "normal"
            if type == "normal", let raw = DocxTransfer.attribute("id", of: note), let id = Int(raw) { noteParts[id] = note }
        }
        var footnoteNumbers: [Int: Int] = [:]
        var endnoteNumbers: [Int: Int] = [:]
        var header = ""
        var footer = ""
        var headerSize: CGFloat = 10
        var footerSize: CGFloat = 10

        func finishSection(_ properties: XMLElement?) {
            let size = DocxTransfer.wordChildren(properties, named: "pgSz").first
            let margin = DocxTransfer.wordChildren(properties, named: "pgMar").first
            func points(_ name: String, in element: XMLElement?, default fallback: CGFloat) -> CGFloat {
                guard let element, let raw = DocxTransfer.attribute(name, of: element),
                      let value = Int(raw), (0...57600).contains(value) else { return fallback }
                return CGFloat(value) / 20
            }
            let width = max(144, points("w", in: size, default: 612))
            let height = max(144, points("h", in: size, default: 792))
            let left = min(width / 3, points("left", in: margin, default: 72) + points("gutter", in: margin, default: 0))
            let right = min(width / 3, points("right", in: margin, default: 72))
            let top = min(height / 3, points("top", in: margin, default: 72))
            let bottom = min(height / 3, points("bottom", in: margin, default: 72))
            for kind in ["header", "footer"] {
                let reference = DocxTransfer.wordChildren(properties, named: kind + "Reference")
                    .first { DocxTransfer.attribute("type", of: $0) == "default" }
                guard let id = reference?.attribute(forLocalName: "id", uri: DocxTransfer.officeRelationships)?.stringValue,
                      let part = runningPart(kind, id) else { continue }
                let label = Self.runningText(part)
                let paragraph = DocxTransfer.wordChildren(part, named: "p").first
                let format = formatter.paragraph(DocxTransfer.wordChildren(paragraph, named: "pPr").first)
                let run = DocxTransfer.wordChildren(paragraph, named: "r").first
                let size = formatter.run(DocxTransfer.wordChildren(run, named: "rPr").first, in: format).size
                if kind == "header" {
                    header = label
                    headerSize = size
                } else {
                    footer = label
                    footerSize = size
                }
            }
            let pageNumber = DocxTransfer.wordChildren(properties, named: "pgNumType").first
                .flatMap { DocxTransfer.attribute("start", of: $0) }.flatMap(Int.init)
                .flatMap { (0...1_000_000).contains($0) ? $0 : nil }
            sections.append(Section(
                text: NSAttributedString(attributedString: source),
                page: CGRect(x: 0, y: 0, width: width, height: height),
                textArea: CGRect(x: left, y: bottom, width: width - left - right, height: height - top - bottom),
                breaks: breaks, header: header, footer: footer, headerSize: headerSize, footerSize: footerSize,
                headerDistance: points("header", in: margin, default: 36),
                footerDistance: points("footer", in: margin, default: 36), firstPage: pageNumber
            ))
            sectionOffset += source.length
            source = NSMutableAttributedString(string: "")
            breaks = []
        }

        func appendBreak() {
            if breaks.last != source.length { breaks.append(source.length) }
        }

        func appendParagraph(_ paragraph: XMLElement, to target: NSMutableAttributedString,
                             noteNumber: Int? = nil, editable: Bool = false) {
            let paragraphProperties = DocxTransfer.wordChildren(paragraph, named: "pPr").first
            let format = formatter.paragraph(paragraphProperties)
            let start = target.length
            if noteNumber == nil && format.pageBreakBefore { appendBreak() }
            let runs = (try? paragraph.nodes(forXPath: ".//*[local-name()='r']"))?.compactMap { $0 as? XMLElement } ?? []
            for run in runs where run.uri == DocxTransfer.wordNamespace && Self.isVisible(run, in: paragraph) {
                let properties = DocxTransfer.wordChildren(run, named: "rPr").first
                let style = formatter.run(properties, in: format)
                for child in DocxTransfer.elements(run) where child.uri == DocxTransfer.wordNamespace {
                    switch child.localName {
                    case "t":
                        let value = child.stringValue ?? ""
                        if editable, fieldDepth == 0, run.parent === paragraph, !value.isEmpty,
                           let span = WordEditableSpan(node: child, offset: sectionOffset + target.length, text: value) {
                            spans.append(span)
                        }
                        formatter.append(value, style: style, to: target)
                    case "fldChar":
                        if editable {
                            switch DocxTransfer.attribute("fldCharType", of: child) {
                            case "begin": fieldDepth += 1
                            case "end": fieldDepth = max(0, fieldDepth - 1)
                            default: break
                            }
                        }
                    case "tab": formatter.append("\t", style: style, to: target)
                    case "noBreakHyphen": formatter.append("\u{2011}", style: style, to: target)
                    case "softHyphen": formatter.append("\u{00AD}", style: style, to: target)
                    case "br" where DocxTransfer.attribute("type", of: child) == "page":
                        if noteNumber == nil { appendBreak() }
                    case "br", "cr":
                        formatter.append("\u{2028}", style: style, to: target)
                    case "footnoteRef":
                        if let noteNumber { formatter.append(String(noteNumber), style: style, to: target, footnote: noteNumber) }
                    case "footnoteReference", "endnoteReference":
                        guard noteNumber == nil, let raw = DocxTransfer.attribute("id", of: child), let id = Int(raw) else { continue }
                        if child.localName == "footnoteReference", let note = noteParts[id] {
                            let number = footnoteNumbers[id] ?? (orderedNotes.count + 1)
                            if footnoteNumbers.updateValue(number, forKey: id) == nil {
                                let content = NSMutableAttributedString(string: "")
                                for paragraph in DocxTransfer.wordChildren(note, named: "p") {
                                    appendParagraph(paragraph, to: content, noteNumber: number)
                                }
                                orderedNotes[number] = content
                            }
                            formatter.append(String(number), style: style, to: target, footnote: number)
                        } else if child.localName == "endnoteReference" {
                            let number = endnoteNumbers[id] ?? (endnoteNumbers.count + 1)
                            endnoteNumbers[id] = number
                            formatter.append(String(number), style: style, to: target, superscript: true)
                        }
                    default: break
                    }
                }
            }
            if editable, fieldDepth == 0, start == target.length {
                let emptyText = DocxTransfer.wordChildren(paragraph, named: "r").lazy
                    .flatMap { DocxTransfer.wordChildren($0, named: "t") }.first
                let emptyParagraph = DocxTransfer.elements(paragraph).allSatisfy { $0.localName == "pPr" }
                if let anchor = emptyText ?? (emptyParagraph ? paragraph : nil),
                   let span = WordEditableSpan(node: anchor, offset: sectionOffset + start, text: "") {
                    spans.append(span)
                }
            }
            formatter.append("\n", style: formatter.run(nil, in: format), to: target)
        }

        let paragraphs = (try? body.nodes(forXPath: ".//*[local-name()='p']"))?.compactMap { $0 as? XMLElement } ?? []
        for paragraph in paragraphs where paragraph.uri == DocxTransfer.wordNamespace && Self.isVisible(paragraph, in: body) {
            appendParagraph(paragraph, to: source, editable: recordEdits)
            let properties = DocxTransfer.wordChildren(paragraph, named: "pPr").first
            if let section = DocxTransfer.wordChildren(properties, named: "sectPr").first {
                finishSection(section)
            }
        }
        if !endnoteNumbers.isEmpty {
            let numbered = DocxTransfer.wordChildren(endnotes, named: "endnote").compactMap { entry -> (Int, XMLElement)? in
                guard let raw = DocxTransfer.attribute("id", of: entry), let id = Int(raw),
                      let number = endnoteNumbers[id] else { return nil }
                return (number, entry)
            }.sorted { $0.0 < $1.0 }
            if !numbered.isEmpty {
                appendBreak()
                let style = formatter.run(nil, in: formatter.paragraph(nil))
                formatter.append("尾注\n", style: style, to: source)
                for (number, entry) in numbered {
                    formatter.append("\(number) ", style: style, to: source)
                    for paragraph in DocxTransfer.wordChildren(entry, named: "p") {
                        appendParagraph(paragraph, to: source)
                    }
                }
            }
        }
        if source.length > 0 || sections.isEmpty {
            finishSection(DocxTransfer.wordChildren(body, named: "sectPr").first)
        }
        self.sections = sections
        notes = orderedNotes
        footnoteIDs = Dictionary(uniqueKeysWithValues: footnoteNumbers.map { ($0.value, $0.key) })
        editableSpans = spans
    }

    @MainActor
    static func isVisible(_ node: XMLElement, in root: XMLElement) -> Bool {
        var item = node.parent
        while let ancestor = item, ancestor !== root {
            if ancestor.uri == DocxTransfer.wordNamespace,
               ["del", "moveFrom", "drawing", "pict"].contains(ancestor.localName ?? "") { return false }
            item = ancestor.parent
        }
        return item === root
    }

    static let pageToken = "\u{FFFC}"

    @MainActor
    private static func runningText(_ root: XMLElement) -> String {
        // Read the stored display text in fields, replacing PAGE with a token for pagination.
        let nodes = (try? root.nodes(forXPath: ".//*[local-name()='t' or local-name()='instrText' or local-name()='fldChar']")) ?? []
        var fields: [(instruction: String, paginate: Bool)] = []
        var text = ""
        for case let element as XMLElement in nodes where element.uri == DocxTransfer.wordNamespace {
            switch element.localName {
            case "fldChar":
                switch DocxTransfer.attribute("fldCharType", of: element) {
                case "begin": fields.append(("", false))
                case "separate":
                    if let last = fields.indices.last,
                       fields[last].instruction.split(whereSeparator: \.isWhitespace).first?.uppercased() == "PAGE" {
                        fields[last].paginate = true
                        if !fields.dropLast().contains(where: \.paginate) { text += pageToken }
                    }
                case "end": if !fields.isEmpty { fields.removeLast() }
                default: break
                }
            case "instrText":
                if let last = fields.indices.last { fields[last].instruction += element.stringValue ?? "" }
            case "t":
                if fields.contains(where: \.paginate) { continue }
                if let simple = element.parent?.parent as? XMLElement, simple.localName == "fldSimple",
                   DocxTransfer.attribute("instr", of: simple)?.split(whereSeparator: \.isWhitespace).first?.uppercased() == "PAGE" {
                    if !text.hasSuffix(pageToken) { text += pageToken }
                } else {
                    text += element.stringValue ?? ""
                }
            default: break
            }
        }
        return text
    }
}
