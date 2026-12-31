import Foundation
import ZIPFoundation

@MainActor
struct WordNoteCommand {
    var edits: [Int:String] = [:]
    var restart = "", numbering = "", separator = "", font = ""
    var start = 0, size = 0, spacing = 0
    var conversion = ""
    var reference: Int?
    var hasStyle: Bool {
        !restart.isEmpty || !numbering.isEmpty || !separator.isEmpty || !font.isEmpty || start > 0 || size > 0 || spacing > 0
    }

    func apply(_ input:WordOriginalFile,_ selection:NSRange) throws -> WordOriginalFile {
        let file = try edits.isEmpty ? input : input.editingFootnotes(edits)
        if let reference { return try link(file,reference,selection) }
        if !conversion.isEmpty { return try convert(file) }
        guard hasStyle else { return file }
        guard !file.footnotes.isEmpty else { throw WordTransferError.incompatible("请先插入脚注。") }
        let archive = try Archive(data:file.encoded(),accessMode:.read)
        let (path,notes,extra) = try WordCitation.notePart("footnote",archive:archive,documentPath:file.entry)
        guard extra.isEmpty, let main = archive[file.entry] else { throw WordTransferError.malformed }
        let xml = try WordPackage.readXML(archive,entry:main)
        if start > 0 || !numbering.isEmpty || !restart.isEmpty {
            guard let body = DocxTransfer.wordChildren(xml.rootElement(),named:"body").first else { throw WordTransferError.malformed }
            _ = WordFormat.child("sectPr",in:body)
            let sections = try body.nodes(forXPath:"./*[local-name()='sectPr'] | ./*[local-name()='p']/*[local-name()='pPr']/*[local-name()='sectPr']")
            for case let section as XMLElement in sections where section.uri == DocxTransfer.wordNamespace {
                let props = WordFormat.child("footnotePr",in:section,before:["endnotePr","type","pgSz","pgMar","cols","docGrid","pgNumType","pgBorders","sectPrChange"])
                if !numbering.isEmpty {
                    WordFormat.set("val",numbering,on:WordFormat.child("numFmt",in:props,before:["numStart","numRestart"]))
                }
                if start > 0 { WordFormat.set("val",String(start),on:WordFormat.child("numStart",in:props,before:["numRestart"])) }
                if !restart.isEmpty { WordFormat.set("val",restart,on:WordFormat.child("numRestart",in:props)) }
            }
        }
        var found = false
        for note in DocxTransfer.wordChildren(notes.rootElement(),named:"footnote") {
            let type = DocxTransfer.attribute("type",of:note) ?? "normal"
            if type == "separator", !separator.isEmpty {
                found = true
                let p = WordFormat.child("p",in:note)
                let props = WordFormat.child("pPr",in:p,first:true)
                for child in DocxTransfer.wordChildren(props,named:"pBdr") { child.detach() }
                for run in DocxTransfer.wordChildren(p,named:"r") {
                    for mark in DocxTransfer.wordChildren(run,named:"separator") { mark.detach() }
                }
                if separator == "default" {
                    WordFormat.child("r",in:p).addChild(WordReview.element("separator"))
                } else if separator != "none" {
                    let border = WordFormat.child("pBdr",in:props,before:["spacing","ind","jc","rPr"])
                    let line = WordFormat.child("bottom",in:border)
                    WordFormat.set("val",separator,on:line)
                    WordFormat.set("sz","4",on:line)
                    WordFormat.set("color","555555",on:line)
                }
            }
            guard type == "normal" else { continue }
            for p in DocxTransfer.wordChildren(note,named:"p") {
                if spacing > 0 { try WordFormat.lineSpacing(spacing).apply(to:p) }
                for case let run as XMLElement in try p.nodes(forXPath:".//*[local-name()='r']") where run.uri == DocxTransfer.wordNamespace {
                    if !font.isEmpty { try WordFormat.font(font).apply(to:run) }
                    if size > 0 { try WordFormat.halfPoints(size).apply(to:run) }
                }
            }
        }
        if !separator.isEmpty && !found { throw WordTransferError.incompatible("原文件没有可修改的脚注分隔线。") }
        let data = try WordPackage.rewrite(archive,replacing:[file.entry:xml.xmlData,path:notes.xmlData])
        guard let result = try DocxTransfer.openOriginal(data).original, result.text.string == file.text.string,
              result.footnotes == file.footnotes, result.footnoteIDs == file.footnoteIDs else { throw WordTransferError.malformed }
        return result
    }

    private func convert(_ file:WordOriginalFile) throws -> WordOriginalFile {
        let from = conversion == "endnote" ? "footnote" : "endnote"
        let archive = try Archive(data:file.encoded(),accessMode:.read)
        guard let entry = archive[file.entry] else { throw WordTransferError.malformed }
        let xml = try WordPackage.readXML(archive,entry:entry)
        let refs = try xml.nodes(forXPath:"//*[local-name()='\(from)Reference']").compactMap { $0 as? XMLElement }
        guard !refs.isEmpty else { throw WordTransferError.incompatible("没有可转换的" + (from == "footnote" ? "脚注" : "尾注") + "。") }
        let (old,source,missing) = try WordCitation.notePart(from,archive:archive,documentPath:file.entry)
        let (new,destination,extra) = try WordCitation.notePart(conversion,archive:archive,documentPath:file.entry)
        let unsupported = WordTransferError.incompatible("注释含有复杂结构、特殊标记或关联资源，无法完整转换。原文已保留。")
        guard missing.isEmpty, old != new, let root = destination.rootElement() else { throw unsupported }
        var used = Set(DocxTransfer.wordChildren(root,named:conversion).compactMap { DocxTransfer.attribute("id",of:$0).flatMap(Int.init) })
        var entries: [Int:XMLElement] = [:]
        for item in DocxTransfer.wordChildren(source.rootElement(),named:from) where (DocxTransfer.attribute("type",of:item) ?? "normal") == "normal" {
            guard let id = DocxTransfer.attribute("id",of:item).flatMap(Int.init), entries.updateValue(item,forKey:id) == nil else { throw unsupported }
        }
        var next = 1
        var expected: [Int:String] = [:]
        for ref in refs {
            guard ref.uri == DocxTransfer.wordNamespace, ref.parent?.localName == "r",
                  DocxTransfer.attribute("customMarkFollows",of:ref) == nil,
                  let id = DocxTransfer.attribute("id",of:ref).flatMap(Int.init), let item = entries.removeValue(forKey:id),
                  DocxTransfer.elements(item).allSatisfy({ $0.localName == "p" }),
                  try item.nodes(forXPath:".//@*[namespace-uri()='\(DocxTransfer.officeRelationships)'] | .//*[local-name()='drawing' or local-name()='object' or local-name()='pict']").isEmpty
            else { throw unsupported }
            while used.contains(next) { next += 1 }
            let target = id > 0 && !used.contains(id) ? id : next
            used.insert(target)
            expected[target] = WordReview.text(item)
            for case let marker as XMLElement in try item.nodes(forXPath:".//*[local-name()='\(from)Ref']") {
                marker.name = "w:" + conversion + "Ref"
            }
            for node in [item,ref] {
                node.name = "w:" + conversion + (node === ref ? "Reference" : "")
                WordFormat.set("id",String(target),on:node)
            }
            item.detach()
            root.addChild(item)
        }
        var parts = extra
        parts[file.entry] = xml.xmlData
        parts[old] = source.xmlData
        parts[new] = destination.xmlData
        let data = try WordPackage.rewrite(archive,replacing:parts)
        let saved = try Archive(data:data,accessMode:.read)
        let (_,check,absent) = try WordCitation.notePart(conversion,archive:saved,documentPath:file.entry)
        guard absent.isEmpty, let main = saved[file.entry] else { throw unsupported }
        let reread = try WordPackage.readXML(saved,entry:main)
        let ids = try reread.nodes(forXPath:"//*[local-name()='\(conversion)Reference']").compactMap { ($0 as? XMLElement).flatMap { DocxTransfer.attribute("id",of:$0) }.flatMap(Int.init) }
        guard Set(ids).isSuperset(of:expected.keys) else { throw unsupported }
        for note in DocxTransfer.wordChildren(check.rootElement(),named:conversion) {
            if let id = DocxTransfer.attribute("id",of:note).flatMap(Int.init), let value = expected.removeValue(forKey:id),
               WordReview.text(note) != value { throw unsupported }
        }
        guard expected.isEmpty, let result = try DocxTransfer.openOriginal(data).original else { throw unsupported }
        return result
    }

    private func link(_ file:WordOriginalFile,_ number:Int,_ selection:NSRange) throws -> WordOriginalFile {
        let error = WordTransferError.incompatible("请将光标放在原脚注标记之后的普通正文文字中。")
        let pos = selection.location
        guard selection.length == 0, let id = file.footnoteIDs[number],
              let original = file.footnoteRange(for:number), pos > NSMaxRange(original) else { throw error }
        let review = try WordReview(file)
        let segments = try review.segments(file.figureBlock(at:max(0,pos-1)))
        guard let segment = segments.first(where:{ WordReview.plain($0.node) && $0.range.location <= pos && NSMaxRange($0.range) >= pos }),
              let text = DocxTransfer.wordChildren(segment.node,named:"t").first,
              let marker = try review.xml.nodes(forXPath:"//*[local-name()='footnoteReference' and @*[local-name()='id']='\(id)']").first,
              let run = marker.parent as? XMLElement, let p = run.parent as? XMLElement, p.localName == "p",
              DocxTransfer.elements(run).allSatisfy({ ["rPr","footnoteReference"].contains($0.localName ?? "") }) else { throw error }
        let bookmarks = try review.xml.nodes(forXPath:"//*[local-name()='bookmarkStart' or local-name()='bookmarkEnd']").compactMap { $0 as? XMLElement }
        let used = Set(bookmarks.compactMap { DocxTransfer.attribute("id",of:$0).flatMap(Int.init) })
        guard let key = (0...used.count).first(where:{ !used.contains($0) }) else { throw error }
        let name = "KWNote" + UUID().uuidString.replacingOccurrences(of:"-",with:"")
        let start = WordReview.element("bookmarkStart"), end = WordReview.element("bookmarkEnd")
        WordFormat.set("id",String(key),on:start)
        WordFormat.set("name",name,on:start)
        WordFormat.set("id",String(key),on:end)
        let index = run.index
        p.insertChild(end,at:index+1)
        p.insertChild(start,at:index)
        let field = try XMLElement(xmlString:"""
        <w:fldSimple xmlns:w="\(DocxTransfer.wordNamespace)" w:instr=" NOTEREF \(name) \\f \\h " w:dirty="true"><w:r><w:rPr><w:vertAlign w:val="superscript"/></w:rPr><w:t>\(number)</w:t></w:r></w:fldSimple>
        """)
        try WordOriginalFile.insertCitation(id,in:text,value:segment.value,offset:pos-segment.range.location,field:field)
        review.changes[file.entry] = review.xml.xmlData
        let expected = (file.text.string as NSString).replacingCharacters(in:selection,with:String(number))
        guard let result = try DocxTransfer.openOriginal(file.bytes,replacing:review.changes).original,
              result.text.string == expected, result.footnotes == file.footnotes, result.footnoteNumber(at:pos) == number else { throw error }
        return result
    }
}
