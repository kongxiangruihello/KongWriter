import SwiftUI

struct WordNoteRequest: Identifiable {
    let id = UUID()
    let revision: UInt64
    let range: NSRange
    let notes: [Int:String]
    let labels: [Int:String]
}

@MainActor
struct WordNotesSheet: View {
    let request: WordNoteRequest
    let save: (WordNoteCommand) throws -> Void
    let jump: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var current: Int?
    @State private var command = WordNoteCommand()
    @State private var error = ""
    @State private var confirming = false
    @State private var conversion = ""
    @State private var tab = 0

    private var numbers: [Int] {
        request.notes.keys.filter { id in
            query.isEmpty || (id == current && command.edits[id] != nil) || String(id) == query || request.labels[id] == query ||
                (command.edits[id] ?? request.notes[id] ?? "").localizedCaseInsensitiveContains(query)
        }.sorted()
    }
    private var dirty: Bool { command.hasStyle || !command.edits.isEmpty }
    private func apply(_ action:WordNoteCommand) {
        do { try save(action); dismiss() }
        catch { self.error = error.localizedDescription }
    }
    private func locate(_ id:Int) {
        guard !dirty else { error = "请先应用修改，再返回正文。"; return }
        dismiss()
        jump(id)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Label("脚注与尾注",systemImage:"list.number").font(.title2.bold())
                Spacer()
                Picker("",selection:$tab) {
                    Text("全部脚注").tag(0)
                    Text("编号与排版").tag(1)
                    Text("转换").tag(2)
                }.pickerStyle(.segmented).frame(width:300)
            }
            Divider()
            Group {
                if tab == 0 { list }
                else if tab == 1 { styles.disabled(request.notes.isEmpty) }
                else {
                    VStack(alignment:.leading,spacing:16) {
                        Text("整篇文稿转换").font(.headline)
                        Text("转换后可用“撤销”恢复。含图片或复杂关联的注释可能无法转换。")
                        Button("全部脚注转为尾注") { conversion = "endnote"; confirming = true }.disabled(request.notes.isEmpty)
                        Button("全部尾注转为脚注") { conversion = "footnote"; confirming = true }
                        if dirty { Text("请先应用当前修改再转换。").foregroundStyle(.secondary) }
                    }.disabled(dirty)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            Divider()
            HStack {
                Text(error).foregroundStyle(.red).lineLimit(3)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用修改") { apply(command) }.disabled(!dirty).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:680,height:460)
        .alert("确认转换整篇文稿的注释？",isPresented:$confirming) {
            Button("转换") { var action = WordNoteCommand(); action.conversion = conversion; apply(action) }
            Button("取消",role:.cancel) {}
        }
    }
    private var list: some View {
        HStack(spacing:14) {
            VStack(alignment:.leading) {
                TextField("搜索脚注内容或编号",text:$query).textFieldStyle(.roundedBorder)
                List(numbers,id:\.self,selection:$current) { id in
                    HStack(alignment:.firstTextBaseline) {
                        Text(request.labels[id] ?? String(id)).bold().monospacedDigit()
                            .onTapGesture(count:2) { locate(id) }.help("双击编号返回正文")
                        Text(command.edits[id] ?? request.notes[id] ?? "").lineLimit(2)
                    }.padding(.vertical,4).tag(id)
                }.listStyle(.inset)
                Text("匹配 \(numbers.count) 条，共 \(request.notes.count) 条").foregroundStyle(.secondary)
            }.frame(width:235)
            Divider()
            if let id = current, numbers.contains(id) {
                VStack(alignment:.leading) {
                    Text("脚注 \(request.labels[id] ?? String(id))  ·  全文第 \(id) 条").font(.headline)
                    TextEditor(text:Binding(get:{ command.edits[id] ?? request.notes[id] ?? "" },set:{
                        command.edits[id] = $0 == request.notes[id] ? nil : $0
                    })).font(.body).padding(6).background(.background,in:RoundedRectangle(cornerRadius:6))
                    HStack {
                        Button("返回正文") { locate(id) }
                        Spacer()
                        Button("在光标处交叉引用") {
                            var action = WordNoteCommand()
                            action.reference = id
                            apply(action)
                        }.disabled(dirty || request.range.length != 0)
                    }
                    Text("交叉引用需将光标放在原注之后，引用同一编号。").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ContentUnavailableView(request.notes.isEmpty ? "暂无脚注" : "请选择脚注",systemImage:"text.quote",
                    description:Text("用“引用”插入脚注，或在“转换”中将尾注转为脚注。"))
            }
        }.onChange(of:query,initial:true) { current = nil; current = numbers.first }
    }
    private var styles: some View {
        Form {
            Picker("编号范围",selection:$command.restart) {
                Text("保持原样").tag(""); Text("全文连续").tag("continuous")
                Text("每页重新编号").tag("eachPage"); Text("每节重新编号").tag("eachSect")
            }
            Picker("编号样式",selection:$command.numbering) {
                Text("保持原样").tag(""); Text("1, 2, 3").tag("decimal"); Text("① ② ③").tag("decimalEnclosedCircle")
                Text("i, ii, iii").tag("lowerRoman"); Text("I, II, III").tag("upperRoman")
                Text("a, b, c").tag("lowerLetter"); Text("A, B, C").tag("upperLetter")
            }
            Stepper(command.start == 0 ? "起始编号保持原样" : "起始编号 \(command.start)",value:$command.start,in:0...999)
            Picker("分隔线",selection:$command.separator) {
                Text("保持原样").tag(""); Text("默认短线").tag("default"); Text("通栏细线").tag("single")
                Text("双线").tag("double"); Text("虚线").tag("dashed"); Text("无").tag("none")
            }
            Picker("脚注字体",selection:$command.font) {
                Text("保持原样").tag("")
                ForEach(NSFontManager.shared.availableFontFamilies.sorted(),id:\.self) { Text($0).tag($0) }
            }
            Picker("字号",selection:$command.size) {
                Text("保持原样").tag("")
                ForEach([16,18,20,21,22,24,28,32],id:\.self) { Text("\(Double($0)/2,specifier:"%g") 磅").tag($0) }
            }
            Picker("行距",selection:$command.spacing) {
                Text("保持原样").tag(""); Text("单倍").tag(240); Text("1.25 倍").tag(300)
                Text("1.5 倍").tag(360); Text("双倍").tag(480)
            }
            Text("设置作用于全文脚注，实际编号见分页预览和 PDF。").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:480)
    }
}
