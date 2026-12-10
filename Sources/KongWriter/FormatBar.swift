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

    @State private var customColor: ColorRole?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach((0...Command.allCases.count).reversed(), id: \.self) { count in
                toolbar(visibleCount: count)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor))
        .buttonStyle(.borderless)
        .menuStyle(.borderlessButton)
        .disabled(editor == nil)
        .popover(item: $customColor, arrowEdge: .bottom) { role in
            let selection = colorSelection(role)
            ColorPicker(role.title, selection: selection, supportsOpacity: false)
                .padding(10)
                .onChange(of: selection.wrappedValue) { _, color in applyColor(color, role: role) }
        }
        .onAppear(perform: readSelection)
        .onChange(of: selection) { readSelection() }
        .onChange(of: editor.map { ObjectIdentifier($0) }) { readSelection() }
    }

    // Earlier commands have priority when the window narrows. Each row keeps its reading order.
    private enum Command: CaseIterable {
        case font, size, bold, italic, underline, bullet, numbering, alignLeft, center
        case textColor, highlight, alignRight, justify, lineSpacing, listStyle
        case grow, shrink, decreaseIndent, increaseIndent, strikethrough
        case subscriptText, superscriptText, changeCase, clearHighlight, reset

        static let top: [Self] = [.font, .size, .grow, .shrink, .changeCase, .reset,
                                  .bullet, .numbering, .listStyle, .decreaseIndent, .increaseIndent, .lineSpacing]
        static let bottom: [Self] = [.bold, .italic, .underline, .strikethrough, .subscriptText, .superscriptText,
                                     .textColor, .highlight, .clearHighlight, .alignLeft, .center, .alignRight, .justify]
    }

    private func toolbar(visibleCount: Int) -> some View {
        let visible = Set(Command.allCases.prefix(visibleCount))
        return VStack(spacing: Self.rowSpacing) {
            ToolbarItems {
                ForEach(Command.top.filter(visible.contains), id: \.self) { control($0, inMenu: false) }
                if visibleCount < Command.allCases.count {
                    Menu {
                        ForEach(Command.top.filter { !visible.contains($0) }, id: \.self) { control($0, inMenu: true) }
                        if Command.top.contains(where: { !visible.contains($0) })
                            && Command.bottom.contains(where: { !visible.contains($0) }) { Divider() }
                        ForEach(Command.bottom.filter { !visible.contains($0) }, id: \.self) { control($0, inMenu: true) }
                    } label: { Label("更多", systemImage: "ellipsis.circle") }
                    .help("更多格式操作")
                }
            }.frame(height: Self.rowHeight)
            ToolbarItems {
                ForEach(Command.bottom.filter(visible.contains), id: \.self) { control($0, inMenu: false) }
            }.frame(height: Self.rowHeight)
        }
    }

    @ViewBuilder private func control(_ command: Command, inMenu: Bool) -> some View {
        switch command {
        case .font: fontMenu(inMenu: inMenu)
        case .size: sizeMenu(inMenu: inMenu)
        case .grow: formatAction("增大字号", "textformat.size.larger", inMenu: inMenu) { setSize(pointSize + 1) }
        case .shrink: formatAction("缩小字号", "textformat.size.smaller", inMenu: inMenu) { setSize(pointSize - 1) }
        case .changeCase: caseMenu(iconOnly: !inMenu)
        case .reset: formatAction("清除格式", "eraser", inMenu: inMenu) { editor?.resetFormatting() }
        case .bold: formatAction("粗体", "bold", active: fontHas(.boldFontMask), inMenu: inMenu) { editor?.toggleWriterBold(nil) }
        case .italic: formatAction("斜体", "italic", active: fontHas(.italicFontMask), inMenu: inMenu) { editor?.toggleWriterItalic(nil) }
        case .underline: formatAction("下划线", "underline", active: attribute(.underlineStyle) != 0, inMenu: inMenu) {
            editor?.toggleCharacterAttribute(.underlineStyle)
        }
        case .strikethrough: formatAction("删除线", "strikethrough", active: attribute(.strikethroughStyle) != 0, inMenu: inMenu) {
            editor?.toggleCharacterAttribute(.strikethroughStyle)
        }
        case .subscriptText: formatAction("下标", "textformat.subscript", active: attribute(.superscript) < 0, inMenu: inMenu) {
            editor?.toggleCharacterAttribute(.superscript, value: -1)
        }
        case .superscriptText: formatAction("上标", "textformat.superscript", active: attribute(.superscript) > 0, inMenu: inMenu) {
            editor?.toggleCharacterAttribute(.superscript)
        }
        case .textColor: colorMenu(.foreground, iconOnly: !inMenu)
        case .highlight: colorMenu(.highlight, iconOnly: !inMenu)
        case .clearHighlight: formatAction("清除突出显示", "highlighter", inMenu: inMenu) {
            editor?.applyColor(nil, key: .backgroundColor)
        }
        case .bullet: formatAction("项目符号", "list.bullet", inMenu: inMenu) { editor?.applyList(.bullet) }
        case .numbering: formatAction("编号列表", "list.number", inMenu: inMenu) { editor?.applyList(.decimal) }
        case .listStyle: listMenu(inMenu: inMenu)
        case .decreaseIndent: formatAction("减少缩进", "decrease.indent", inMenu: inMenu) { editor?.adjustIndent(-16) }
        case .increaseIndent: formatAction("增加缩进", "increase.indent", inMenu: inMenu) { editor?.adjustIndent(16) }
        case .lineSpacing: lineSpacingMenu(iconOnly: !inMenu)
        case .alignLeft: alignment("左对齐", "text.alignleft", .left, inMenu: inMenu)
        case .center: alignment("居中", "text.aligncenter", .center, inMenu: inMenu)
        case .alignRight: alignment("右对齐", "text.alignright", .right, inMenu: inMenu)
        case .justify: alignment("两端对齐", "text.justify", .justified, inMenu: inMenu)
        }
    }

    private func fontMenu(inMenu: Bool) -> some View {
        Menu {
            ForEach(fonts, id: \.self) { family in
                Button(family) {
                    editor?.applyFont(family: family)
                    readSelection()
                }
            }
        } label: {
            if inMenu { Text("字体") }
            else { Text(fontLabel).lineLimit(1).frame(width: 90, alignment: .leading) }
        }.help("字体")
    }

    private func sizeMenu(inMenu: Bool) -> some View {
        Menu {
            ForEach([8, 9, 10, 11, 12, 14, 15, 16, 18, 20, 24, 28, 32, 36, 48, 72], id: \.self) { size in
                Button("\(size) pt") { setSize(Double(size)) }
            }
        } label: {
            if inMenu { Text("字号") }
            else { Text(pointSize.formatted(.number.precision(.fractionLength(0...1)))).monospacedDigit().frame(width: 27) }
        }.help("字号")
    }

    private func caseMenu(iconOnly: Bool) -> some View {
        Menu {
            Button("全部大写") { editor?.changeCase(.uppercase) }
            Button("全部小写") { editor?.changeCase(.lowercase) }
            Button("词首大写") { editor?.changeCase(.capitalized) }
        } label: {
            if iconOnly { Label("转换大小写", systemImage: "textformat").labelStyle(.iconOnly) }
            else { Text("转换大小写") }
        }
    }

    private func listMenu(inMenu: Bool) -> some View {
        Menu {
            Button("一级编号 1.") { editor?.applyList(.decimal) }
            Button("多级编号 1.1.") { editor?.applyList(.outline) }
            Button("清除列表") { editor?.applyList(nil) }
        } label: {
            if inMenu { Text("列表样式") }
            else { Label("列表样式", systemImage: "list.bullet.indent").labelStyle(.iconOnly) }
        }
        .help("列表样式")
    }

    private func lineSpacingMenu(iconOnly: Bool) -> some View {
        Menu {
            ForEach([1.0, 1.15, 1.5, 2.0], id: \.self) { spacing in
                Button("\(spacing.formatted()) 倍行距") { editor?.formatParagraph { $0.lineHeightMultiple = CGFloat(spacing) } }
            }
        } label: {
            if iconOnly { Label("行距", systemImage: "arrow.up.and.down.text.horizontal").labelStyle(.iconOnly) }
            else { Text("行距") }
        }.help("行距")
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
    private func alignment(_ title: String, _ symbol: String, _ value: NSTextAlignment, inMenu: Bool = false) -> some View {
        let current = (editor?.formattingAttributes[.paragraphStyle] as? NSParagraphStyle)?.alignment ?? .natural
        return formatAction(title, symbol, active: current == value, inMenu: inMenu) { editor?.formatParagraph { $0.alignment = value } }
    }
    @ViewBuilder private func formatAction(_ title: String, _ symbol: String, active: Bool = false,
                                           inMenu: Bool, action: @escaping () -> Void) -> some View {
        if inMenu {
            Button(title) {
                action()
                readSelection()
            }
        } else {
            icon(title, symbol, active: active, action: action)
        }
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

    private enum ColorRole: String, Identifiable {
        case foreground, highlight

        var id: Self { self }
        var title: String { self == .foreground ? "文字颜色" : "突出显示" }
        var icon: String { self == .foreground ? "textformat" : "highlighter" }
        var key: NSAttributedString.Key { self == .foreground ? .foregroundColor : .backgroundColor }
    }

    private static let palette: [(String, Color)] = [
        ("黑色", .black), ("红色", .red), ("橙色", .orange), ("黄色", .yellow),
        ("绿色", .green), ("青色", .cyan), ("蓝色", .blue), ("紫色", .purple)
    ]

    private func colorSelection(_ role: ColorRole) -> Binding<Color> {
        role == .foreground ? $foreground : $highlight
    }

    private func applyColor(_ color: Color, role: ColorRole) {
        editor?.applyColor(NSColor(color), key: role.key)
    }

    private func colorMenu(_ role: ColorRole, iconOnly: Bool) -> some View {
        let selection = colorSelection(role)
        return Menu {
            ForEach(Self.palette, id: \.0) { name, color in
                Button(name) {
                    selection.wrappedValue = color
                    applyColor(color, role: role)
                }
            }
            Divider()
            Button("其他颜色…") { customColor = role }
        } label: {
            if iconOnly {
                VStack(spacing: 2) {
                    Image(systemName: role.icon).imageScale(.small)
                    RoundedRectangle(cornerRadius: 1).fill(selection.wrappedValue).frame(width: 13, height: 3)
                }.frame(width: 18, height: 22)
            } else {
                Text(role.title)
            }
        }.help(role.title).accessibilityLabel(role.title)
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
