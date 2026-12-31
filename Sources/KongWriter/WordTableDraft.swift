import AppKit

extension NSAttributedString.Key {
    static let wordBodyBlock = NSAttributedString.Key("KongWriter.BodyBlock")
}

/// All gestures and typing mutate a private XML document until Apply.
@MainActor
final class WordTableDraft: ObservableObject, Identifiable {
    let id = UUID()
    let xml: XMLDocument
    let table: XMLElement
    let inserted: Bool
    let revision: UInt64
    @Published var widths: [CGFloat] = []
    @Published var rows: [XMLElement] = []
    @Published var selectedRow = 0
    @Published var selectedCell = 0
    @Published var error = ""
    private let ns = DocxTransfer.wordNamespace

    init(xml: XMLDocument, block: Int?, revision: UInt64) throws {
        self.xml = xml
        self.revision = revision
        guard let body = DocxTransfer.wordChildren(xml.rootElement(), named: "body").first else { throw WordTransferError.malformed }
        let children = DocxTransfer.elements(body)
        let current = block.flatMap { children.indices.contains($0) ? children[$0] : nil }
        if let current, current.localName == "tbl" {
            table = current
            inserted = false
        } else {
            guard let current, current.localName == "p" else {
                throw WordTransferError.incompatible("请将光标放在普通正文段落或表格内。")
            }
            let row = "<w:tr>" + String(repeating: "<w:tc><w:p/></w:tc>", count: 3) + "</w:tr>"
            let grid = String(repeating: "<w:gridCol w:w=\"2400\"/>", count: 3)
            let borders = ["top","left","bottom","right","insideH","insideV"].map {
                "<w:\($0) w:val=\"single\" w:sz=\"4\" w:color=\"8796AB\"/>"
            }.joined()
            table = try XMLElement(xmlString: """
            <w:tbl xmlns:w="\(DocxTransfer.wordNamespace)"><w:tblPr><w:tblW w:w="7200" w:type="dxa"/>
            <w:tblBorders>\(borders)</w:tblBorders><w:tblLayout w:type="fixed"/></w:tblPr>
            <w:tblGrid>\(grid)</w:tblGrid>\(row)\(row)\(row)</w:tbl>
            """)
            inserted = true
            body.insertChild(table, at: current.index + 1)
        }
        rows = childrenOf(table, "tr")
        widths = childrenOf(childrenOf(table, "tblGrid").first, "gridCol").map {
            CGFloat(Int(DocxTransfer.attribute("w", of: $0) ?? "") ?? 0) / 20
        }
        guard (1...24).contains(widths.count), widths.allSatisfy({ $0 > 0 && $0 <= 2880 }),
              !rows.isEmpty, rows.count <= 2000,
              try table.nodes(forXPath: ".//*[local-name()='tbl' or local-name()='vMerge' or local-name()='hMerge' or local-name()='gridBefore' or local-name()='gridAfter' or local-name()='sdt' or local-name()='ins' or local-name()='del' or local-name()='fldChar' or local-name()='bookmarkStart' or local-name()='bookmarkEnd' or contains(local-name(),'RangeStart') or contains(local-name(),'RangeEnd') or local-name()='permStart' or local-name()='permEnd']").isEmpty,
              rows.allSatisfy({ row in
                  let members = childrenOf(row,"tc")
                  return members.reduce(0) { $0 + span($1) } == widths.count &&
                      members.allSatisfy { !childrenOf($0,"p").isEmpty }
              }) else {
            throw WordTransferError.incompatible("网格编辑适用于 24 列、2000 行以内的常规表格。复杂结构或受保护内容已保留。")
        }
        if inserted { syncWidths() }
    }

    func childrenOf(_ element: XMLElement?, _ key: String) -> [XMLElement] {
        DocxTransfer.wordChildren(element, named: key)
    }
    private func node(_ key: String) -> XMLElement { XMLElement(name: "w:" + key, uri: ns) }
    private func property(_ parent: XMLElement, _ key: String) -> XMLElement {
        WordFormat.child(key, in: parent, first: true)
    }
    private func blank() -> XMLElement {
        let cell = node("tc")
        cell.addChild(node("p"))
        return cell
    }
    func cells(_ i: Int) -> [XMLElement] { childrenOf(rows[i], "tc") }
    var selected: XMLElement { cells(selectedRow)[selectedCell] }
    func span(_ cell: XMLElement) -> Int {
        guard let n = childrenOf(childrenOf(cell,"tcPr").first,"gridSpan").first else { return 1 }
        return max(1, min(65, Int(DocxTransfer.attribute("val", of: n) ?? "") ?? 1))
    }
    func column(_ r: Int, _ c: Int) -> Int { cells(r).prefix(c).reduce(0) { $0 + span($1) } }
    var rectangular: Bool { rows.allSatisfy { childrenOf($0, "tc").count == widths.count } }
    var header: Bool {
        guard let mark = childrenOf(childrenOf(rows[0],"trPr").first,"tblHeader").first else { return false }
        return !["0","false","off"].contains(DocxTransfer.attribute("val", of: mark) ?? "1")
    }
    func toggleHeader() {
        objectWillChange.send()
        let enable = !header
        if !enable {
            for row in rows {
                for mark in childrenOf(childrenOf(row,"trPr").first,"tblHeader") { mark.detach() }
            }
        } else {
            let property = property(rows[0],"trPr")
            WordFormat.set("val","1",on: WordFormat.child("tblHeader", in: property, before: ["tblCellSpacing","jc","hidden","trPrChange"]))
        }
    }
    func height(_ row: XMLElement) -> CGFloat {
        guard let n = childrenOf(childrenOf(row,"trPr").first,"trHeight").first else { return 20 }
        return max(20, CGFloat(Int(DocxTransfer.attribute("val", of: n) ?? "") ?? 0) / 20)
    }
    func resizeRow(_ row: XMLElement, _ points: CGFloat) {
        objectWillChange.send()
        let n = WordFormat.child("trHeight", in: property(row,"trPr"), before: ["tblHeader","tblCellSpacing","jc","hidden","trPrChange"])
        WordFormat.set("hRule","atLeast",on:n)
        WordFormat.set("val",String(Int((min(720,max(20,points))*20).rounded())),on:n)
    }
    func resizeColumn(_ i: Int, _ points: CGFloat) {
        guard widths.indices.contains(i) else { return }
        widths[i] = max(32,min(720,points))
        syncWidths()
    }
    private func syncWidths() {
        let grid = WordFormat.child("tblGrid", in: table, before: ["tr"])
        let props = property(table,"tblPr")
        let twips = widths.map { Int(($0 * 20).rounded()) }
        func setWidth(_ node: XMLElement, _ amount: Int) {
            WordFormat.set("type","dxa",on:node)
            WordFormat.set("w",String(amount),on:node)
        }
        let width = WordFormat.child("tblW", in: props, before: ["jc","tblCellSpacing","tblInd","tblBorders","shd","tblLayout","tblCellMar","tblLook","tblPrChange"])
        setWidth(width,twips.reduce(0,+))
        WordFormat.set("type","fixed",on:WordFormat.child("tblLayout",in:props,before:["tblCellMar","tblLook","tblCaption","tblDescription","tblPrChange"]))
        for col in childrenOf(grid,"gridCol") { col.detach() }
        for (i,w) in twips.enumerated() {
            let col = node("gridCol")
            WordFormat.set("w",String(w),on:col)
            grid.insertChild(col,at:i)
        }
        for row in rows {
            var i = 0
            for cell in childrenOf(row,"tc") {
                let stop = i + span(cell)
                let tc = property(cell,"tcPr")
                let w = WordFormat.child("tcW", in: tc, before: ["gridSpan","tcBorders","shd","noWrap","tcMar","textDirection","tcFitText","vAlign","hideMark","tcPrChange"])
                setWidth(w,twips[i..<stop].reduce(0,+))
                i = stop
            }
        }
    }

    func insertRow() {
        guard rows.count < 2000 else { return }
        let row = node("tr")
        for _ in widths { row.addChild(blank()) }
        table.insertChild(row, at: rows[selectedRow].index + 1)
        rows = childrenOf(table,"tr")
        selectedRow += 1
        selectedCell = 0
        syncWidths()
    }
    func insertColumn() {
        guard rectangular, widths.count < 24 else { return }
        let i = selectedCell
        for row in rows { row.insertChild(blank(), at: childrenOf(row,"tc")[i].index + 1) }
        widths.insert(widths[i], at:i + 1)
        selectedCell += 1
        syncWidths()
    }
    func remove(row: Bool) {
        guard (row ? rows.count > 1 : rectangular && widths.count > 1) else { return }
        let targets = row ? [rows[selectedRow]] : rows.map { childrenOf($0,"tc")[selectedCell] }
        guard targets.allSatisfy({ element in
            (try? element.nodes(forXPath: ".//*[local-name()='footnoteReference' or local-name()='endnoteReference' or local-name()='drawing' or local-name()='object' or local-name()='pict' or local-name()='fldSimple' or local-name()='commentReference']").isEmpty) == true
        }) else { error = "行列中含引用、图片或对象，已保留。"; return }
        for element in targets { element.detach() }
        if row {
            rows = childrenOf(table,"tr")
            selectedRow = min(selectedRow,rows.count - 1)
            selectedCell = 0
        } else {
            widths.remove(at:selectedCell)
            selectedCell = min(selectedCell,widths.count - 1)
            syncWidths()
        }
    }

    func mergeRight() {
        let list = cells(selectedRow)
        guard selectedCell + 1 < list.count else { return }
        let left = list[selectedCell], right = list[selectedCell + 1]
        let combined = span(left) + span(right)
        for p in childrenOf(right,"p") { p.detach(); left.addChild(p) }
        right.detach()
        let value = WordFormat.child("gridSpan", in: property(left,"tcPr"), before:["tcBorders","shd","noWrap","tcMar","textDirection","tcFitText","vAlign","hideMark","tcPrChange"])
        WordFormat.set("val",String(combined),on:value)
        objectWillChange.send()
        syncWidths()
    }

    func split() {
        let cell = selected, count = span(cell)
        guard count > 1 else { return }
        let paragraphs = childrenOf(cell,"p")
        for n in childrenOf(property(cell,"tcPr"),"gridSpan") { n.detach() }
        for offset in 1..<count {
            let next = node("tc")
            if paragraphs.count == count {
                paragraphs[offset].detach()
                next.addChild(paragraphs[offset])
            } else { next.addChild(node("p")) }
            rows[selectedRow].insertChild(next, at: cell.index + offset)
        }
        objectWillChange.send()
        syncWidths()
    }

    func editable(_ cell: XMLElement) -> Bool {
        let paragraphs = childrenOf(cell,"p")
        guard paragraphs.count == 1, let p = paragraphs.first,
              DocxTransfer.elements(p).allSatisfy({ ["pPr","r"].contains($0.localName ?? "") && $0.uri == ns }) else { return false }
        let runs = childrenOf(p,"r")
        guard let run = runs.first else { return true }
        return runs.count == 1 && DocxTransfer.elements(run).allSatisfy {
            ["rPr","t","tab","br"].contains($0.localName ?? "") && $0.uri == ns &&
                ($0.localName != "br" || DocxTransfer.attribute("type",of:$0) == nil)
        }
    }
    func text(_ cell: XMLElement) -> String {
        childrenOf(cell,"p").map { p in
            childrenOf(p,"r").map { r in DocxTransfer.elements(r).map {
                switch $0.localName {
                case "t": return $0.stringValue ?? ""
                case "br": return "\n"
                case "tab": return "\t"
                default: return ""
                }
            }.joined() }.joined()
        }.joined(separator:"\n")
    }
    func write(_ value: String, in cell: XMLElement) {
        guard editable(cell), let p = childrenOf(cell,"p").first,
              value.unicodeScalars.allSatisfy({ $0.value >= 32 || [9,10,13].contains($0.value) }) else { return }
        let run = WordFormat.child("r",in:p)
        for n in DocxTransfer.elements(run) where n.localName != "rPr" { n.detach() }
        let t = node("t")
        run.addChild(t)
        do { try WordOriginalFile.write(value,to:t) } catch { self.error = error.localizedDescription }
        objectWillChange.send()
    }
    func decorate(fill: String? = nil, border: String? = nil, alignment: NSTextAlignment? = nil) {
        let tc = property(selected,"tcPr")
        if let fill {
            let shd = WordFormat.child("shd", in:tc,before:["noWrap","tcMar","textDirection","tcFitText","vAlign","hideMark","tcPrChange"])
            for key in ["themeFill","themeFillTint","themeFillShade"] {
                shd.attribute(forLocalName:key,uri:ns)?.detach()
            }
            WordFormat.set("val","clear",on:shd)
            WordFormat.set("fill",fill,on:shd)
        }
        if let border {
            let group = WordFormat.child("tcBorders",in:tc,before:["shd","noWrap","tcMar","textDirection","tcFitText","vAlign","hideMark","tcPrChange"])
            for n in DocxTransfer.elements(group) where ["start","end","top","bottom","left","right"].contains(n.localName ?? "") { n.detach() }
            for key in ["top","left","bottom","right"] {
                let side = node(key)
                WordFormat.set("val",border,on:side)
                WordFormat.set("sz","8",on:side)
                WordFormat.set("color","36557A",on:side)
                group.addChild(side)
            }
        }
        if let alignment {
            do { for p in childrenOf(selected,"p") { try WordFormat.alignment(alignment).apply(to:p) } }
            catch { self.error = error.localizedDescription }
        }
        objectWillChange.send()
    }
}
