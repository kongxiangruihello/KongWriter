import AppKit
import ZIPFoundation

struct WordReviewItem: Identifiable {
    let id: String
    let author: String
    let text: String
    let range: NSRange?
    var kind = "comment"
    var done = false
    var parent: String?
    var editable = true
}

enum WordReviewAction {
    case comment(String), reply(String,String), edit(String,String), resolve(String,Bool), remove(String)
    case decide(String?,Bool)
}

@MainActor
final class WordReview {
    static let ns = DocxTransfer.wordNamespace
    static let office = DocxTransfer.officeRelationships
    static let w14 = "http://schemas.microsoft.com/office/word/2010/wordml"
    static let w15 = "http://schemas.microsoft.com/office/word/2012/wordml"
    static let extended = "http://schemas.microsoft.com/office/2011/relationships/commentsExtended"
    static let protected = WordTransferError.incompatible("请选择同一段内的普通文字。脚注、域和复杂修订已保留。")
    let file: WordOriginalFile
    let xml: XMLDocument
    let blocks: [XMLElement]
    var changes: [String:Data]
    var locations: [Int:NSRange] = [:]
    var revisions: [String:XMLElement] = [:]
    var items: [WordReviewItem] = []
    var anchors: [String:NSRange] = [:]
    var author: String

    init(_ file: WordOriginalFile, author: String = "KongWriter") throws {
        self.file = file
        self.author = author
        let snapshot = try file.reviewSnapshot()
        changes = snapshot.replacements
        if let data = changes[file.entry] {
            xml = try XMLDocument(data:data,options:[.nodeLoadExternalEntitiesNever])
        } else {
            let archive = try Archive(data:snapshot.original,accessMode:.read)
            guard let main = archive[file.entry] else { throw WordTransferError.malformed }
            xml = try WordPackage.readXML(archive,entry:main)
        }
        guard let body = DocxTransfer.wordChildren(xml.rootElement(),named:"body").first else { throw WordTransferError.malformed }
        blocks = DocxTransfer.elements(body)
        file.text.enumerateAttribute(.wordBodyBlock,in:NSRange(location:0,length:file.text.length)) { value,range,_ in
            if let i = value as? Int { self.locations[i] = range }
        }
        if let last = blocks.lastIndex(where:{ $0.localName == "p" || $0.localName == "tbl" }), locations[last] == nil {
            locations[last] = NSRange(location:file.text.length,length:0)
        }
    }

    static func element(_ name:String) -> XMLElement {
        XMLElement(name:"w:"+name,uri:ns)
    }
    static func text(_ node:XMLElement, name:String = "t") -> String {
        ((try? node.nodes(forXPath:".//*[local-name()='\(name)']")) ?? []).compactMap { $0.stringValue }.joined()
    }
    static func plain(_ run:XMLElement, name:String = "t") -> Bool {
        run.uri == ns && run.localName == "r" && DocxTransfer.wordChildren(run,named:name).count == 1 &&
            DocxTransfer.elements(run).allSatisfy { $0.uri == ns && ($0.localName == name || $0.localName == "rPr") }
    }
    struct Segment {
        let node: XMLElement
        let range: NSRange
        let value: String
    }
    // Resolve the same UTF-16 projection used by the editor. Never guess a range
    // when a paragraph contains an unsupported field or inline object.
    func segments(_ i:Int) throws -> [Segment] {
        guard let location = locations[i], blocks.indices.contains(i), blocks[i].localName == "p" else { throw Self.protected }
        let source = file.text.string as NSString
        var result: [Segment] = []
        var start = location.location
        for node in DocxTransfer.elements(blocks[i]) {
            var value = ""
            if node.localName != "del" && node.localName != "moveFrom" {
                let runs = node.localName == "r" ? [node] : DocxTransfer.wordChildren(node,named:"r")
                for run in runs {
                    for child in DocxTransfer.elements(run) {
                        switch child.localName {
                        case "t": value += child.stringValue ?? ""
                        case "tab": value += "\t"
                        case "br","cr":
                            if !["page","column"].contains(DocxTransfer.attribute("type",of:child) ?? "") { value += "\u{2028}" }
                        case "footnoteReference":
                            let pos = start + value.utf16.count
                            guard pos < file.text.length, let number = file.footnoteNumber(at:pos) else { throw Self.protected }
                            value += String(number)
                        default: break
                        }
                    }
                }
            }
            let range = NSRange(location:start,length:value.utf16.count)
            guard NSMaxRange(range) <= NSMaxRange(location), source.substring(with:range).utf8.elementsEqual(value.utf8) else { throw Self.protected }
            result.append(Segment(node:node,range:range,value:value))
            start = NSMaxRange(range)
        }
        guard start == NSMaxRange(location) || (start+1 == NSMaxRange(location) && source.character(at:start) == 10) else { throw Self.protected }
        return result
    }

    func scan() {
        var starts: [String:Int] = [:]
        for (i,p) in blocks.enumerated() where p.localName == "p" {
            guard DocxTransfer.elements(p).contains(where:{ ["commentRangeStart","commentRangeEnd","ins","del"].contains($0.localName ?? "") }),
                  let list = try? segments(i) else { continue }
            for part in list {
                let node = part.node
                guard node.uri == Self.ns, let id = DocxTransfer.attribute("id",of:node), let name = node.localName else { continue }
                switch name {
                case "commentRangeStart": starts[id] = part.range.location
                case "commentRangeEnd":
                    if let start = starts[id], start <= part.range.location {
                        anchors[id] = NSRange(location:start,length:part.range.location-start)
                    }
                case "ins","del":
                    let key = "\(i)-\(node.index)-\(name)-\(id)"
                    let runs = DocxTransfer.elements(node)
                    let safe = !runs.isEmpty && runs.allSatisfy { Self.plain($0,name:name == "del" ? "delText" : "t") }
                    if safe { revisions[key] = node }
                    items.append(.init(id:key,author:DocxTransfer.attribute("author",of:node) ?? "Word",
                        text:name == "del" ? Self.text(node,name:"delText") : part.value,
                        range:part.range,kind:name,editable:safe))
                default: break
                }
            }
        }
    }

    private func copyRun(_ source:XMLElement?,_ value:String,deleted:Bool = false) throws -> XMLElement {
        let run = Self.element("r")
        if let props = DocxTransfer.wordChildren(source,named:"rPr").first?.copy() as? XMLElement { run.addChild(props) }
        let t = Self.element(deleted ? "delText" : "t")
        t.stringValue = value
        t.addAttribute(XMLNode.attribute(withName:"xml:space",stringValue:"preserve") as! XMLNode)
        run.addChild(t)
        return run
    }

    func mark(_ range:NSRange, id:String?, replacement:String?) throws {
        let i = try file.figureBlock(at:range.location)
        let list = try segments(i)
        let p = blocks[i]
        let end = NSMaxRange(range)
        guard range.location >= 0, end <= file.text.length,
              let location = locations[i], end <= NSMaxRange(location),
              !(file.text.string as NSString).substring(with:range).contains("\n") else { throw Self.protected }
        var hits = list.filter { NSIntersectionRange(range,$0.range).length > 0 }
        if range.length == 0 {
            guard let replacement, !replacement.isEmpty else { throw Self.protected }
            let candidates = list.filter { $0.range.length > 0 && $0.range.location <= end && NSMaxRange($0.range) >= end }
            if let target = candidates.first(where:{ $0.node.localName == "ins" && DocxTransfer.attribute("author",of:$0.node) == author }) ?? candidates.first(where:{ Self.plain($0.node) }) {
                hits = [target]
            }
        }
        if let part = hits.first, hits.count == 1, part.node.localName == "ins", let replacement,
           DocxTransfer.attribute("author",of:part.node) == author, DocxTransfer.elements(part.node).count == 1,
           let run = DocxTransfer.elements(part.node).first, Self.plain(run),
           let t = DocxTransfer.wordChildren(run,named:"t").first {
            let local = NSRange(location:range.location-part.range.location,length:range.length)
            let next = (part.value as NSString).replacingCharacters(in:local,with:replacement)
            if next.isEmpty { part.node.detach() } else { try WordOriginalFile.write(next,to:t) }
            return
        }
        guard hits.allSatisfy({ Self.plain($0.node) }), !hits.isEmpty || (range.length == 0 && list.allSatisfy({ $0.range.length == 0 })) else { throw Self.protected }
        if let first = hits.first, let last = hits.last {
            let covered = DocxTransfer.elements(p).filter { $0.index >= first.node.index && $0.index <= last.node.index }
            guard covered.count == hits.count else { throw Self.protected }
        }
        let slot = hits.first?.node.index ?? p.childCount
        var before: [XMLElement] = [], selected: [XMLElement] = [], after: [XMLElement] = []
        for part in hits {
            let value = part.value as NSString
            let a = max(0,range.location-part.range.location), b = min(value.length,end-part.range.location)
            if a > 0 { before.append(try copyRun(part.node,value.substring(to:a))) }
            if b > a { selected.append(try copyRun(part.node,value.substring(with:NSRange(location:a,length:b-a)),deleted:id == nil)) }
            if b < value.length { after.append(try copyRun(part.node,value.substring(from:b))) }
        }
        var middle: [XMLElement] = []
        if let id {
            guard !selected.isEmpty else { throw Self.protected }
            func marker(_ name:String) -> XMLElement {
                let mark = Self.element(name)
                WordFormat.set("id",id,on:mark)
                return mark
            }
            let reference = Self.element("r")
            reference.addChild(marker("commentReference"))
            middle = [marker("commentRangeStart")]+selected+[marker("commentRangeEnd"),reference]
        } else if let replacement {
            var used = Set(try xml.nodes(forXPath:"//*[local-name()='ins' or local-name()='del' or local-name()='moveFrom' or local-name()='moveTo']").compactMap { ($0 as? XMLElement).flatMap { DocxTransfer.attribute("id",of:$0) } })
            func revision(_ name:String, _ runs:[XMLElement]) -> XMLElement {
                var n = used.count
                while used.contains(String(n)) { n += 1 }
                used.insert(String(n))
                let node = Self.element(name)
                WordFormat.set("id",String(n),on:node)
                WordFormat.set("author",author,on:node)
                WordFormat.set("date",ISO8601DateFormatter().string(from:Date()),on:node)
                for run in runs { node.addChild(run) }
                return node
            }
            if !selected.isEmpty { middle.append(revision("del",selected)) }
            if !replacement.isEmpty { middle.append(revision("ins",[try copyRun(hits.first?.node,replacement)])) }
        }
        for part in hits { part.node.detach() }
        for (offset,node) in (before+middle+after).enumerated() { p.insertChild(node,at:slot+offset) }
    }

    func tracked(_ change: WordTextReplacement, expected:String) throws -> WordOriginalFile {
        guard !change.value.contains(where:{ $0.isNewline || $0 == "\t" }) else { throw Self.protected }
        try mark(change.range,id:nil,replacement:change.value)
        return try finish(expected:expected)
    }

    func decide(_ key:String?, accept:Bool) throws -> WordOriginalFile {
        scan()
        let targets = items.filter { $0.editable && (key == nil || key == $0.id) }
        guard !targets.isEmpty else { throw Self.protected }
        let expected = NSMutableString(string:file.text.string)
        for item in targets.reversed() {
            guard let node = revisions[item.id], let p = node.parent as? XMLElement, let range = item.range else { throw Self.protected }
            let keep = (item.kind == "ins") == accept
            if !accept { expected.replaceCharacters(in:range,with:item.kind == "ins" ? "" : item.text) }
            let slot = node.index
            node.detach()
            if keep {
                for (offset,run) in DocxTransfer.elements(node).enumerated() {
                    if item.kind == "del" {
                        let value = DocxTransfer.wordChildren(run,named:"delText").first?.stringValue ?? ""
                        p.insertChild(try copyRun(run,value),at:slot+offset)
                    } else {
                        run.detach()
                        p.insertChild(run,at:slot+offset)
                    }
                }
            }
        }
        return try finish(expected:expected as String)
    }

    func finish(expected:String, package:Bool = false) throws -> WordOriginalFile {
        changes[file.entry] = xml.xmlData
        let result: WordOriginalFile?
        if package {
            let output = try WordPackage.rewrite(Archive(data:file.bytes,accessMode:.read),replacing:changes)
            result = try DocxTransfer.openOriginal(output).original
        } else { result = try DocxTransfer.openOriginal(file.bytes,replacing:changes).original }
        guard let result, result.text.string.utf8.elementsEqual(expected.utf8), result.footnotes == file.footnotes else {
            throw WordTransferError.incompatible("审阅回读与预期不符，已保留原文。")
        }
        return result
    }
}
