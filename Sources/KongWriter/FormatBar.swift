import AppKit
import SwiftUI

struct FormatBar: View {
    let editor: WriterTextView?
    let selection: NSRange
    @State private var foreground = Color.black
    @State private var highlight = Color.yellow
    @State private var pointSize = 15.0
    private let fonts = NSFontManager.shared.availableFontFamilies.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .center, spacing: 13) {
                VStack(alignment: .leading, spacing: 5) {
                    fontControls
                    characterControls
                }
                Divider()
                VStack(alignment: .leading, spacing: 5) {
                    listControls
                    paragraphControls
                }
            }.padding(.horizontal, 14).padding(.vertical, 7)
        }
        .scrollIndicators(.hidden)
        .background(.bar)
        .buttonStyle(.borderless)
        .disabled(editor == nil)
        .onAppear(perform: readSelection)
        .onChange(of: selection) { readSelection() }
    }

    private var fontControls: some View {
        HStack(spacing: 7) {
            Menu {
                ForEach(fonts, id: \.self) { family in Button(family) { editor?.applyFont(family: family) } }
            } label: {
                Text(currentFont?.familyName ?? "字体").lineLimit(1).frame(width: 116, alignment: .leading)
            }
            Menu {
                ForEach([8, 9, 10, 11, 12, 14, 15, 16, 18, 20, 24, 28, 32, 36, 48, 72], id: \.self) { size in
                    Button("\(size) pt") { setSize(Double(size)) }
                }
            } label: {
                Text(pointSize.formatted(.number.precision(.fractionLength(0...1)))).monospacedDigit().frame(width: 27)
            }
            icon("增大字号", "textformat.size.larger") { setSize(pointSize + 1) }
            icon("缩小字号", "textformat.size.smaller") { setSize(pointSize - 1) }
            Menu {
                Button("全部大写") { editor?.changeCase(.uppercase) }
                Button("全部小写") { editor?.changeCase(.lowercase) }
                Button("词首大写") { editor?.changeCase(.capitalized) }
            } label: { Label("转换大小写", systemImage: "textformat") }.labelStyle(.iconOnly)
            icon("清除格式", "eraser") { editor?.resetFormatting() }
        }.frame(height: 26)
    }

    private var characterControls: some View {
        HStack(spacing: 5) {
            icon("粗体", "bold", active: fontHas(.boldFontMask)) { editor?.toggleWriterBold(nil) }
            icon("斜体", "italic", active: fontHas(.italicFontMask)) { editor?.toggleWriterItalic(nil) }
            icon("下划线", "underline", active: attribute(.underlineStyle) != 0) { editor?.toggleCharacterAttribute(.underlineStyle) }
            icon("删除线", "strikethrough", active: attribute(.strikethroughStyle) != 0) { editor?.toggleCharacterAttribute(.strikethroughStyle) }
            icon("下标", "textformat.subscript", active: attribute(.superscript) < 0) { editor?.toggleCharacterAttribute(.superscript, value: -1) }
            icon("上标", "textformat.superscript", active: attribute(.superscript) > 0) { editor?.toggleCharacterAttribute(.superscript) }
            ColorPicker("文字颜色", selection: $foreground, supportsOpacity: false).labelsHidden()
                .help("文字颜色").onChange(of: foreground) { editor?.applyColor(NSColor(foreground), key: .foregroundColor) }
            ColorPicker("突出显示", selection: $highlight, supportsOpacity: false).labelsHidden()
                .help("突出显示").onChange(of: highlight) { editor?.applyColor(NSColor(highlight), key: .backgroundColor) }
            icon("清除突出显示", "highlighter") { editor?.applyColor(nil, key: .backgroundColor) }
        }.frame(height: 26)
    }

    private var listControls: some View {
        HStack(spacing: 5) {
            icon("项目符号", "list.bullet") { editor?.applyList(.bullet) }
            icon("编号列表", "list.number") { editor?.applyList(.decimal) }
            Menu {
                Button("一级编号 1.") { editor?.applyList(.decimal) }
                Button("多级编号 1.1.") { editor?.applyList(.outline) }
                Button("清除列表") { editor?.applyList(nil) }
            } label: { Label("列表样式", systemImage: "list.bullet.indent") }.labelStyle(.iconOnly)
            Divider().frame(height: 19)
            icon("减少缩进", "decrease.indent") { editor?.adjustIndent(-16) }
            icon("增加缩进", "increase.indent") { editor?.adjustIndent(16) }
            Menu {
                ForEach([1.0, 1.15, 1.5, 2.0], id: \.self) { spacing in
                    Button("\(spacing.formatted()) 倍行距") { editor?.formatParagraph { $0.lineHeightMultiple = CGFloat(spacing) } }
                }
            } label: { Label("行距", systemImage: "arrow.up.and.down.text.horizontal") }.labelStyle(.iconOnly)
        }.frame(height: 26)
    }

    private var paragraphControls: some View {
        HStack(spacing: 5) {
            align("左对齐", "text.alignleft", .left)
            align("居中", "text.aligncenter", .center)
            align("右对齐", "text.alignright", .right)
            align("两端对齐", "text.justify", .justified)
        }.frame(height: 26)
    }

    private var currentFont: NSFont? { editor?.formattingAttributes[.font] as? NSFont }
    private func fontHas(_ trait: NSFontTraitMask) -> Bool {
        currentFont.map { NSFontManager.shared.traits(of: $0).contains(trait) } ?? false
    }
    private func attribute(_ key: NSAttributedString.Key) -> Int { editor?.formattingAttributes[key] as? Int ?? 0 }
    private func readSelection() { pointSize = Double(currentFont?.pointSize ?? 15) }
    private func setSize(_ size: Double) {
        pointSize = min(144, max(6, size))
        editor?.applyFont(size: pointSize)
    }
    private func align(_ title: String, _ symbol: String, _ value: NSTextAlignment) -> some View {
        let current = (editor?.formattingAttributes[.paragraphStyle] as? NSParagraphStyle)?.alignment ?? .natural
        return icon(title, symbol, active: current == value) { editor?.formatParagraph { $0.alignment = value } }
    }
    private func icon(_ title: String, _ symbol: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            action()
            readSelection()
        } label: {
            Image(systemName: symbol).frame(width: 25, height: 24)
                .foregroundStyle(active ? Color.accentColor : Color.primary)
                .background(active ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 5))
        }.help(title).accessibilityLabel(title)
    }
}
