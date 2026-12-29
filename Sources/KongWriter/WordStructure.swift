import AppKit
import SwiftUI

enum WordStructureAction {
    case number, unnumber, contents, removeContents
}

@MainActor
enum WordStructure {
    static let prefixTag = "KongWriter.HeadingNumber.v1"
    static let tocTag = "KongWriter.Contents.v1"
    static func tagged(_ element: XMLElement, _ tag: String) -> Bool {
        guard element.localName == "sdt", element.uri == DocxTransfer.wordNamespace,
              let properties = DocxTransfer.wordChildren(element, named: "sdtPr").first,
              let value = DocxTransfer.wordChildren(properties, named: "tag").first else { return false }
        return DocxTransfer.attribute("val", of: value) == tag
    }

    static func control(_ tag: String, _ content: String) throws -> XMLElement {
        try XMLElement(xmlString: """
        <w:sdt xmlns:w="\(DocxTransfer.wordNamespace)"><w:sdtPr><w:tag w:val="\(tag)"/></w:sdtPr>
        <w:sdtContent>\(content)</w:sdtContent></w:sdt>
        """)
    }

    static func definition(_ id: String, depth: Int) throws -> XMLElement {
        let name = depth > 0 ? "heading \(depth)" : id
        let base = id == "Normal" ? "" : "<w:basedOn w:val=\"Normal\"/>"
        let layout = depth > 0 ? "<w:pPr><w:keepNext/><w:outlineLvl w:val=\"\(depth - 1)\"/></w:pPr><w:rPr><w:b/><w:sz w:val=\"\(44 - 4 * depth)\"/></w:rPr>" :
            (id == "Quote" ? "<w:pPr><w:ind w:leftChars=\"200\" w:rightChars=\"200\"/></w:pPr>" : "")
        return try XMLElement(xmlString: "<w:style xmlns:w=\"\(DocxTransfer.wordNamespace)\" w:type=\"paragraph\" w:styleId=\"\(id)\"><w:name w:val=\"\(name)\"/>\(base)\(layout)</w:style>")
    }

    static func level(_ p: XMLElement) -> Int {
        let properties = DocxTransfer.wordChildren(p, named: "pPr")
        if let raw = WordPreviewStyles.value("outlineLvl", in: properties), let n = Int(raw) {
            return (0...2).contains(n) ? n + 1 : 0
        }
        let id = WordPreviewStyles.value("pStyle", in: properties)?.lowercased() ?? ""
        return ["heading1": 1, "heading2": 2, "heading3": 3][id] ?? 0
    }

    private static func title(_ p: XMLElement) throws -> String {
        let nodes = try p.nodes(forXPath: ".//*[local-name()='t']")
        return nodes.compactMap { node -> String? in
            guard let node = node as? XMLElement, node.uri == DocxTransfer.wordNamespace, WordPreviewDocument.isVisible(node, in: p) else { return nil }
            return node.stringValue
        }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func update(_ action: WordStructureAction, xml: XMLDocument) throws {
        guard let body = DocxTransfer.wordChildren(xml.rootElement(), named: "body").first else {
            throw WordTransferError.malformed
        }
        let old = DocxTransfer.wordChildren(body, named: "sdt").filter { tagged($0, tocTag) }
        guard old.count <= 1 else { throw WordTransferError.incompatible("文稿内有多份自动目录，请先检查目录。") }
        let paragraphs = DocxTransfer.wordChildren(body, named: "p")
        if action == .removeContents {
            old.first?.detach()
            return
        }
        if action == .number || action == .unnumber {
            var counters = [0, 0, 0]
            for p in paragraphs {
                for prefix in DocxTransfer.wordChildren(p, named: "sdt") where tagged(prefix, prefixTag) {
                    prefix.detach()
                }
                let depth = level(p)
                guard action == .number, depth > 0, try !title(p).isEmpty else { continue }
                let props = DocxTransfer.wordChildren(p, named: "pPr").first
                guard DocxTransfer.wordChildren(props, named: "numPr").isEmpty else {
                    throw WordTransferError.incompatible("标题已有 Word 列表编号，为避免重复编号，已保留原文。")
                }
                counters[depth - 1] += 1
                for i in depth..<3 { counters[i] = 0 }
                var runs = ""
                for i in 0..<depth where counters[i] > 0 {
                    if !runs.isEmpty { runs += "<w:r><w:t>.</w:t></w:r>" }
                    let flag = i < depth - 1 ? "\\c" : (counters[i] == 1 ? "\\r 1" : "\\n")
                    runs += "<w:fldSimple w:instr=\" SEQ KWHeading\(i + 1) \(flag) \"><w:r><w:t>\(counters[i])</w:t></w:r></w:fldSimple>"
                }
                runs += "<w:r><w:t xml:space=\"preserve\">　</w:t></w:r>"
                let prefix = try control(prefixTag, runs)
                p.insertChild(prefix, at: props.map { $0.index + 1 } ?? 0)
            }
            if action == .number && counters.allSatisfy({ $0 == 0 }) {
                throw WordTransferError.incompatible("请先为正文段落设置标题 1、2 或 3。")
            }
        }
        guard action == .contents || !old.isEmpty else { return }
        let entries = try paragraphs.compactMap { p -> (Int, String)? in
            let depth = level(p)
            guard depth > 0 else { return nil }
            let text = try title(p)
            return text.isEmpty ? nil : (depth, DocxTransfer.escaped(text))
        }
        guard !entries.isEmpty else { throw WordTransferError.incompatible("请先为正文段落设置标题 1、2 或 3。") }
        var content = "<w:p><w:pPr><w:outlineLvl w:val=\"9\"/></w:pPr><w:r><w:rPr><w:b/><w:sz w:val=\"32\"/></w:rPr><w:t>目录</w:t></w:r></w:p>"
        for (i, entry) in entries.enumerated() {
            content += "<w:p><w:pPr><w:ind w:left=\"\((entry.0 - 1) * 420)\"/><w:outlineLvl w:val=\"9\"/></w:pPr>"
            if i == 0 {
                content += #"<w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText xml:space="preserve"> TOC \o "1-3" \h \u \n </w:instrText></w:r><w:r><w:fldChar w:fldCharType="separate"/></w:r>"#
            }
            content += "<w:r><w:t>\(entry.1)</w:t></w:r>"
            if i == entries.count - 1 { content += "<w:r><w:fldChar w:fldCharType=\"end\"/></w:r>" }
            content += "</w:p>"
        }
        let index = old.first?.index ?? 0
        old.first?.detach()
        body.insertChild(try control(tocTag, content), at: index)
    }
}

struct WordOutlineItem: Identifiable {
    let id: Int
    let depth: Int
    let title: String
    let page: Int?
    @MainActor
    static func read(_ text: NSAttributedString, proof: WordProof?) -> [Self] {
        let source = text.string as NSString
        var result: [Self] = []
        var offset = 0
        while offset < source.length {
            let range = source.paragraphRange(for: NSRange(location: offset, length: 0))
            let depth = DocxTransfer.semanticStyle(in: text, at: offset).headingLevel
            if depth > 0 {
                let title = source.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty {
                    result.append(Self(id: offset, depth: depth, title: title, page: proof?.line(at: offset).map { $0.page + 1 }))
                }
            }
            offset = NSMaxRange(range)
        }
        return result
    }
}

@MainActor
struct WordStructureBar: View {
    let content: WordOriginalFile
    let editor: WordBodyTextView?
    let selection: NSRange
    let proof: WordProof?
    let apply: (WordFormat) -> Void
    @State private var ruler = false
    @State private var outline = false
    @State private var entries: [WordOutlineItem] = []

    private var position: Int { min(content.text.length, max(0, selection.location)) }
    private var currentStyle: String {
        guard position < content.text.length,
              let id = content.text.attribute(.wordParagraphStyleID, at: position, effectiveRange: nil) as? String else { return "正文" }
        return WriterParagraphStyle.allCases.first { $0.wordID == id }?.title ?? content.styleLibrary[id] ?? "正文"
    }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 12) {
                Menu {
                    ForEach(WriterParagraphStyle.allCases) { style in
                        Button(style.title) { apply(.style(style.wordID, style.headingLevel)) }
                    }
                    Divider()
                    Menu("文档样式") {
                        ForEach(content.styleLibrary.keys.sorted(), id: \.self) { id in
                            Button(content.styleLibrary[id] ?? id) { apply(.style(id, -1)) }
                        }
                    }
                } label: {
                    Text(currentStyle).lineLimit(1).frame(maxWidth: 88)
                }.help("段落样式")
                Menu {
                    Button("生成或更新多级编号") { apply(.structure(.number)) }
                    Button("移除本应用生成的编号") { apply(.structure(.unnumber)) }
                } label: { Label("编号", systemImage: "list.number") }
                Menu {
                    Button("插入或更新文首目录") { apply(.structure(.contents)) }
                    Button("移除本应用生成的目录") { apply(.structure(.removeContents)) }
                } label: { Label("目录", systemImage: "list.bullet.indent") }
                Button {
                    entries = WordOutlineItem.read(content.text, proof: proof)
                    outline = true
                } label: { Label("导航", systemImage: "sidebar.left") }
                .popover(isPresented: $outline) { navigation }
                Spacer(minLength: 2)
                Menu {
                    ForEach([0, 1, 2, 3, 4], id: \.self) { amount in
                        Button(amount == 0 ? "不缩进" : "首行缩进 \(amount) 字符") { apply(.indent("firstLine", amount * 100)) }
                    }
                    Divider()
                    Button("悬挂缩进 2 字符") { apply(.indent("hanging", 200)) }
                } label: { Label("缩进", systemImage: "increase.indent") }
                Button { ruler.toggle() } label: {
                    Image(systemName: "ruler").foregroundStyle(ruler ? Color.accentColor : Color.primary)
                }.help("显示或隐藏段落标尺").accessibilityLabel("段落标尺")
            }
            .menuStyle(.borderlessButton).buttonStyle(.borderless)
            .controlSize(.small).padding(.horizontal, 12).frame(height: 27)
            .disabled(editor == nil)
            if ruler {
                WordIndentRuler(settings: content.paragraphSettings(at: position), em: em, apply: apply)
                    .padding(.horizontal, 28).frame(height: 34)
            }
        }.background(.bar)
    }

    private var em: CGFloat {
        guard position < content.text.length,
              let style = content.text.attribute(.paragraphStyle, at: position, effectiveRange: nil) as? NSParagraphStyle,
              let size = content.text.attribute(.wordSourceSize, at: position, effectiveRange: nil) as? NSNumber else { return 12 }
        let settings = content.paragraphSettings(at: position)
        if settings.left.relative && settings.left.value > 0 { return max(6, style.headIndent / CGFloat(settings.left.value)) }
        return max(6, CGFloat(size.doubleValue))
    }

    private var navigation: some View {
        VStack(alignment: .leading) {
            Text("文稿导航").font(.headline)
            if entries.isEmpty { Text("设置标题 1 至标题 3 后，即可在这里跳转。").foregroundStyle(.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(entries) { item in
                        Button {
                            outline = false
                            Task { @MainActor in
                                guard let editor, !editor.hasMarkedText(), item.id <= editor.string.utf16.count else { return }
                                let range = NSRange(location: item.id, length: 0)
                                editor.window?.makeFirstResponder(editor)
                                editor.setSelectedRange(range)
                                editor.scrollRangeToVisible(range)
                            }
                        } label: {
                            HStack {
                                Text(item.title).lineLimit(2).multilineTextAlignment(.leading)
                                Spacer()
                                if let page = item.page { Text("\(page)").monospacedDigit().foregroundStyle(.secondary) }
                            }.padding(.leading, CGFloat(item.depth - 1) * 16).padding(.vertical, 5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
            }
        }.padding().frame(width: 340, height: 360)
    }
}

@MainActor
private struct WordIndentRuler: View {
    let settings: WordParagraphSettings
    let em: CGFloat
    let apply: (WordFormat) -> Void
    @State private var dragging: String?
    @State private var value: CGFloat = 0

    private func chars(_ measure: WordParagraphSettings.Measure) -> CGFloat {
        CGFloat(measure.value) / (measure.relative ? 1 : em)
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let left = chars(settings.left)
            let right = chars(settings.right)
            let first = left + (settings.special == "hanging" ? -1 : 1) * chars(settings.offset)
            ZStack(alignment: .topLeading) {
                Canvas { context, size in
                    for i in 0...Int(width / em) {
                        let x = CGFloat(i) * em
                        let major = i.isMultiple(of: 5)
                        context.fill(Path(CGRect(x: x, y: 11, width: 1, height: major ? 11 : 5)), with: .color(.secondary))
                        if major { context.draw(Text("\(i)").font(.system(size: 9)), at: CGPoint(x: x + 7, y: 18)) }
                    }
                }
                handle("firstLine", "首行", first, width, left, right)
                handle("left", "左缩进", left, width, left, right)
                handle("right", "右缩进", width / em - right, width, left, right)
            }.coordinateSpace(name: "word-ruler")
        }
    }

    private func handle(_ key: String, _ title: String, _ x: CGFloat, _ width: CGFloat,
                        _ left: CGFloat, _ right: CGFloat) -> some View {
        let top = key == "firstLine"
        let point = dragging == key ? value : x
        return Image(systemName: top ? "arrowtriangle.down.fill" : "arrowtriangle.up.fill")
            .font(.system(size: 11)).foregroundStyle(Color.accentColor)
            .frame(width: 18, height: 14).contentShape(Rectangle())
            .position(x: min(width, max(0, point * em)), y: top ? 6 : 28)
            .help(title + "（每格一字符，拖动按半字符调整）").accessibilityLabel(title)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("word-ruler"))
                .onChanged { event in
                    dragging = key
                    let step = (event.location.x / em * 2).rounded() / 2
                    value = key == "right" ? min(width / em, max(left + 2, step)) : max(0, min(width / em - right - 2, step))
                }
                .onEnded { _ in
                    defer { dragging = nil }
                    guard dragging == key else { return }
                    let amount = top ? abs(value - left) : key == "right" ? max(0, ((width / em - value) * 2).rounded() / 2) : value
                    apply(.indent(top && value < left ? "hanging" : key, Int((amount * 100).rounded())))
                })
    }
}
