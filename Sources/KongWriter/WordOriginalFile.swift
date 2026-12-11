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
}

@MainActor
final class WordOriginalFile {
    private let bytes: Data
    private let document: XMLDocument
    private let entry: String
    private let stylesEntry: String?
    private let footnotesEntry: String?
    private let footnoteIDs: [Int: Int]
    private var spans: [WordEditableSpan]
    private let storage = NSMutableAttributedString(string: "")
    private(set) var baseline = SaveBaseline()
    let footnotes: [Int: String]

    var text: NSAttributedString { storage }
    var canEdit: Bool { !spans.isEmpty }
    var canSetParagraphDefaults: Bool { stylesEntry != nil }
    var hasChanges: Bool { spans.contains { $0.value != $0.original } }

    init(bytes: Data, document: XMLDocument, entry: String, stylesEntry: String?,
         footnotesEntry: String?, preview: WordPreviewDocument) {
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
        for section in preview.sections { storage.append(section.text) }
        if storage.string.hasSuffix("\n") {
            storage.deleteCharacters(in: NSRange(location: storage.length - 1, length: 1))
        }
        baseline.accept(bytes)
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
        let current = storage.string
        guard current != next else { return false }
        if let proposed, proposed.range.location != NSNotFound, NSMaxRange(proposed.range) <= storage.length,
           (current as NSString).replacingCharacters(in: proposed.range, with: proposed.value) == next {
            try replace(proposed.range, with: proposed.value)
            return true
        }
        var oldStart = current.startIndex
        var newStart = next.startIndex
        while oldStart < current.endIndex, newStart < next.endIndex, current[oldStart] == next[newStart] {
            current.formIndex(after: &oldStart)
            next.formIndex(after: &newStart)
        }
        var oldEnd = current.endIndex
        var newEnd = next.endIndex
        while oldEnd > oldStart, newEnd > newStart {
            let oldPrevious = current.index(before: oldEnd)
            let newPrevious = next.index(before: newEnd)
            guard current[oldPrevious] == next[newPrevious] else { break }
            oldEnd = oldPrevious
            newEnd = newPrevious
        }
        let range = NSRange(oldStart..<oldEnd, in: current)
        try replace(range, with: String(next[newStart..<newEnd]))
        return true
    }

    private func replace(_ range: NSRange, with value: String) throws {
        guard value.unicodeScalars.allSatisfy({ $0.value >= 0x20 || [0x09, 0x0A, 0x0D].contains($0.value) }),
              !value.unicodeScalars.contains(where: { $0.value == 0xfffe || $0.value == 0xffff }) else {
            throw WordTransferError.incompatible("此字符无法保存为 Word 文档。")
        }
        let insertion = range.length == 0
        let first: Int?
        if insertion {
            first = spans.firstIndex { $0.range.location <= range.location && range.location <= NSMaxRange($0.range) }
        } else {
            first = spans.firstIndex { NSIntersectionRange($0.range, range).length > 0 }
        }
        guard let first else { throw Self.restrictedEdit }
        if !insertion {
            var covered = 0
            for span in spans[first...] {
                if span.range.location >= NSMaxRange(range) { break }
                covered += NSIntersectionRange(span.range, range).length
            }
            guard covered == range.length else { throw Self.restrictedEdit }
        }

        let originalFirst = spans[first].range
        var shift = 0
        let replacedLength = value.utf16.count
        for index in first..<spans.count {
            let originalRange = spans[index].range
            spans[index].range.location += shift
            let overlap = insertion && index == first ? range : NSIntersectionRange(originalRange, range)
            if overlap.length == 0 && !(insertion && index == first) { continue }
            let local = NSRange(location: overlap.location - originalRange.location, length: overlap.length)
            let replacement = index == first ? value : ""
            spans[index].value = (spans[index].value as NSString).replacingCharacters(in: local, with: replacement)
            let change = (index == first ? replacedLength : 0) - overlap.length
            spans[index].range.length += change
            shift += change
        }
        let attributePosition = storage.length == 0 ? nil :
            min(range.location == NSMaxRange(originalFirst) && originalFirst.length > 0
                ? range.location - 1 : range.location, storage.length - 1)
        var attributes = attributePosition.map { storage.attributes(at: $0, effectiveRange: nil) } ??
            WriterParagraphStyle.body.attributes()
        attributes.removeValue(forKey: .wordPreviewFootnote)
        storage.replaceCharacters(in: range, with: NSAttributedString(string: value, attributes: attributes))
    }

    func inheritBaseline(from original: WordOriginalFile) {
        baseline = original.baseline
    }

    func editingFootnote(_ number: Int, source: String) throws -> WordOriginalFile {
        guard let path = footnotesEntry, let id = footnoteIDs[number] else { throw WordTransferError.malformed }
        let archive = try Archive(data: encoded(), accessMode: .read)
        guard let part = archive[path] else { throw WordTransferError.malformed }
        let notes = try WordPackage.readXML(archive, entry: part)
        let matches = DocxTransfer.wordChildren(notes.rootElement(), named: "footnote").filter {
            DocxTransfer.attribute("id", of: $0).flatMap(Int.init) == id
        }
        guard matches.count == 1 else { throw WordTransferError.malformed }
        let lines = try WordCitation.lines(source)
        try WordCitation.update(matches[0], lines: lines)
        let output = try WordPackage.rewrite(archive, replacing: [path: notes.xmlData])
        guard let revised = try DocxTransfer.openOriginal(output).original,
              revised.footnoteIDs[number] == id,
              revised.footnotes[number] == lines.joined(separator: "\n") else {
            throw WordTransferError.incompatible("无法完整保存这条脚注，已保留原文。")
        }
        revised.inheritBaseline(from: self)
        return revised
    }

    func encoded(format: WordFormat? = nil, selection: NSRange = NSRange(location: 0, length: 0),
                 citation: String? = nil) throws -> Data {
        guard hasChanges || format != nil || citation != nil else { return bytes }
        guard let clone = document.copy() as? XMLDocument, let root = clone.rootElement() else {
            throw WordTransferError.malformed
        }

        func target(of span: WordEditableSpan) throws -> XMLElement {
            let node = span.path.reduce(root as XMLNode?) { node, index in
                guard let children = node?.children, children.indices.contains(index) else { return nil }
                return children[index]
            }
            guard let element = node as? XMLElement else { throw WordTransferError.malformed }
            return element
        }

        let changed = try spans.filter { $0.value != $0.original }.map { (try target(of: $0), $0.value) }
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
                        ($0.range.length == 0 && $0.range.location == paragraph.location)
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
                guard selection.length > 0, affected.reduce(0, { $0 + NSIntersectionRange($1.range, selection).length }) == selection.length else {
                    throw WordTransferError.incompatible("请选中要调整格式的正文文字。")
                }
                let targets = try affected.map { (try target(of: $0), $0) }
                for (element, span) in targets {
                    let intersection = NSIntersectionRange(span.range, selection)
                    let local = NSRange(location: intersection.location - span.range.location, length: intersection.length)
                    try Self.writeFormatting(format, value: span.value, range: local, to: element)
                    formatted.insert(ObjectIdentifier(element))
                }
            }
        }
        let archive = try Archive(data: bytes, accessMode: .read)
        var parts: [String: Data] = [:]
        if case .paragraph(let change)? = format, change.makeDefault {
            guard let path = stylesEntry, let entry = archive[path] else {
                throw WordTransferError.incompatible("此 DOCX 没有文档样式部件，无法写入段落默认值。")
            }
            let styles = try WordPackage.readXML(archive, entry: entry)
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
            let note = try WordCitation.add(citation, in: archive, documentPath: entry, main: root)
            try Self.insertCitation(note.id, in: element, value: span.value, offset: insertion - span.range.location)
            formatted.insert(ObjectIdentifier(element))
            parts = note.parts
        }
        for (target, value) in changed where !formatted.contains(ObjectIdentifier(target)) {
            try Self.write(value, to: target)
        }
        parts[entry] = clone.xmlData
        return try WordPackage.rewrite(archive, replacing: parts)
    }

    private static var restrictedEdit: WordTransferError {
        .incompatible("可修改段落中的普通文字。跨段选区、脚注标记和 Word 域需要分别编辑。")
    }

    private static func insertCitation(_ id: Int, in element: XMLElement, value: String, offset: Int) throws {
        let reference = try WordCitation.reference(id)
        if element.localName == "p" {
            let text = XMLElement(name: "w:t", uri: DocxTransfer.wordNamespace)
            let run = XMLElement(name: "w:r", uri: DocxTransfer.wordNamespace)
            run.addChild(text)
            element.addChild(run)
            if !value.isEmpty { try write(value, to: text) }
            element.addChild(reference)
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
