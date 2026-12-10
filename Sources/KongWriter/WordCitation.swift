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
            ?? XMLDocument(xmlString: "<Relationships xmlns=\"\(WordPackage.relationshipsNamespace)\"/>", options: [])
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
            let reference = """
            <Relationship xmlns="\(WordPackage.relationshipsNamespace)" Id="\(id)" Type="\(relationshipType)" Target="\(target)"/>
            """
            relationshipsRoot.addChild(try XMLElement(xmlString: reference))
            parts[relationshipsPath] = relationships.xmlData

            guard let contentTypes = archive["[Content_Types].xml"] else { throw WordTransferError.malformed }
            let types = try WordPackage.readXML(archive, entry: contentTypes)
            guard let typesRoot = types.rootElement(), typesRoot.localName == "Types",
                  typesRoot.uri == WordPackage.contentTypesNamespace else { throw WordTransferError.malformed }
            let type = "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml"
            let partName = DocxTransfer.escaped(path).replacingOccurrences(of: "\"", with: "&quot;")
            let override = """
            <Override xmlns="\(WordPackage.contentTypesNamespace)" PartName="/\(partName)" ContentType="\(type)"/>
            """
            typesRoot.addChild(try XMLElement(xmlString: override))
            parts["[Content_Types].xml"] = types.xmlData

            footnotes = try XMLDocument(xmlString: """
            <w:footnotes xmlns:w="\(namespace)">
                <w:footnote w:id="-1" w:type="separator"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>
                <w:footnote w:id="0" w:type="continuationSeparator"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>
            </w:footnotes>
            """, options: [])
        }

        guard let root = footnotes.rootElement(), root.localName == "footnotes", root.uri == namespace else {
            throw WordTransferError.malformed
        }
        let references = try main.nodes(forXPath: ".//*[local-name()='footnoteReference']").compactMap { $0 as? XMLElement }
        let nodes = DocxTransfer.wordChildren(root, named: "footnote") + references
        let used = Set(nodes.compactMap { DocxTransfer.attribute("id", of: $0).flatMap(Int.init) })
        guard let id = (1...used.count + 1).first(where: { !used.contains($0) }) else { throw WordTransferError.malformed }
        let lines = citation.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let paragraphs = lines.enumerated().map { index, line in
            let prefix = index == 0 ? superscript("<w:footnoteRef/>") : ""
            let value = DocxTransfer.wordText((index == 0 ? " " : "") + line)
            return #"<w:p><w:pPr><w:pStyle w:val="FootnoteText"/></w:pPr>"# + prefix + "<w:r>\(value)</w:r></w:p>"
        }.joined()
        let note = try XMLElement(xmlString: """
        <w:footnote xmlns:w="\(namespace)" w:id="\(id)">\(paragraphs)</w:footnote>
        """)
        root.addChild(note)
        parts[path] = footnotes.xmlData
        return Insertion(id: id, parts: parts)
    }

    static func reference(_ id: Int) throws -> XMLElement {
        let content = #"<w:footnoteReference w:id="\#(id)"/>"#
        return try XMLElement(xmlString: superscript(content, declaration: #" xmlns:w="\#(namespace)""#))
    }

    private static func superscript(_ content: String, declaration: String = "") -> String {
        #"<w:r\#(declaration)><w:rPr><w:vertAlign w:val="superscript"/></w:rPr>\#(content)</w:r>"#
    }
}
