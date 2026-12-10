import Foundation
import ZIPFoundation

@MainActor
enum WordCitation {
    private static let namespace = DocxTransfer.wordNamespace
    private static let relationshipType = DocxTransfer.officeRelationships + "/footnotes"

    struct Insertion {
        let id: Int
        let parts: [String: Data]
    }

    static func add(_ source: String, in archive: Archive, documentPath: String, main: XMLElement) throws -> Insertion {
        let citation = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !citation.isEmpty,
              citation.unicodeScalars.allSatisfy({ ($0.value >= 0x20 && $0.value != 0xfffe && $0.value != 0xffff) ||
                                                  [0x09, 0x0a, 0x0d].contains($0.value) }) else {
            throw WordTransferError.incompatible("请填写可保存为脚注的引用出处。")
        }

        let components = documentPath.split(separator: "/")
        guard let filename = components.last else { throw WordTransferError.malformed }
        let directory = components.dropLast().map { String($0) + "/" }.joined()
        let relationshipsPath = directory + "_rels/" + filename + ".rels"
        let relationships = try archive[relationshipsPath].map { try WordPackage.readXML(archive, entry: $0) }
            ?? newDocument("Relationships", namespace: WordPackage.relationshipsNamespace)
        guard let relationshipsRoot = relationships.rootElement(), relationshipsRoot.localName == "Relationships",
              relationshipsRoot.uri == WordPackage.relationshipsNamespace else { throw WordTransferError.malformed }

        let links = DocxTransfer.elements(relationshipsRoot)
        let footnoteLinks = links.filter { $0.attribute(forName: "Type")?.stringValue == relationshipType }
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
            var target = "footnotes.xml"
            var suffix = 1
            while archive[directory + target] != nil {
                target = "footnotes\(suffix).xml"
                suffix += 1
            }
            path = directory + target
            let link = XMLElement(name: "Relationship", uri: WordPackage.relationshipsNamespace)
            addAttribute("Id", id, to: link)
            addAttribute("Type", relationshipType, to: link)
            addAttribute("Target", target, to: link)
            relationshipsRoot.addChild(link)
            parts[relationshipsPath] = relationships.xmlData

            guard let contentTypes = archive["[Content_Types].xml"] else { throw WordTransferError.malformed }
            let types = try WordPackage.readXML(archive, entry: contentTypes)
            guard let typesRoot = types.rootElement(), typesRoot.localName == "Types",
                  typesRoot.uri == WordPackage.contentTypesNamespace else { throw WordTransferError.malformed }
            let override = XMLElement(name: "Override", uri: WordPackage.contentTypesNamespace)
            addAttribute("PartName", "/" + path, to: override)
            addAttribute("ContentType", "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml", to: override)
            typesRoot.addChild(override)
            parts["[Content_Types].xml"] = types.xmlData

            footnotes = newDocument("w:footnotes", namespace: namespace)
            if let root = footnotes.rootElement() {
                root.addChild(separator("separator", id: -1))
                root.addChild(separator("continuationSeparator", id: 0))
            }
        }

        guard let root = footnotes.rootElement(), root.localName == "footnotes", root.uri == namespace else {
            throw WordTransferError.malformed
        }
        let references = try main.nodes(forXPath: ".//*[local-name()='footnoteReference']").compactMap { $0 as? XMLElement }
        let nodes = DocxTransfer.wordChildren(root, named: "footnote") + references
        let used = Set(nodes.compactMap { DocxTransfer.attribute("id", of: $0).flatMap(Int.init) })
        guard let id = (1...used.count + 1).first(where: { !used.contains($0) }) else { throw WordTransferError.malformed }
        let note = word("footnote")
        setID(id, on: note)
        let lines = citation.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let paragraph = word("p")
            let properties = word("pPr")
            let style = word("pStyle")
            addAttribute("w:val", "FootnoteText", to: style, namespace: namespace)
            properties.addChild(style)
            paragraph.addChild(properties)
            if index == 0 { paragraph.addChild(superscript("footnoteRef")) }
            let run = word("r")
            let text = word("t")
            addAttribute("xml:space", "preserve", to: text)
            text.stringValue = (index == 0 ? " " : "") + line
            run.addChild(text)
            paragraph.addChild(run)
            note.addChild(paragraph)
        }
        root.addChild(note)
        parts[path] = footnotes.xmlData
        return Insertion(id: id, parts: parts)
    }

    static func reference(_ id: Int) -> XMLElement {
        let run = superscript("footnoteReference")
        if let element = DocxTransfer.wordChildren(run, named: "footnoteReference").first { setID(id, on: element) }
        return run
    }

    private static func superscript(_ name: String) -> XMLElement {
        let run = word("r")
        let properties = word("rPr")
        let vertical = word("vertAlign")
        addAttribute("w:val", "superscript", to: vertical, namespace: namespace)
        properties.addChild(vertical)
        run.addChild(properties)
        run.addChild(word(name))
        return run
    }

    private static func separator(_ kind: String, id: Int) -> XMLElement {
        let note = word("footnote")
        setID(id, on: note)
        addAttribute("w:type", kind, to: note, namespace: namespace)
        let paragraph = word("p")
        let run = word("r")
        run.addChild(word(kind))
        paragraph.addChild(run)
        note.addChild(paragraph)
        return note
    }

    private static func word(_ name: String) -> XMLElement { XMLElement(name: "w:" + name, uri: namespace) }

    private static func setID(_ id: Int, on element: XMLElement) {
        addAttribute("w:id", String(id), to: element, namespace: namespace)
    }

    private static func addAttribute(_ name: String, _ value: String, to element: XMLElement, namespace: String? = nil) {
        let attribute = namespace.map { XMLNode.attribute(withName: name, uri: $0, stringValue: value) }
            ?? XMLNode.attribute(withName: name, stringValue: value)
        if let node = attribute as? XMLNode { element.addAttribute(node) }
    }

    private static func newDocument(_ root: String, namespace: String) -> XMLDocument {
        XMLDocument(rootElement: XMLElement(name: root, uri: namespace))
    }
}
