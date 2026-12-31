import AppKit
import SwiftUI

extension NSAttributedString.Key {
    static let wordHighlight = NSAttributedString.Key("KongWriter.WordHighlight")
    static let wordLatinFamily = NSAttributedString.Key("KongWriter.WordLatinFamily")
    static let wordAsianFamily = NSAttributedString.Key("KongWriter.WordAsianFamily")
    static let wordSourceSize = NSAttributedString.Key("KongWriter.WordSourceSize")
}

enum WordPalette {
    static let ink = [("黑色","000000"), ("深蓝","17365D"), ("蓝色","0070C0"), ("红色","C00000"),
                      ("橙色","C55A11"), ("深绿","006B45"), ("紫色","7030A0"), ("灰色","595959")]
    static let marks = [
        ("黄色","yellow","FFFF00"), ("绿色","green","00FF00"), ("青色","cyan","00FFFF"),
        ("品红","magenta","FF00FF"), ("浅灰","lightGray","C0C0C0"), ("红色","red","FF0000"),
        ("蓝色","blue","0000FF"), ("深蓝","darkBlue","000080"), ("深青","darkCyan","008080"),
        ("深绿","darkGreen","008000"), ("深紫","darkMagenta","800080"), ("深红","darkRed","800000"),
        ("深黄","darkYellow","808000"), ("深灰","darkGray","808080"), ("黑色","black","000000"),
        ("白色","white","FFFFFF")
    ]
    @MainActor static func highlight(_ name: String?) -> NSColor? {
        DocxTransfer.rgb(marks.first { $0.1 == name }?.2)
    }
}

@MainActor
final class WordBrush: ObservableObject {
    @Published private(set) var sample: WordFormat?

    @Published private(set) var continuous = false

    func capture(_ attributes: [NSAttributedString.Key: Any], repeatUse: Bool = false) {
        guard let format = Self.paint(attributes) else { NSSound.beep(); return }
        continuous = repeatUse
        sample = format
    }

    static func paint(_ attributes: [NSAttributedString.Key: Any]) -> WordFormat? {
        guard attributes[.wordPreviewFootnote] == nil, let font = attributes[.font] as? NSFont else { return nil }
        let western = attributes[.wordLatinFamily] as? String ?? font.familyName ?? font.fontName
        let asian = attributes[.wordAsianFamily] as? String ?? western
        let size = (attributes[.wordSourceSize] as? NSNumber)?.doubleValue ?? Double(font.pointSize)
        let ink = DocxTransfer.rgbHex(attributes[.foregroundColor] as? NSColor) ?? "auto"
        let mark = attributes[.wordHighlight] as? String ?? "none"
        let position = (attributes[.wordVertical] as? String).flatMap(WordFormat.Vertical.init(rawValue:)) ?? .baseline
        guard size.isFinite, size > 0 && size <= 1638 else { return nil }
        return .paint([.clear, .families(western, asian), .halfPoints(max(2, Int((size * 2).rounded()))),
                         .bold(WordTextStyle.bold.active(attributes)), .italic(WordTextStyle.italic.active(attributes)),
                         .underline(WordTextStyle.underline.active(attributes)), .strike(WordTextStyle.strike.active(attributes)),
                         .vertical(position), .ink(ink), .highlight(mark)])
    }

    func cancel() {
        continuous = false
        sample = nil
    }

    func apply(to view: WordBodyTextView) {
        guard let command = sample, view.isEditable, !view.hasMarkedText(),
              view.selectedRange().length > 0, let format = view.formatCommand else { return }
        if !continuous { cancel() }
        format(command)
    }
}

@MainActor
struct WordBrushButton: View {
    let editor: WordBodyTextView
    @ObservedObject var brush: WordBrush
    var body: some View {
        Button { editor.useBrush(repeatUse: NSEvent.modifierFlags.contains(.option)) } label: {
            Image(systemName: brush.continuous ? "paintbrush.pointed.fill" : "paintbrush.fill")
                .foregroundStyle(brush.sample == nil ? Color.primary : Color.accentColor)
                .accessibilityLabel(brush.continuous ? "结束连续格式刷" : brush.sample == nil ? "格式刷" : "应用格式刷")
        }
        .contextMenu {
            Button("连续格式刷") { editor.useBrush(repeatUse: true) }
            if brush.sample != nil { Button("结束格式刷") { brush.cancel() } }
        }
        .help(brush.continuous ? "连续格式刷已开启，按 Esc 或点击结束" : "格式刷 · 按住 Option 点击或右键开启连续格式刷")
    }
}

enum WordSmartPaste {
    static func normalized(_ source: String) -> String {
        source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    // Join likely PDF wraps only on explicit request. Do not delete hyphens,
    // blank lines, indentation, tabular separators or sentence boundaries.
    static func joined(_ source: String) -> String {
        let lines = normalized(source).replacingOccurrences(of: "\u{2028}", with: "\n").components(separatedBy: "\n")
        var output = ""
        var previous = ""
        for (index, line) in lines.enumerated() {
            if index > 0 {
                var separator = "\n"
                if let left = previous.last, let right = line.first,
                   !left.isWhitespace, !right.isWhitespace, !previous.contains("\t"), !line.contains("\t"),
                   !"。！？；：.!?;:」』”".contains(left), !line.hasPrefix(String(right) + "、"),
                   !right.isNumber, !"（(【#•●▪◆".contains(right) {
                    if left.isASCII && right.isASCII {
                        if left.isLetter && right.isLetter { separator = " " }
                        else if left == "-" && right.isLetter { separator = "" }
                    } else if left.isLetter || right.isLetter {
                        separator = ""
                    }
                }
                output += separator
            }
            output += line
            previous = line
        }
        return output
    }
}
