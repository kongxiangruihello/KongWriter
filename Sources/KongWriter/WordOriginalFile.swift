import AppKit
import ZIPFoundation

struct WordEditableSpan {
    let path: [Int]
    let original: String
    var value: String
    var range: NSRange

    init?(node: XMLElement, offset: Int, text: String) {
        var indices: [Int] = []
        var current: XMLNode = node
        while let parent = current.parent, parent.kind != .document {
            indices.append(current.index)
            current = parent
        }
        guard current.parent?.kind == .document, !indices.isEmpty else { return nil }
        path = Array(indices.reversed())
        original = text
        value = text
        range = NSRange(location: offset, length: text.utf16.count)
    }
}

/// Preserves the OOXML package and changes only the selected text elements in its main XML part.
struct WordTextReplacement {
    let range: NSRange
    let value: String

    // Validate the exact UTF-8 slices instead of allocating a second manuscript
    // with replacingCharacters. IME commits can differ from the proposed edit.
    static func resolve(from old: String, to new: String, proposed: Self?) -> Self? {
        guard old.utf8.count != new.utf8.count || !old.utf8.elementsEqual(new.utf8) else { return nil }
        if let proposed, proposed.range.location >= 0, proposed.range.length >= 0,
           proposed.range.location <= old.utf16.count,
           proposed.range.length <= old.utf16.count - proposed.range.location,
           let range = Range(proposed.range, in: old) {
            let prefix = old[..<range.lowerBound].utf8
            let suffix = old[range.upperBound...].utf8
            let insertion = proposed.value.utf8
            let result = new.utf8
            if prefix.count + insertion.count + suffix.count == result.count,
               result.prefix(prefix.count).elementsEqual(prefix),
               result.suffix(suffix.count).elementsEqual(suffix),
               result.dropFirst(prefix.count).prefix(insertion.count).elementsEqual(insertion) {
                return proposed
            }
        }
        var a = old.startIndex, b = new.startIndex
        while a < old.endIndex && b < new.endIndex && old[a].utf8.elementsEqual(new[b].utf8) {
            old.formIndex(after: &a)
            new.formIndex(after: &b)
        }
        var x = old.endIndex, y = new.endIndex
        while x > a && y > b {
            let i = old.index(before: x), j = new.index(before: y)
            guard old[i].utf8.elementsEqual(new[j].utf8) else { break }
            x = i
            y = j
        }
        return Self(range: NSRange(a..<x, in: old), value: String(new[b..<y]))
    }
}

@MainActor
final class WordOriginalFile {
    let bytes: Data
    private let pending: [String: Data]
    private var positions: WordSpanIndex
    private var cachedOutput: Data?
    // Only the current text revision can share XML across proof, recovery and save.
    private var cachedMainXML: Data?
    func discardSnapshotCache() { cachedMainXML = nil }
    private var dirty = Set<Int>()
    var estimatedBytes: Int { bytes.count + storage.length * 10 + spans.count * 512 + pending.values.reduce(0) { $0 + $1.count } }
    private let document: XMLDocument
    let entry: String
    private let stylesEntry: String?
    private let footnotesEntry: String?
    let footnoteIDs: [Int: Int]
    private var spans: [WordEditableSpan]
    private let storage = NSMutableAttributedString(string: "")
    let footnotes: [Int: String]
    let paper: WordPaper?
    private let spacingRules: [WordLayoutRules]
    let styleLibrary: [String: String]
    let figures: [(block:Int,index:Int)]

    func figureBlock(at position: Int) throws -> Int {
        let block = storage.length == 0 ? 0 : storage.attribute(.wordBodyBlock,at:min(max(0,position),storage.length-1),effectiveRange:nil) as? Int
        guard let block else { throw WordTransferError.incompatible("请在正文段落插入图片。") }
        return block
    }
    var figureWidth: CGFloat { paper.map { $0.width-2*$0.side } ?? 430 }

    var text: NSAttributedString { storage }
    private let reviewable: Bool
    var canEdit: Bool { !spans.isEmpty || !footnotes.isEmpty || reviewable }
    var canSetParagraphDefaults: Bool { stylesEntry != nil }
    var hasChanges: Bool { !dirty.isEmpty || !pending.isEmpty }

    init(bytes: Data, document: XMLDocument, entry: String, stylesEntry: String?,
         footnotesEntry: String?, preview: WordPreviewDocument, pending: [String: Data] = [:]) {
        let body = DocxTransfer.wordChildren(document.rootElement(),named:"body").first
        var locations: [(block:Int,index:Int)] = []
        for (i,p) in DocxTransfer.elements(body).enumerated() where p.localName == "p" {
            for j in WordFigure.drawings(p).indices { locations.append((i,j)) }
        }
        figures = locations
        reviewable = preview.editableSpans.isEmpty && ((try? document.nodes(forXPath:"//*[local-name()='ins' or local-name()='del']").isEmpty) == false)
        self.pending = pending
        spacingRules = preview.sections.flatMap(\.layoutRules)
        paper = preview.sections.first.flatMap(WordPaper.init)
        styleLibrary = preview.styleLibrary
        positions = WordSpanIndex(count: preview.editableSpans.count)
        self.bytes = bytes
        self.document = document
        self.entry = entry
        self.stylesEntry = stylesEntry
        self.footnotesEntry = footnotesEntry
        footnoteIDs = preview.footnoteIDs
        spans = preview.editableSpans
        footnotes = preview.notes.mapValues { note in
            let plain = note.string as NSString
            var body = ""
            note.enumerateAttribute(.wordPreviewFootnote, in: NSRange(location: 0, length: note.length)) { marker, range, _ in
                if marker == nil { body += plain.substring(with: range) }
            }
            return body.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var base = 0
        for section in preview.sections {
            section.appendEditorText(to: storage, base: base)
            base += section.layoutRules.count
        }
        if storage.string.hasSuffix("\n") {
            storage.deleteCharacters(in: NSRange(location: storage.length - 1, length: 1))
        }
    }

    // Rebuild display kerning from original run spacing, never from the
    // previously displayed text. Typing next to a number must not copy its gap.
    func applySpacing(to display: NSMutableAttributedString, near edit: NSRange? = nil) {
        guard storage.length > 0, storage.length == display.length else { return }
        let plain = storage.string as NSString
        var range = NSRange(location: 0, length: storage.length)
        if let edit, edit.location <= storage.length, edit.length <= storage.length - edit.location {
            range = plain.paragraphRange(for: edit)
        }
        guard range.length > 0 else { return }
        display.beginEditing()
        defer { display.endEditing() }
        if edit != nil {
            storage.enumerateAttribute(.kern, in: range) { value, run, _ in
                if let value { display.addAttribute(.kern, value: value, range: run) }
                else { display.removeAttribute(.kern, range: run) }
            }
        }
        var i = range.location
        while i < NSMaxRange(range) {
            let paragraph = plain.paragraphRange(for: NSRange(location: i, length: 0))
            guard NSMaxRange(paragraph) > i else { break }
            let index = storage.attribute(.wordLayoutIndex, at: i, effectiveRange: nil) as? Int ?? 0
            if spacingRules.indices.contains(index) {
                let settings = storage.attribute(.wordParagraphSettings, at: i, effectiveRange: nil) as? WordParagraphSettings ?? .init()
                spacingRules[index].space(display, plain: plain, range: paragraph, settings: settings,
                                          snap: settings.switches["snapToGrid"] != false)
            }
            i = NSMaxRange(paragraph)
        }
    }

    func footnoteNumber(at location: Int) -> Int? {
        guard location >= 0, location < text.length else { return nil }
        return text.attribute(.wordPreviewFootnote, at: location, effectiveRange: nil) as? Int
    }

    func footnoteRange(for number: Int, preferred: NSRange? = nil) -> NSRange? {
        if let preferred, preferred.location >= 0, preferred.location < text.length {
            var current = NSRange()
            let value = text.attribute(.wordPreviewFootnote, at: preferred.location, effectiveRange: &current)
            if value as? Int == number, current == preferred { return current }
        }
        var result: NSRange?
        text.enumerateAttribute(.wordPreviewFootnote, in: NSRange(location: 0, length: text.length)) { value, range, stop in
            if value as? Int == number {
                result = range
                stop.pointee = true
            }
        }
        return result
    }

    func paragraphSettings(at location: Int) -> WordParagraphSettings {
        guard text.length > 0, location >= 0 else { return WordParagraphSettings() }
        return text.attribute(.wordParagraphSettings, at: min(location, text.length - 1),
                              effectiveRange: nil) as? WordParagraphSettings ?? WordParagraphSettings()
    }

    @discardableResult
    func updateText(_ next: String, proposed: WordTextReplacement? = nil) throws -> Bool {
        guard let change = WordTextReplacement.resolve(from: storage.string, to: next, proposed: proposed) else { return false }
        try replaceValidated(change)
        return true
    }

    func replaceValidated(_ change: WordTextReplacement) throws {
        try replace(change.range, with: change.value)
    }

    private func replace(_ range: NSRange, with value: String) throws {
        guard value.unicodeScalars.allSatisfy({ $0.value >= 0x20 || [0x09, 0x0A, 0x0D].contains($0.value) }),
              !value.unicodeScalars.contains(where: { $0.value == 0xfffe || $0.value == 0xffff }) else {
            throw WordTransferError.incompatible("此字符无法保存为 Word 文档。")
        }
        let insertion = range.length == 0
        var low = 0, high = spans.count
        while low < high {
            let middle = (low + high) / 2
            let end = NSMaxRange(positioned(middle).range)
            if end < range.location || (!insertion && end == range.location) { low = middle + 1 }
            else { high = middle }
        }
        let first = low
        guard first < spans.count else { throw Self.restrictedEdit }
        let originalFirst = positioned(first).range
        guard originalFirst.location <= range.location else { throw Self.restrictedEdit }
        var affected: [(Int, NSRange)] = []
        if insertion { affected.append((first, NSRange(location: range.location - originalFirst.location, length: 0))) }
        else {
            var covered = 0
            for i in first..<spans.count {
                let current = positioned(i).range
                if current.location >= NSMaxRange(range) { break }
                let overlap = NSIntersectionRange(current, range)
                if overlap.length > 0 {
                    affected.append((i, NSRange(location: overlap.location - current.location, length: overlap.length)))
                    covered += overlap.length
                }
            }
            guard covered == range.length else { throw Self.restrictedEdit }
        }
        for (i, local) in affected {
            let replacement = i == first ? value : ""
            spans[i].value = (spans[i].value as NSString).replacingCharacters(in: local, with: replacement)
            let change = replacement.utf16.count - local.length
            spans[i].range.length += change
            if change != 0 { positions.shift(after: i, by: change) }
            dirty.insert(i)
        }
        cachedOutput = nil
        discardSnapshotCache()
        let attributePosition = storage.length == 0 ? nil :
            min(range.location == NSMaxRange(originalFirst) && originalFirst.length > 0
                ? range.location - 1 : range.location, storage.length - 1)
        var attributes = attributePosition.map { storage.attributes(at: $0, effectiveRange: nil) } ??
            WriterParagraphStyle.body.attributes()
        attributes.removeValue(forKey: .wordPreviewFootnote)
        storage.replaceCharacters(in: range, with: NSAttributedString(string: value, attributes: attributes))
    }

    func editingFootnote(_ number: Int, source: String) throws -> WordOriginalFile {
        try editingFootnotes([number: source])
    }

    func editingFootnotes(_ changes: [Int: String]) throws -> WordOriginalFile {
        guard let path = footnotesEntry else { throw WordTransferError.malformed }
        let archive = try Archive(data: encoded(), accessMode: .read)
        guard let part = archive[path] else { throw WordTransferError.malformed }
        let notes = try WordPackage.readXML(archive, entry: part)
        var nodes: [Int: XMLElement] = [:]
        for node in DocxTransfer.wordChildren(notes.rootElement(), named: "footnote") {
            guard let id = DocxTransfer.attribute("id", of: node).flatMap(Int.init) else { continue }
            guard nodes.updateValue(node, forKey: id) == nil else { throw WordTransferError.malformed }
        }
        var expected = footnotes
        for (number, source) in changes {
            guard let id = footnoteIDs[number], let node = nodes[id] else { throw WordTransferError.malformed }
            let lines = try WordCitation.lines(source)
            try WordCitation.update(node, lines: lines)
            expected[number] = lines.joined(separator: "\n")
        }
        let output = try WordPackage.rewrite(archive, replacing: [path: notes.xmlData])
        guard let revised = try DocxTransfer.openOriginal(output).original,
              revised.footnoteIDs == footnoteIDs, revised.footnotes == expected,
              revised.text.string.utf8.elementsEqual(text.string.utf8) else {
            throw WordTransferError.incompatible("脚注替换未通过回读校验，已保留原文。")
        }
        return revised
    }

    private func positioned(_ index: Int) -> WordEditableSpan {
        var span = spans[index]
        span.range.location += positions.offset(index)
        return span
    }

    func encoded(format: WordFormat? = nil, selection: NSRange = NSRange(location: 0, length: 0),
                 citation: String? = nil) throws -> Data {
        if format == nil && citation == nil {
            if let cachedOutput { return cachedOutput }
            if !hasChanges { return bytes }
        }
        let parts = try editedParts(format: format, selection: selection, citation: citation)
        let output = try WordSnapshot(original: bytes, replacements: parts).build()
        if format == nil && citation == nil {
            cachedOutput = output
            discardSnapshotCache()
        }
        return output
    }

    func reviewSnapshot() throws -> WordSnapshot {
        WordSnapshot(original:bytes,replacements:try editedParts())
    }

    func snapshot() throws -> WordSnapshot {
        if let cachedOutput { return WordSnapshot(original: cachedOutput, replacements: [:]) }
        return WordSnapshot(original: bytes, replacements: try editedParts())
    }

    func tableDraft(at position: Int, revision: UInt64) throws -> WordTableDraft {
        let parts = try editedParts()
        let data = parts[entry] ?? document.xmlData
        let xml = try XMLDocument(data:data,options:[.nodeLoadExternalEntitiesNever])
        let block = storage.length == 0 ? 0 : storage.attribute(.wordBodyBlock, at:min(max(0,position),storage.length - 1),
                                                              effectiveRange:nil) as? Int
        return try WordTableDraft(xml:xml,block:block,revision:revision)
    }

    func applying(_ format: WordFormat, to selection: NSRange) throws -> WordOriginalFile {
        if case .notes(let command) = format { return try command.apply(self, selection) }
        if case .review(let action,let author) = format {
            let review = try WordReview(self,author:author)
            if case .decide(let id,let accept) = action { return try review.decide(id,accept:accept) }
            review.scan()
            return try WordReview.Comments(review).apply(action,range:selection)
        }
        if case .setup(let setup,let action) = format { return try setup.build(self,action:action) }
        if case .figure(let draft) = format { return try draft.build(self) }
        if case .table(let draft) = format {
            var parts = try editedParts()
            parts[entry] = draft.xml.xmlData
            let result = try revised(parts)
            guard result.footnoteIDs == footnoteIDs, result.footnotes == footnotes else { throw Self.restrictedEdit }
            return result
        }
        if case .structure(let action) = format {
            var parts = try editedParts()
            let xml: XMLDocument
            if let data = parts[entry] { xml = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]) }
            else if let clone = document.copy() as? XMLDocument { xml = clone }
            else { throw WordTransferError.malformed }
            if case .chapter(let chapter) = action {
                let needed = try WordStructure.editChapter(chapter, xml: xml)
                try WordFigure.renumber(xml)
                for depth in needed.sorted() {
                    try ensureStyle("Heading\(depth)", depth: depth, parts: &parts)
                }
            } else {
                try WordStructure.update(action, xml: xml)
            }
            parts[entry] = xml.xmlData
            let result = try revised(parts)
            guard result.footnoteIDs.count == footnoteIDs.count,
                  result.footnotes.count == footnotes.count else { throw Self.restrictedEdit }
            let ordinals = Dictionary(uniqueKeysWithValues: footnoteIDs.map { ($0.value, $0.key) })
            for (number, id) in result.footnoteIDs {
                guard let prior = ordinals[id], result.footnotes[number] == footnotes[prior] else { throw Self.restrictedEdit }
            }
            return result
        }
        var parts = try editedParts(format: format, selection: selection)
        if case .style(let id, let depth) = format { try ensureStyle(id, depth: depth, parts: &parts) }
        return try revised(parts)
    }

    private func ensureStyle(_ id: String, depth: Int, parts: inout [String: Data]) throws {
        if styleLibrary[id] == nil, let path = stylesEntry {
            let archive = try Archive(data: bytes, accessMode: .read)
            guard let item = archive[path] else { throw WordTransferError.malformed }
            let styles = try parts[path].map { try XMLDocument(data: $0, options: [.nodeLoadExternalEntitiesNever]) }
                ?? WordPackage.readXML(archive, entry: item)
            guard let root = styles.rootElement(), WriterParagraphStyle.allCases.contains(where: { $0.wordID == id }),
                  !DocxTransfer.wordChildren(root, named: "style").contains(where: { DocxTransfer.attribute("styleId", of: $0) == id })
            else { throw Self.restrictedEdit }
            root.addChild(try WordStructure.definition(id, depth: depth))
            parts[path] = styles.xmlData
        }
    }

    private func revised(_ parts: [String: Data]) throws -> WordOriginalFile {
        guard let result = try DocxTransfer.openOriginal(bytes, replacing: parts).original else {
            throw WordTransferError.malformed
        }
        return result
    }

    private func editedParts(format: WordFormat? = nil, selection: NSRange = NSRange(location: 0, length: 0),
                             citation: String? = nil) throws -> [String: Data] {
        if dirty.isEmpty && format == nil && citation == nil { return pending }
        let plain = format == nil && citation == nil
        if plain, let cachedMainXML {
            var parts = pending
            parts[entry] = cachedMainXML
            return parts
        }
        guard let clone = document.copy() as? XMLDocument, let root = clone.rootElement() else {
            throw WordTransferError.malformed
        }

        func target(of span: WordEditableSpan) throws -> XMLElement {
            let node = span.path.reduce(root as XMLNode?) { node, index in
                guard let node, index >= 0, index < node.childCount else { return nil }
                return node.child(at: index)
            }
            guard let element = node as? XMLElement else { throw WordTransferError.malformed }
            return element
        }

        // XML paths stay stable across text edits. Only formatting and citation
        // insertion need the current UTF-16 offsets of every span.
        var changed: [(XMLElement, String)] = []
        for index in dirty.sorted() {
            let span = self.spans[index]
            if !span.value.utf8.elementsEqual(span.original.utf8) {
                changed.append((try target(of: span), span.value))
            }
        }
        if plain && changed.isEmpty { return pending }
        let spans = plain ? [] : self.spans.indices.map(positioned)
        var formatted = Set<ObjectIdentifier>()
        if let format {
            guard selection.location >= 0, selection.location <= storage.length,
                  selection.length >= 0, selection.length <= storage.length - selection.location else {
                throw Self.restrictedEdit
            }
            if format.formatsParagraph {
                let paragraph = (storage.string as NSString).paragraphRange(for: selection)
                var paragraphs = Set<ObjectIdentifier>()
                let affected = try spans.filter {
                    NSIntersectionRange($0.range, paragraph).length > 0 ||
                        ($0.range.length == 0 && ($0.range.location == paragraph.location || NSLocationInRange($0.range.location, paragraph)))
                }.map(target)
                guard !affected.isEmpty else { throw Self.restrictedEdit }
                for element in affected {
                    let node = element.localName == "p" ? element : element.parent?.parent
                    if let node = node as? XMLElement, node.localName == "p", paragraphs.insert(ObjectIdentifier(node)).inserted {
                        try format.apply(to: node)
                    }
                }
            } else {
                let affected = spans.filter { NSIntersectionRange($0.range, selection).length > 0 }
                guard !affected.isEmpty else {
                    throw WordTransferError.incompatible("请选中要调整格式的正文文字。")
                }
                // Skip paragraph separators and note anchors, never a field or a protected run.
                var cursor = selection.location
                let plainText = storage.string as NSString
                func checkGap(until end: Int) throws {
                    while cursor < end {
                        guard plainText.character(at: cursor) == 10 || footnoteNumber(at: cursor) != nil else {
                            throw WordTransferError.incompatible("选区包含无法安全修改的内容，请分段选择正文。")
                        }
                        cursor += 1
                    }
                }
                for span in affected {
                    let covered = NSIntersectionRange(span.range, selection)
                    try checkGap(until: covered.location)
                    cursor = NSMaxRange(covered)
                }
                try checkGap(until: NSMaxRange(selection))
                let targets = try affected.map { (try target(of: $0), $0) }
                for (element, span) in targets {
                    let intersection = NSIntersectionRange(span.range, selection)
                    let local = NSRange(location: intersection.location - span.range.location, length: intersection.length)
                    try Self.writeFormatting(format, value: span.value, range: local, to: element)
                    formatted.insert(ObjectIdentifier(element))
                }
            }
        }
        var parts = pending
        if case .paragraph(let change)? = format, change.makeDefault {
            let archive = try Archive(data: bytes, accessMode: .read)
            guard let path = stylesEntry, let entry = archive[path] else {
                throw WordTransferError.incompatible("此 DOCX 没有文档样式部件，无法写入段落默认值。")
            }
            let styles = try pending[path].map { try XMLDocument(data: $0, options: [.nodeLoadExternalEntitiesNever]) } ?? WordPackage.readXML(archive, entry: entry)
            guard let root = styles.rootElement(), root.uri == DocxTransfer.wordNamespace, root.localName == "styles" else {
                throw WordTransferError.malformed
            }
            let normal = DocxTransfer.wordChildren(root, named: "style").first {
                DocxTransfer.attribute("type", of: $0) == "paragraph" &&
                    ["1", "on", "true"].contains(DocxTransfer.attribute("default", of: $0) ?? "")
            }
            let properties: XMLElement
            if let normal {
                properties = WordFormat.child("pPr", in: normal, before: ["rPr", "tblPr", "trPr", "tcPr", "tblStylePr"])
            } else {
                let defaults = WordFormat.child("docDefaults", in: root, first: true)
                let paragraphDefaults = WordFormat.child("pPrDefault", in: defaults)
                properties = WordFormat.child("pPr", in: paragraphDefaults)
            }
            try change.apply(to: properties, force: true)
            parts[path] = styles.xmlData
        }

        if let citation {
            guard format == nil, selection.location >= 0, selection.location <= storage.length,
                  selection.length >= 0, selection.length <= storage.length - selection.location else {
                throw Self.restrictedEdit
            }
            let insertion = NSMaxRange(selection)
            guard let span = spans.last(where: { $0.range.location < insertion && insertion <= NSMaxRange($0.range) })
                ?? spans.first(where: { $0.range.location == insertion }) else {
                throw WordTransferError.incompatible("请在正文文字处插入引用。")
            }
            let element = try target(of: span)
            let archive = try Archive(data: bytes, accessMode: .read)
            let note = try WordCitation.add(citation, in: archive, documentPath: entry, main: root)
            try Self.insertCitation(note.id, in: element, value: span.value, offset: insertion - span.range.location)
            formatted.insert(ObjectIdentifier(element))
            parts.merge(note.parts) { _, new in new }
        }
        for (target, value) in changed where !formatted.contains(ObjectIdentifier(target)) {
            try Self.write(value, to: target)
        }
        let xml = clone.xmlData
        parts[entry] = xml
        if plain, xml.count <= 16 * 1024 * 1024 { cachedMainXML = xml }
        return parts
    }

    func structuralEdit(_ change: WordTextReplacement, expected: String, styled: NSAttributedString? = nil) throws -> WordOriginalFile {
        var parts = try editedParts()
        let xml: XMLDocument
        if let current = parts[entry] { xml = try XMLDocument(data: current, options: [.nodeLoadExternalEntitiesNever]) }
        else if let copy = document.copy() as? XMLDocument { xml = copy }
        else { throw WordTransferError.malformed }
        try WordParagraphEdit.apply(change, to: xml, text: storage.string, noteIDs: footnoteIDs, styled: styled)
        parts[entry] = xml.xmlData
        let next = try revised(parts)
        guard next.text.string.utf16.elementsEqual(expected.utf16), next.footnotes == footnotes else {
            throw Self.restrictedEdit
        }
        return next
    }

    private static var restrictedEdit: WordTransferError {
        .incompatible("选区含受保护的域、脚注或复杂结构，请分段编辑。")
    }

    static func insertCitation(_ id: Int, in element: XMLElement, value: String, offset: Int, field:XMLElement? = nil) throws {
        let reference = try field ?? WordCitation.reference(id)
        if element.localName == "p" {
            let text = XMLElement(name: "w:t", uri: DocxTransfer.wordNamespace)
            let run = XMLElement(name: "w:r", uri: DocxTransfer.wordNamespace)
            run.addChild(text)
            element.addChild(run)
            try insertCitation(id, in: text, value: value, offset: offset, field:field)
            return
        }
        guard element.localName == "t", let run = element.parent as? XMLElement,
              let paragraph = run.parent as? XMLElement,
              DocxTransfer.elements(run).allSatisfy({ $0.localName == "rPr" || $0 === element }),
              let index = paragraph.children?.firstIndex(where: { $0 === run }),
              let point = Range(NSRange(location: offset, length: 0), in: value)?.lowerBound else {
            throw WordTransferError.incompatible("请在普通正文文字或段末插入引用。")
        }
        let right = String(value[point...])
        let left = String(value[..<point])
        if left.isEmpty {
            paragraph.insertChild(reference, at: index)
            try write(value, to: element)
        } else {
            if !right.isEmpty {
                guard let tail = run.copy() as? XMLElement,
                      let text = DocxTransfer.wordChildren(tail, named: "t").first else {
                    throw WordTransferError.malformed
                }
                try write(right, to: text)
                paragraph.insertChild(tail, at: index + 1)
            }
            try write(left, to: element)
            paragraph.insertChild(reference, at: index + 1)
        }
    }

    private static func writeFormatting(_ format: WordFormat, value: String, range: NSRange,
                                        to element: XMLElement) throws {
        guard element.localName == "t", let run = element.parent as? XMLElement,
              let paragraph = run.parent as? XMLElement,
              DocxTransfer.elements(run).allSatisfy({ $0.localName == "rPr" || $0 === element }) else {
            throw WordTransferError.incompatible("此选区含有复合 Word 元素，请选择普通正文文字。")
        }
        let source = value as NSString
        if range.length == source.length {
            try write(value, to: element)
            try format.apply(to: run)
            return
        }

        let parts = [source.substring(to: range.location), source.substring(with: range),
                     source.substring(from: NSMaxRange(range))]
        let start = run.index
        var inserted = 0
        for (index, part) in parts.enumerated() where !part.isEmpty {
            guard let copy = run.copy() as? XMLElement,
                  let text = DocxTransfer.wordChildren(copy, named: "t").first else {
                throw WordTransferError.malformed
            }
            try write(part, to: text)
            if index == 1 { try format.apply(to: copy) }
            paragraph.insertChild(copy, at: start + inserted)
            inserted += 1
        }
        run.detach()
    }

    static func write(_ value: String, to element: XMLElement) throws {
        let prefix = element.prefix.flatMap { $0.isEmpty ? nil : $0 + ":" } ?? ""
        let namespace = DocxTransfer.wordNamespace
        func wordElement(_ name: String) -> XMLElement {
            XMLElement(name: prefix + name, uri: namespace)
        }
        let text: XMLElement
        let run: XMLElement
        if element.localName == "p" {
            run = wordElement("r")
            element.addChild(run)
            text = wordElement("t")
            run.addChild(text)
        } else if element.localName == "t", let parent = element.parent as? XMLElement {
            text = element
            run = parent
        } else {
            throw WordTransferError.malformed
        }

        func setText(_ value: String, _ node: XMLElement) {
            node.stringValue = value
            if let space = node.attribute(forName: "xml:space") {
                space.stringValue = "preserve"
            } else {
                node.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
            }
        }

        let normalized = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let separators: Set<Character> = ["\n", "\t", "\u{2028}"]
        let firstBreak = normalized.firstIndex(where: separators.contains) ?? normalized.endIndex
        setText(String(normalized[..<firstBreak]), text)
        var offset = text.index + 1
        var cursor = firstBreak
        while cursor < normalized.endIndex {
            run.insertChild(wordElement(normalized[cursor] == "\t" ? "tab" : "br"), at: offset)
            offset += 1
            let start = normalized.index(after: cursor)
            cursor = normalized[start...].firstIndex(where: separators.contains) ?? normalized.endIndex
            if start < cursor {
                let continuation = wordElement("t")
                setText(String(normalized[start..<cursor]), continuation)
                run.insertChild(continuation, at: offset)
                offset += 1
            }
        }
    }
}
