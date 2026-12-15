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

    private func actionRow(compact: Bool) -> some View {
        ToolbarItems {
            Button(action: save) { Label("保存 DOCX", systemImage: "square.and.arrow.down") }
            if !compact {
                Button("撤销", systemImage: "arrow.uturn.backward") { editor?.undoManager?.undo() }
                    .disabled(editor == nil)
                Button("重做", systemImage: "arrow.uturn.forward") { editor?.undoManager?.redo() }
                    .disabled(editor == nil)
                Button("查找", systemImage: "magnifyingglass", action: find)
                    .disabled(editor == nil)
            }
            Button("段落", systemImage: "paragraphsign", action: paragraph)
                .help("段落设置")
                .disabled(editor == nil)
            Button("引用", systemImage: "quote.opening", action: citation)
                .help("插入引用脚注")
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
                    Button(paired ? "关闭同步预览" : "同步预览", action: togglePair)
                    Button("分页预览", action: preview)
                } label: { Label("更多", systemImage: "ellipsis.circle") }
                .disabled(editor == nil)
            }
        }
    }

    private func formatRow(compact: Bool) -> some View {
        ToolbarItems {
            fonts
            sizes
            formatButton("粗体", "bold", active: isBold, .bold(!isBold))
            formatButton("斜体", "italic", active: isItalic, .italic(!isItalic))
            if !compact {
                formatButton("下划线", "underline", active: isUnderlined, .underline(!isUnderlined))
            }
            Menu {
                ForEach(alignments.indices, id: \.self) { index in
                    let alignment = alignments[index]
                    Button(alignment.title, systemImage: alignment.icon) { format(.alignment(alignment.value)) }
                }
            } label: {
                Image(systemName: alignments.first { $0.value == paragraphAlignment }?.icon ?? "text.alignleft")
                    .accessibilityLabel("段落对齐")
            }
            .help("段落对齐")
            if compact {
                Menu {
                    Button("下划线") { format(.underline(!isUnderlined)) }
                        .disabled(selection.length == 0)
                } label: { Label("更多", systemImage: "ellipsis.circle") }
            }
        }
        .disabled(editor == nil)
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

    private func formatButton(_ title: String, _ icon: String, active: Bool, _ command: WordFormat) -> some View {
        Button { format(command) } label: {
            Image(systemName: icon)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .accessibilityLabel(title)
        }
        .help(title).disabled(selection.length == 0)
    }

    private var attributes: [NSAttributedString.Key: Any] {
        guard let storage = text, storage.length > 0 else { return [:] }
        return storage.attributes(at: min(selection.location, storage.length - 1), effectiveRange: nil)
    }

    private var font: NSFont? { attributes[.font] as? NSFont }
    private var isBold: Bool {
        font?.fontDescriptor.symbolicTraits.contains(.bold) == true || (attributes[.strokeWidth] as? Double ?? 0) < 0
    }
    private var isItalic: Bool { font?.fontDescriptor.symbolicTraits.contains(.italic) == true }
    private var isUnderlined: Bool { (attributes[.underlineStyle] as? Int ?? 0) > 0 }
    private var paragraphAlignment: NSTextAlignment? { (attributes[.paragraphStyle] as? NSParagraphStyle)?.alignment }

    private var alignments: [(value: NSTextAlignment, title: String, icon: String)] {
        [(.left, "左对齐", "text.alignleft"), (.center, "居中", "text.aligncenter"),
         (.right, "右对齐", "text.alignright"), (.justified, "两端对齐", "text.justify")]
    }

    private func find() {
        let menu = NSMenuItem()
        menu.tag = NSTextFinder.Action.showFindInterface.rawValue
        editor?.performTextFinderAction(menu)
    }
}
