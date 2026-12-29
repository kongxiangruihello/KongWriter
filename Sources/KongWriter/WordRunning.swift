import Foundation
import ZIPFoundation

extension WordOriginalFile {
    // A shared default part is safe to edit only when all pages use it.
    func runningText(_ kind: String) throws -> String {
        try runningPart(kind, replacement: nil).text
    }

    func editingRunning(_ kind: String, value: String) throws -> WordOriginalFile {
        guard value.unicodeScalars.allSatisfy({ $0.value >= 32 && ![0x2028, 0x2029, 0xfffe, 0xffff].contains($0.value) }) else {
            throw WordTransferError.incompatible("页眉和页脚仅支持单行文字。")
        }
        let result = try runningPart(kind, replacement: value)
        if result.text.utf8.elementsEqual(value.utf8) { return self }
        guard let data = result.output, let revised = try DocxTransfer.openOriginal(data).original,
              revised.text.string.utf8.elementsEqual(text.string.utf8), revised.footnotes == footnotes,
              try revised.runningText(kind).utf8.elementsEqual(value.utf8) else {
            throw WordTransferError.incompatible("页眉页脚未能完整保存，已保留原稿。")
        }
        return revised
    }

    private func runningPart(_ kind: String, replacement: String?) throws -> (text: String, output: Data?) {
        let unsupported = WordTransferError.incompatible("仅支持单节、各页相同的简单文字页眉页脚。分节、域和复杂格式已保留。")
        let archive = try Archive(data: encoded(), accessMode: .read)
        guard ["header", "footer"].contains(kind), let item = archive[entry] else { throw WordTransferError.malformed }
        let main = try WordPackage.readXML(archive, entry: item)
        let word = DocxTransfer.wordNamespace
        let office = DocxTransfer.officeRelationships
        let root = kind == "header" ? "hdr" : "ftr"
        guard let body = DocxTransfer.wordChildren(main.rootElement(), named: "body").first,
              let section = DocxTransfer.wordChildren(body, named: "sectPr").first,
              try main.nodes(forXPath: "//*[local-name()='sectPr']").count == 1,
              DocxTransfer.wordChildren(section, named: "titlePg").isEmpty else { throw unsupported }
        let refs = DocxTransfer.wordChildren(section, named: kind + "Reference")
        let dir = String(entry.dropLast(entry.split(separator: "/").last?.count ?? 0))
        let relPath = dir + "_rels/" + String(entry.dropFirst(dir.count)) + ".rels"
        let relNS = WordPackage.relationshipsNamespace
        let rels = try archive[relPath].map { try WordPackage.readXML(archive, entry: $0) }
            ?? XMLDocument(xmlString: "<Relationships xmlns=\"\(relNS)\"/>", options: [])
        guard let links = rels.rootElement(), links.uri == relNS else { throw WordTransferError.malformed }
        let all = DocxTransfer.elements(links)
        func localPath(_ link: XMLElement) throws -> String {
            guard link.attribute(forName: "TargetMode")?.stringValue != "External",
                  let target = link.attribute(forName: "Target")?.stringValue, !target.isEmpty,
                  !target.contains(":"), !target.contains("\\"), !target.split(separator: "/").contains("..") else { throw unsupported }
            return target.hasPrefix("/") ? String(target.dropFirst()) : dir + target
        }
        for link in all where link.attribute(forName: "Type")?.stringValue == office + "/settings" {
            guard let settings = archive[try localPath(link)] else { throw unsupported }
            let xml = try WordPackage.readXML(archive, entry: settings)
            guard DocxTransfer.wordChildren(xml.rootElement(), named: "evenAndOddHeaders").isEmpty else { throw unsupported }
        }
        let part: XMLDocument
        let path: String
        var changes: [String: Data] = [:]
        if let ref = refs.first {
            guard refs.count == 1, DocxTransfer.attribute("type", of: ref) == "default",
                  let id = ref.attribute(forLocalName: "id", uri: office)?.stringValue,
                  let link = all.first(where: { $0.attribute(forName: "Id")?.stringValue == id }),
                  link.attribute(forName: "Type")?.stringValue == office + "/" + kind else { throw unsupported }
            path = try localPath(link)
            guard let existing = archive[path] else { throw unsupported }
            part = try WordPackage.readXML(archive, entry: existing)
        } else {
            guard replacement != nil else { return ("", nil) }
            let id = "rId" + UUID().uuidString
            var suffix = 1
            while archive[dir + kind + String(suffix) + ".xml"] != nil { suffix += 1 }
            let target = kind + String(suffix) + ".xml"
            path = dir + target
            let reference = try XMLElement(xmlString: """
            <w:\(kind)Reference xmlns:w="\(word)" xmlns:r="\(office)" w:type="default" r:id="\(id)"/>
            """)
            section.insertChild(reference, at: 0)
            changes[entry] = main.xmlData
            links.addChild(try XMLElement(xmlString: """
            <Relationship xmlns="\(relNS)" Id="\(id)" Type="\(office)/\(kind)" Target="\(target)"/>
            """))
            changes[relPath] = rels.xmlData
            guard let typesEntry = archive["[Content_Types].xml"] else { throw unsupported }
            let types = try WordPackage.readXML(archive, entry: typesEntry)
            let ns = WordPackage.contentTypesNamespace
            guard let list = types.rootElement(), list.uri == ns,
                  !DocxTransfer.elements(list).contains(where: { $0.attribute(forName: "PartName")?.stringValue == "/" + path }) else { throw unsupported }
            let escaped = DocxTransfer.escaped(path).replacingOccurrences(of: "\"", with: "&quot;")
            list.addChild(try XMLElement(xmlString: """
            <Override xmlns="\(ns)" PartName="/\(escaped)" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.\(kind)+xml"/>
            """))
            changes["[Content_Types].xml"] = types.xmlData
            part = try XMLDocument(xmlString: """
            <w:\(root) xmlns:w="\(word)"><w:p><w:pPr><w:jc w:val="center"/></w:pPr><w:r><w:t xml:space="preserve"/></w:r></w:p></w:\(root)>
            """, options: [])
        }
        func simple(_ node: XMLElement, _ allowed: [String]) -> Bool {
            DocxTransfer.elements(node).allSatisfy { $0.uri == word && allowed.contains($0.localName ?? "") }
        }
        guard let container = part.rootElement(), container.uri == word, container.localName == root,
              simple(container, ["p"]), DocxTransfer.elements(container).count == 1,
              let paragraph = DocxTransfer.wordChildren(container, named: "p").first, simple(paragraph, ["pPr", "r"]),
              DocxTransfer.wordChildren(paragraph, named: "r").count == 1,
              let run = DocxTransfer.wordChildren(paragraph, named: "r").first, simple(run, ["rPr", "t"]),
              DocxTransfer.wordChildren(run, named: "t").count == 1,
              let node = DocxTransfer.wordChildren(run, named: "t").first else { throw unsupported }
        let old = node.stringValue ?? ""
        guard let replacement else { return (old, nil) }
        node.stringValue = replacement
        if node.attribute(forName: "xml:space") == nil {
            node.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
        }
        changes[path] = part.xmlData
        return (old, try WordPackage.rewrite(archive, replacing: changes))
    }
}
