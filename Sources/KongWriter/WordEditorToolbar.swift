import AppKit
import SwiftUI

@MainActor
struct WordEditorToolbar: View {
    let editor: WordBodyTextView?
    let text: NSAttributedString?
    let selection: NSRange
    let save: () -> Void
    let preview: () -> Void
    let citation: () -> Void
    let paragraph: () -> Void
    let format: (WordFormat) -> Void

    var notes: () -> Void = {}
    private var noteButton: some View {
        Button("注释", systemImage:"list.number",action:notes).disabled(editor == nil)
            .help("管理脚注、尾注与交叉引用")
    }
    var review: () -> Void = {}
    var tracking = false
    private var reviewButton: some View {
        Button(tracking ? "修订中" : "审阅",systemImage:"text.bubble",action:review)
            .foregroundStyle(tracking ? Color.red : Color.primary).disabled(editor == nil)
    }
    var layout: (WordPageSetup.Action) -> Void = { _ in }
    var table: () -> Void = {}
    private var pages: some View {
        Menu {
            Button("页面设置…") { layout(.layout) }
            Divider()
            Button("在当前段落前插入分页符") { layout(.page) }
            Button("在当前段落后分节（下一页）") { layout(.section) }
        } label: { Label("布局",systemImage:"doc.text") }
        .disabled(editor == nil)
    }
    var figureCount = 0
    var figure: (Int) -> Void = { _ in }

    private var pictures: some View {
        Menu {
            Button("从文件插入…") { figure(-1) }
            Button("粘贴图片") { figure(-2) }
            if figureCount > 0 {
                Divider()
                Menu("编辑或另存文中图片") {
                    ForEach(0..<figureCount,id: \.self) { i in
                        Button("图片 \(i+1)") { figure(i) }
                    }
                }
            }
        } label: { Label("图片",systemImage:"photo") }
        .disabled(editor == nil)
    }
    var paired = false
    var togglePair: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                actionRow(compact: false)
                actionRow(compact: true)
            }
            .frame(height: SourceEditor.toolbarHeight)
            Divider()
            ViewThatFits(in: .horizontal) {
                formatRow(compact: false)
                formatRow(compact: true)
            }
            .frame(height: 36)
        }
        .padding(.horizontal, 12)
        .background(.bar)
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .accessibilityIdentifier("word-editor-toolbar")
    }

    @ViewBuilder private var pasteActions: some View {
        Button("匹配目标格式  ⌘V") { editor?.paste(nil) }
        Button("保留源格式  ⌥⌘V") { editor?.pasteSourceFormat() }
        Button("智能合并折行  ⇧⌘V") { editor?.smartPaste() }
    }

    private func actionRow(compact: Bool) -> some View {
        WordToolbarRow {
            Button(action: save) { Label("保存 DOCX", systemImage: "square.and.arrow.down") }
            if !compact {
                Button("撤销", systemImage: "arrow.uturn.backward") { editor?.undoManager?.undo() }
                    .disabled(editor == nil)
                Button("重做", systemImage: "arrow.uturn.forward") { editor?.undoManager?.redo() }
                    .disabled(editor == nil)
                Button("查找", systemImage: "magnifyingglass", action: find)
                    .disabled(editor == nil)
            }
            if !compact {
                Menu {
                    pasteActions
                } label: { Label("粘贴", systemImage: "clipboard") }
                    .help("选择粘贴方式").disabled(editor == nil)
            }
            Button("段落", systemImage: "paragraphsign", action: paragraph)
                .help("段落设置")
                .disabled(editor == nil)
            if !compact { noteButton; reviewButton; pages; pictures }
            if !compact { Button("表格",systemImage:"tablecells",action:table).disabled(editor == nil) }
            Button("引用", systemImage: "quote.opening", action: citation)
                .help("插入引用脚注 ⌥⌘F")
                .disabled(editor == nil)
            if !compact {
                Button("同步预览", systemImage: "rectangle.split.2x1", action: togglePair)
                    .foregroundStyle(paired ? Color.accentColor : Color.primary)
                    .help(paired ? "关闭同步预览" : "并排显示正文与分页结果")
            }
            if !compact { Button(action: preview) { Label("分页预览", systemImage: "doc.richtext") } }
            if compact {
                Menu {
                    Button("撤销") { editor?.undoManager?.undo() }
                    Button("重做") { editor?.undoManager?.redo() }
                    Button("查找", action: find)
                    noteButton
                    reviewButton
                    pages
                    pictures
                    Button("表格",systemImage:"tablecells",action:table)
                    pasteActions
                    Button(paired ? "关闭同步预览" : "同步预览", action: togglePair)
                    Button("分页预览", action: preview)
                } label: { Label("更多", systemImage: "ellipsis.circle") }
                .disabled(editor == nil)
            }
        }
    }

    private func formatRow(compact: Bool) -> some View {
        WordToolbarRow {
            fonts
            sizes
            if let editor { WordBrushButton(editor: editor, brush: editor.brush) }
            formatButton(.bold, "bold")
            formatButton(.italic, "italic")
            if !compact {
                formatButton(.underline, "underline")
                formatButton(.strike, "strikethrough")
                inkMenu
                markMenu
                Button { editor?.brush.cancel(); format(.clear) } label: { Image(systemName: "eraser").accessibilityLabel("清除字符格式") }
                    .help("清除字符格式，保留段落设置").disabled(selection.length == 0)
            }
            Menu {
                if compact {
                    inkMenu
                    markMenu
                    Button("清除字符格式") { editor?.brush.cancel(); format(.clear) }
                    Divider()
                }
                ForEach(WordTextStyle.allCases, id: \.self) { style in
                    Button { format(style.toggled(attributes)) } label: {
                        Label(style.rawValue + "  " + style.hint,
                              systemImage: style.active(attributes) ? "checkmark" : "textformat")
                    }
                }
            } label: { Image(systemName: "textformat.superscript").accessibilityLabel("字符格式") }
            .help("字符格式、上标和下标").disabled(selection.length == 0)
            Menu {
                if compact { spacingMenu; Divider() }
                ForEach(alignments.indices, id: \.self) { index in
                    let alignment = alignments[index]
                    Button(alignment.title, systemImage: alignment.icon) { format(.alignment(alignment.value)) }
                }
            } label: {
                Image(systemName: alignments.first { $0.value == paragraphAlignment }?.icon ?? "text.alignleft")
                    .accessibilityLabel("段落对齐")
            }
            .help("左对齐 ⌘L　居中 ⌘E　右对齐 ⌘R　两端对齐 ⌘J")
            if !compact { spacingMenu }
        }
        .disabled(editor == nil)
    }

    private var inkMenu: some View {
        Menu {
            Button("自动颜色") { format(.ink("auto")) }
            ForEach(WordPalette.ink.indices, id: \.self) { index in
                let item = WordPalette.ink[index]
                Button { format(.ink(item.1)) } label: { swatch(item.0, item.1) }
            }
        } label: {
            Label("字体颜色", systemImage: "textformat")
                .foregroundStyle(Color(nsColor: attributes[.foregroundColor] as? NSColor ?? .labelColor))
                .labelStyle(.iconOnly)
        }.help("字体颜色").disabled(selection.length == 0)
    }

    private var markMenu: some View {
        Menu {
            Button("无高亮") { format(.highlight("none")) }
            ForEach(WordPalette.marks.indices, id: \.self) { index in
                let item = WordPalette.marks[index]
                Button { format(.highlight(item.1)) } label: { swatch(item.0, item.2) }
            }
        } label: {
            Label("文字高亮", systemImage: "highlighter").labelStyle(.iconOnly)
        }.help("文字高亮").disabled(selection.length == 0)
    }

    private func swatch(_ title: String, _ hex: String) -> some View {
        Label { Text(title) } icon: {
            Image(systemName: "circle.fill").foregroundStyle(Color(nsColor: DocxTransfer.rgb(hex) ?? .labelColor))
        }
    }

    private var spacingMenu: some View {
        Menu {
            Button("单倍行距  ⌘1") { format(.lineSpacing(240)) }
            Button("1.15 倍行距") { format(.lineSpacing(276)) }
            Button("1.5 倍行距  ⌘5") { format(.lineSpacing(360)) }
            Button("双倍行距  ⌘2") { format(.lineSpacing(480)) }
            Button("2.5 倍行距") { format(.lineSpacing(600)) }
            Button("3 倍行距") { format(.lineSpacing(720)) }
            Divider()
            Button("段落设置…", action: paragraph)
        } label: {
            Label("行距", systemImage: "arrow.up.and.down.text.horizontal").labelStyle(.iconOnly)
        }.help("行距")
    }

    private var fonts: some View {
        Menu {
            ForEach(NSFontManager.shared.availableFontFamilies.sorted(), id: \.self) { name in
                Button(name) { format(.font(name)) }
            }
        } label: {
            Text(FormatBar.displayName(of: font)).lineLimit(1).frame(maxWidth: 75)
        }
        .help("字体").disabled(selection.length == 0)
    }

    private var sizes: some View {
        Menu {
            ForEach([8, 9, 10, 11, 12, 14, 15, 16, 18, 20, 22, 24, 28, 32, 36, 48, 72], id: \.self) { size in
                Button("\(size) pt") { format(.size(size)) }
            }
        } label: {
            Text(Double(font?.pointSize ?? 12).formatted(.number.precision(.fractionLength(0...1))))
                .monospacedDigit()
        }
        .help("字号").disabled(selection.length == 0)
    }

    private func formatButton(_ style: WordTextStyle, _ icon: String) -> some View {
        Button { format(style.toggled(attributes)) } label: {
            Image(systemName: icon)
                .foregroundStyle(style.active(attributes) ? Color.accentColor : Color.primary)
                .accessibilityLabel(style.rawValue)
        }
        .help(style.rawValue + " " + style.hint).disabled(selection.length == 0)
    }

    private var attributes: [NSAttributedString.Key: Any] {
        guard let storage = text, storage.length > 0 else { return [:] }
        return storage.attributes(at: min(selection.location, storage.length - 1), effectiveRange: nil)
    }

    private var font: NSFont? { attributes[.font] as? NSFont }
    private var paragraphAlignment: NSTextAlignment? { (attributes[.paragraphStyle] as? NSParagraphStyle)?.alignment }

    private var alignments: [(value: NSTextAlignment, title: String, icon: String)] {
        [(.left, "左对齐", "text.alignleft"), (.center, "居中", "text.aligncenter"),
         (.right, "右对齐", "text.alignright"), (.justified, "两端对齐", "text.justify")]
    }

    private func find() {
        editor?.findCommand?()
    }
}

// Reserve intrinsic widths for font menus. Distribute the remaining room
// evenly so a wide font name does not force every button into overflow.
private struct WordToolbarRow: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let minimum = sizes.reduce(CGFloat(0)) { $0 + $1.width } + CGFloat(max(0, sizes.count - 1)) * 7
        let offered = proposal.width ?? minimum
        return CGSize(width: offered.isFinite ? max(minimum, offered) : minimum, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let total = sizes.reduce(CGFloat(0)) { $0 + $1.width }
        let gap = max(0, bounds.width - total) / CGFloat(max(1, sizes.count - 1))
        var x = bounds.minX
        for (i, view) in subviews.enumerated() {
            view.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            x += sizes[i].width + gap
        }
    }
}
