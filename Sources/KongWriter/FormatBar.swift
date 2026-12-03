import AppKit
import SwiftUI

struct FormatBar: View {
    private static let rowHeight: CGFloat = 26
    private static let rowSpacing: CGFloat = 5
    private static let verticalPadding: CGFloat = 7
    static var height: CGFloat { 2 * rowHeight + rowSpacing + 2 * verticalPadding }

    let editor: WriterTextView?
    let selection: NSRange
    @State private var foreground = Color.black
    @State private var highlight = Color.yellow
    @State private var pointSize = 15.0
    @State private var fontLabel = "系统字体"
    private let fonts = NSFontManager.shared.availableFontFamilies.sorted { $0.localizedStandardCompare($1) == .orderedAscending }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .center, spacing: 13) {
                VStack(alignment: .leading, spacing: Self.rowSpacing) {
                    fontControls
                    characterControls
                }
                Divider().frame(height: Self.rowHeight * 2 - 2)
                VStack(alignment: .leading, spacing: Self.rowSpacing) {
                    listControls
                    paragraphControls
                }
            }
            .fixedSize(horizontal: true, vertical: true)
            .padding(.horizontal, 14)
            .padding(.vertical, Self.verticalPadding)
        }
        .frame(height: Self.height)
        .scrollIndicators(.hidden)
        .background(Color(nsColor: .controlBackgroundColor))
        .buttonStyle(.borderless)
        .disabled(editor == nil)
        .onAppear(perform: readSelection)
        .onChange(of: selection) { readSelection() }
        .onChange(of: editor.map { ObjectIdentifier($0) }) { readSelection() }
    }

    private var fontControls: some View {
        HStack(spacing: 7) {
            Menu {
                ForEach(fonts, id: \.self) { family in
                    Button(family) {
                        editor?.applyFont(family: family)
                        readSelection()
                    }
                }
            } label: {
                Text(fontLabel).lineLimit(1).frame(width: 116, alignment: .leading)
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
        }.frame(height: Self.rowHeight)
    }

    private var characterControls: some View {
        HStack(spacing: 5) {
            icon("粗体", "bold", active: fontHas(.boldFontMask)) { editor?.toggleWriterBold(nil) }
            icon("斜体", "italic", active: fontHas(.italicFontMask)) { editor?.toggleWriterItalic(nil) }
            icon("下划线", "underline", active: attribute(.underlineStyle) != 0) { editor?.toggleCharacterAttribute(.underlineStyle) }
            icon("删除线", "strikethrough", active: attribute(.strikethroughStyle) != 0) { editor?.toggleCharacterAttribute(.strikethroughStyle) }
            icon("下标", "textformat.subscript", active: attribute(.superscript) < 0) { editor?.toggleCharacterAttribute(.superscript, value: -1) }
            icon("上标", "textformat.superscript", active: attribute(.superscript) > 0) { editor?.toggleCharacterAttribute(.superscript) }
            FormatColorMenu(title: "文字颜色", symbol: "textformat", selection: $foreground) {
                editor?.applyColor(NSColor($0), key: .foregroundColor)
            }
            FormatColorMenu(title: "突出显示", symbol: "highlighter", selection: $highlight) {
                editor?.applyColor(NSColor($0), key: .backgroundColor)
            }
            icon("清除突出显示", "highlighter") { editor?.applyColor(nil, key: .backgroundColor) }
        }.frame(height: Self.rowHeight)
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
        }.frame(height: Self.rowHeight)
    }

    private var paragraphControls: some View {
        HStack(spacing: 5) {
            align("左对齐", "text.alignleft", .left)
            align("居中", "text.aligncenter", .center)
            align("右对齐", "text.alignright", .right)
            align("两端对齐", "text.justify", .justified)
        }.frame(height: Self.rowHeight)
    }

    private var currentFont: NSFont? { editor?.formattingAttributes[.font] as? NSFont }
    private func fontHas(_ trait: NSFontTraitMask) -> Bool {
        currentFont.map { NSFontManager.shared.traits(of: $0).contains(trait) } ?? false
    }
    private func attribute(_ key: NSAttributedString.Key) -> Int { editor?.formattingAttributes[key] as? Int ?? 0 }
    static func displayName(of font: NSFont?) -> String {
        guard let family = font?.familyName, !family.hasPrefix("."),
              family != NSFont.systemFont(ofSize: NSFont.systemFontSize).familyName else { return "系统字体" }
        return family
    }

    private func readSelection() {
        pointSize = Double(currentFont?.pointSize ?? 15)
        fontLabel = Self.displayName(of: currentFont)
    }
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

private struct FormatColorMenu: View {
    let title: String
    let symbol: String
    @Binding var selection: Color
    let apply: @MainActor (Color) -> Void
    @State private var showPicker = false

    private let palette: [(String, Color)] = [
        ("黑色", .black), ("红色", .red), ("橙色", .orange), ("黄色", .yellow),
        ("绿色", .green), ("青色", .cyan), ("蓝色", .blue), ("紫色", .purple)
    ]

    var body: some View {
        Menu {
            ForEach(palette, id: \.0) { name, color in
                Button(name) { choose(color) }
            }
            Divider()
            Button("其他颜色…") { showPicker = true }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: symbol).imageScale(.small)
                RoundedRectangle(cornerRadius: 1).fill(selection).frame(width: 13, height: 3)
            }.frame(width: 18, height: 22)
        }
        .help(title)
        .accessibilityLabel(title)
        .popover(isPresented: $showPicker) {
            ColorPicker(title, selection: $selection, supportsOpacity: false)
                .padding(10)
                .onChange(of: selection) { apply(selection) }
        }
    }

    private func choose(_ color: Color) {
        selection = color
        apply(color)
    }
}

struct ParagraphRuler: View {
    let editor: WriterTextView?
    let selection: NSRange
    @State private var previewIndent: CGFloat?
    private let origin: CGFloat = 30
    private let step: CGFloat = 36

    private var indent: CGFloat {
        (editor?.formattingAttributes[.paragraphStyle] as? NSParagraphStyle)?.firstLineHeadIndent ?? 0
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            Canvas { context, size in
                guard size.width > origin else { return }
                for index in 0...Int((size.width - origin) / (step / 4)) {
                    let x = origin + CGFloat(index) * step / 4
                    let full = index.isMultiple(of: 4)
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: full ? 10 : 15))
                    tick.addLine(to: CGPoint(x: x, y: 22))
                    context.stroke(tick, with: .color(.secondary), lineWidth: 1)
                    if full {
                        context.draw(Text("\(index / 4)").font(.system(size: 8)).foregroundStyle(.secondary),
                                     at: CGPoint(x: x, y: 5))
                    }
                }
                let x = min(size.width - 6, origin + (previewIndent ?? indent))
                var marker = Path()
                marker.move(to: CGPoint(x: x - 4, y: 10))
                marker.addLine(to: CGPoint(x: x + 4, y: 10))
                marker.addLine(to: CGPoint(x: x, y: 17))
                marker.closeSubpath()
                context.fill(marker, with: .color(.accentColor))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { if editor != nil { previewIndent = dragValue($0.location.x, width: width) } }
                .onEnded {
                    let indent = dragValue($0.location.x, width: width)
                    editor?.formatParagraph { $0.firstLineHeadIndent = indent }
                    previewIndent = nil
                }
            )
        }
        .frame(height: 22)
        .background(.bar)
        .accessibilityLabel("段落首行缩进标尺")
        .accessibilityValue("\(Int(indent)) pt")
        .accessibilityAdjustableAction { direction in
            if direction == .increment { editor?.adjustIndent(9) }
            if direction == .decrement { editor?.adjustIndent(-9) }
        }
        .onChange(of: selection) { previewIndent = nil }
    }

    private func dragValue(_ position: CGFloat, width: CGFloat) -> CGFloat {
        max(0, min(width - origin - 12, ((position - origin) / 4).rounded() * 4))
    }
}
