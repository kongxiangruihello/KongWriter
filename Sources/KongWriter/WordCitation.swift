import Foundation
import ZIPFoundation

@MainActor
enum WordCitation {
    private static let namespace = DocxTransfer.wordNamespace

    struct Insertion {
        let id: Int
        let parts: [String: Data]
    }

    static func lines(_ source: String) throws -> [String] {
        let citation = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !citation.isEmpty,
              citation.unicodeScalars.allSatisfy({ ($0.value >= 0x20 && $0.value != 0xfffe && $0.value != 0xffff) ||
                                                  [0x09, 0x0a, 0x0d].contains($0.value) }) else {
            throw WordTransferError.incompatible("请填写可保存为脚注的引用出处。")
        }

        return citation.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").components(separatedBy: "\n")
    }

    static func notePart(_ kind:String, archive:Archive, documentPath:String) throws -> (String,XMLDocument,[String:Data]) {
        let linkType = DocxTransfer.officeRelationships + "/" + kind + "s"
        let components = documentPath.split(separator: "/")
        guard let filename = components.last else { throw WordTransferError.malformed }
        let directory = components.dropLast().map { String($0) + "/" }.joined()
        let relationshipsPath = directory + "_rels/" + filename + ".rels"
        let relationships = try archive[relationshipsPath].map { try WordPackage.readXML(archive, entry: $0) }
            ?? XMLDocument(xmlString: "<Relationships xmlns=\"\(WordPackage.relationshipsNamespace)\"/>", options: [])
        guard let relationshipsRoot = relationships.rootElement(), relationshipsRoot.localName == "Relationships",
              relationshipsRoot.uri == WordPackage.relationshipsNamespace else { throw WordTransferError.malformed }

        let links = DocxTransfer.elements(relationshipsRoot)
        let footnoteLinks = links.filter { $0.attribute(forName: "Type")?.stringValue == linkType }
        guard footnoteLinks.count <= 1 else { throw WordTransferError.malformed }
        let path: String
        let footnotes: XMLDocument
        var parts: [String: Data] = [:]
        if let link = footnoteLinks.first {
            guard link.attribute(forName: "TargetMode")?.stringValue != "External",
                  let target = link.attribute(forName: "Target")?.stringValue, !target.isEmpty,
                  !target.contains("\\"), !target.contains(":"), !target.split(separator: "/").contains("..") else {
                throw WordTransferError.malformed
            }
            path = target.hasPrefix("/") ? String(target.dropFirst()) : directory + target
            guard let entry = archive[path] else { throw WordTransferError.malformed }
            footnotes = try WordPackage.readXML(archive, entry: entry)
        } else {
            let usedIDs = Set(links.compactMap { $0.attribute(forName: "Id")?.stringValue })
            let id = (1...links.count + 1).map { "rId\($0)" }.first { !usedIDs.contains($0) }
            guard let id else { throw WordTransferError.malformed }
            var target = "\(kind)s.xml"
            var suffix = 1
            while archive[directory + target] != nil {
                target = "\(kind)s\(suffix).xml"
                suffix += 1
            }
            path = directory + target
            let reference = """
            <Relationship xmlns="\(WordPackage.relationshipsNamespace)" Id="\(id)" Type="\(linkType)" Target="\(target)"/>
            """
            relationshipsRoot.addChild(try XMLElement(xmlString: reference))
            parts[relationshipsPath] = relationships.xmlData

            guard let contentTypes = archive["[Content_Types].xml"] else { throw WordTransferError.malformed }
            let types = try WordPackage.readXML(archive, entry: contentTypes)
            guard let typesRoot = types.rootElement(), typesRoot.localName == "Types",
                  typesRoot.uri == WordPackage.contentTypesNamespace else { throw WordTransferError.malformed }
            let type = "application/vnd.openxmlformats-officedocument.wordprocessingml.\(kind)s+xml"
            let partName = DocxTransfer.escaped(path).replacingOccurrences(of: "\"", with: "&quot;")
            let override = """
            <Override xmlns="\(WordPackage.contentTypesNamespace)" PartName="/\(partName)" ContentType="\(type)"/>
            """
            typesRoot.addChild(try XMLElement(xmlString: override))
            parts["[Content_Types].xml"] = types.xmlData

            footnotes = try XMLDocument(xmlString: """
            <w:\(kind)s xmlns:w="\(namespace)">
                <w:\(kind) w:id="-1" w:type="separator"><w:p><w:r><w:separator/></w:r></w:p></w:\(kind)>
                <w:\(kind) w:id="0" w:type="continuationSeparator"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:\(kind)>
            </w:\(kind)s>
            """, options: [])
        }

        guard let root = footnotes.rootElement(), root.localName == kind + "s", root.uri == namespace else {
            throw WordTransferError.malformed
        }
        return (path,footnotes,parts)
    }

    static func add(_ source: String, in archive: Archive, documentPath: String, main: XMLElement) throws -> Insertion {
        let lines = try Self.lines(source)
        var (path,footnotes,parts) = try notePart("footnote", archive:archive, documentPath:documentPath)
        guard let root = footnotes.rootElement() else { throw WordTransferError.malformed }
        let references = try main.nodes(forXPath: ".//*[local-name()='footnoteReference']").compactMap { $0 as? XMLElement }
        let nodes = DocxTransfer.wordChildren(root, named: "footnote") + references
        let used = Set(nodes.compactMap { DocxTransfer.attribute("id", of: $0).flatMap(Int.init) })
        guard let id = (1...used.count + 1).first(where: { !used.contains($0) }) else { throw WordTransferError.malformed }
        let paragraphs = Self.paragraphs(lines, includeMarker: true)
        let note = try XMLElement(xmlString: """
        <w:footnote xmlns:w="\(namespace)" w:id="\(id)">\(paragraphs)</w:footnote>
        """)
        root.addChild(note)
        parts[path] = footnotes.xmlData
        return Insertion(id: id, parts: parts)
    }

    private static func paragraphs(_ lines: [String], includeMarker: Bool) -> String {
        lines.enumerated().map { index, line in
            let prefix = includeMarker && index == 0 ? superscript("<w:footnoteRef/>") : ""
            let value = DocxTransfer.wordText((includeMarker && index == 0 ? " " : "") + line)
            return #"<w:p><w:pPr><w:pStyle w:val="FootnoteText"/></w:pPr>"# + prefix + "<w:r>\(value)</w:r></w:p>"
        }.joined()
    }

    static func update(_ note: XMLElement, lines: [String]) throws {
        let unsupported = WordTransferError.incompatible("脚注含有域、修订或其他复杂内容，无法安全修改。")
        let existing = DocxTransfer.wordChildren(note, named: "p")
        guard existing.count == DocxTransfer.elements(note).count, !existing.isEmpty else { throw unsupported }
        for (index, paragraph) in existing.enumerated() {
            var texts: [XMLElement] = []
            var separators: [XMLElement] = []
            var old = ""
            for run in DocxTransfer.elements(paragraph) {
                guard run.uri == namespace else { throw unsupported }
                if run.localName == "pPr" { continue }
                guard run.localName == "r" else { throw unsupported }
                for item in DocxTransfer.elements(run) {
                    guard item.uri == namespace else { throw unsupported }
                    switch item.localName {
                    case "rPr", "lastRenderedPageBreak": continue
                    case "footnoteRef" where index == 0: continue
                    case "t":
                        texts.append(item)
                        old += item.stringValue ?? ""
                    case "tab", "br", "cr":
                        guard DocxTransfer.attribute("type", of: item) == nil else { throw unsupported }
                        separators.append(item)
                        old += item.localName == "tab" ? "\t" : "\n"
                    default: throw unsupported
                    }
                }
            }
            guard index < lines.count else {
                paragraph.detach()
                continue
            }
            let lead = index == 0 ? String(old.prefix(while: { $0 == " " || $0 == "\t" })) : ""
            let value = lead + lines[index]
            if old.utf8.elementsEqual(value.utf8) { continue }
            if texts.isEmpty {
                for separator in separators { separator.detach() }
                try WordOriginalFile.write(value, to: paragraph)
            } else if separators.isEmpty || (lead.hasPrefix("\t") && separators.count == 1 && separators[0].localName == "tab") {
                let body = separators.isEmpty ? value : String(value.dropFirst())
                try reviseRuns(texts, to: body)
            } else {
                let keepTab = lead == "\t" && separators.first?.localName == "tab"
                for separator in separators.dropFirst(keepTab ? 1 : 0) { separator.detach() }
                try WordOriginalFile.write(keepTab ? lines[index] : value, to: texts[0])
                for text in texts.dropFirst() { text.stringValue = "" }
            }
        }
        if lines.count > existing.count {
            let extra = paragraphs(Array(lines.dropFirst(existing.count)), includeMarker: false)
            let wrapper = try XMLElement(xmlString: "<w:footnote xmlns:w=\"\(namespace)\">\(extra)</w:footnote>")
            for child in DocxTransfer.elements(wrapper) {
                child.detach()
                note.addChild(child)
            }
        }
    }

    // Apply disjoint changes from right to left using the original UTF-16
    // offsets. Unchanged text nodes retain their run properties.
    private static func reviseRuns(_ texts: [XMLElement], to value: String) throws {
        if texts.count == 1 {
            try WordOriginalFile.write(value, to: texts[0])
            return
        }
        let originals = texts.map { $0.stringValue ?? "" }
        var values = originals
        var ranges: [NSRange] = []
        var offset = 0
        for part in originals {
            let length = part.utf16.count
            ranges.append(NSRange(location: offset, length: length))
            offset += length
        }
        for change in try WordTextReplacement.pageChanges(from: originals.joined(), to: value, base: 0) {
            let start = change.range.location
            let first = ranges.firstIndex { NSMaxRange($0) > start } ?? (ranges.count - 1)
            for i in first..<ranges.count {
                let span = ranges[i]
                if i != first && span.location >= NSMaxRange(change.range) { break }
                let local = NSRange(location: max(0, start - span.location),
                                    length: NSIntersectionRange(span, change.range).length)
                values[i] = (values[i] as NSString).replacingCharacters(in: local, with: i == first ? change.value : "")
            }
        }
        guard values.joined().utf8.elementsEqual(value.utf8) else { throw WordTransferError.malformed }
        for i in texts.indices where !values[i].utf8.elementsEqual(originals[i].utf8) {
            try WordOriginalFile.write(values[i], to: texts[i])
        }
    }

    static func reference(_ id: Int) throws -> XMLElement {
        let content = #"<w:footnoteReference w:id="\#(id)"/>"#
        return try XMLElement(xmlString: superscript(content, declaration: #" xmlns:w="\#(namespace)""#))
    }

    private static func superscript(_ content: String, declaration: String = "") -> String {
        #"<w:r\#(declaration)><w:rPr><w:vertAlign w:val="superscript"/></w:rPr>\#(content)</w:r>"#
    }
}
