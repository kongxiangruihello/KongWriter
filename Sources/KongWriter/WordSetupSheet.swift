import SwiftUI

struct WordSetupSheet: View {
    @ObservedObject var draft: WordPageSetup
    let apply: () throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var running = false
    @State private var variant = "default"
    @State private var error = ""
    @State private var evenPreview = false
    @State private var dragStart: Double?
    private let sizes: [(String,Double,Double)] = [
        ("A4",210,297), ("A3",297,420), ("A5",148,210), ("B5 (ISO)",176,250), ("B5 (JIS)",182,257), ("Letter",215.9,279.4)
    ]
    private var v: WordPageSetup.Values { draft.values }
    private var paper: Binding<Int> {
        Binding(get: {
            sizes.firstIndex { abs($0.1-min(v.width,v.height)) < 0.15 && abs($0.2-max(v.width,v.height)) < 0.15 } ?? -1
        },set: { i in
            guard sizes.indices.contains(i) else { return }
            let side = v.landscape
            draft.values.width = side ? sizes[i].2 : sizes[i].1
            draft.values.height = side ? sizes[i].1 : sizes[i].2
        })
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("页面设置",systemImage:"doc.text").font(.title2.weight(.semibold))
                Spacer()
                Text("第 \(draft.ordinal+1) 节").foregroundStyle(.secondary)
            }
            Divider()
            HStack(alignment:.top,spacing:22) {
                VStack(spacing:14) {
                    Picker("设置",selection:$running) {
                        Text("纸张与页边距").tag(false)
                        Text("页眉、页脚与页码").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                    if running { runningControls } else { geometryControls }
                    Spacer(minLength:0)
                }.frame(width:355)
                Divider()
                VStack(spacing:8) {
                    Picker("装订预览",selection:$evenPreview) {
                        Text("奇数页").tag(false)
                        Text("偶数页").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:170)
                    preview
                    Text("拖动蓝色标尺手柄调整版心").font(.caption).foregroundStyle(.secondary)
                }
            }.frame(height:390)
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
            if !v.valid { Text("请检查页码和边距。每侧边距含装订线最多为对应纸边的三分之一。").font(.caption).foregroundStyle(.red) }
            Divider()
            HStack {
                Button("还原") { draft.values = draft.initial; variant = "default"; error = "" }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    do { try apply(); dismiss() } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(!v.valid || v == draft.initial)
            }
        }.padding(20).frame(width:720)
    }

    private var geometryControls: some View {
        VStack(alignment:.leading,spacing:14) {
            Picker("纸张",selection:paper) {
                if paper.wrappedValue == -1 { Text("原稿尺寸").tag(-1) }
                ForEach(sizes.indices,id:\.self) { i in
                    Text("\(sizes[i].0) · \(sizes[i].1,specifier:"%g") × \(sizes[i].2,specifier:"%g") mm").tag(i)
                }
            }
            Picker("方向",selection:Binding(get:{ v.landscape },set:{ landscape in
                if landscape != v.landscape {
                    let w = v.width
                    draft.values.width = v.height
                    draft.values.height = w
                }
            })) {
                Text("纵向").tag(false)
                Text("横向").tag(true)
            }.pickerStyle(.segmented)
            Divider()
            Text("页边距（毫米）").font(.headline)
            Grid(horizontalSpacing:18,verticalSpacing:10) {
                GridRow { measure("上",$draft.values.top); measure("下",$draft.values.bottom) }
                GridRow {
                    measure(v.mirror ? "内侧" : "左",$draft.values.left)
                    measure(v.mirror ? "外侧" : "右",$draft.values.right)
                }
                GridRow {
                    measure("装订线",$draft.values.gutter)
                    Button("标准边距") {
                        draft.values.left = 25.4
                        draft.values.right = 25.4
                        draft.values.top = 25.4
                        draft.values.bottom = 25.4
                        draft.values.gutter = 0
                    }
                }
            }
            Toggle("对称页边距（全文）",isOn:$draft.values.mirror)
            Text("装订线加在左侧。启用对称页边距后，偶数页在右侧预留装订位置。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func measure(_ name:String,_ value:Binding<Double>) -> some View {
        HStack {
            Text(name).frame(width:44,alignment:.trailing)
            TextField(name,value:value,format:.number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder).frame(width:72)
        }
    }

    private var runningControls: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Toggle("首页不同",isOn:$draft.values.first).onChange(of:v.first) { variant = v.first ? "first" : "default" }
                Toggle("奇偶页不同（全文）",isOn:$draft.values.even).onChange(of:v.even) { variant = v.even ? "even" : "default" }
            }
            Picker("编辑",selection:$variant) {
                Text(v.even ? "奇数页" : "常规").tag("default")
                if v.first { Text("首页").tag("first") }
                if v.even { Text("偶数页").tag("even") }
            }.pickerStyle(.segmented)
            labelField("页眉","header")
            labelField("页脚","footer")
            HStack {
                Button("页脚加页码") { draft.values.labels["footer"+variant,default:""] += "{页码}" }
                Button("页脚加总页数") { draft.values.labels["footer"+variant,default:""] += "{总页数}" }
            }.controlSize(.small).disabled(draft.protected.contains("footer"+variant))
            Text("可输入 {页码}、{总页数}。修改后该项使用居中单行文字，后续链接到本节的页眉页脚会随之更新。")
                .font(.caption).foregroundStyle(.secondary)
            Divider()
            Picker("页码格式",selection:$draft.values.numbering) {
                Text("1, 2, 3").tag("decimal")
                Text("01, 02, 03").tag("decimalZero")
                Text("i, ii, iii").tag("lowerRoman")
                Text("I, II, III").tag("upperRoman")
                if !["decimal","decimalZero","lowerRoman","upperRoman"].contains(v.numbering) { Text("原稿格式").tag(v.numbering) }
            }
            HStack {
                Toggle("重新编号",isOn:$draft.values.restart)
                TextField("起始页码",value:$draft.values.start,format:.number.grouping(.never))
                    .textFieldStyle(.roundedBorder).frame(width:84).disabled(!v.restart)
                Text(v.restart ? "起始页码" : "续前节").foregroundStyle(.secondary)
            }
        }
    }

    private func labelField(_ title:String,_ kind:String) -> some View {
        let key = kind+variant
        let locked = draft.protected.contains(key)
        return HStack {
            Text(title)
            TextField(locked ? "复杂内容已保护" : "留空则不显示",text:Binding(get:{ v.labels[key] ?? "" },set:{ draft.values.labels[key] = $0 }))
                .disabled(locked).textFieldStyle(.roundedBorder)
        }
    }

    private var preview: some View {
        let scale = min(235/max(1,v.width),294/max(1,v.height))
        let flipped = v.mirror && evenPreview
        let inner = max(0,min(v.width/3,v.left+v.gutter))
        let outer = max(0,min(v.width/3,v.right))
        let l = (flipped ? outer : inner)*scale, r = (flipped ? inner : outer)*scale
        let t = max(0,min(v.height/3,v.top))*scale, b = max(0,min(v.height/3,v.bottom))*scale
        let w = v.width*scale, h = v.height*scale
        return ZStack(alignment:.topLeading) {
            Color.white.shadow(radius:3)
            Rectangle().fill(Color.blue.opacity(0.06)).frame(width:max(1,w-l-r),height:max(1,h-t-b)).offset(x:l,y:t)
            Path { path in
                for i in 0..<16 {
                    let y = t+(h-t-b)*(Double(i)+1)/17
                    path.move(to:CGPoint(x:l+3,y:y))
                    path.addLine(to:CGPoint(x:w-r-3,y:y))
                }
            }.stroke(Color.gray.opacity(0.4),lineWidth:1)
            Rectangle().fill(Color.orange.opacity(0.24)).frame(width:max(0,min(v.gutter,inner))*scale,height:h)
                .offset(x:flipped ? w-max(0,min(v.gutter,inner))*scale : 0)
            handle(flipped ? $draft.values.right : $draft.values.left,true,1,scale).position(x:l,y:0)
            handle(flipped ? $draft.values.left : $draft.values.right,true,-1,scale).position(x:w-r,y:0)
            handle($draft.values.top,false,1,scale).position(x:0,y:t)
            handle($draft.values.bottom,false,-1,scale).position(x:0,y:h-b)
        }.frame(width:w,height:h).frame(maxWidth:.infinity,maxHeight:.infinity)
    }

    private func handle(_ value:Binding<Double>,_ horizontal:Bool,_ sign:Double,_ scale:Double) -> some View {
        Image(systemName:horizontal ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
            .font(.system(size:12)).foregroundStyle(Color.blue).padding(6).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global).onChanged { event in
                if dragStart == nil { dragStart = value.wrappedValue }
                let distance = horizontal ? event.translation.width : event.translation.height
                let amount = (dragStart ?? 0)+sign*distance/scale
                value.wrappedValue = max(0,min((horizontal ? v.width : v.height)/3,(amount*10).rounded()/10))
            }.onEnded { _ in dragStart = nil })
    }
}
