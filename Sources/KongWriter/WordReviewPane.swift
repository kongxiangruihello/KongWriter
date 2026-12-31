import SwiftUI

struct WordReviewPane: View {
    @ObservedObject var model: WordDocumentModel
    let editor: WordBodyTextView?
    let selection: NSRange
    let format: (WordFormat,NSRange) throws -> Void
    let close: () -> Void
    @State private var comments = [WordReviewItem]()
    @State private var revisions = [WordReviewItem]()
    @State private var changes = false
    @State private var revision: UInt64?
    @State private var message = ""
    @State private var error = ""
    @State private var target: WordReviewItem?
    @State private var replying = false
    @State private var bulk: Bool?
    @State private var selected: String?
    @State private var anchor: NSRange?
    @State private var locked = false

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Text("审阅").font(.headline)
                Spacer()
                Toggle("修订",isOn:$model.tracking).toggleStyle(.switch)
                Button(action:close) { Image(systemName:"xmark") }.buttonStyle(.plain).accessibilityLabel("关闭审阅")
            }
            TextField("署名",text:$model.reviewAuthor).textFieldStyle(.roundedBorder)
            if model.tracking { Text("记录正文段内输入与删除，换段请先关闭修订。").font(.caption).foregroundStyle(.secondary) }
            Picker("审阅内容",selection:$changes) {
                Text("批注 \(comments.count)").tag(false)
                Text("修订 \(revisions.count)").tag(true)
            }.labelsHidden().pickerStyle(.segmented)
            if changes {
                HStack {
                    Button("全部接受") { bulk = true }
                    Button("全部拒绝") { bulk = false }
                }.disabled(!revisions.contains(where: { $0.editable }))
            } else if locked {
                Text("新版 Word 云批注仅供查看。").font(.caption)
            } else {
                if let target {
                    HStack {
                        Text(replying ? "回复 \(target.author)" : "修改批注").lineLimit(1)
                        Spacer()
                        Button("取消") { reset() }
                    }
                }
                TextField("选中文字后填写批注",text:$message).textFieldStyle(.roundedBorder)
                    .onChange(of:message) { old,new in
                        if old.isEmpty && !new.isEmpty && target == nil { anchor = selection }
                        if new.isEmpty { anchor = nil }
                    }
                Button(target == nil ? "添加批注" : replying ? "发送回复" : "保存修改") {
                    if let target { perform(replying ? .reply(target.id,message) : .edit(target.id,message)) }
                    else { perform(.comment(message)) }
                }.disabled(message.isEmpty || (target == nil && (anchor ?? selection).length == 0))
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.caption) }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:8) {
                    if changes {
                        if revisions.isEmpty { Text("暂无可显示的段内文字修订").foregroundStyle(.secondary) }
                        ForEach(revisions) { item in card(item) }
                    } else {
                        if comments.isEmpty { Text("暂无批注").foregroundStyle(.secondary) }
                        ForEach(comments) { item in card(item) }
                    }
                }
            }
        }.padding(10).controlSize(.small).background(.bar)
        .onAppear { changes = model.tracking }
        .onChange(of:model.tracking) { if model.tracking { changes = true } }
        .task(id:model.searchRevision) {
            if revision != nil {
                do { try await Task.sleep(for:.milliseconds(220)) } catch { return }
            }
            guard let file = model.content else { return }
            do {
                let review = try WordReview(file)
                review.scan()
                let notes = try WordReview.Comments(review)
                revisions = review.items
                comments = notes.list()
                locked = notes.modern
                revision = model.searchRevision
                if anchor != nil { anchor = nil; error = "正文已改变，请重新选择批注原文。" }
            } catch { self.error = error.localizedDescription }
        }
        .alert(bulk == true ? "接受全部普通文字修订？" : "拒绝全部普通文字修订？",
               isPresented:Binding(get:{bulk != nil},set:{if !$0 { bulk = nil }}),presenting:bulk) { value in
            Button("取消",role:.cancel) {}
            Button("确认") { perform(.decide(nil,value)) }
        } message: { _ in Text("复杂修订保持原样。本次操作可一次撤销。") }
    }

    private func card(_ item:WordReviewItem) -> some View {
        let note = item.kind == "comment"
        let insert = item.kind == "ins"
        return VStack(alignment:.leading,spacing:6) {
            Button { jump(item) } label: {
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(item.author).fontWeight(.semibold).lineLimit(1)
                        Spacer()
                        Text(note ? (item.done ? "已解决" : item.parent == nil ? "批注 #"+item.id : "回复 #"+(item.parent ?? "")) : insert ? "新增" : "删除")
                            .foregroundStyle(note ? Color.secondary : insert ? Color.blue : Color.red)
                    }
                    Text(item.text).strikethrough(!note && !insert)
                        .foregroundStyle(note ? Color.primary : insert ? Color.blue : Color.red)
                        .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                }.frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            if note && !locked {
                HStack {
                    if item.parent == nil {
                        Button("回复") { target = item; replying = true; message = ""; anchor = nil }
                        Button(item.done ? "重开" : "解决") { perform(.resolve(item.id,!item.done)) }
                    }
                    if item.editable {
                        Button("修改") { target = item; replying = false; message = item.text; anchor = nil }
                        Button("删除") { perform(.remove(item.id)) }
                    }
                }
            } else if !note && item.editable {
                HStack {
                    Button("接受") { perform(.decide(item.id,true)) }
                    Button("拒绝") { perform(.decide(item.id,false)) }
                }
            } else { Text("只读").font(.caption).foregroundStyle(.secondary) }
        }.padding(9).background(selected == item.id ? Color.accentColor.opacity(0.13) : Color(nsColor:.controlBackgroundColor),
                               in:RoundedRectangle(cornerRadius:8))
        .padding(.leading,item.parent == nil ? 0 : 14)
    }

    private func jump(_ item: WordReviewItem) {
        guard revision == model.searchRevision, let editor, !editor.hasMarkedText(), let range = item.range,
              NSMaxRange(range) <= editor.string.utf16.count else { error = "此项目前无法定位。"; return }
        selected = item.id
        error = ""
        editor.window?.makeFirstResponder(editor)
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
        if range.length > 0 { editor.showFindIndicator(for:range) }
    }

    private func reset() { message = ""; target = nil; anchor = nil; error = "" }
    private func perform(_ action: WordReviewAction) {
        guard revision == model.searchRevision, editor?.hasMarkedText() == false else {
            error = "文稿正在更新，请稍后重试。"; return
        }
        do {
            try format(.review(action,model.author),anchor ?? selection)
            reset()
        } catch { self.error = error.localizedDescription }
    }
}
