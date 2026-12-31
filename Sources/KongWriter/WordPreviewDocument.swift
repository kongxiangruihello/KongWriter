import AppKit

extension NSAttributedString.Key {
    static let wordReviewInsertion = NSAttributedString.Key("KongWriter.ReviewInsertion")
    static let wordInlineImage = NSAttributedString.Key("KongWriter.WordInlineImage")
    static let wordKeepNext = NSAttributedString.Key("KongWriter.WordKeepNext")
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

        // The PDF has inline image placeholders. Editable spans and XML positions
        // use the same text-only projection as previous releases.
        @MainActor
        func appendEditorText(to storage: NSMutableAttributedString, base: Int) {
            let text = NSMutableAttributedString(attributedString: self.text)
            typography(text, editorBase: base)
            var start = 0
            text.enumerateAttribute(.wordInlineImage, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                guard value != nil else { return }
                storage.append(text.attributedSubstring(from: NSRange(location: start, length: range.location - start)))
                start = NSMaxRange(range)
            }
            if start == 0 { storage.append(text) }
            else if start < text.length {
                storage.append(text.attributedSubstring(from: NSRange(location: start, length: text.length - start)))
            }
        }
        let page: CGRect
        let textArea: CGRect
        let mirror: Bool
        func area(on physicalPage: Int) -> CGRect {
            guard mirror, physicalPage.isMultiple(of:2) else { return textArea }
            return CGRect(x:page.width-textArea.maxX,y:textArea.minY,width:textArea.width,height:textArea.height)
        }
        let breaks: [WordFlowBreak]
        let bands: [WordColumnBand]
        let layoutRules: [WordLayoutRules]
        let sectionStarts: [Int]

        /// Count shared pages for both continuous sections. The page header
        /// belongs to the first section with text on that page.
        func sectionPageCounts(pageStarts: [Int]) -> [Int] {
            guard sectionStarts.count > 1 else { return Array(repeating: pageStarts.count, count: pageStarts.count) }
            var owners: [Int] = []
            var counts = Array(repeating: 0, count: sectionStarts.count)
            var current = 0
            for (index, start) in pageStarts.enumerated() {
                let end = index + 1 < pageStarts.count ? pageStarts[index + 1] : text.length
                while current + 1 < sectionStarts.count && sectionStarts[current + 1] <= start { current += 1 }
                owners.append(current)
                counts[current] += 1
                while current + 1 < sectionStarts.count && sectionStarts[current + 1] < end {
                    current += 1
                    counts[current] += 1
                }
            }
            return owners.map { counts[$0] }
        }
        let running: [String: Running]
        let specialFirst: Bool
        let evenOdd: Bool
        let start: String
        let numbering: String
        let rows: [Int: WordTableRow]
        let images: [Int: [WordPicture]]
        let headerDistance: CGFloat
        let footerDistance: CGFloat
        let firstPage: Int?
    }

    struct Running {
        let label: String
        let font: NSFont
        let alignment: NSTextAlignment
    }

    let sections: [Section]
    let notes: [Int: NSAttributedString]
    let footnoteIDs: [Int: Int]
    let editableSpans: [WordEditableSpan]
    let styleLibrary: [String: String]

    @MainActor
    init(body: XMLElement, paragraphs: [XMLElement], styles: XMLElement?, theme: XMLElement?, settings: XMLElement?,
         footnotes: XMLElement?, endnotes: XMLElement?, recordEdits: Bool,
         imagePart: (String) -> CGImage?, runningPart: (String, String) -> XMLElement?) {
        var library: [String: String] = [:]
        for node in DocxTransfer.wordChildren(styles, named: "style")
            where DocxTransfer.attribute("type", of: node) == "paragraph" {
            if let id = DocxTransfer.attribute("styleId", of: node) {
                library[id] = WordPreviewStyles.value("name", in: [node]) ?? id
            }
        }
        styleLibrary = library
        let formatter = WordPreviewStyles(styles: styles, theme: theme, settings: settings)
        var sections: [Section] = []
        var source = NSMutableAttributedString(string: "")
        var sectionOffset = 0
        var inlineCount = 0
        var fieldDepth = 0
        var spans: [WordEditableSpan] = []
        var breaks: [WordFlowBreak] = []
        var orderedNotes: [Int: NSAttributedString] = [:]
        var noteParts: [Int: XMLElement] = [:]
        for note in DocxTransfer.wordChildren(footnotes, named: "footnote") {
            let type = DocxTransfer.attribute("type", of: note) ?? "normal"
            if type == "normal", let raw = DocxTransfer.attribute("id", of: note), let id = Int(raw) { noteParts[id] = note }
        }
        var firstNoteID = 1
        var footnoteNumbers: [Int: Int] = [:]
        var endnoteNumbers: [Int: Int] = [:]
        var targets: [String:(Int,Bool)] = [:]
        var running: [String: Running] = [:]
        var images: [Int: [WordPicture]] = [:]
        var rows: [Int: WordTableRow] = [:]
        var table = WordTableCollector()
        func enabled(_ key: String, in parent: XMLElement?) -> Bool {
            guard let element = DocxTransfer.wordChildren(parent, named: key).first else { return false }
            return !["0", "false", "off"].contains(DocxTransfer.attribute("val", of: element) ?? "1")
        }
        let evenOdd = enabled("evenAndOddHeaders", in: settings)
        var numbering = "decimal"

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
                for reference in DocxTransfer.wordChildren(properties, named: kind + "Reference") {
                    guard let id = reference.attribute(forLocalName: "id", uri: DocxTransfer.officeRelationships)?.stringValue,
                          let part = runningPart(kind, id) else { continue }
                    let paragraph = DocxTransfer.wordChildren(part, named: "p").first
                    let format = formatter.paragraph(DocxTransfer.wordChildren(paragraph, named: "pPr").first)
                    let run = DocxTransfer.wordChildren(paragraph, named: "r").first
                    let style = formatter.run(DocxTransfer.wordChildren(run, named: "rPr").first, in: format)
                    let sample = NSMutableAttributedString(string: "")
                    let label = Self.runningText(part)
                    formatter.append(String(label.first(where: { !$0.isWhitespace && !$0.isNewline && !$0.isASCII }) ?? "0"), style: style, to: sample)
                    let font = sample.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: style.size)
                    let align = (format.attributes[.paragraphStyle] as? NSParagraphStyle)?.alignment ?? .natural
                    let type = DocxTransfer.attribute("type", of: reference) ?? "default"
                    running[kind + type] = Running(label: label, font: font, alignment: align)
                }
            }
            let pageType = DocxTransfer.wordChildren(properties, named: "pgNumType").first
            numbering = pageType.flatMap { DocxTransfer.attribute("fmt", of: $0) } ?? numbering
            let start = DocxTransfer.wordChildren(properties, named: "type").first
                .flatMap { DocxTransfer.attribute("val", of: $0) } ?? "nextPage"
            let pageNumber = DocxTransfer.wordChildren(properties, named: "pgNumType").first
                .flatMap { DocxTransfer.attribute("start", of: $0) }.flatMap(Int.init)
                .flatMap { (0...1_000_000).contains($0) ? $0 : nil }
            let page = CGRect(x: 0, y: 0, width: width, height: height)
            let area = CGRect(x: left, y: bottom, width: width - left - right, height: height - top - bottom)
            let columns = WordColumns(DocxTransfer.wordChildren(properties, named: "cols").first, width: area.width)
            var bands = [WordColumnBand(start: 0, layout: columns)]
            var sectionStarts = [0]
            var rules = [WordLayoutRules(properties, settings: settings, footnotes: footnotes, firstID: firstNoteID)]
            firstNoteID = orderedNotes.count + 1
            let headerDistance = points("header", in: margin, default: 36)
            let footerDistance = points("footer", in: margin, default: 36)
            let specialFirst = enabled("titlePg", in: properties)
            sectionOffset += source.length
            var origin = start
            var first = pageNumber
            var title = specialFirst
            // Compatible continuous sections share one text flow. Never change editor offsets.
            if start == "continuous", let previous = sections.last, previous.page == page, previous.textArea == area,
               previous.numbering == numbering, pageNumber == nil, !specialFirst,
               previous.headerDistance == headerDistance, previous.footerDistance == footerDistance,
               DocxTransfer.wordChildren(properties, named: "headerReference").isEmpty,
               DocxTransfer.wordChildren(properties, named: "footerReference").isEmpty {
                sections.removeLast()
                let shift = previous.text.length
                source.insert(previous.text, at: 0)
                breaks = previous.breaks + breaks.map { WordFlowBreak(offset: $0.offset + shift, column: $0.column, paragraph: $0.paragraph) }
                rules = previous.layoutRules + rules
                sectionStarts = previous.sectionStarts + [shift]
                bands = previous.bands
                if bands.last?.layout != columns {
                    bands.append(WordColumnBand(start: shift, layout: columns))
                }
                let nextRows = rows
                rows = previous.rows
                for (key, row) in nextRows { rows[key + shift] = row.shifted(by: shift) }
                let nextImages = images
                images = previous.images
                for (key, list) in nextImages { images[key + shift] = list }
                origin = previous.start
                first = previous.firstPage
                title = previous.specialFirst
            }
            if sectionStarts.count == 1, breaks.first?.offset == 0, breaks.first?.paragraph == true {
                breaks.removeFirst()
            }
            sections.append(Section(
                text: NSAttributedString(attributedString: source), page: page, textArea: area, mirror: enabled("mirrorMargins",in:settings),
                breaks: breaks, bands: bands, layoutRules: rules, sectionStarts: sectionStarts,
                running: running, specialFirst: title, evenOdd: evenOdd,
                start: origin, numbering: numbering, rows: rows, images: images,
                headerDistance: headerDistance, footerDistance: footerDistance, firstPage: first
            ))
            source = NSMutableAttributedString(string: "")
            breaks = []
            rows = [:]
            images = [:]
        }

        func appendBreak() {
            if breaks.last?.offset != source.length || breaks.last?.column == true {
                breaks.append(WordFlowBreak(offset: source.length, column: false, paragraph: true))
            }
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
                        if let field = run.parent as? XMLElement, field.localName == "fldSimple",
                           let instruction = DocxTransfer.attribute("instr",of:field) {
                            let parts = instruction.split(whereSeparator:{ $0.isWhitespace })
                            if parts.count >= 2, parts[0] == "NOTEREF", let (ordinal,foot) = targets[String(parts[1])] {
                                formatter.append(String(ordinal),style:style,to:target,footnote:foot ? ordinal : nil,superscript:true)
                                continue
                            }
                        }
                        let value = child.stringValue ?? ""
                        if editable, fieldDepth == 0, run.parent === paragraph, !value.isEmpty,
                           let span = WordEditableSpan(node: child, offset: sectionOffset + target.length - inlineCount, text: value) {
                            spans.append(span)
                        }
                        let position = target.length
                        formatter.append(value, style: style, to: target)
                        if editable, run.parent?.localName == "ins", target.length > position {
                            target.addAttribute(.wordReviewInsertion,value:true,range:NSRange(location:position,length:target.length-position))
                        }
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
                    case "br" where ["page", "column"].contains(DocxTransfer.attribute("type", of: child) ?? ""):
                        if noteNumber == nil {
                            let column = DocxTransfer.attribute("type", of: child) == "column"
                            breaks.append(WordFlowBreak(offset: target.length, column: column, paragraph: false))
                        }
                    case "drawing":
                        if noteNumber == nil, let picture = WordPicture(child, load: imagePart) {
                            if picture.inline {
                                let position = target.length
                                formatter.append("\u{FFFC}", style: style, to: target)
                                target.addAttribute(.wordInlineImage, value: picture, range: NSRange(location: position, length: 1))
                                inlineCount += 1
                            } else {
                                images[max(start, breaks.last?.offset ?? 0), default: []].append(picture)
                            }
                        }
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
                        let foot = child.localName == "footnoteReference"
                        if let ordinal = foot ? footnoteNumbers[id] : endnoteNumbers[id] {
                            var previous = run.previousSibling
                            while let node = previous {
                                previous = node.previousSibling
                                if node.kind == .text { continue }
                                guard let mark = node as? XMLElement, mark.localName == "bookmarkStart" else { break }
                                if let name = DocxTransfer.attribute("name",of:mark), name.hasPrefix("KWNote") {
                                    targets[name] = (ordinal,foot)
                                }
                            }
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
                   let span = WordEditableSpan(node: anchor, offset: sectionOffset + start - inlineCount, text: "") {
                    spans.append(span)
                }
            }
            formatter.append("\n", style: formatter.run(nil, in: format), to: target)
        }

        let blocks = DocxTransfer.elements(body)
        let blockIndices = Dictionary(uniqueKeysWithValues: blocks.enumerated().map { (ObjectIdentifier($0.element), $0.offset) })
        for paragraph in paragraphs where Self.isVisible(paragraph, in: body) {
            let start = source.length
            let inContents = (paragraph.parent?.parent as? XMLElement).map { WordStructure.tagged($0, WordStructure.tocTag) } ?? false
            appendParagraph(paragraph, to: source, editable: recordEdits && !inContents)
            if recordEdits {
                let owner = paragraph.parent === body ? paragraph : paragraph.parent?.parent?.parent as? XMLElement
                if let owner, let ordinal = blockIndices[ObjectIdentifier(owner)] {
                    source.addAttribute(.wordBodyBlock, value: ordinal, range: NSRange(location:start,length:source.length - start))
                }
            }
            if let row = table.collect(paragraph, range: NSRange(location: start, length: source.length - start)) {
                rows[row.range.location] = row
            }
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

    // Control characters unavailable in XML 1.0 cannot collide with literal text.
    static let pageToken = "\u{1}"
    static let totalToken = "\u{2}"
    static let sectionToken = "\u{3}"

    @MainActor
    private static func runningText(_ root: XMLElement) -> String {
        // Resolve only pagination fields. Keep stored text for all other fields.
        var fields: [(instruction: String, paginate: Bool)] = []
        var text = ""
        func token(_ value: String) -> String? {
            switch value.split(whereSeparator: \.isWhitespace).first?.uppercased() {
            case "PAGE": return pageToken
            case "NUMPAGES": return totalToken
            case "SECTIONPAGES": return sectionToken
            default: return nil
            }
        }
        func walk(_ element: XMLElement, depth: Int) {
            guard depth <= 64 else { return }
            if element.uri == DocxTransfer.wordNamespace {
                switch element.localName {
                case "del", "moveFrom": return
                case "fldSimple":
                    if let marker = token(DocxTransfer.attribute("instr", of: element) ?? "") {
                        if !fields.contains(where: \.paginate) { text += marker }
                        return
                    }
                case "fldChar":
                    switch DocxTransfer.attribute("fldCharType", of: element) {
                    case "begin": fields.append(("", false))
                    case "separate":
                        if let last = fields.indices.last, let marker = token(fields[last].instruction) {
                            fields[last].paginate = true
                            if !fields.dropLast().contains(where: \.paginate) { text += marker }
                        }
                    case "end": if !fields.isEmpty { fields.removeLast() }
                    default: break
                    }
                case "instrText":
                    if let last = fields.indices.last { fields[last].instruction += element.stringValue ?? "" }
                case "t":
                    if !fields.contains(where: \.paginate) { text += element.stringValue ?? "" }
                case "tab": text += "\t"
                default: break
                }
            }
            for child in DocxTransfer.elements(element) { walk(child, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return text
    }
}
