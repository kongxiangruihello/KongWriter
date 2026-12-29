import AppKit
import Foundation
import ZIPFoundation

enum WriterParagraphStyle: String, Codable, CaseIterable, Identifiable, Sendable {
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
    let notes: [WriterNote]
    let changes: [String]
    let preview: WordPreviewDocument?
    let original: WordOriginalFile?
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
    static let wordNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let officeRelationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let packageRelationships = WordPackage.relationshipsNamespace

    static func read(_ url: URL) throws -> DocxImport {
        let metadata = try url.resourceValues(forKeys: [.fileSizeKey])
        guard (metadata.fileSize ?? Int.max) <= 128 * 1024 * 1024 else { throw WordTransferError.tooLarge }
        return try read(Archive(url: url, accessMode: .read), originalBytes: nil)
    }

    static func openOriginal(_ data: Data, replacing parts: [String: Data] = [:]) throws -> DocxImport {
        guard data.count <= 128 * 1024 * 1024 else { throw WordTransferError.tooLarge }
        return try read(Archive(data: data, accessMode: .read), originalBytes: data, replacing: parts)
    }

    static func previewOnly(_ snapshot: WordSnapshot) throws -> WordPreviewDocument {
        guard snapshot.original.count <= 128 * 1024 * 1024 else { throw WordTransferError.tooLarge }
        let archive = try Archive(data: snapshot.original, accessMode: .read)
        let result = try read(archive, originalBytes: nil, replacing: snapshot.replacements, proofOnly: true)
        guard let preview = result.preview else { throw WordTransferError.malformed }
        return preview
    }

    private static func read(_ archive: Archive, originalBytes: Data?, replacing parts: [String: Data] = [:],
                             proofOnly: Bool = false) throws -> DocxImport {
        var entries: [String: Entry] = [:]
        for entry in archive {
            guard entries.count < 3000 else { throw WordTransferError.tooLarge }
            guard entries[entry.path] == nil else { throw WordTransferError.malformed }
            entries[entry.path] = entry
        }
        func readPart(_ name: String) throws -> XMLDocument {
            guard let entry = entries[name] else { throw WordTransferError.malformed }
            if let data = parts[name] {
                guard data.count <= 16 * 1024 * 1024 else { throw WordTransferError.tooLarge }
                return try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
            }
            return try WordPackage.readXML(archive, entry: entry)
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

        let documentURL = URL(fileURLWithPath: "/" + documentPath)
        let parent = documentURL.deletingLastPathComponent().path
        let partDirectory = parent == "/" ? "" : String(parent.dropFirst()) + "/"
        let relationshipPath = partDirectory + "_rels/" + documentURL.lastPathComponent + ".rels"
        let relationships = elements((try? readPart(relationshipPath))?.rootElement())
        func relatedPath(_ kind: String, id: String? = nil) -> String? {
            guard let link = relationships.first(where: {
                $0.attribute(forName: "Type")?.stringValue == officeRelationships + "/" + kind &&
                    (id == nil || $0.attribute(forName: "Id")?.stringValue == id)
            }), link.attribute(forName: "TargetMode")?.stringValue != "External",
               let target = link.attribute(forName: "Target")?.stringValue,
               !target.contains("\\"), !target.contains(":"),
               !target.split(separator: "/").contains("..") else { return nil }
            return target.hasPrefix("/") ? String(target.dropFirst()) : partDirectory + target
        }
        func relatedPart(_ kind: String, id: String? = nil) -> XMLElement? {
            guard let path = relatedPath(kind, id: id) else { return nil }
            return (try? readPart(path))?.rootElement()
        }

        let issueNames: [String: String] = [
            "endnoteReference": "尾注", "tbl": "表格",
            "drawing": "图片或绘图", "object": "嵌入对象", "pict": "传统图形",
            "commentRangeStart": "批注", "commentReference": "批注",
            "ins": "修订", "del": "修订", "moveFrom": "修订", "moveTo": "修订",
            "fldSimple": "域", "instrText": "域", "hyperlink": "超链接", "sdt": "内容控件",
            "numPr": "自动编号", "altChunk": "嵌入内容", "headerReference": "页眉",
            "footerReference": "页脚", "pageBreakBefore": "强制分页",
            "br": "手动换行或分页", "ruby": "注音", "highlight": "Word 预设高亮",
            "spacing": "自定义段落间距"
        ]
        let supported: Set<String> = [
            "p", "pPr", "r", "rPr", "t", "tab", "pStyle", "b", "i", "bCs", "iCs", "lang",
            "sectPr", "pgSz", "pgMar", "cols", "docGrid", "proofErr", "lastRenderedPageBreak", "footnoteReference",
            "footnotePr", "numFmt", "numStart", "numRestart", "pos",
            "u", "strike", "vertAlign", "color", "shd", "rFonts", "sz", "jc", "ind"
        ]
        var findings: [String: Int] = [:]
        var changes: [String] = []
        var paragraphOrdinal = 0
        var sectionOrdinal = 0
        var footnotes: [Int: WriterNote] = [:]
        var footnotePart: XMLElement?
        let descendants = try body.nodes(forXPath: ".//*").compactMap { $0 as? XMLElement }
        let paragraphs = descendants.filter { $0.localName == "p" && $0.uri == wordNamespace }
        guard !paragraphs.isEmpty else { throw WordTransferError.malformed }
        if descendants.contains(where: { $0.localName == "footnoteReference" }),
           let root = relatedPart("footnotes"), root.uri == wordNamespace, root.localName == "footnotes" {
            footnotePart = root
        }
        func makePreview() -> WordPreviewDocument {
            let images = WordImageCache()
            return WordPreviewDocument(
                body: body, paragraphs: paragraphs, styles: relatedPart("styles"), theme: relatedPart("theme"),
                settings: relatedPart("settings"), footnotes: footnotePart,
                endnotes: relatedPart("endnotes"), recordEdits: originalBytes != nil,
                imagePart: { id in
                    guard let path = relatedPath("image", id: id), let entry = entries[path] else { return nil }
                    return images.image(path, archive: archive, entry: entry)
                },
                runningPart: { kind, id in relatedPart(kind, id: id) }
            )
        }
        // Rendering needs the same layout and note data, but no draft conversion or editor index.
        if proofOnly {
            return DocxImport(text: NSAttributedString(string: ""), unsupported: [], notes: [],
                              changes: [], preview: makePreview(), original: nil)
        }
        if let root = footnotePart {
            for entry in wordChildren(root, named: "footnote") {
                guard attribute("type", of: entry) == nil || attribute("type", of: entry) == "normal",
                      let raw = attribute("id", of: entry), let wordID = Int(raw) else { continue }
                let supportedNoteElements: Set<String> = ["p", "r", "rPr", "rStyle", "pPr", "pStyle",
                                                         "t", "footnoteRef", "tab", "br", "lang"]
                let nodes = try entry.nodes(forXPath: ".//*").compactMap { $0 as? XMLElement }
                if nodes.contains(where: { $0.uri != wordNamespace || !supportedNoteElements.contains($0.localName ?? "") })
                    || footnotes[wordID] != nil {
                    findings["脚注格式或结构超出支持范围", default: 0] += 1
                }
                let lines = wordChildren(entry, named: "p").map { paragraph in
                    wordChildren(paragraph, named: "r").flatMap { elements($0) }.map { element in
                        switch element.localName {
                        case "t": element.stringValue ?? ""
                        case "tab": "\t"
                        case "br": "\n"
                        default: ""
                        }
                    }.joined()
                }
                footnotes[wordID] = WriterNote(number: footnotes.count + 1, text: lines.joined(separator: "\n"))
            }
        }
        let noteSetting: [String: String] = ["numFmt": "decimal", "numStart": "1",
                                             "numRestart": "continuous", "pos": "pageBottom"]
        for element in descendants {
            guard element.uri == wordNamespace, let name = element.localName else {
                findings["扩展 XML 内容", default: 0] += 1
                continue
            }
            if name == "p" { paragraphOrdinal += 1 }
            if name == "sectPr" { sectionOrdinal += 1 }
            if name == "pgSz" { changes.append("第 \(max(1, sectionOrdinal)) 节纸张改用 A4") }
            if name == "pgMar" { changes.append("第 \(max(1, sectionOrdinal)) 节页边距改用 KongWriter 默认值") }
            if name == "highlight", originalBytes != nil,
               let mark = attribute("val", of: element), mark == "none" || WordPalette.highlight(mark) != nil {
                continue
            }
            if let label = issueNames[name] {
                let position = switch name {
                case "headerReference", "footerReference": "第 \(max(1, sectionOrdinal)) 节"
                case "ins", "del", "moveFrom", "moveTo", "commentRangeStart", "commentReference":
                    "第 \(max(1, paragraphOrdinal)) 段"
                default: ""
                }
                findings[position + label, default: 0] += 1
            } else if !supported.contains(name) && name != "rStyle" {
                findings["未验证的 Word 元素：\(name)", default: 0] += 1
            }
            if name == "pStyle", let id = attribute("val", of: element),
               !WriterParagraphStyle.allCases.contains(where: { $0.wordID == id }) {
                findings["自定义段落样式：\(id)", default: 0] += 1
            }
            if name == "numRestart", element.parent?.localName == "footnotePr",
               attribute("val", of: element) == "eachSect" {
                changes.append("第 \(max(1, sectionOrdinal)) 节的脚注按节编号，导入时按正文顺序呈现")
            } else if let accepted = noteSetting[name],
                      element.parent?.localName != "footnotePr" || attribute("val", of: element) != accepted {
                findings["脚注编号方式或位置超出支持范围", default: 0] += 1
            }
            if let reason = unsupportedFormatting(element, name: name) {
                findings[reason, default: 0] += 1
            }
            if name == "rStyle", attribute("val", of: element) != "FootnoteReference" {
                findings["字符样式", default: 0] += 1
            }
        }
        let pathSet = Set(entries.keys)
        for (suffix, title) in [("/endnotes.xml", "尾注"), ("/comments.xml", "批注")] {
            if pathSet.contains(where: { $0.hasSuffix(suffix) }),
               findings[title] == nil {
                findings[title] = 1
            }
        }
        let text = NSMutableAttributedString(string: "")
        var orderedNotes: [WriterNote] = []
        var usedNotes = Set<UUID>()
        for (index, paragraph) in paragraphs.enumerated() {
            let styleID = wordChildren(wordChildren(paragraph, named: "pPr").first, named: "pStyle")
                .first.flatMap { attribute("val", of: $0) }
            let style = WriterParagraphStyle.allCases.first { $0.wordID == styleID } ?? .body
            var base = style.attributes()
            let layout = (base[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            let paragraphProperties = wordChildren(paragraph, named: "pPr").first
            if let alignment = wordChildren(paragraphProperties, named: "jc").first.flatMap({ attribute("val", of: $0) }) {
                layout.alignment = ["left": NSTextAlignment.left, "center": .center, "right": .right, "both": .justified][alignment] ?? .natural
            }
            if let indent = wordChildren(paragraphProperties, named: "ind").first {
                let left = twips("left", in: indent)
                let first = twips("firstLine", in: indent)
                let hanging = twips("hanging", in: indent)
                layout.headIndent = left
                layout.firstLineHeadIndent = left + first - hanging
            }
            base[.paragraphStyle] = layout
            let runs = try paragraph.nodes(forXPath: ".//*[local-name()='r']").compactMap { $0 as? XMLElement }
                .filter { $0.uri == wordNamespace }
            for run in runs {
                var attributes = base
                let properties = wordChildren(run, named: "rPr").first
                var font = base[.font] as? NSFont ?? .systemFont(ofSize: 15)
                if let specified = wordChildren(properties, named: "rFonts").first,
                   let family = attribute("ascii", of: specified) {
                    let converted = NSFontManager.shared.convert(font, toFamily: family)
                    if converted.familyName != family { changes.append("第 \(index + 1) 段字体 \(family) 不可用") }
                    font = converted
                }
                if let size = wordChildren(properties, named: "sz").first.flatMap({ attribute("val", of: $0) }).flatMap(Double.init),
                   (12...288).contains(size) { font = NSFontManager.shared.convert(font, toSize: CGFloat(size / 2)) }
                if isEnabled(wordChildren(properties, named: "b").first ?? wordChildren(properties, named: "bCs").first) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
                }
                if isEnabled(wordChildren(properties, named: "i").first ?? wordChildren(properties, named: "iCs").first) {
                    font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
                }
                attributes[.font] = font
                if wordChildren(properties, named: "u").first.flatMap({ attribute("val", of: $0) }) == "single" {
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                if isEnabled(wordChildren(properties, named: "strike").first) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let vertical = wordChildren(properties, named: "vertAlign").first.flatMap({ attribute("val", of: $0) }) {
                    if vertical == "superscript" { attributes[.superscript] = 1 }
                    if vertical == "subscript" { attributes[.superscript] = -1 }
                }
                attributes[.foregroundColor] = wordChildren(properties, named: "color").first.flatMap { rgb(attribute("val", of: $0)) }
                attributes[.backgroundColor] = WordPalette.highlight(wordChildren(properties, named: "highlight").first.flatMap { attribute("val", of: $0) }) ?? wordChildren(properties, named: "shd").first.flatMap { rgb(attribute("fill", of: $0)) }
                var value = ""
                for child in elements(run) {
                    switch child.localName {
                    case "t": value += child.stringValue ?? ""
                    case "tab": value += "\t"
                    case "br": value += "\n"
                    case "footnoteReference":
                        text.append(NSAttributedString(string: value, attributes: attributes))
                        value = ""
                        if let raw = attribute("id", of: child), let wordID = Int(raw), var note = footnotes[wordID],
                           attribute("customMarkFollows", of: child) == nil {
                            if usedNotes.insert(note.id).inserted {
                                note.number = orderedNotes.count + 1
                                orderedNotes.append(note)
                            }
                            text.append(FootnoteAnchors.symbol(note.id, attributes: attributes))
                        } else {
                            findings["第 \(index + 1) 段的脚注无法完整导入", default: 0] += 1
                            value = "［注］"
                        }
                    case "endnoteReference": value += "［尾注］"
                    default: break
                    }
                }
                text.append(NSAttributedString(string: value, attributes: attributes))
            }
            if index < paragraphs.count - 1 {
                text.append(NSAttributedString(string: "\n", attributes: base))
            }
        }
        let preview = findings.isEmpty && originalBytes == nil ? nil : makePreview()
        let original = originalBytes.flatMap { bytes in
            preview.map { WordOriginalFile(bytes: bytes, document: document, entry: documentPath,
                                               stylesEntry: relatedPath("styles").flatMap { entries[$0] == nil ? nil : $0 },
                                               footnotesEntry: relatedPath("footnotes"), preview: $0, pending: parts) }
        }
        return DocxImport(text: text, unsupported: findings.sorted(by: { $0.key < $1.key })
            .map { "\($0.key)（\($0.value)）" }, notes: orderedNotes, changes: changes, preview: preview, original: original)
    }

    static func blankDocument() throws -> Data {
        try packageData([NSAttributedString(string: "")], notes: [], restartPerSection: false)
    }

    static func write(_ text: NSAttributedString, notes: [WriterNote] = [], to url: URL) throws {
        try writeExclusive(packageData([text], notes: notes, restartPerSection: false), to: url)
    }

    static func writeSections(_ sections: [NSAttributedString], notes: [WriterNote], to url: URL) throws {
        try writeExclusive(packageData(sections, notes: notes, restartPerSection: true), to: url)
    }

    private static func packageData(_ sections: [NSAttributedString], notes: [WriterNote],
                                    restartPerSection: Bool) throws -> Data {
        let archive = try Archive(accessMode: .create)
        var lookup: [UUID: WriterNote] = [:]
        for note in notes {
            guard lookup.updateValue(note, forKey: note.id) == nil else { throw WordTransferError.malformed }
        }
        let footnoteSettings = restartPerSection ? #"<w:footnotePr><w:numRestart w:val="eachSect"/></w:footnotePr>"# : ""
        let sectionSettings = #"<w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:top="1417" w:right="1417" w:bottom="1417" w:left="1417" w:header="720" w:footer="720" w:gutter="0"/>"#
        let sectionProperties = "<w:sectPr>\(footnoteSettings)\(sectionSettings)</w:sectPr>"
        var noteEntries: [WriterNote] = []
        var paragraphXML = ""
        for (index, text) in sections.enumerated() {
            let anchors = FootnoteAnchors.locations(in: text)
            var references: [Int: Int] = [:]
            for (id, range) in anchors {
                guard let note = lookup[id], validXML(note.text) else {
                    throw WordTransferError.incompatible("有脚注缺少正文或包含无效字符，已中止导出。")
                }
                noteEntries.append(note)
                references[range.location] = noteEntries.count
            }
            if index > 0 { paragraphXML += "<w:p><w:pPr>\(sectionProperties)</w:pPr></w:p>" }
            paragraphXML += try paragraphs(from: text, references: references)
        }
        let override = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        var parts = [
            "[Content_Types].xml": """
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
            <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
            <Default Extension="xml" ContentType="application/xml"/>
            <Override PartName="/word/document.xml" ContentType="\(override).document.main+xml"/>
            <Override PartName="/word/styles.xml" ContentType="\(override).styles+xml"/>
            \(noteEntries.isEmpty ? "" : "<Override PartName=\"/word/footnotes.xml\" ContentType=\"\(override).footnotes+xml\"/>")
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
            \(noteEntries.isEmpty ? "" : "<Relationship Id=\"rId2\" Type=\"\(officeRelationships)/footnotes\" Target=\"footnotes.xml\"/>")
            </Relationships>
            """,
            "word/document.xml": """
            <w:document xmlns:w="\(wordNamespace)"><w:body>\(paragraphXML)
            \(sectionProperties)
            </w:body></w:document>
            """,
            "word/styles.xml": """
            <w:styles xmlns:w="\(wordNamespace)">\(wordStyles())</w:styles>
            """
        ]
        if !noteEntries.isEmpty {
            let body = noteEntries.enumerated().map { index, note in
                let lines = note.text.replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
                let paragraphs = lines.enumerated().map { lineIndex, line in
                    let reference = lineIndex == 0 ? "<w:r>\(footnoteReferenceStyle)<w:footnoteRef/></w:r>" : ""
                    return "<w:p>\(reference)<w:r>\(wordText(line))</w:r></w:p>"
                }.joined()
                return "<w:footnote w:id=\"\(index + 1)\">\(paragraphs)</w:footnote>"
            }.joined()
            let separators = """
            <w:footnote w:type="separator" w:id="-1"><w:p><w:r><w:separator/></w:r></w:p></w:footnote>
            <w:footnote w:type="continuationSeparator" w:id="0"><w:p><w:r><w:continuationSeparator/></w:r></w:p></w:footnote>
            """
            parts["word/footnotes.xml"] = "<w:footnotes xmlns:w=\"\(wordNamespace)\">\(separators)\(body)</w:footnotes>"
        }
        for (path, xml) in parts.sorted(by: { $0.key < $1.key }) {
            let bytes = Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>" + xml).utf8)
            guard bytes.count <= 16 * 1024 * 1024 else { throw WordTransferError.tooLarge }
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(bytes.count), compressionMethod: .deflate) {
                position, count in
                bytes.subdata(in: Int(position)..<(Int(position) + count))
            }
        }
        guard let data = archive.data else { throw WordTransferError.malformed }
        let checked = try Archive(data: WriterLimits.checked(data), accessMode: .read)
        for path in parts.keys {
            guard let entry = checked[path] else { throw WordTransferError.malformed }
            _ = try WordPackage.readXML(checked, entry: entry)
        }
        return data
    }

    static func writeExclusive(_ data: Data, to url: URL) throws {
        try FileSafety.preflight(url, bytes: data.count, checkVersions: false)
        // Stage and link so even a racing destination or an existing alias is never overwritten.
        let fm = FileManager.default
        let stage = url.deletingLastPathComponent().appendingPathComponent(".kongwriter-\(UUID())")
        try data.write(to: stage, options: [.withoutOverwriting])
        defer { try? fm.removeItem(at: stage) }
        try FileSafety.verify(stage, expected: data)
        do {
            try fm.linkItem(at: stage, to: url)
        } catch let cause as NSError where cause.domain == NSCocoaErrorDomain
                && cause.code == NSFileWriteFileExistsError {
            throw WordTransferError.cannotOverwrite
        }
    }

    private static func paragraphs(from text: NSAttributedString, references: [Int: Int]) throws -> String {
        // Give the first typed characters a real run for formatting and citations
        // without inserting any visible placeholder into a blank document.
        if text.length == 0 {
            return #"<w:p><w:pPr><w:pStyle w:val="Normal"/></w:pPr><w:r><w:t xml:space="preserve"/></w:r></w:p>"#
        }
        let plain = text.string as NSString
        guard validXML(text.string) else { throw WordTransferError.incompatible("文稿有 DOCX 不支持的控制字符。") }
        var chunks: [String] = []
        var cursor = 0
        repeat {
            var end = 0
            var contentEnd = 0
            plain.getParagraphStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
            let range = NSRange(location: cursor, length: contentEnd - cursor)
            let style = cursor < text.length ? semanticStyle(in: text, at: cursor) : .body
            var extra = ""
            if cursor < text.length, let paragraph = text.attribute(.paragraphStyle, at: cursor, effectiveRange: nil) as? NSParagraphStyle {
                let alignments: [NSTextAlignment: String] = [.left: "left", .center: "center", .right: "right", .justified: "both"]
                let left = wordTwips(paragraph.headIndent)
                let first = wordTwips(paragraph.firstLineHeadIndent - paragraph.headIndent)
                if left != 0 || first != 0 {
                    extra += "<w:ind w:left=\"\(left)\" w:\(first < 0 ? "hanging" : "firstLine")=\"\(abs(first))\"/>"
                }
                if let alignment = alignments[paragraph.alignment] { extra += "<w:jc w:val=\"\(alignment)\"/>" }
            }
            var xml = "<w:p><w:pPr><w:pStyle w:val=\"\(style.wordID)\"/>\(extra)</w:pPr>"
            text.enumerateAttributes(in: range) { attributes, span, _ in
                let styleXML = wordRunStyle(attributes, defaultStyle: style)
                var start = span.location
                for offset in span.location..<NSMaxRange(span) {
                    guard let id = references[offset] else { continue }
                    if start < offset {
                        let value = plain.substring(with: NSRange(location: start, length: offset - start))
                        xml += "<w:r><w:rPr>\(styleXML)</w:rPr>\(wordText(value))</w:r>"
                    }
                    xml += "<w:r>\(footnoteReferenceStyle)<w:footnoteReference w:id=\"\(id)\"/></w:r>"
                    start = offset + 1
                }
                if start < NSMaxRange(span) {
                    let value = plain.substring(with: NSRange(location: start, length: NSMaxRange(span) - start))
                    xml += "<w:r><w:rPr>\(styleXML)</w:rPr>\(wordText(value))</w:r>"
                }
            }
            chunks.append(xml + "</w:p>")
            if cursor == end { break }
            cursor = end
        } while cursor < plain.length
        if plain.hasSuffix("\n") || plain.hasSuffix("\r") { chunks.append("<w:p/>") }
        return chunks.joined()
    }

    private static func wordRunStyle(_ attributes: [NSAttributedString.Key: Any], defaultStyle: WriterParagraphStyle) -> String {
        let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 15)
        let defaultFont = defaultStyle.attributes()[.font] as? NSFont
        let traits = NSFontManager.shared.traits(of: font)
        var xml = ""
        if let family = font.familyName, family != defaultFont?.familyName, validXML(family) {
            let name = escaped(family).replacingOccurrences(of: "\"", with: "&quot;")
            xml += "<w:rFonts w:ascii=\"\(name)\" w:hAnsi=\"\(name)\" w:eastAsia=\"\(name)\"/>"
        }
        if traits.contains(.boldFontMask) { xml += "<w:b/>" }
        if traits.contains(.italicFontMask) { xml += "<w:i/>" }
        if (attributes[.strikethroughStyle] as? Int ?? 0) != 0 { xml += "<w:strike/>" }
        if let color = rgbHex(attributes[.foregroundColor] as? NSColor) { xml += "<w:color w:val=\"\(color)\"/>" }
        if font.pointSize != defaultFont?.pointSize { xml += "<w:sz w:val=\"\(Int(min(144, max(6, font.pointSize)) * 2))\"/>" }
        if (attributes[.underlineStyle] as? Int ?? 0) != 0 { xml += #"<w:u w:val="single"/>"# }
        if let color = rgbHex(attributes[.backgroundColor] as? NSColor) { xml += "<w:shd w:val=\"clear\" w:fill=\"\(color)\"/>" }
        if let shift = attributes[.superscript] as? Int, shift != 0 {
            xml += "<w:vertAlign w:val=\"\(shift > 0 ? "superscript" : "subscript")\"/>"
        }
        return xml
    }

    private static func unsupportedFormatting(_ element: XMLElement, name: String) -> String? {
        let value = attribute("val", of: element) ?? ""
        switch name {
        case "u" where !["none", "single"].contains(value): return "非单线下划线"
        case "vertAlign" where !["baseline", "superscript", "subscript"].contains(value): return "上标或下标样式"
        case "color" where value != "auto" && rgb(value) == nil: return "文字颜色"
        case "shd" where element.parent?.localName != "rPr" || value != "clear" || rgb(attribute("fill", of: element)) == nil:
            return "背景底纹"
        case "jc" where !["left", "center", "right", "both"].contains(value): return "对齐方式"
        case "sz" where Double(value).map({ !(12...288).contains($0) }) ?? true: return "原文字号"
        case "rFonts" where attribute("ascii", of: element) == nil: return "主题字体"
        case "ind" where (element.attributes ?? []).contains(where: { !["left", "firstLine", "hanging"].contains($0.localName ?? "") }):
            return "复杂缩进"
        default: return nil
        }
    }

    private static func wordTwips(_ points: CGFloat) -> Int {
        guard points.isFinite else { return 0 }
        return Int(max(-31680, min(31680, points * 20)))
    }

    private static func twips(_ key: String, in element: XMLElement) -> CGFloat {
        guard let raw = attribute(key, of: element), let number = Int(raw), (-31680...31680).contains(number) else { return 0 }
        return CGFloat(number) / 20
    }

    static func rgb(_ hex: String?) -> NSColor? {
        guard let hex, hex.count == 6, let number = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((number >> 16) & 255) / 255, green: CGFloat((number >> 8) & 255) / 255,
                       blue: CGFloat(number & 255) / 255, alpha: 1)
    }

    static func rgbHex(_ color: NSColor?) -> String? {
        guard let color, color != .textColor, let rgb = color.usingColorSpace(.sRGB) else { return nil }
        return String(format: "%02X%02X%02X", Int((rgb.redComponent * 255).rounded()),
                      Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
    }

    static func semanticStyle(in text: NSAttributedString, at index: Int) -> WriterParagraphStyle {
        if let id = text.attribute(.writerParagraphStyle, at: index, effectiveRange: nil) as? String,
           let style = WriterParagraphStyle(rawValue: id) { return style }
        let paragraph = text.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
        return WriterParagraphStyle.allCases.first { $0.headingLevel == paragraph?.headerLevel } ?? .body
    }

    private static let footnoteReferenceStyle = #"<w:rPr><w:rStyle w:val="FootnoteReference"/></w:rPr>"#

    private static func wordStyles() -> String {
        let footnote = #"<w:style w:type="character" w:styleId="FootnoteReference"><w:name w:val="footnote reference"/><w:rPr><w:vertAlign w:val="superscript"/></w:rPr></w:style>"#
        return footnote + WriterParagraphStyle.allCases.map { style in
            let base = style == .body ? "" : "<w:basedOn w:val=\"Normal\"/>"
            let outline = style.headingLevel > 0
                ? "<w:pPr><w:keepNext/><w:outlineLvl w:val=\"\(style.headingLevel - 1)\"/></w:pPr><w:rPr><w:b/><w:sz w:val=\"\(44 - style.headingLevel * 4)\"/></w:rPr>"
                : (style == .quotation ? "<w:pPr><w:ind w:leftChars=\"200\" w:rightChars=\"200\"/></w:pPr>" : "")
            let name = style.headingLevel > 0 ? "heading \(style.headingLevel)" : style.wordID
            return "<w:style w:type=\"paragraph\" w:styleId=\"\(style.wordID)\"><w:name w:val=\"\(name)\"/>\(base)\(outline)</w:style>"
        }.joined()
    }

    private static func validXML(_ value: String) -> Bool {
        !value.unicodeScalars.contains {
            let code = $0.value
            return (code < 32 && code != 9 && code != 10 && code != 13) || code == 0xFFFE || code == 0xFFFF
        }
    }

    static func wordText(_ value: String) -> String {
        value.components(separatedBy: "\t").map {
            "<w:t xml:space=\"preserve\">\(escaped($0))</w:t>"
        }.joined(separator: "<w:tab/>")
    }

    static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    static func elements(_ node: XMLNode?) -> [XMLElement] {
        node?.children?.compactMap { $0 as? XMLElement } ?? []
    }

    static func wordChildren(_ node: XMLNode?, named name: String) -> [XMLElement] {
        elements(node).filter { $0.localName == name && $0.uri == wordNamespace }
    }

    static func attribute(_ name: String, of element: XMLElement) -> String? {
        element.attribute(forLocalName: name, uri: wordNamespace)?.stringValue
    }

    private static func isEnabled(_ element: XMLElement?) -> Bool {
        guard let element else { return false }
        let value = attribute("val", of: element) ?? "1"
        return value == "1" || value == "true" || value == "on"
    }
}
