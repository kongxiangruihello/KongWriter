import Foundation
import ZIPFoundation

extension WordReview {
    @MainActor
    final class Comments {
        let owner: WordReview
        let comments: XMLDocument
        let extra: XMLDocument
        let links: XMLDocument
        let archive: Archive
        let dir: String
        let relPath: String
        let mainPath: String
        let extPath: String
        let modern: Bool
        var records: [String:XMLElement] = [:]
        var metadata: [String:XMLElement] = [:]
        var paragraphs: [String:String] = [:]

        init(_ review: WordReview) throws {
            owner = review
            let archive = try Archive(data:review.file.bytes,accessMode:.read)
            self.archive = archive
            let entry = review.file.entry
            let name = String(entry.split(separator:"/").last ?? "")
            let dir = String(entry.dropLast(name.count))
            self.dir = dir
            let path = dir+"_rels/"+name+".rels"
            relPath = path
            let links = try archive[path].map { try WordPackage.readXML(archive,entry:$0) }
                ?? XMLDocument(xmlString:"<Relationships xmlns=\"\(WordPackage.relationshipsNamespace)\"/>",options:[])
            self.links = links
            let all = DocxTransfer.elements(links.rootElement())
            modern = all.contains { ($0.attribute(forName:"Type")?.stringValue ?? "").contains("commentsIds") || ($0.attribute(forName:"Type")?.stringValue ?? "").contains("commentsExtensible") }
            func load(_ type:String,_ fallback:String,_ empty:String) throws -> (String,XMLDocument) {
                guard let link = all.first(where:{ $0.attribute(forName:"Type")?.stringValue == type }) else {
                    guard archive[dir+fallback] == nil else { throw WordReview.protected }
                    return (dir+fallback,try XMLDocument(xmlString:empty,options:[]))
                }
                guard link.attribute(forName:"TargetMode")?.stringValue != "External",
                      let target = link.attribute(forName:"Target")?.stringValue, !target.contains(":"),
                      !target.contains("\\"), !target.split(separator:"/").contains("..") else { throw WordReview.protected }
                let part = target.hasPrefix("/") ? String(target.dropFirst()) : dir+target
                guard let item = archive[part] else { throw WordReview.protected }
                return (part,try WordPackage.readXML(archive,entry:item))
            }
            (mainPath,comments) = try load(WordReview.office+"/comments","comments.xml","<w:comments xmlns:w=\"\(WordReview.ns)\"/>")
            (extPath,extra) = try load(WordReview.extended,"commentsExtended.xml","<w15:commentsEx xmlns:w15=\"\(WordReview.w15)\"/>")
            guard comments.rootElement()?.localName == "comments",extra.rootElement()?.localName == "commentsEx" else { throw WordReview.protected }
            for node in DocxTransfer.wordChildren(comments.rootElement(),named:"comment") {
                guard let id = DocxTransfer.attribute("id",of:node), records[id] == nil else { throw WordReview.protected }
                records[id] = node
                if let paragraph = DocxTransfer.wordChildren(node,named:"p").last,
                   let pid = paragraph.attribute(forLocalName:"paraId",uri:WordReview.w14)?.stringValue {
                    guard paragraphs[pid] == nil else { throw WordReview.protected }
                    paragraphs[pid] = id
                }
            }
            for node in DocxTransfer.elements(extra.rootElement()) {
                if let pid = node.attribute(forLocalName:"paraId",uri:WordReview.w15)?.stringValue, let id = paragraphs[pid] {
                    metadata[id] = node
                }
            }
        }

        func parent(_ id:String) -> String? {
            guard let pid = metadata[id]?.attribute(forLocalName:"paraIdParent",uri:WordReview.w15)?.stringValue else { return nil }
            return paragraphs[pid]
        }
        func simple(_ node:XMLElement) -> Bool {
            let p = DocxTransfer.wordChildren(node,named:"p")
            guard p.count == 1 else { return false }
            let runs = DocxTransfer.wordChildren(p[0],named:"r")
            return runs.count == 1 && WordReview.plain(runs[0]) && DocxTransfer.elements(p[0]).allSatisfy { ["pPr","r"].contains($0.localName ?? "") }
        }
        func list() -> [WordReviewItem] {
            records.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }.compactMap { id in
                guard let node = records[id] else { return nil }
                let parentID = parent(id)
                let done = metadata[id]?.attribute(forLocalName:"done",uri:WordReview.w15)?.stringValue
                return WordReviewItem(id:id,author:DocxTransfer.attribute("author",of:node) ?? "Word",
                    text:WordReview.text(node),range:owner.anchors[id] ?? parentID.flatMap { owner.anchors[$0] },
                    done:done == "1" || done == "true",parent:parentID,editable:!modern && simple(node))
            }
        }

        private func paraID(_ id:String) throws -> String {
            if let pid = paragraphs.first(where:{ $0.value == id })?.key { return pid }
            guard let p = DocxTransfer.wordChildren(records[id],named:"p").last else { throw WordReview.protected }
            var pid: String
            repeat { pid = String(format:"%08X",Int.random(in:1...0x7ffffffe)) } while paragraphs[pid] != nil
            if p.resolveNamespace(forName:"w14:paraId") == nil {
                p.addNamespace(XMLNode.namespace(withName:"w14",stringValue:WordReview.w14) as! XMLNode)
            }
            p.addAttribute(XMLNode.attribute(withName:"w14:paraId",uri:WordReview.w14,stringValue:pid) as! XMLNode)
            paragraphs[pid] = id
            return pid
        }
        private func state(_ id:String, parent:String? = nil, done:Bool) throws {
            let pid = try paraID(id)
            let flag = done ? "1" : "0"
            if let previous = metadata[id] {
                if let attr = previous.attribute(forLocalName:"done",uri:WordReview.w15) { attr.stringValue = flag }
                else { previous.addAttribute(XMLNode.attribute(withName:"w15:done",uri:WordReview.w15,stringValue:flag) as! XMLNode) }
                return
            }
            var link = ""
            if let parent { link = " w15:paraIdParent=\"\(try paraID(parent))\"" }
            let node = try XMLElement(xmlString:"<w15:commentEx xmlns:w15=\"\(WordReview.w15)\" w15:paraId=\"\(pid)\"\(link) w15:done=\"\(flag)\"/>")
            extra.rootElement()?.addChild(node)
            metadata[id] = node
        }
        private func add(_ value:String, parent:String?, range:NSRange) throws {
            var number = records.count
            while records[String(number)] != nil || owner.anchors[String(number)] != nil { number += 1 }
            let id = String(number)
            if let parent {
                guard records[parent] != nil else { throw WordReview.protected }
                try state(parent,done:false)
            } else { try owner.mark(range,id:id,replacement:nil) }
            let node = try XMLElement(xmlString:"<w:comment xmlns:w=\"\(WordReview.ns)\" xmlns:w14=\"\(WordReview.w14)\" w:id=\"\(id)\"><w:p><w:r><w:t xml:space=\"preserve\">\(DocxTransfer.escaped(value))</w:t></w:r></w:p></w:comment>")
            WordFormat.set("author",owner.author,on:node)
            WordFormat.set("date",ISO8601DateFormatter().string(from:Date()),on:node)
            comments.rootElement()?.addChild(node)
            records[id] = node
            try state(id,parent:parent,done:false)
        }
        func apply(_ action:WordReviewAction,range:NSRange) throws -> WordOriginalFile {
            guard !modern else { throw WordTransferError.incompatible("此文稿含新版 Word 云批注，已保留为只读。") }
            func checked(_ text:String) throws -> String {
                let value = text.trimmingCharacters(in:.whitespacesAndNewlines)
                guard (1...12000).contains(value.count),value.unicodeScalars.allSatisfy({$0.value >= 32 && $0.value != 0xfffe && $0.value != 0xffff}) else {
                    throw WordTransferError.incompatible("请输入 1 至 12000 字的单行批注。")
                }
                return value
            }
            switch action {
            case .comment(let value): try add(checked(value),parent:nil,range:range)
            case let .reply(id,value): try add(checked(value),parent:id,range:range)
            case let .edit(id,value):
                guard let node = records[id], simple(node), let t = try node.nodes(forXPath:".//*[local-name()='t']").first else { throw WordReview.protected }
                t.stringValue = try checked(value)
            case let .resolve(id,done): try state(id,done:done)
            case let .remove(id):
                guard let node = records[id],simple(node),!records.keys.contains(where:{ parent($0) == id }) else {
                    throw WordTransferError.incompatible("请先删除回复。含复杂格式的批注已保留。")
                }
                node.detach()
                metadata[id]?.detach()
                for case let marker as XMLElement in try owner.xml.nodes(forXPath:"//*[local-name()='commentRangeStart' or local-name()='commentRangeEnd' or local-name()='commentReference']") where marker.uri == WordReview.ns && DocxTransfer.attribute("id",of:marker) == id {
                    let run = marker.parent as? XMLElement
                    marker.detach()
                    if run?.localName == "r" && DocxTransfer.elements(run).allSatisfy({$0.localName == "rPr"}) { run?.detach() }
                }
            case .decide: throw WordReview.protected
            }
            guard let item = archive["[Content_Types].xml"] else { throw WordReview.protected }
            let types = try WordPackage.readXML(archive,entry:item)
            for (path,rel,mime) in [(mainPath,WordReview.office+"/comments","application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"),
                                    (extPath,WordReview.extended,"application/vnd.openxmlformats-officedocument.wordprocessingml.commentsExtended+xml")] where archive[path] == nil {
                let target = String(path.dropFirst(dir.count))
                let safe = DocxTransfer.escaped(path).replacingOccurrences(of:"\"",with:"&quot;")
                links.rootElement()?.addChild(try XMLElement(xmlString:"<Relationship xmlns=\"\(WordPackage.relationshipsNamespace)\" Id=\"rIdKW\(UUID().uuidString)\" Type=\"\(rel)\" Target=\"\(target)\"/>"))
                types.rootElement()?.addChild(try XMLElement(xmlString:"<Override xmlns=\"\(WordPackage.contentTypesNamespace)\" PartName=\"/\(safe)\" ContentType=\"\(mime)\"/>"))
                owner.changes[relPath] = links.xmlData
                owner.changes["[Content_Types].xml"] = types.xmlData
            }
            owner.changes[mainPath] = comments.xmlData
            owner.changes[extPath] = extra.xmlData
            return try owner.finish(expected:owner.file.text.string,package:true)
        }
    }
}
