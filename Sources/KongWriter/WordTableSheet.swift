import SwiftUI

struct WordTableSheet: View {
    private struct Item: Identifiable {
        let index: Int
        let node: XMLElement
        var id: ObjectIdentifier { ObjectIdentifier(node) }
    }
    private func items(_ nodes: [XMLElement]) -> [Item] {
        nodes.enumerated().map { Item(index:$0.offset,node:$0.element) }
    }
    @ObservedObject var draft: WordTableDraft
    let apply: () throws -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: ObjectIdentifier?
    @State private var deletion: Bool?
    @State private var delta: CGFloat = 0
    @State private var resizing: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "tablecells").foregroundStyle(Color.accentColor)
                Text(draft.inserted ? "在当前段落后插入表格" : "编辑表格").font(.headline)
                Spacer()
                Text("\(draft.rows.count) 行 × \(draft.widths.count) 列").monospacedDigit().foregroundStyle(.secondary)
                Toggle("跨页重复首行",isOn:Binding(get:{ draft.header },set:{ if $0 != draft.header { draft.toggleHeader() } }))
            }
            Divider()
            HStack {
                Button("下方插入行") { draft.insertRow() }.disabled(draft.rows.count >= 2000)
                Button("右侧插入列") { draft.insertColumn() }.disabled(!draft.rectangular || draft.widths.count >= 24)
                Button("删除行") { deletion = true }.disabled(draft.rows.count <= 1)
                Button("删除列") { deletion = false }.disabled(!draft.rectangular || draft.widths.count <= 1)
                Spacer()
                Button("向右合并") { draft.mergeRight() }.disabled(draft.selectedCell + 1 >= draft.cells(draft.selectedRow).count)
                Button("拆分单元格") { draft.split() }.disabled(draft.span(draft.selected) == 1)
            }.controlSize(.small)
            HStack {
                Text("第 \(draft.selectedRow + 1) 行 · 第 \(draft.column(draft.selectedRow,draft.selectedCell) + 1) 列")
                    .font(.callout.weight(.medium)).foregroundStyle(Color.accentColor)
                Spacer()
                ForEach([NSTextAlignment.left,.center,.right],id:\.rawValue) { alignment in
                    Button { draft.decorate(alignment:alignment) } label: {
                        Image(systemName:alignment == .left ? "text.alignleft" : alignment == .right ? "text.alignright" : "text.aligncenter")
                    }.help(alignment == .left ? "左对齐" : alignment == .right ? "右对齐" : "居中")
                }
                Menu("底色") {
                    Button("浅蓝") { draft.decorate(fill:"DFEBFA") }
                    Button("浅绿") { draft.decorate(fill:"E0F1E9") }
                    Button("米黄") { draft.decorate(fill:"FFF0CF") }
                    Button("浅灰") { draft.decorate(fill:"E6E9EE") }
                    Button("白色") { draft.decorate(fill:"FFFFFF") }
                }.frame(width:80)
                Menu("边框") {
                    Button("单线") { draft.decorate(border:"single") }
                    Button("双线") { draft.decorate(border:"double") }
                    Button("虚线") { draft.decorate(border:"dashed") }
                    Button("无边框") { draft.decorate(border:"nil") }
                }.frame(width:80)
            }.controlSize(.small)
            ScrollView([.horizontal,.vertical]) {
                LazyVStack(alignment:.leading,spacing:0) {
                    HStack(spacing:0) {
                        Color.clear.frame(width:46,height:30)
                        ForEach(draft.widths.indices,id:\.self) { c in
                            handle(c,points:draft.widths[c],horizontal:true)
                        }
                    }
                    ForEach(items(draft.rows)) { item in
                        let r = item.index, row = item.node
                        HStack(spacing:0) {
                            handle(r,points:draft.height(row),horizontal:false)
                            ForEach(items(draft.cells(r))) { member in
                                let c = member.index, cell = member.node
                                field(cell,r,c).frame(height:height(r))
                            }
                        }
                    }
                }.padding(4)
            }.background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:8))
            Text("拖动列号右边缘或行号下边缘调整列宽与最小行高。多段或富文本请在正文中编辑。")
                .font(.caption).foregroundStyle(.secondary)
            if !draft.rectangular { Text("增删列前请先拆分合并单元格。").font(.caption).foregroundStyle(.secondary) }
            if !draft.error.isEmpty { Text(draft.error).foregroundStyle(.red) }
            HStack {
                Text("按磅显示尺寸，纸张视图会按版心缩放宽表。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    do { try apply(); dismiss() } catch { draft.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width:740,height:520)
        .alert(deletion == true ? "删除选中行及其内容？" : "删除选中列及其内容？",
               isPresented:Binding(get:{ deletion != nil },set:{ if !$0 { deletion = nil } })) {
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) { if let deletion { draft.remove(row:deletion) } }
        }
    }

    private func width(_ c: Int) -> CGFloat {
        max(64,draft.widths[c] * 1.5 + (resizing == c ? delta : 0))
    }
    private func height(_ r: Int) -> CGFloat {
        max(36,draft.height(draft.rows[r]) * 1.8 + (resizing == -r - 1 ? delta : 0))
    }
    private func handle(_ i: Int, points: CGFloat, horizontal: Bool) -> some View {
        let key = horizontal ? i : -i - 1
        let unit: CGFloat = horizontal ? 1.5 : 1.8
        let value = points + (resizing == key ? delta / unit : 0)
        return Text(horizontal ? "\(i + 1) · \(Int(value))" : "\(i + 1)\n\(Int(value))")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(width:horizontal ? width(i) : 46,height:horizontal ? 30 : height(i))
            .background(Color.secondary.opacity(0.08))
            .overlay(alignment:horizontal ? .trailing : .bottom) {
                Rectangle().fill(Color.accentColor.opacity(resizing == key ? 0.9 : 0.35))
                    .frame(width:horizontal ? 3 : 32,height:horizontal ? 20 : 3)
                    .padding(3).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global)
                        .onChanged { event in
                            resizing = key
                            delta = min((720 - points)*unit,max(((horizontal ? 32 : 20) - points)*unit,
                                horizontal ? event.translation.width : event.translation.height))
                        }
                        .onEnded { _ in
                            if horizontal { draft.resizeColumn(i,points + delta/unit) }
                            else { draft.resizeRow(draft.rows[i],points + delta/unit) }
                            delta = 0
                            resizing = nil
                        })
            }
    }

    private func field(_ cell: XMLElement, _ r: Int, _ c: Int) -> some View {
        let start = draft.column(r,c)
        let size = (start..<(start + draft.span(cell))).reduce(CGFloat.zero) { $0 + width($1) }
        let active = r == draft.selectedRow && c == draft.selectedCell
        let props = draft.childrenOf(cell,"tcPr").first
        let shade = draft.childrenOf(props,"shd").first.flatMap { DocxTransfer.attribute("fill",of:$0) }
        let p = draft.childrenOf(cell,"p").first
        let jc = draft.childrenOf(draft.childrenOf(p,"pPr").first,"jc").first.flatMap { DocxTransfer.attribute("val",of:$0) }
        let edge = draft.childrenOf(draft.childrenOf(props,"tcBorders").first,"top").first.flatMap { DocxTransfer.attribute("val",of:$0) }
        let editable = draft.editable(cell)
        let identifier = ObjectIdentifier(cell)
        return Group {
            if editable {
                TextField("",text:Binding(get:{ draft.text(cell) },set:{ draft.write($0,in:cell) }),axis:.vertical)
                    .textFieldStyle(.plain).focused($focus,equals:identifier)
                    .onChange(of:focus == identifier) { if focus == identifier { select(r,c) } }
            } else {
                Text(draft.text(cell).isEmpty ? "复合内容" : draft.text(cell)).foregroundStyle(.secondary)
            }
        }.multilineTextAlignment(jc == "center" ? .center : jc == "right" ? .trailing : .leading)
        .padding(7).frame(width:size,height:height(r),alignment:jc == "center" ? .center : jc == "right" ? .trailing : .leading)
        .clipped()
        .foregroundStyle(shade == nil ? Color.primary : Color.black)
        .background(DocxTransfer.rgb(shade).map { Color(nsColor:$0) } ?? Color.clear)
        .overlay(Rectangle().strokeBorder(active ? Color.accentColor : Color.secondary.opacity(edge == "nil" ? 0.12 : 0.45),
            style:StrokeStyle(lineWidth:active ? 2 : edge == "double" ? 1.5 : 0.5,dash:edge == "dashed" ? [4,3] : []))
            .allowsHitTesting(false))
        .contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded {
            select(r,c)
            focus = editable ? identifier : nil
        })
    }
    private func select(_ r: Int,_ c: Int) {
        draft.selectedRow = r
        draft.selectedCell = c
        draft.error = ""
    }
}
