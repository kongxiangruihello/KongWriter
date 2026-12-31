import AppKit
import ImageIO
import ZIPFoundation

struct WordCrop: Equatable {
    var left = 0.0, top = 0.0, right = 0.0, bottom = 0.0

    init() {}
    init(_ rect: XMLElement?) {
        func edge(_ name: String) -> Double {
            let n = Double(rect?.attribute(forName:name)?.stringValue ?? "") ?? 0
            return min(99,max(0,n / 1000))
        }
        left = edge("l"); right = edge("r"); top = edge("t"); bottom = edge("b")
    }
    func apply(_ image: CGImage) -> CGImage {
        guard self != WordCrop() else { return image }
        let w = CGFloat(image.width)/100, h = CGFloat(image.height)/100
        let rect = CGRect(x:w*left,y:h*top,width:w*max(1,100-left-right),height:h*max(1,100-top-bottom))
        return image.cropping(to:rect.integral) ?? image
    }
}

@MainActor
final class WordFigure: ObservableObject, Identifiable {
    let id = UUID()
    let revision: UInt64
    let block: Int
    let existing: Int?
    let image: CGImage
    let source: Data
    let area: CGFloat
    @Published var width: CGFloat
    @Published var crop = WordCrop()
    @Published var mode = "inline"
    @Published var alignment = "center"
    @Published var x: CGFloat = 0
    @Published var y: CGFloat = 0
    @Published var caption = ""
    var ratio: CGFloat {
        CGFloat(image.height) * max(1,100-crop.top-crop.bottom) / (CGFloat(image.width) * max(1,100-crop.left-crop.right))
    }
    var maxWidth: CGFloat { min(area, 480 / ratio) }
    var actualWidth: CGFloat { min(width,maxWidth) }
    var height: CGFloat { actualWidth * ratio }
    var offset: CGFloat {
        switch alignment {
        case "center": return (area-actualWidth)/2
        case "right": return area-actualWidth
        case "custom": return min(area-actualWidth,max(0,x))
        default: return 0
        }
    }

    init(data: Data, revision: UInt64, block: Int, area: CGFloat, existing: Int? = nil) throws {
        guard data.count <= 16*1024*1024,
              let decoder = CGImageSourceCreateWithData(data as CFData,nil),
              let info = CGImageSourceCopyPropertiesAtIndex(decoder,0,nil) as? [CFString:Any],
              let w = info[kCGImagePropertyPixelWidth] as? Int, let h = info[kCGImagePropertyPixelHeight] as? Int,
              (1...24000).contains(w), (1...24000).contains(h), w*h <= 60_000_000,
              let bitmap = CGImageSourceCreateThumbnailAtIndex(decoder,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:max(w,h)] as CFDictionary)
        else { throw WordTransferError.incompatible("无法读取图片，请使用 16 MB、6000 万像素以内的图片。") }
        self.revision = revision
        self.block = block
        self.existing = existing
        self.area = max(120,area)
        image = bitmap
        self.source = data
        width = min(area, max(36,CGFloat(bitmap.width)*0.75))
    }

    func png(cropped: Bool) throws -> Data {
        let bitmap = cropped ? crop.apply(image) : image
        guard let bytes = NSBitmapImageRep(cgImage:bitmap).representation(using:.png,properties:[:]) else {
            throw WordTransferError.incompatible("无法编码 PNG。")
        }
        return bytes
    }

    private static let wp = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    private static let a = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let pic = "http://schemas.openxmlformats.org/drawingml/2006/picture"
    private static let w = DocxTransfer.wordNamespace
    private static let rel = DocxTransfer.officeRelationships

    private static func paths(_ entry: String) -> (String,String) {
        let parts = entry.split(separator:"/")
        let dir = parts.dropLast().map { String($0)+"/" }.joined()
        return (dir,dir+"_rels/"+String(parts.last ?? "")+".rels")
    }

    static func drawings(_ p: XMLElement) -> [XMLElement] {
        DocxTransfer.wordChildren(p,named:"r").flatMap { DocxTransfer.wordChildren($0,named:"drawing") }
    }

    static func load(file: WordOriginalFile, block: Int, index: Int, revision: UInt64, area: CGFloat) throws -> WordFigure {
        let archive = try Archive(data:file.encoded(),accessMode:.read)
        let (dir,path) = paths(file.entry)
        guard let main = archive[file.entry], let relationships = archive[path] else { throw WordTransferError.incompatible("找不到正文或图片关系文件。") }
        let xml = try WordPackage.readXML(archive,entry:main)
        let body = DocxTransfer.wordChildren(xml.rootElement(),named:"body").first
        let blocks = DocxTransfer.elements(body)
        guard blocks.indices.contains(block) else { throw WordTransferError.incompatible("原图所在段落已改变。") }
        let list = drawings(blocks[block])
        guard list.indices.contains(index),
              let blip = try list[index].nodes(forXPath:".//*[local-name()='blip']").first as? XMLElement,
              let rid = blip.attribute(forLocalName:"embed",uri:rel)?.stringValue else {
            throw WordTransferError.incompatible("请将光标放在包含嵌入图片的正文段落。")
        }
        let links = try WordPackage.readXML(archive,entry:relationships)
        guard let link = DocxTransfer.elements(links.rootElement()).first(where:{
            $0.attribute(forName:"Id")?.stringValue == rid && $0.attribute(forName:"Type")?.stringValue == rel+"/image"
        }), link.attribute(forName:"TargetMode")?.stringValue != "External",
              let target = link.attribute(forName:"Target")?.stringValue, !target.contains(":"),
              !target.contains("\\"), !target.split(separator:"/").contains(".."),
              let part = archive[target.hasPrefix("/") ? String(target.dropFirst()) : dir+target],
              part.type == .file, part.uncompressedSize <= 16*1024*1024 else { throw WordTransferError.incompatible("找不到内嵌图片资源，或文件过大。") }
        var data = Data()
        let crc = try archive.extract(part) { chunk in
            guard chunk.count <= 16*1024*1024-data.count else { throw WordTransferError.tooLarge }
            data.append(chunk)
        }
        guard crc == part.checksum else { throw WordTransferError.incompatible("原始图片校验失败。") }
        let draft = try WordFigure(data:data,revision:revision,block:block,area:area,existing:index)
        guard let picture = WordPicture(list[index],load:{ _ in draft.image }) else { throw WordTransferError.incompatible("无法解析图片布局。") }
        draft.crop = WordCrop(try list[index].nodes(forXPath:".//*[local-name()='srcRect']").first as? XMLElement)
        draft.mode = picture.inline ? "inline" : picture.wrap ? "square" : "above"
        draft.width = min(draft.maxWidth,picture.size.width)
        let jc = WordPreviewStyles.value("jc",in:DocxTransfer.wordChildren(blocks[block],named:"pPr"))
        draft.alignment = picture.inline ? jc ?? "left" : picture.offset == nil ? picture.alignment : "custom"
        draft.x = picture.offset ?? 0
        draft.y = min(160,max(0,picture.verticalOffset))
        return draft
    }

    private func addMedia(_ archive: Archive,entry: String,parts: inout [String:Data]) throws -> String {
        let (dir,path) = Self.paths(entry)
        let links = try archive[path].map { try WordPackage.readXML(archive,entry:$0) }
            ?? XMLDocument(xmlString:"<Relationships xmlns=\"\(WordPackage.relationshipsNamespace)\"/>",options:[])
        guard let root = links.rootElement(), root.uri == WordPackage.relationshipsNamespace,
              let types = archive["[Content_Types].xml"] else { throw WordTransferError.incompatible("缺少文档关系或内容类型。") }
        let content = try WordPackage.readXML(archive,entry:types)
        guard let typesRoot = content.rootElement(), typesRoot.uri == WordPackage.contentTypesNamespace else { throw WordTransferError.incompatible("文档内容类型异常。") }
        let rid = "rIdKW"+id.uuidString
        let target = "media/KW-\(id.uuidString).png"
        let data = try png(cropped:false)
        guard data.count <= 16*1024*1024 else { throw WordTransferError.tooLarge }
        parts[dir+target] = data
        root.addChild(try XMLElement(xmlString:"<Relationship xmlns=\"\(WordPackage.relationshipsNamespace)\" Id=\"\(rid)\" Type=\"\(Self.rel)/image\" Target=\"\(target)\"/>"))
        let name = DocxTransfer.escaped(dir+target).replacingOccurrences(of:"\"",with:"&quot;")
        typesRoot.addChild(try XMLElement(xmlString:"<Override xmlns=\"\(WordPackage.contentTypesNamespace)\" PartName=\"/\(name)\" ContentType=\"image/png\"/>"))
        parts[path] = links.xmlData
        parts["[Content_Types].xml"] = content.xmlData
        return rid
    }

    func build(_ file: WordOriginalFile) throws -> WordOriginalFile {
        let archive = try Archive(data:file.encoded(),accessMode:.read)
        guard let main = archive[file.entry] else { throw WordTransferError.incompatible("未找到文档主体。") }
        let xml = try WordPackage.readXML(archive,entry:main)
        guard let body = DocxTransfer.wordChildren(xml.rootElement(),named:"body").first else { throw WordTransferError.incompatible("未找到正文。") }
        let blocks = DocxTransfer.elements(body)
        guard blocks.indices.contains(block), blocks[block].localName == "p", actualWidth >= 1, height >= 1 else {
            throw WordTransferError.incompatible("请在普通正文段落插图，并检查图片比例。")
        }
        var paragraph = blocks[block]
        var parts: [String:Data] = [:]
        var previous: XMLElement?
        let rid: String
        if let existing {
            let list = Self.drawings(paragraph)
            guard list.indices.contains(existing) else { throw WordTransferError.incompatible("未找到要编辑的图片。") }
            previous = list[existing]
            rid = "existing"
        } else {
            rid = try addMedia(archive,entry:file.entry,parts:&parts)
            if mode != "square" {
                let p = try XMLElement(xmlString:"<w:p xmlns:w=\"\(Self.w)\"/>")
                body.insertChild(p,at:paragraph.index+1)
                paragraph = p
            }
        }
        let ids = try xml.nodes(forXPath:"//*[local-name()='docPr']").compactMap { ($0 as? XMLElement)?.attribute(forName:"id")?.stringValue }
        let used = Set(ids)
        let number = (1...(ids.count+1)).first { !used.contains(String($0)) } ?? 1
        let cx = Int((actualWidth*12700).rounded()), cy = Int((height*12700).rounded())
        let tag = mode == "inline" ? "inline" : "anchor"
        let attrs = tag == "inline" ? "" : "simplePos=\"0\" relativeHeight=\"251658240\" behindDoc=\"0\" locked=\"0\" layoutInCell=\"1\" allowOverlap=\"0\""
        let horizontal = alignment == "custom" ? "<wp:posOffset>\(Int(offset*12700))</wp:posOffset>" : "<wp:align>\(["left","center","right"].contains(alignment) ? alignment : "left")</wp:align>"
        let position = tag == "inline" ? "" : """
        <wp:simplePos x="0" y="0"/><wp:positionH relativeFrom="column">\(horizontal)</wp:positionH>
        <wp:positionV relativeFrom="paragraph"><wp:posOffset>\(Int(y*12700))</wp:posOffset></wp:positionV>
        """
        let wrap = tag == "inline" ? "" : mode == "square" ? "<wp:wrapSquare wrapText=\"bothSides\"/>" : "<wp:wrapTopAndBottom/>"
        let drawing = try XMLElement(xmlString:"""
        <w:drawing xmlns:w="\(Self.w)" xmlns:wp="\(Self.wp)" xmlns:pic="\(Self.pic)" xmlns:a="\(Self.a)" xmlns:r="\(Self.rel)">
        <wp:\(tag) distT="0" distB="50800" distL="50800" distR="50800" \(attrs)>
        \(position)<wp:extent cx="\(cx)" cy="\(cy)"/>\(wrap)<wp:docPr id="\(number)" name="KongWriter \(number)"/>
        <wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>
        <a:graphic><a:graphicData uri="\(Self.pic)"><pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="Figure.png"/><pic:cNvPicPr/></pic:nvPicPr>
        <pic:blipFill><a:blip r:embed="\(rid)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>
        <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>
        </pic:pic></a:graphicData></a:graphic></wp:\(tag)></w:drawing>
        """)
        guard let box = DocxTransfer.elements(drawing).first else { throw WordTransferError.incompatible("图片布局节点缺失。") }
        func child(_ parent: XMLElement?, _ key: String) -> XMLElement? {
            DocxTransfer.elements(parent).first { $0.localName == key }
        }
        func picture(_ layout: XMLElement) throws -> XMLElement {
            guard let graphic = child(layout,"graphic"), let data = child(graphic,"graphicData"),
                  let image = child(data,"pic"), image.uri == Self.pic,
                  DocxTransfer.elements(data).count == 1 else {
                throw WordTransferError.incompatible("仅支持独立的正文图片，原图形已保留。")
            }
            return image
        }
        if let previous {
            guard let run = previous.parent as? XMLElement,
                  let old = child(previous,"inline") ?? child(previous,"anchor") else {
                throw WordTransferError.incompatible("原图缺少定位信息。")
            }
            _ = try picture(old)
            for key in ["docPr","cNvGraphicFramePr","graphic"] {
                guard let original = DocxTransfer.elements(old).first(where:{$0.localName == key}),
                      let placeholder = DocxTransfer.elements(box).first(where:{$0.localName == key}) else { continue }
                let slot = placeholder.index
                placeholder.detach()
                original.detach()
                box.insertChild(original,at:slot)
            }
            let slot = previous.index
            previous.detach()
            run.insertChild(drawing,at:slot)
        } else {
            let run = XMLElement(name:"w:r",uri:Self.w)
            run.addChild(drawing)
            paragraph.addChild(run)
        }
        let imageNode = try picture(box)
        guard let fill = child(imageNode,"blipFill"), let blip = child(fill,"blip"),
              let relation = blip.attribute(forLocalName:"embed",uri:Self.rel)?.stringValue, relation != "existing" else {
            throw WordTransferError.incompatible("该图形无法保留原始图片。")
        }
        for old in DocxTransfer.elements(fill) where old.localName == "srcRect" { old.detach() }
        let rect = try XMLElement(xmlString:"<a:srcRect xmlns:a=\"\(Self.a)\" l=\"\(Int(crop.left*1000))\" t=\"\(Int(crop.top*1000))\" r=\"\(Int(crop.right*1000))\" b=\"\(Int(crop.bottom*1000))\"/>")
        fill.insertChild(rect,at:blip.index+1)
        if let ext = child(child(child(imageNode,"spPr"),"xfrm"),"ext") {
            ext.attribute(forName:"cx")?.stringValue = String(cx)
            ext.attribute(forName:"cy")?.stringValue = String(cy)
        }
        if mode == "inline", existing == nil || (try? paragraph.nodes(forXPath:".//*[local-name()='t']").isEmpty) == true {
            try WordFormat.alignment(alignment == "center" ? .center : alignment == "right" ? .right : .left).apply(to:paragraph)
        }
        let title = caption.trimmingCharacters(in:.whitespacesAndNewlines)
        if !title.isEmpty {
            let p = try XMLElement(xmlString:"""
            <w:p xmlns:w="\(Self.w)"><w:pPr><w:jc w:val="center"/></w:pPr><w:r><w:t xml:space="preserve">图 </w:t></w:r>
            <w:fldSimple w:instr=" SEQ KWFigure "><w:r><w:t>1</w:t></w:r></w:fldSimple><w:r><w:t xml:space="preserve">　\(DocxTransfer.escaped(title))</w:t></w:r></w:p>
            """)
            body.insertChild(p,at:paragraph.index+1)
            let keep = WordFormat.child("pPr",in:paragraph,first:true)
            WordFormat.set("val","1",on:WordFormat.child("keepNext",in:keep,before:["keepLines","spacing","ind","jc","outlineLvl","sectPr"]))
            try Self.renumber(xml)
        }
        parts[file.entry] = xml.xmlData
        let data = try WordPackage.rewrite(archive,replacing:parts)
        guard let result = try DocxTransfer.openOriginal(data).original, result.footnotes == file.footnotes else { throw WordTransferError.incompatible("图片回读或脚注校验失败。") }
        return result
    }

    static func renumber(_ xml: XMLDocument) throws {
        var n = 0
        for case let field as XMLElement in try xml.nodes(forXPath:"//*[local-name()='fldSimple']") where DocxTransfer.attribute("instr",of:field) == " SEQ KWFigure " {
            guard let label = try field.nodes(forXPath:".//*[local-name()='t']").first else { continue }
            n += 1
            label.stringValue = String(n)
        }
    }
}
