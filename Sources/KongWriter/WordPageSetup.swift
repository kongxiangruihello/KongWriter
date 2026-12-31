import AppKit
import ZIPFoundation

@MainActor
final class WordPageSetup: ObservableObject, Identifiable {
    enum Action { case layout, page, section }
    struct Values: Equatable {
        var width = 215.9, height = 279.4
        var left = 25.4, right = 25.4, top = 25.4, bottom = 25.4, gutter = 0.0
        var first = false, even = false, mirror = false
        var numbering = "decimal"
        var start = 1
        var restart = false
        var labels: [String:String] = [:]
        var landscape: Bool { width > height }
        var valid: Bool {
            [left,right,top,bottom,gutter].allSatisfy { $0.isFinite && $0 >= 0 } &&
            max(left+gutter,right) <= width/3 && max(top,bottom) <= height/3 &&
            (!restart || (1...999999).contains(start))
        }
    }
    let id = UUID()
    let revision: UInt64
    let block: Int
    let ordinal: Int
    let initial: Values
    let protected: Set<String>
    @Published var values: Values

    private static let w = DocxTransfer.wordNamespace
    private static let r = DocxTransfer.officeRelationships
    private static let rel = WordPackage.relationshipsNamespace
    private static let types = WordPackage.contentTypesNamespace
    private static let order = ["headerReference","footerReference","footnotePr","endnotePr","type","pgSz","pgMar",
                                "paperSrc","pgBorders","lnNumType","pgNumType","cols","formProt","vAlign",
                                "noEndnote","titlePg","textDirection","bidi","rtlGutter","docGrid","printerSettings","sectPrChange"]
    private static func prop(_ key:String, _ section:XMLElement) -> XMLElement {
        WordFormat.child(key,in:section,before:Set(order.drop { $0 != key }.dropFirst()))
    }
    private static func child(_ key:String, _ parent:XMLElement?) -> XMLElement? {
        DocxTransfer.wordChildren(parent,named:key).first
    }
    private static func attr(_ key:String, _ node:XMLElement?) -> String? {
        node.flatMap { DocxTransfer.attribute(key,of:$0) }
    }
    private static func flag(_ key:String, _ parent:XMLElement?) -> Bool {
        guard let node = child(key,parent) else { return false }
        return !["0","false","off"].contains(attr("val",node) ?? "1")
    }
    struct Package {
        let archive: Archive
        let main: XMLDocument
        let body: XMLElement
        let links: XMLDocument
        let directory: String
        let relPath: String
        let section: XMLElement
        let sections: [XMLElement]
        let anchor: XMLElement
        let ordinal: Int
    }

    private static func package(_ file: WordOriginalFile, _ block: Int) throws -> Package {
        let archive = try Archive(data:file.encoded(),accessMode:.read)
        guard let item = archive[file.entry] else { throw WordTransferError.malformed }
        let main = try WordPackage.readXML(archive,entry:item)
        guard let body = child("body",main.rootElement()) else { throw WordTransferError.malformed }
        let blocks = DocxTransfer.elements(body)
        guard blocks.indices.contains(block), ["p","tbl"].contains(blocks[block].localName ?? "") else {
            throw WordTransferError.incompatible("请先将光标放到普通正文或表格内。")
        }
        var sections: [XMLElement] = []
        var ordinal = 0
        for (i,p) in blocks.enumerated() where p.localName == "p" {
            if let sect = child("sectPr",child("pPr",p)) {
                sections.append(sect)
                if i < block { ordinal += 1 }
            }
        }
        sections.append(WordFormat.child("sectPr",in:body))
        let name = String(file.entry.split(separator:"/").last ?? "")
        let dir = String(file.entry.dropLast(name.count))
        let path = dir+"_rels/"+name+".rels"
        let links = try archive[path].map { try WordPackage.readXML(archive,entry:$0) }
            ?? XMLDocument(xmlString:"<Relationships xmlns=\"\(rel)\"/>",options:[])
        guard links.rootElement()?.uri == rel else { throw WordTransferError.malformed }
        return Package(archive:archive,main:main,body:body,links:links,directory:dir,relPath:path,
                       section:sections[ordinal],sections:sections,anchor:blocks[block],ordinal:ordinal)
    }

    private static func part(_ kind:String, _ pack:Package, id:String? = nil) throws -> (String,XMLDocument)? {
        guard let link = DocxTransfer.elements(pack.links.rootElement()).first(where:{
            $0.attribute(forName:"Type")?.stringValue == r+"/"+kind &&
                (id == nil || $0.attribute(forName:"Id")?.stringValue == id)
        }) else { return nil }
        guard link.attribute(forName:"TargetMode")?.stringValue != "External",
              let target = link.attribute(forName:"Target")?.stringValue,
              !target.contains(":"), !target.contains("\\"), !target.split(separator:"/").contains("..") else {
            throw WordTransferError.malformed
        }
        let path = target.hasPrefix("/") ? String(target.dropFirst()) : pack.directory+target
        guard let item = pack.archive[path] else { throw WordTransferError.malformed }
        return (path,try WordPackage.readXML(pack.archive,entry:item))
    }

    private static func label(_ root:XMLElement) -> String? {
        let paragraphs = DocxTransfer.wordChildren(root,named:"p")
        guard paragraphs.count == 1, DocxTransfer.elements(root).count == 1 else { return nil }
        var result = ""
        for node in DocxTransfer.elements(paragraphs[0]) {
            switch node.localName {
            case "pPr": continue
            case "r":
                for item in DocxTransfer.elements(node) {
                    if item.localName == "t" { result += item.stringValue ?? "" }
                    else if item.localName != "rPr" { return nil }
                }
            case "fldSimple":
                let field = attr("instr",node)?.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
                if field == "PAGE" { result += "{页码}" }
                else if field == "NUMPAGES" { result += "{总页数}" }
                else { return nil }
            default: return nil
            }
        }
        return result
    }

    init(file: WordOriginalFile, position: Int, revision: UInt64) throws {
        self.revision = revision
        let block = try file.figureBlock(at:position)
        self.block = block
        let pack = try Self.package(file,block)
        ordinal = pack.ordinal
        let section = pack.section
        let size = Self.child("pgSz",section), margins = Self.child("pgMar",section)
        let settings = try Self.part("settings",pack)?.1.rootElement()
        func mm(_ key:String, _ node:XMLElement?, _ fallback:Double) -> Double {
            guard let raw = Self.attr(key,node), let n = Int(raw) else { return fallback }
            return (Double(n)*25.4/1440*100).rounded()/100
        }
        var v = Values()
        v.width = mm("w",size,v.width)
        v.height = mm("h",size,v.height)
        v.left = mm("left",margins,v.left)
        v.right = mm("right",margins,v.right)
        v.top = mm("top",margins,v.top)
        v.bottom = mm("bottom",margins,v.bottom)
        v.gutter = mm("gutter",margins,0)
        v.first = Self.flag("titlePg",section)
        v.even = Self.flag("evenAndOddHeaders",settings)
        v.mirror = Self.flag("mirrorMargins",settings)
        let numbering = Self.child("pgNumType",section)
        v.numbering = pack.sections.prefix(pack.ordinal+1).compactMap { Self.attr("fmt",Self.child("pgNumType",$0)) }.last ?? "decimal"
        if let n = Self.attr("start",numbering).flatMap(Int.init) { v.start = n; v.restart = true }
        var locked = Set<String>()
        for kind in ["header","footer"] {
            for variant in ["default","even","first"] {
                let key = kind+variant
                let reference = pack.sections.prefix(pack.ordinal+1).reversed().compactMap { section in
                    DocxTransfer.wordChildren(section,named:kind+"Reference").first { Self.attr("type",$0) == variant }
                }.first
                guard let reference else { continue }
                guard let id = reference.attribute(forLocalName:"id",uri:Self.r)?.stringValue,
                      let root = try Self.part(kind,pack,id:id)?.1.rootElement(), let text = Self.label(root) else {
                    locked.insert(key)
                    continue
                }
                v.labels[key] = text
            }
        }
        initial = v
        values = v
        protected = locked
    }

    func build(_ file: WordOriginalFile, action:Action) throws -> WordOriginalFile {
        let pack = try Self.package(file,block)
        let section = pack.section
        var changes: [String:Data] = [:]
        switch action {
        case .page:
            guard pack.anchor.localName == "p" else { throw WordTransferError.incompatible("请在正文段落前分页。") }
            let br = try XMLElement(xmlString:"<w:r xmlns:w=\"\(Self.w)\"><w:br w:type=\"page\"/></w:r>")
            let offset = Self.child("pPr",pack.anchor).map { $0.index+1 } ?? 0
            pack.anchor.insertChild(br,at:offset)
        case .section:
            guard pack.anchor.localName == "p", Self.child("sectPr",Self.child("pPr",pack.anchor)) == nil,
                  DocxTransfer.elements(pack.body).contains(where: { $0.index > pack.anchor.index && ["p","tbl"].contains($0.localName ?? "") }),
                  let prior = section.copy() as? XMLElement else {
                throw WordTransferError.incompatible("请在后面仍有正文、且没有分节符的段落末尾分节。")
            }
            let props = WordFormat.child("pPr",in:pack.anchor,first:true)
            let offset = Self.child("pPrChange",props)?.index ?? props.childCount
            props.insertChild(prior,at:offset)
            WordFormat.set("val","nextPage",on:Self.prop("type",section))
            Self.child("pgNumType",section)?.attribute(forLocalName:"start",uri:Self.w)?.detach()
        case .layout:
            guard values.valid, (50...1000).contains(values.width), (50...1000).contains(values.height) else {
                throw WordTransferError.incompatible("请检查纸张、页边距和起始页码。每侧边距含装订线不能超过对应纸边的三分之一。")
            }
            func twips(_ mm:Double) -> String { String(Int((mm*1440/25.4).rounded())) }
            if values.width != initial.width || values.height != initial.height {
                let size = Self.prop("pgSz",section)
                WordFormat.set("w",twips(values.width),on:size)
                WordFormat.set("h",twips(values.height),on:size)
                WordFormat.set("orient",values.landscape ? "landscape" : "portrait",on:size)
                size.attribute(forLocalName:"code",uri:Self.w)?.detach()
            }
            let sides = [("left",values.left,initial.left),("right",values.right,initial.right),
                         ("top",values.top,initial.top),("bottom",values.bottom,initial.bottom),
                         ("gutter",values.gutter,initial.gutter)]
            if sides.contains(where: { $0.1 != $0.2 }) {
                let m = Self.prop("pgMar",section)
                for (key,val,old) in sides where val != old || Self.attr(key,m) == nil { WordFormat.set(key,twips(val),on:m) }
                for key in ["header","footer"] where Self.attr(key,m) == nil { WordFormat.set(key,"720",on:m) }
            }
            if values.first != initial.first {
                if values.first { WordFormat.set("val","1",on:Self.prop("titlePg",section)) }
                else { Self.child("titlePg",section)?.detach() }
            }
            if values.numbering != initial.numbering || values.restart != initial.restart || values.start != initial.start {
                let n = Self.prop("pgNumType",section)
                WordFormat.set("fmt",values.numbering,on:n)
                if values.restart { WordFormat.set("start",String(values.start),on:n) }
                else { n.attribute(forLocalName:"start",uri:Self.w)?.detach() }
            }
            try writeParts(pack,changes:&changes)
        }
        changes[file.entry] = pack.main.xmlData
        let bytes = try WordPackage.rewrite(pack.archive,replacing:changes)
        guard let result = try DocxTransfer.openOriginal(bytes).original,
              result.text.string.utf8.elementsEqual(file.text.string.utf8), result.footnotes == file.footnotes else {
            throw WordTransferError.incompatible("页面设置回读时正文或脚注发生变化，已保留原稿。")
        }
        return result
    }
}

extension WordPageSetup {
    private func writeParts(_ pack:Package, changes:inout [String:Data]) throws {
        guard let links = pack.links.rootElement(), let item = pack.archive["[Content_Types].xml"] else { throw WordTransferError.malformed }
        let manifest = try WordPackage.readXML(pack.archive,entry:item)
        guard let types = manifest.rootElement(), types.uri == Self.types else { throw WordTransferError.malformed }
        var added = false
        func create(_ kind:String, _ data:Data) throws -> String {
            let token = UUID().uuidString
            let id = "rIdKW"+token
            let name = "KW-"+kind+"-"+token+".xml"
            let path = pack.directory+name
            changes[path] = data
            links.addChild(try XMLElement(xmlString:"<Relationship xmlns=\"\(Self.rel)\" Id=\"\(id)\" Type=\"\(Self.r)/\(kind)\" Target=\"\(name)\"/>"))
            let escaped = DocxTransfer.escaped(path).replacingOccurrences(of:"\"",with:"&quot;")
            types.addChild(try XMLElement(xmlString:"<Override xmlns=\"\(Self.types)\" PartName=\"/\(escaped)\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.\(kind)+xml\"/>"))
            added = true
            return id
        }
        if values.even != initial.even || values.mirror != initial.mirror {
            let original = try Self.part("settings",pack)
            let doc = try original?.1 ?? XMLDocument(xmlString:"<w:settings xmlns:w=\"\(Self.w)\"/>",options:[])
            guard let root = doc.rootElement(), root.localName == "settings" else { throw WordTransferError.malformed }
            for (key,value,old) in [("mirrorMargins",values.mirror,initial.mirror),("evenAndOddHeaders",values.even,initial.even)] where value != old {
                Self.child(key,root)?.detach()
                if value {
                    let predecessors: Set<String> = ["writeProtection","view","zoom","removePersonalInformation","removeDateAndTime","doNotDisplayPageBoundaries","displayBackgroundShape","printPostScriptOverText","printFractionalCharacterWidth","printFormsDataOnly","embedTrueTypeFonts","embedSystemFonts","saveSubsetFonts","saveFormsData"]
                    let following: Set<String> = ["bookFoldRevPrinting","bookFoldPrinting","bookFoldPrintingSheets","drawingGridHorizontalSpacing","displayHorizontalDrawingGridEvery","characterSpacingControl","compat","footnotePr","endnotePr","rsids","mathPr","themeFontLang","clrSchemeMapping","decimalSymbol","listSeparator"]
                    let index = DocxTransfer.elements(root).first { node in
                        let name = node.localName ?? ""
                        return key == "mirrorMargins" ? !predecessors.contains(name) : following.contains(name)
                    }?.index ?? root.childCount
                    root.insertChild(try XMLElement(xmlString:"<w:\(key) xmlns:w=\"\(Self.w)\"/>"),at:index)
                }
            }
            if let original { changes[original.0] = doc.xmlData }
            else { _ = try create("settings",doc.xmlData) }
        }
        for kind in ["header","footer"] {
            for variant in ["default","first","even"] {
                let key = kind+variant
                let label = values.labels[key] ?? ""
                guard label != (initial.labels[key] ?? "") else { continue }
                guard !protected.contains(key), label.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 0xfffe && $0.value != 0xffff }) else {
                    throw WordTransferError.incompatible("复杂页眉页脚已保留，请使用单行文本。")
                }
                let root = kind == "header" ? "hdr" : "ftr"
                var content = "<w:r><w:t xml:space=\"preserve\">"+DocxTransfer.escaped(label)+"</w:t></w:r>"
                for (marker,field) in [("{页码}","PAGE"),("{总页数}","NUMPAGES")] {
                    content = content.replacingOccurrences(of:marker,with:"</w:t></w:r><w:fldSimple w:instr=\" \(field) \"><w:r><w:t>1</w:t></w:r></w:fldSimple><w:r><w:t xml:space=\"preserve\">")
                }
                let doc = try XMLDocument(xmlString:"<w:\(root) xmlns:w=\"\(Self.w)\"><w:p><w:pPr><w:jc w:val=\"center\"/></w:pPr>\(content)</w:p></w:\(root)>",options:[])
                let refs = DocxTransfer.wordChildren(pack.section,named:kind+"Reference").filter { Self.attr("type",$0) == variant }
                // Reuse only private parts owned by this section. Imported and linked parts stay intact.
                if let old = refs.first?.attribute(forLocalName:"id",uri:Self.r)?.stringValue,
                   old.hasPrefix("rIdKW"), let part = try Self.part(kind,pack,id:old),
                   part.0.hasPrefix(pack.directory+"KW-"+kind+"-"),
                   pack.sections.flatMap({ DocxTransfer.wordChildren($0,named:kind+"Reference") }).filter({
                       $0.attribute(forLocalName:"id",uri:Self.r)?.stringValue == old
                   }).count == 1 {
                    changes[part.0] = doc.xmlData
                    continue
                }
                let newID = try create(kind,doc.xmlData)
                for ref in refs { ref.detach() }
                let reference = try XMLElement(xmlString:"<w:\(kind)Reference xmlns:w=\"\(Self.w)\" xmlns:r=\"\(Self.r)\" w:type=\"\(variant)\" r:id=\"\(newID)\"/>")
                let slot = DocxTransfer.elements(pack.section).first { $0.localName != "headerReference" }?.index ?? pack.section.childCount
                pack.section.insertChild(reference,at:slot)
            }
        }
        if added {
            changes[pack.relPath] = pack.links.xmlData
            changes["[Content_Types].xml"] = manifest.xmlData
        }
    }
}
