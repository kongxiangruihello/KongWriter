import SwiftUI

struct WordParagraphDialog: View {
    @Environment(\.dismiss) private var dismiss
    let initial: WordParagraphSettings
    let canSetDefault: Bool
    let sample: String
    let em: Double
    let apply: (WordParagraphChange) throws -> Void
    @State private var draft: WordParagraphSettings
    @State private var category = Category.spacing
    @State private var makeDefault = false
    @State private var error: String?

    private enum Category: String, CaseIterable, Identifiable {
        case spacing = "缩进与间距"
        case pagination = "换行与分页"
        case chinese = "中文排版"
        case tabs = "制表位"
        var id: Self { self }
        var icon: String {
            switch self {
            case .spacing: "text.alignleft"
            case .pagination: "doc.on.doc"
            case .chinese: "character"
            case .tabs: "arrow.right.to.line"
            }
        }
    }

    init(initial: WordParagraphSettings, canSetDefault: Bool, sample: String, em: Double,
         apply: @escaping (WordParagraphChange) throws -> Void) {
        self.initial = initial
        self.canSetDefault = canSetDefault
        self.sample = sample
        self.em = em
        self.apply = apply
        _draft = State(initialValue: initial)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("段落设置").font(.title2.weight(.semibold)).padding(18)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Category.allCases) { item in
                        Button {
                            category = item
                        } label: {
                            Label(item.rawValue, systemImage: item.icon)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(7)
                                .background(category == item ? Color.accentColor.opacity(0.16) : .clear,
                                            in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(category == item ? .isSelected : [])
                    }
                    Spacer()
                }
                .frame(width: 133)
                .padding(10)
                Divider()
                VStack(alignment: .leading, spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            switch category {
                            case .spacing: spacing
                            case .pagination: toggles(WordParagraphSettings.paginationSwitches)
                            case .chinese: chinese
                            case .tabs: tabs
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    samplePreview
                }
            }
            Divider()
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).padding(.horizontal, 16).padding(.top, 9)
            }
            HStack {
                Toggle("设为本文档默认值", isOn: $makeDefault)
                    .disabled(!canSetDefault)
                    .help(canSetDefault ? "同时写入此 DOCX 的默认段落样式" : "此 DOCX 没有样式部件")
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("应用") {
                    do {
                        try apply(WordParagraphChange(initial: initial, current: draft, makeDefault: makeDefault))
                        dismiss()
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft == initial && !makeDefault)
            }
            .padding(16)
        }
        .frame(width: 670, height: 560)
    }

    private var spacing: some View {
        VStack(alignment: .leading, spacing: 12) {
            group("常规") {
                HStack {
                    choices("对齐", selection: $draft.alignment,
                            values: [("左对齐", "left"), ("居中", "center"), ("右对齐", "right"),
                                     ("两端对齐", "both"), ("分散对齐", "distribute")])
                    Picker("大纲级别", selection: $draft.outline) {
                        Text("正文文本").tag(9)
                        ForEach(0..<9) { Text("级别 \($0 + 1)").tag($0) }
                    }
                }
                Toggle("默认折叠", isOn: $draft.collapsed)
                    .disabled(draft.outline == 9)
            }
            group("缩进") {
                HStack {
                    measure("左侧", value: $draft.left, relative: "字符")
                    measure("右侧", value: $draft.right, relative: "字符")
                }
                HStack {
                    choices("特殊格式", selection: $draft.special, values: [("无", "none"),
                                                                           ("首行缩进", "firstLine"), ("悬挂缩进", "hanging")])
                    measure("缩进量", value: $draft.offset, relative: "字符").disabled(draft.special == "none")
                }
                toggles(Array(WordParagraphSettings.layoutSwitches.prefix(2)))
            }
            group("间距") {
                HStack {
                    Text("段距预设").foregroundStyle(.secondary)
                    Button("无段距") { draft.before = .init(); draft.after = .init() }
                    Button("段后 6 磅") { draft.before = .init(); draft.after = .init(value: 6) }
                    Button("段前后各半行") {
                        draft.before = .init(value: 0.5, relative: true)
                        draft.after = draft.before
                    }
                }.controlSize(.small)
                HStack {
                    measure("段前", value: $draft.before, relative: "行")
                    measure("段后", value: $draft.after, relative: "行")
                }
                HStack {
                    Picker("行距", selection: Binding(
                        get: { draft.lineMode },
                        set: { draft.selectLineMode($0, em: em) }
                    )) {
                        ForEach(WordParagraphSettings.LineMode.allCases) { Text($0.title).tag($0) }
                    }
                    if [.atLeast, .exact, .multiple].contains(draft.lineMode) {
                        TextField("设置值", value: $draft.lineValue, format: .number.precision(.fractionLength(0...2)))
                            .frame(width: 65)
                            .textFieldStyle(.roundedBorder)
                        Text(draft.lineMode == .multiple ? "倍" : "磅").foregroundStyle(.secondary)
                    }
                }
                toggles(Array(WordParagraphSettings.layoutSwitches.dropFirst(2)))
            }
        }
    }

    private var chinese: some View {
        VStack(alignment: .leading, spacing: 12) {
            toggles(WordParagraphSettings.eastAsianSwitches)
            choices("文字对齐", selection: $draft.textAlignment,
                    values: [("自动", "auto"), ("顶端", "top"), ("居中", "center"),
                             ("基线", "baseline"), ("底端", "bottom")])
        }
    }

    private var tabs: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(draft.tabs.indices, id: \.self) { index in
                HStack {
                    TextField("位置（磅）", value: $draft.tabs[index].position, format: .number)
                        .textFieldStyle(.roundedBorder).frame(width: 90)
                    choices("对齐", selection: $draft.tabs[index].alignment,
                            values: [("左", "left"), ("中", "center"), ("右", "right"), ("小数点", "decimal"), ("竖线", "bar")])
                    choices("前导符", selection: $draft.tabs[index].leader,
                            values: [("无", "none"), ("点", "dot"), ("短线", "hyphen"), ("下划线", "underscore")])
                    Button(role: .destructive) { draft.tabs.remove(at: index) } label: {
                        Image(systemName: "minus.circle")
                    }.accessibilityLabel("删除制表位")
                }
            }
            Button("添加制表位", systemImage: "plus") {
                draft.tabs.append(.init(position: (draft.tabs.map(\.position).max() ?? 0) + 36))
            }
            if !draft.tabs.isEmpty { Button("清除制表位") { draft.tabs.removeAll() } }
        }
    }

    private var samplePreview: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("段落预览").fontWeight(.semibold)
                Spacer()
                if draft.switches["pageBreakBefore"] == true { Text("段前分页") }
                if draft.switches["keepLines"] == true { Text("段中不分页") }
                if draft.switches["keepNext"] == true { Text("与下段同页") }
                if draft.switches["widowControl"] != false { Text("孤行控制") }
            }.font(.caption).foregroundStyle(.secondary)
            if let value = try? WordParagraphSample.render(draft, sample: sample, em: em) {
                WordSampleView(value: value).frame(height: 96)
            } else {
                Text("请检查段落数值。").foregroundStyle(.red).frame(height: 96)
            }
        }
        .padding(8)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GroupBox(title) { VStack(alignment: .leading, spacing: 8, content: content).frame(maxWidth: .infinity, alignment: .leading) }
    }

    private func choices(_ title: String, selection: Binding<String>, values: [(String, String)]) -> some View {
        Picker(title, selection: selection) {
            ForEach(values.indices, id: \.self) { index in Text(values[index].0).tag(values[index].1) }
            if !values.contains(where: { $0.1 == selection.wrappedValue }) {
                Text("原值").tag(selection.wrappedValue)
            }
        }
    }

    private func measure(_ title: String, value: Binding<WordParagraphSettings.Measure>, relative: String) -> some View {
        HStack(spacing: 5) {
            Text(title).fixedSize()
            TextField(title, value: value.value, format: .number.precision(.fractionLength(0...2)))
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 56)
                .accessibilityLabel(title)
            Picker(title + "单位", selection: value.relative) {
                Text("磅").tag(false)
                Text(relative).tag(true)
            }
            .labelsHidden()
            .frame(width: 63)
        }
    }

    private func toggles(_ options: [WordParagraphSettings.Switch]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(options) { option in
                Toggle(option.title, isOn: Binding(
                    get: { draft.switches[option.id] ?? option.defaultValue },
                    set: { draft.switches[option.id] = $0 }
                ))
            }
        }
    }
}
