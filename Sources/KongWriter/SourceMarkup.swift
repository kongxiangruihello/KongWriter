import Foundation
import SwiftUI

struct SourcePreviewBlock: Equatable, Sendable {
    enum Style: Equatable, Sendable {
        case text, heading(Int), quote, code, rule, table
    }
    var style: Style
    var text: AttributedString
}

enum SourceMarkup {
    private static let previewLimit = 750_000

    static func blocks(_ source: String, kind: WriterSourceKind) -> [SourcePreviewBlock] {
        guard source.utf8.count <= previewLimit else {
            return [block("文档较长，已暂停预览。源码仍可完整编辑。", .quote)]
        }
        switch kind {
        case .plain: return []
        case .markdown: return markdown(source)
        case .html: return html(source)
        }
    }

    private static func block(_ text: String, _ style: SourcePreviewBlock.Style = .text,
                              inline: Bool = false) -> SourcePreviewBlock {
        guard inline else { return .init(style: style, text: AttributedString(text)) }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        result.link = nil
        return .init(style: style, text: result)
    }

    private static func markdown(_ source: String) -> [SourcePreviewBlock] {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var result: [SourcePreviewBlock] = []
        var pending: [String] = []
        var fence: Character?
        var fenceWidth = 0
        var index = 0

        func flush(_ style: SourcePreviewBlock.Style = .text) {
            if !pending.isEmpty { result.append(block(pending.joined(separator: "\n"), style, inline: style == .text)) }
            pending.removeAll(keepingCapacity: true)
        }

        while index < lines.count {
            let line = lines[index]
            index += 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let first = trimmed.first, first == "`" || first == "~" {
                let count = trimmed.prefix { $0 == first }.count
                if count >= 3 {
                    if fence == nil { flush(); fence = first; fenceWidth = count; continue }
                    if fence == first, count >= fenceWidth,
                       trimmed.dropFirst(count).allSatisfy(\.isWhitespace) {
                        flush(.code); fence = nil; continue
                    }
                }
            }
            if fence != nil { pending.append(line); continue }
            if trimmed.isEmpty { flush(); continue }
            if index < lines.count, trimmed.contains("|"), isTableBoundary(lines[index]) {
                flush()
                index += 1
                var rows = [tableRow(trimmed)]
                while index < lines.count, lines[index].contains("|") {
                    rows.append(tableRow(lines[index]))
                    index += 1
                }
                result.append(block(rows.joined(separator: "\n"), .table))
                continue
            }
            let level = trimmed.prefix { $0 == "#" }.count
            if (1...6).contains(level), trimmed.dropFirst(level).first?.isWhitespace == true {
                flush()
                result.append(block(String(trimmed.dropFirst(level)).trimmingCharacters(in: .whitespaces),
                                    .heading(level), inline: true))
            } else if trimmed.hasPrefix(">") {
                flush()
                result.append(block(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces), .quote, inline: true))
            } else if trimmed.count >= 3, let marker = trimmed.first, "-*_".contains(marker),
                      trimmed.allSatisfy({ $0 == marker || $0.isWhitespace }) {
                flush()
                result.append(block("", .rule))
            } else if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
                flush()
                result.append(block("• " + trimmed.dropFirst(2), inline: true))
            } else {
                pending.append(line)
            }
        }
        flush(fence == nil ? .text : .code)
        return result
    }

    private static func isTableBoundary(_ line: String) -> Bool {
        let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        return !cells.isEmpty && cells.allSatisfy { value in
            value.contains("-") && value.allSatisfy { $0 == "-" || $0 == ":" }
        }
    }

    private static func tableRow(_ line: String) -> String {
        line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "  │  ")
    }

    private final class HTMLNode {
        let name: String
        let text: String
        var children: [HTMLNode] = []
        init(_ name: String, _ text: String = "") {
            self.name = name
            self.text = text
        }
    }

    private static let ignored: Set<String> = ["script", "style", "head", "iframe", "object", "embed", "svg", "template", "noscript"]

    private static func html(_ source: String) -> [SourcePreviewBlock] {
        // Parse into inert text blocks. App content is never passed to a browser or HTML document importer.
        let expression = #"(?s)<!--.*?(?:-->|$)|<(?:[^"'<>]|"[^"]*"|'[^']*')*>|[^<]+|<"#
        guard let regex = try? NSRegularExpression(pattern: expression) else { return [] }
        let plain = source as NSString
        let root = HTMLNode("root")
        var stack = [root]
        let voids: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"]
        for match in regex.matches(in: source, range: NSRange(location: 0, length: plain.length)) {
            let token = plain.substring(with: match.range)
            guard token.hasPrefix("<"), token.hasSuffix(">"), token.count > 2 else {
                stack[stack.count - 1].children.append(HTMLNode("#text", decodeEntities(token)))
                continue
            }
            if token.hasPrefix("<!") || token.hasPrefix("<?") { continue }
            var tag = token.dropFirst().dropLast().trimmingCharacters(in: .whitespacesAndNewlines)[...]
            let closing = tag.first == "/"
            if closing { tag.removeFirst() }
            let name = String(tag.prefix { $0.isLetter || $0.isNumber || $0 == "-" }).lowercased()
            guard !name.isEmpty else { continue }
            if closing {
                if let index = stack.lastIndex(where: { $0.name == name }), index > 0 { stack.removeSubrange(index...) }
                continue
            }
            // Common optional end tags in editable HTML.
            if ["p", "li", "tr", "td", "th"].contains(name), stack.last?.name == name { stack.removeLast() }
            let node = HTMLNode(name)
            stack[stack.count - 1].children.append(node)
            if !voids.contains(name), tag.last != "/" {
                guard stack.count < 128 else { return [block("HTML 嵌套过深，已暂停预览。", .quote)] }
                stack.append(node)
            }
        }
        var result: [SourcePreviewBlock] = []
        appendHTML(root, to: &result)
        return result
    }

    private static func appendHTML(_ node: HTMLNode, to result: inout [SourcePreviewBlock]) {
        if ignored.contains(node.name) { return }
        if node.name == "hr" { result.append(block("", .rule)); return }
        if node.name == "pre" { result.append(.init(style: .code, text: htmlText(node, preformatted: true))); return }
        if node.name == "table" {
            let rows = htmlChildren(node, matching: ["tr"]).map { row in
                htmlChildren(row, matching: ["td", "th"]).map { String(htmlText($0).characters) }.joined(separator: "  │  ")
            }
            if !rows.isEmpty { result.append(block(rows.joined(separator: "\n"), .table)) }
            return
        }
        let style: SourcePreviewBlock.Style
        if node.name.count == 2, node.name.first == "h", let level = Int(node.name.suffix(1)), (1...6).contains(level) {
            style = .heading(level)
        } else { style = node.name == "blockquote" ? .quote : .text }
        let groups: Set<String> = ["html", "body", "main", "article", "section", "header", "footer", "div", "p", "ul", "ol", "li", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "table", "hr"]
        var buffer = AttributedString()
        func flush() {
            let plain = String(buffer.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if !plain.isEmpty { result.append(.init(style: style, text: buffer)) }
            buffer = AttributedString()
        }
        if node.name == "li" { buffer = AttributedString("• ") }
        for child in node.children {
            if groups.contains(child.name) { flush(); appendHTML(child, to: &result) }
            else { buffer += htmlText(child) }
        }
        flush()
    }

    private static func htmlChildren(_ node: HTMLNode, matching names: Set<String>) -> [HTMLNode] {
        node.children.flatMap { names.contains($0.name) ? [$0] : htmlChildren($0, matching: names) }
    }

    private static func htmlText(_ node: HTMLNode, preformatted: Bool = false) -> AttributedString {
        if ignored.contains(node.name) { return AttributedString() }
        if node.name == "br" { return AttributedString("\n") }
        if node.name == "img" { return AttributedString("［图片］") }
        if node.name == "#text" {
            return AttributedString(preformatted ? node.text : node.text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression))
        }
        var value = node.children.reduce(into: AttributedString()) { $0 += htmlText($1, preformatted: preformatted) }
        switch node.name {
        case "b", "strong": value.inlinePresentationIntent = .stronglyEmphasized
        case "i", "em": value.inlinePresentationIntent = .emphasized
        case "code": value.inlinePresentationIntent = .code
        default: break
        }
        return value
    }

    private static func decodeEntities(_ value: String) -> String {
        guard value.contains("&"), let regex = try? NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[A-Za-z]+);"#) else { return value }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        let original = value as NSString
        let output = NSMutableString(string: value)
        for match in regex.matches(in: value, range: NSRange(location: 0, length: original.length)).reversed() {
            let key = original.substring(with: match.range(at: 1))
            let number = key.hasPrefix("#x") ? UInt32(key.dropFirst(2), radix: 16) : UInt32(key.dropFirst())
            if let replacement = named[key] ?? number.flatMap(UnicodeScalar.init).map(String.init) {
                output.replaceCharacters(in: match.range, with: replacement)
            }
        }
        return output as String
    }
}

struct SourcePreviewPane: View {
    let blocks: [SourcePreviewBlock]

    var body: some View {
        ScrollView {
            if blocks.isEmpty {
                ContentUnavailableView("尚无预览内容", systemImage: "doc.text.magnifyingglass").padding()
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(blocks.indices, id: \.self) { index in
                        let item = blocks[index]
                        switch item.style {
                        case .text: Text(item.text)
                        case .heading(let level): Text(item.text).font(level == 1 ? .title : level == 2 ? .title2 : .headline).bold()
                        case .quote:
                            Text(item.text).padding(.leading, 10).foregroundStyle(.secondary)
                                .overlay(alignment: .leading) { Rectangle().fill(.tertiary).frame(width: 2) }
                        case .code, .table:
                            ScrollView(.horizontal) { Text(item.text).font(.system(.body, design: .monospaced)).padding(8) }
                                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                        case .rule: Divider()
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(20).textSelection(.enabled)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityLabel("格式预览")
    }
}
