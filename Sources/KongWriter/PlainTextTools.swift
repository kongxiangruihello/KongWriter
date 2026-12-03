import AppKit
import UniformTypeIdentifiers

enum PlainTextTools {
    enum ParagraphAction: String, CaseIterable {
        case up = "上移段落"
        case down = "下移段落"
        case split = "从光标拆分段落"
        case merge = "与下一段合并"
    }

    struct Edit {
        let range: NSRange
        let text: String
        let selection: NSRange
    }

    private static let paragraphBreak = #"(?:\r\n|\r(?!\n)|\n)(?:[ \t]*(?:\r\n|\r(?!\n)|\n))+"#

    static func paragraph(_ action: ParagraphAction, text: String, selection: NSRange) -> Edit? {
        let source = text as NSString
        guard selection.location >= 0, selection.location <= source.length,
              selection.length >= 0, selection.length <= source.length - selection.location else { return nil }
        if action == .split {
            let lineBreak = text.range(of: #"\r\n|\r|\n"#, options: .regularExpression)
                .map { String(text[$0]) } ?? "\n"
            let replacement = lineBreak + lineBreak
            return Edit(range: NSRange(location: selection.location, length: 0), text: replacement,
                        selection: NSRange(location: selection.location + replacement.utf16.count, length: 0))
        }

        guard let separatorPattern = try? NSRegularExpression(pattern: paragraphBreak) else { return nil }
        let separators = separatorPattern.matches(in: text, range: NSRange(location: 0, length: source.length)).map(\.range)
        let index = separators.firstIndex { $0.location >= selection.location } ?? separators.count
        let start = index == 0 ? 0 : NSMaxRange(separators[index - 1])
        let end = index == separators.count ? source.length : separators[index].location
        guard selection.location >= start, NSMaxRange(selection) <= end else { return nil }
        if action == .merge {
            guard index < separators.count else { return nil }
            return Edit(range: separators[index], text: " ", selection: selection)
        }

        let upper = action == .up ? index - 1 : index
        guard separators.indices.contains(upper) else { return nil }
        let gap = separators[upper]
        let lowerStart = NSMaxRange(gap)
        let first = upper == 0 ? 0 : NSMaxRange(separators[upper - 1])
        let last = upper + 1 == separators.count ? source.length : separators[upper + 1].location
        let leading = source.substring(with: NSRange(location: first, length: gap.location - first))
        let trailing = source.substring(with: NSRange(location: lowerStart, length: last - lowerStart))
        let delta = action == .up ? first - lowerStart : trailing.utf16.count + gap.length
        return Edit(range: NSRange(location: first, length: last - first),
                    text: trailing + source.substring(with: gap) + leading,
                    selection: NSRange(location: selection.location + delta, length: selection.length))
    }

    static func joinLines(_ text: String, dehyphenate: Bool, compactSpaces: Bool) -> String {
        let lineBreak = text.range(of: #"\r\n|\r|\n"#, options: .regularExpression)
            .map { String(text[$0]) } ?? "\n"
        var value = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if dehyphenate {
            value = value.replacingOccurrences(of: #"([A-Za-z])[-‐]\n([A-Za-z])"#, with: "$1$2", options: .regularExpression)
        }
        let lines = value.components(separatedBy: "\n").map { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            return compactSpaces ? line.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression) : line
        }
        var output = ""
        for (index, line) in lines.enumerated() {
            if index > 0 {
                if line.isEmpty || lines[index - 1].isEmpty {
                    output += lineBreak
                } else if let last = output.last, let first = line.first,
                          last.isASCII, first.isASCII, last.isLetter || last.isNumber, first.isLetter || first.isNumber {
                    output += " "
                }
            }
            output += line
        }
        return output
    }

    enum ExportFormat {
        case pdf, word

        var suffix: String { self == .pdf ? "pdf" : "docx" }
        var type: UTType { self == .pdf ? .pdf : .wordOpenXML }

        @MainActor
        func write(_ text: String, to url: URL) throws {
            try write(NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 12)]), to: url)
        }

        @MainActor
        func write(_ body: NSAttributedString, to url: URL) throws {
            switch self {
            case .pdf:
                var draft = DraftDocument()
                try draft.chapters[0].update(from: body)
                try DocxTransfer.writeExclusive(PageComposer.pdf(for: draft), to: url)
            case .word:
                try DocxTransfer.write(body, to: url)
            }
        }
    }
}
