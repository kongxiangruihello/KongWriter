import AppKit

enum MarkupTools {
    enum Command: Hashable {
        case heading(Int), bold, italic, paragraph, unordered, ordered, task, quote, link, image, table, inlineCode, codeBlock, rule

        var title: String {
            switch self {
            case .heading(let level): "标题 \(level)"
            case .bold: "粗体"
            case .italic: "斜体"
            case .paragraph: "正文段落"
            case .unordered: "无序列表"
            case .ordered: "有序列表"
            case .task: "任务列表"
            case .quote: "引用"
            case .link: "链接"
            case .image: "图片引用"
            case .table: "表格"
            case .inlineCode: "行内代码"
            case .codeBlock: "代码块"
            case .rule: "分隔线"
            }
        }

        static func insertionItems(for kind: WriterSourceKind) -> [Command] {
            let common: [Command] = [.unordered, .ordered, .quote, .link, .image, .table, .inlineCode, .codeBlock, .rule]
            return kind == .html ? [.paragraph] + common : [.task] + common
        }
    }

    struct Heading: Identifiable {
        let id: Int
        let level: Int
        let title: String
    }

    static func bodyStart(in source: String) -> Int? {
        let bodyTag = (source as NSString).range(of: #"<body(?:\s[^>]*)?>"#, options: [.regularExpression, .caseInsensitive])
        guard bodyTag.location != NSNotFound else { return nil }
        let suffix = (source as NSString).substring(from: NSMaxRange(bodyTag))
        let newline = suffix.first.flatMap { $0.isNewline ? String($0).utf16.count : nil } ?? 0
        return NSMaxRange(bodyTag) + newline
    }

    static func edit(_ command: Command, kind: WriterSourceKind, source: String,
                     selection: NSRange) -> PlainTextTools.Edit? {
        let text = source as NSString
        guard kind != .plain, selection.location >= 0, selection.location <= text.length,
              selection.length >= 0, selection.length <= text.length - selection.location else { return nil }
        if kind == .markdown, let edit = markdownToggle(command, source: source, selection: selection) {
            return edit
        }
        let selected = text.substring(with: selection)
        let value = selected.isEmpty ? "文字" : selected
        let newline = source.range(of: #"\r\n|\r|\n"#, options: .regularExpression).map { String(source[$0]) } ?? "\n"

        func wrap(_ before: String, _ value: String, _ after: String) -> PlainTextTools.Edit {
            PlainTextTools.Edit(range: selection, text: before + value + after,
                               selection: NSRange(location: selection.location + before.utf16.count, length: value.utf16.count))
        }
        func tag(_ name: String, _ value: String, attributes: String = "") -> PlainTextTools.Edit {
            wrap("<\(name)\(attributes)>", value, "</\(name)>")
        }
        func prefixLines(_ prefix: (Int) -> String) -> PlainTextTools.Edit {
            let scope = text.lineRange(for: selection)
            let lines = text.substring(with: scope).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            let revised = lines.enumerated().map { index, line in
                if scope.length > 0, index == lines.count - 1, line.isEmpty { return "" }
                return prefix(index) + line
            }.joined(separator: newline)
            let start = scope.location + prefix(0).utf16.count
            return PlainTextTools.Edit(range: scope, text: revised,
                selection: NSRange(location: start, length: selection.length == 0 ? 0 : max(0, revised.utf16.count - prefix(0).utf16.count)))
        }

        if kind == .html {
            switch command {
            case .heading(let level): return tag("h\(level)", value)
            case .bold: return tag("strong", value)
            case .italic: return tag("em", value)
            case .paragraph: return tag("p", value)
            case .quote: return tag("blockquote", value)
            case .unordered, .ordered:
                let name = command == .ordered ? "ol" : "ul"
                let items = value.split(whereSeparator: \.isNewline).map { "  <li>\($0)</li>" }.joined(separator: newline)
                return tag(name, newline + items + newline)
            case .link: return tag("a", selected.isEmpty ? "链接文字" : selected, attributes: #" href="https://""#)
            case .image: return wrap(#"<img src=""#, "image.png", #"" alt="图片说明">"#)
            case .table:
                return wrap("<table>" + newline + "  <tr><th>", "列名",
                            "</th><th>列名</th></tr>" + newline + "  <tr><td>内容</td><td>内容</td></tr>" + newline + "</table>")
            case .inlineCode: return tag("code", escapeHTML(selected.isEmpty ? "代码" : selected))
            case .codeBlock: return wrap("<pre><code>", escapeHTML(selected.isEmpty ? "代码" : selected), "</code></pre>")
            case .rule: return wrap("", "<hr>", "")
            case .task: return nil
            }
        }

        switch command {
        case .heading(let level): return prefixLines { _ in String(repeating: "#", count: level) + " " }
        case .bold: return wrap("**", value, "**")
        case .italic: return wrap("*", value, "*")
        case .unordered: return prefixLines { _ in "- " }
        case .ordered: return prefixLines { "\($0 + 1). " }
        case .task: return prefixLines { _ in "- [ ] " }
        case .quote: return prefixLines { _ in "> " }
        case .link: return wrap("[", selected.isEmpty ? "链接文字" : selected, "](https://)")
        case .image: return wrap("![图片说明](", "image.png", ")")
        case .table: return wrap(newline + "| ", "列名", " | 列名 |" + newline + "| --- | --- |" + newline + "| 内容 | 内容 |" + newline)
        case .inlineCode:
            let code = selected.isEmpty ? "代码" : selected
            let marker = codeFence(for: code, minimum: 1)
            let padding = code.hasPrefix("\u{60}") || code.hasSuffix("\u{60}") ? " " : ""
            return wrap(marker + padding, code, padding + marker)
        case .codeBlock:
            let fence = codeFence(for: selected, minimum: 3)
            return wrap(newline + fence + newline, selected.isEmpty ? "代码" : selected, newline + fence + newline)
        case .rule: return wrap(newline + newline, "---", newline + newline)
        case .paragraph: return wrap("", value, newline)
        }
    }

    private static func codeFence(for text: String, minimum: Int) -> String {
        let scanner = try? NSRegularExpression(pattern: "\u{60}+")
        let longest = scanner?.matches(in: text, range: NSRange(location: 0, length: text.utf16.count))
            .map(\.range.length).max() ?? 0
        return String(repeating: "\u{60}", count: max(minimum, longest + 1))
    }

    static func markdownHeadings(in source: String) -> [Heading] {
        guard source.utf8.count <= SourceMarkup.previewLimit else { return [] }
        let text = source as NSString
        var position = 0
        var fence: (marker: Character, width: Int)?
        var headings: [Heading] = []
        while position < text.length {
            let range = text.lineRange(for: NSRange(location: position, length: 0))
            let line = text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            if let marker = line.first, marker == "\u{60}" || marker == "~" {
                let width = line.prefix { $0 == marker }.count
                if width >= 3 {
                    if let open = fence {
                        if marker == open.marker, width >= open.width, line.dropFirst(width).allSatisfy(\.isWhitespace) { fence = nil }
                    } else { fence = (marker, width) }
                }
            } else if fence == nil {
                let level = line.prefix { $0 == "#" }.count
                let remainder = line.dropFirst(level)
                if (1...6).contains(level), remainder.first?.isWhitespace == true {
                    headings.append(Heading(id: range.location, level: level, title: remainder.trimmingCharacters(in: .whitespaces)))
                }
            }
            position = NSMaxRange(range)
        }
        return headings
    }

    static func syntaxExample(for kind: WriterSourceKind) -> String {
        if kind == .html {
            return "<h1>标题</h1>\n<p><strong>粗体</strong>和<em>斜体</em></p>\n<ul><li>列表</li></ul>\n<a href=\"https://example.org\">链接</a>\n<img src=\"image.png\" alt=\"图片说明\">"
        }
        return "# 标题\n\n**粗体**  *斜体*\n- 列表\n- [ ] 待办\n> 引用\n[链接](https://example.org)\n![图片说明](image.png)"
    }

    @MainActor
    static func exportText(_ source: String, kind: WriterSourceKind) throws -> NSAttributedString {
        guard source.utf8.count <= SourceMarkup.previewLimit else {
            throw WordTransferError.incompatible("文档太长，无法按格式导出。")
        }
        let output = NSMutableAttributedString(string: "")
        for block in SourceMarkup.blocks(source, kind: kind) {
            if output.length > 0 { output.append(NSAttributedString(string: "\n")) }
            let style: WriterParagraphStyle
            switch block.style {
            case .heading(1): style = .heading1
            case .heading(2): style = .heading2
            case .heading: style = .heading3
            case .quote: style = .quotation
            default: style = .body
            }
            let attributes = style.attributes()
            if block.style == .rule {
                output.append(NSAttributedString(string: "──────────", attributes: attributes))
                continue
            }
            for run in block.text.runs {
                let content = String(block.text[run.range].characters)
                var formatted = attributes
                let intent = run.inlinePresentationIntent ?? []
                let base = attributes[.font] as? NSFont ?? .systemFont(ofSize: 15)
                var font = base
                if intent.contains(.code) || block.style == .code || block.style == .table {
                    font = .monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
                }
                if intent.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
                if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                formatted[.font] = font
                output.append(NSAttributedString(string: content, attributes: formatted))
            }
        }
        return output
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
