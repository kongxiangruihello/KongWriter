import AppKit
import Foundation
import ZIPFoundation

enum WriterParagraphStyle: String, Codable, CaseIterable, Identifiable {
    case body, heading1, heading2, heading3, quotation
    var id: Self { self }

    var title: String {
        switch self {
        case .body: "正文"
        case .heading1: "标题 1"
        case .heading2: "标题 2"
        case .heading3: "标题 3"
        case .quotation: "引文"
        }
    }

    var headingLevel: Int {
        switch self {
        case .heading1: 1
        case .heading2: 2
        case .heading3: 3
        default: 0
        }
    }

    var wordID: String {
        switch self {
        case .body: "Normal"
        case .heading1: "Heading1"
        case .heading2: "Heading2"
        case .heading3: "Heading3"
        case .quotation: "Quote"
        }
    }

    @MainActor
    func attributes() -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.headerLevel = headingLevel
        style.paragraphSpacing = self == .body ? 5 : 8
        style.paragraphSpacingBefore = headingLevel > 0 ? 12 : 0
        style.headIndent = self == .quotation ? 24 : 0
        style.firstLineHeadIndent = style.headIndent
        let size = headingLevel > 0 ? CGFloat(25 - 3 * headingLevel) : 15
        let font = NSFont.systemFont(ofSize: size, weight: headingLevel > 0 ? .semibold : .regular)
        return [.font: font, .paragraphStyle: style, .writerParagraphStyle: rawValue]
    }
}

extension NSAttributedString.Key {
    static let writerParagraphStyle = NSAttributedString.Key("KongWriter.ParagraphStyle")
}

struct DocxImport {
    let text: NSAttributedString
    let unsupported: [String]
    var readOnly: Bool { !unsupported.isEmpty }
}

enum WordTransferError: LocalizedError {
    case malformed
    case tooLarge
    case cannotOverwrite
    case incompatible(String)

    var errorDescription: String? {
        switch self {
        case .malformed: "无法读取完整的 DOCX 文档结构。"
        case .tooLarge: "该文档的压缩包或 XML 部件超出安全读取范围。"
        case .cannotOverwrite: "请选择一个尚不存在的文件名。"
        case .incompatible(let reason): reason
        }
    }
}

@MainActor
enum DocxTransfer {
    private static let wordNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let officeRelationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let packageRelationships = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let maxPartBytes = 16 * 1024 * 1024

    static func read(_ url: URL) throws -> DocxImport {
        let metadata = try url.resourceValues(forKeys: [.fileSizeKey])
        guard (metadata.fileSize ?? Int.max) <= 128 * 1024 * 1024 else { throw WordTransferError.tooLarge }
        let archive = try Archive(url: url, accessMode: .read)
        var entries: [String: Entry] = [:]
        for entry in archive {
            guard entries.count < 3000 else { throw WordTransferError.tooLarge }
            guard entries[entry.path] == nil else { throw WordTransferError.malformed }
            entries[entry.path] = entry
        }
        func readPart(_ name: String) throws -> XMLDocument {
            guard let entry = entries[name], entry.type == .file else { throw WordTransferError.malformed }
            guard entry.uncompressedSize <= UInt64(maxPartBytes) else { throw WordTransferError.tooLarge }
            var data = Data()
            let crc = try archive.extract(entry) { chunk in
                guard chunk.count <= maxPartBytes - data.count else { throw WordTransferError.tooLarge }
                data.append(chunk)
            }
            guard crc == entry.checksum, let source = String(data: data, encoding: .utf8),
                  !source.localizedCaseInsensitiveContains("<!DOCTYPE"),
                  !source.localizedCaseInsensitiveContains("<!ENTITY") else { throw WordTransferError.malformed }
            return try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        }
        let rootRelationships = try readPart("_rels/.rels")
        let documentLinks = elements(rootRelationships.rootElement()).filter {
            $0.attribute(forName: "Type")?.stringValue == officeRelationships + "/officeDocument"
        }
        guard documentLinks.count == 1, let documentLink = documentLinks.first,
              documentLink.attribute(forName: "TargetMode")?.stringValue != "External",
              let target = documentLink.attribute(forName: "Target")?.stringValue else {
            throw WordTransferError.malformed
        }
        let documentPath = String(target.drop(while: { $0 == "/" }))
        guard !documentPath.isEmpty, !documentPath.split(separator: "/").contains(".."),
              entries[documentPath] != nil else { throw WordTransferError.malformed }
        let document = try readPart(documentPath)
        guard let root = document.rootElement(), root.uri == wordNamespace,
              root.localName == "document", let body = wordChildren(root, named: "body").first else {
            throw WordTransferError.malformed
        }

        let issueNames: [String: String] = [
            "footnoteReference": "脚注", "endnoteReference": "尾注", "tbl": "表格",
            "drawing": "图片或绘图", "object": "嵌入对象", "pict": "传统图形",
            "commentRangeStart": "批注", "commentReference": "批注",
            "ins": "修订", "del": "修订", "moveFrom": "修订", "moveTo": "修订",
            "fldSimple": "域", "instrText": "域", "hyperlink": "超链接", "sdt": "内容控件",
            "numPr": "自动编号", "altChunk": "嵌入内容", "headerReference": "页眉",
            "footerReference": "页脚", "pageBreakBefore": "强制分页",
            "br": "手动换行或分页", "vertAlign": "上标或下标", "ruby": "注音",
            "u": "下划线", "strike": "删除线", "highlight": "高亮",
            "shd": "背景底纹", "rFonts": "原文字体", "sz": "原文字号", "color": "文字颜色",
            "jc": "对齐方式", "ind": "段落缩进", "spacing": "自定义段落间距"
        ]
        let supported: Set<String> = [
            "p", "pPr", "r", "rPr", "t", "tab", "pStyle", "b", "i", "bCs", "iCs", "lang",
            "sectPr", "pgSz", "pgMar", "cols", "docGrid", "proofErr", "lastRenderedPageBreak"
        ]
        var findings: [String: Int] = [:]
        let descendants = try body.nodes(forXPath: ".//*").compactMap { $0 as? XMLElement }
        for element in descendants {
            guard element.uri == wordNamespace, let name = element.localName else {
                findings["扩展 XML 内容", default: 0] += 1
                continue
            }
            if let label = issueNames[name] {
                findings[label, default: 0] += 1
            } else if !supported.contains(name) && name != "rStyle" {
                findings["未验证的 Word 元素：\(name)", default: 0] += 1
            }
            if name == "pStyle", let id = attribute("val", of: element),
               !WriterParagraphStyle.allCases.contains(where: { $0.wordID == id }) {
                findings["自定义段落样式：\(id)", default: 0] += 1
            }
            if name == "rStyle" {
                findings["字符样式", default: 0] += 1
            }
        }
        let pathSet = Set(entries.keys)
        for (suffix, title) in [("/footnotes.xml", "脚注"), ("/endnotes.xml", "尾注"),
                                ("/comments.xml", "批注"), ("/numbering.xml", "列表编号定义")] {
            if pathSet.contains(where: { $0.hasSuffix(suffix) }),
               findings[title] == nil, title != "列表编号定义" {
                findings[title] = 1
            }
        }
        let paragraphs = try body.nodes(forXPath: ".//*[local-name()='p']").compactMap { $0 as? XMLElement }
            .filter { $0.uri == wordNamespace }
        let text = NSMutableAttributedString(string: "")
        for (index, paragraph) in paragraphs.enumerated() {
            let styleID = wordChildren(wordChildren(paragraph, named: "pPr").first, named: "pStyle")
                .first.flatMap { attribute("val", of: $0) }
            let style = WriterParagraphStyle.allCases.first { $0.wordID == styleID } ?? .body
            let base = style.attributes()
            let runs = try paragraph.nodes(forXPath: ".//*[local-name()='r']").compactMap { $0 as? XMLElement }
                .filter { $0.uri == wordNamespace }
            for run in runs {
                var attributes = base
                let properties = wordChildren(run, named: "rPr").first
                var font = base[.font] as? NSFont ?? .systemFont(ofSize: 15)
                if isEnabled(wordChildren(properties, named: "b").first ?? wordChildren(properties, named: "bCs").first) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                }
                if isEnabled(wordChildren(properties, named: "i").first ?? wordChildren(properties, named: "iCs").first) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                attributes[.font] = font
                var value = ""
                for child in elements(run) {
                    switch child.localName {
                    case "t": value += child.stringValue ?? ""
                    case "tab": value += "\t"
                    case "br": value += "\n"
                    case "footnoteReference", "endnoteReference": value += "［注］"
                    default: break
                    }
                }
                text.append(NSAttributedString(string: value, attributes: attributes))
            }
            if index < paragraphs.count - 1 {
                text.append(NSAttributedString(string: "\n", attributes: base))
            }
        }
        if paragraphs.isEmpty { throw WordTransferError.malformed }
        return DocxImport(text: text, unsupported: findings.sorted(by: { $0.key < $1.key })
            .map { "\($0.key)（\($0.value)）" })
    }

    static func write(_ text: NSAttributedString, to url: URL) throws {
        let archive = try Archive(accessMode: .create)
        let paragraphXML = try paragraphs(from: text)
        let override = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        let parts = [
            "[Content_Types].xml": """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Default Extension="xml" ContentType="application/xml"/>
            <Override PartName="/word/document.xml" ContentType="\(override).document.main+xml"/>
            <Override PartName="/word/styles.xml" ContentType="\(override).styles+xml"/>
            </Types>
            """,
            "_rels/.rels": """
            <Relationships xmlns="\(packageRelationships)">
            <Relationship Id="rId1" Type="\(officeRelationships)/officeDocument" Target="word/document.xml"/>
            </Relationships>
            """,
            "word/_rels/document.xml.rels": """
            <Relationships xmlns="\(packageRelationships)">
            <Relationship Id="rId1" Type="\(officeRelationships)/styles" Target="styles.xml"/>
            </Relationships>
            """,
            "word/document.xml": """
            <w:document xmlns:w="\(wordNamespace)"><w:body>\(paragraphXML)
            <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1417" w:right="1417" w:bottom="1417" w:left="1417" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>
            </w:body></w:document>
            """,
            "word/styles.xml": """
            <w:styles xmlns:w="\(wordNamespace)">\(wordStyles())</w:styles>
            """
        ]
        for (path, xml) in parts.sorted(by: { $0.key < $1.key }) {
            let bytes = Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>" + xml).utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) {
                position, count in
                bytes.subdata(in: Int(position)..<(Int(position) + count))
            }
        }
        guard let data = archive.data else { throw WordTransferError.malformed }
        try writeExclusive(data, to: url)
    }

    static func writeExclusive(_ data: Data, to url: URL) throws {
        // Stage and link so even a racing destination or an existing alias is never overwritten.
        let fm = FileManager.default
        let stage = url.deletingLastPathComponent().appendingPathComponent(".kongwriter-\(UUID())")
        try data.write(to: stage, options: [.withoutOverwriting])
        defer { try? fm.removeItem(at: stage) }
        do {
            try fm.linkItem(at: stage, to: url)
        } catch let cause as NSError where cause.domain == NSCocoaErrorDomain
                && cause.code == NSFileWriteFileExistsError {
            throw WordTransferError.cannotOverwrite
        }
    }

    private static func paragraphs(from text: NSAttributedString) throws -> String {
        let plain = text.string as NSString
        guard !text.string.unicodeScalars.contains(where: { scalar in
            let value = scalar.value
            return value < 32 && value != 9 && value != 10 && value != 13 || value == 0xFFFE || value == 0xFFFF
        }) else { throw WordTransferError.incompatible("文稿有 DOCX 不支持的控制字符。") }
        var chunks: [String] = []
        var cursor = 0
        repeat {
            var end = 0
            var contentEnd = 0
            plain.getParagraphStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
            let range = NSRange(location: cursor, length: contentEnd - cursor)
            let style = cursor < text.length ? semanticStyle(in: text, at: cursor) : .body
            var xml = "<w:p><w:pPr><w:pStyle w:val=\"\(style.wordID)\"/></w:pPr>"
            text.enumerateAttribute(.font, in: range) { value, span, _ in
                let font = value as? NSFont ?? .systemFont(ofSize: 15)
                let traits = NSFontManager.shared.traits(of: font)
                let styleXML = (traits.contains(.boldFontMask) ? "<w:b/>" : "")
                    + (traits.contains(.italicFontMask) ? "<w:i/>" : "")
                let content = plain.substring(with: span).components(separatedBy: "\t").map {
                    "<w:t xml:space=\"preserve\">\(escaped($0))</w:t>"
                }.joined(separator: "<w:tab/>")
                xml += "<w:r><w:rPr>\(styleXML)</w:rPr>\(content)</w:r>"
            }
            chunks.append(xml + "</w:p>")
            if cursor == end { break }
            cursor = end
        } while cursor < plain.length
        if plain.hasSuffix("\n") || plain.hasSuffix("\r") { chunks.append("<w:p/>") }
        return chunks.joined()
    }

    static func semanticStyle(in text: NSAttributedString, at index: Int) -> WriterParagraphStyle {
        if let id = text.attribute(.writerParagraphStyle, at: index, effectiveRange: nil) as? String,
           let style = WriterParagraphStyle(rawValue: id) { return style }
        let paragraph = text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
        return WriterParagraphStyle.allCases.first { $0.headingLevel == paragraph?.headerLevel } ?? .body
    }

    private static func wordStyles() -> String {
        WriterParagraphStyle.allCases.map { style in
            let base = style == .body ? "" : "<w:basedOn w:val=\"Normal\"/>"
            let outline = style.headingLevel > 0 ? "<w:pPr><w:outlineLvl w:val=\"\(style.headingLevel - 1)\"/></w:pPr>" : ""
            let name = style.headingLevel > 0 ? "heading \(style.headingLevel)" : style.wordID
            return "<w:style w:type=\"paragraph\" w:styleId=\"\(style.wordID)\"><w:name w:val=\"\(name)\"/>\(base)\(outline)</w:style>"
        }.joined()
    }

    private static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func elements(_ node: XMLNode?) -> [XMLElement] {
        node?.children?.compactMap { $0 as? XMLElement } ?? []
    }

    private static func wordChildren(_ node: XMLNode?, named name: String) -> [XMLElement] {
        elements(node).filter { $0.localName == name && $0.uri == wordNamespace }
    }

    private static func attribute(_ name: String, of element: XMLElement) -> String? {
        element.attribute(forLocalName: name, uri: wordNamespace)?.stringValue
    }

    private static func isEnabled(_ element: XMLElement?) -> Bool {
        guard let element else { return false }
        let value = attribute("val", of: element) ?? "1"
        return value == "1" || value == "true" || value == "on"
    }
}
