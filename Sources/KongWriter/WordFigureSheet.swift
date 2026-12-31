import SwiftUI
import UniformTypeIdentifiers

struct WordFigureSheet: View {
    @ObservedObject var figure: WordFigure
    let apply: () throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error = ""
    @State private var original: CGRect?
    @State private var preview: CGImage?

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label(figure.existing == nil ? "插入图片" : "编辑图片",systemImage:"photo").font(.headline)
                Spacer()
                Button("另存为 PNG…") { save() }
            }
            Divider()
            HStack(alignment:.top,spacing:18) {
                VStack {
                    canvas
                    Text("拖动蓝色控制点等比缩放 · 拖动图片调整浮动位置").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment:.leading,spacing:12) {
                    Picker("环绕",selection:$figure.mode) {
                        Text("嵌入型").tag("inline")
                        Text("四周型").tag("square")
                        Text("上下型").tag("above")
                    }.onChange(of:figure.mode) {
                        if figure.mode == "inline" && figure.alignment == "custom" { figure.alignment = "center" }
                    }
                    Picker("对齐",selection:$figure.alignment) {
                        Text("左").tag("left")
                        Text("居中").tag("center")
                        Text("右").tag("right")
                        if figure.mode != "inline" { Text("自由").tag("custom") }
                    }.pickerStyle(.segmented)
                    Text("尺寸  \(Int(figure.actualWidth)) × \(Int(figure.height)) 磅").monospacedDigit()
                    Slider(value:Binding(get:{ figure.actualWidth },set:{ figure.width = $0 }), in:min(8,figure.maxWidth/2)...figure.maxWidth)
                    Divider()
                    HStack {
                        Text("裁剪").fontWeight(.medium)
                        Spacer()
                        Button("还原") { figure.crop = WordCrop() }
                    }
                    edge("左",$figure.crop.left,figure.crop.right)
                    edge("右",$figure.crop.right,figure.crop.left)
                    edge("上",$figure.crop.top,figure.crop.bottom)
                    edge("下",$figure.crop.bottom,figure.crop.top)
                    Divider()
                    TextField("新增题注（自动编号）",text:$figure.caption).textFieldStyle(.roundedBorder)
                    Text(figure.mode == "square" ? "四周型锚定当前段落，题注位于段落后。" : "新图置于当前段落后。含正文的嵌入图沿用段落对齐。")
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(width:245)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Text("原图保留在文稿中，实际位置以纸张视图为准。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    do { try apply(); dismiss() } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width:735)
        .onChange(of:figure.crop,initial:true) {
            preview = figure.crop.apply(figure.image)
        }
    }

    private func edge(_ title: String,_ value: Binding<Double>,_ other: Double) -> some View {
        HStack {
            Text(title)
            Slider(value:value,in:0...max(1,95-other),step:1)
            Text("\(Int(value.wrappedValue))%").monospacedDigit().frame(width:40)
        }
    }

    private var canvas: some View {
        let scale = min(395/figure.area,360/640)
        let rect = CGRect(x:figure.offset,y:figure.mode == "inline" ? 0 : figure.y,
                          width:figure.actualWidth,height:figure.height)
        return ZStack(alignment:.topLeading) {
            Color.white
            VStack(spacing:10) {
                ForEach(0..<25,id:\.self) { _ in
                    Rectangle().fill(Color.gray.opacity(0.15)).frame(height:4)
                }
            }.padding(.horizontal,10)
            Image(decorative:preview ?? figure.image,scale:1)
                .resizable().frame(width:rect.width*scale,height:rect.height*scale)
                .background(Color.white).overlay(Rectangle().stroke(Color.blue))
                .offset(x:rect.minX*scale,y:rect.minY*scale)
                .gesture(DragGesture(coordinateSpace:.global).onChanged { drag in
                    if original == nil { original = rect }
                    guard let origin = original else { return }
                    if figure.mode == "inline" { figure.mode = "above" }
                    figure.alignment = "custom"
                    figure.x = max(0,min(figure.area-rect.width,origin.minX + drag.translation.width/scale))
                    figure.y = max(0,min(160,origin.minY + drag.translation.height/scale))
                }.onEnded { _ in original = nil })
            ForEach(0..<9,id:\.self) { i in
                if i != 4 {
                    let dx = CGFloat(i%3)/2, dy = CGFloat(i/3)/2
                    Circle().fill(Color.blue).frame(width:9,height:9)
                        .overlay(Circle().stroke(Color.white)).padding(4).contentShape(Rectangle())
                        .position(x:(rect.minX+dx*rect.width)*scale,y:(rect.minY+dy*rect.height)*scale)
                        .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global).onChanged { drag in
                            if original == nil { original = rect }
                            guard let origin = original else { return }
                            let change = dx == 0.5 ? (2*dy-1)*drag.translation.height/figure.ratio : (2*dx-1)*drag.translation.width
                            figure.width = min(figure.maxWidth,max(8,origin.width + change/scale))
                            if figure.mode != "inline" {
                                figure.alignment = "custom"
                                figure.x = max(0,origin.minX+(origin.width-figure.actualWidth)*(1-dx))
                                figure.y = min(160,max(0,origin.minY+(origin.height-figure.height)*(1-dy)))
                            }
                        }.onEnded { _ in original = nil })
                }
            }
        }.frame(width:figure.area*scale,height:365).padding(12)
        .frame(maxWidth:.infinity).background(Color.secondary.opacity(0.10),in:RoundedRectangle(cornerRadius:8))
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "图片.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try figure.png(cropped:true).write(to:url,options:.atomic) }
        catch { self.error = error.localizedDescription }
    }
}
