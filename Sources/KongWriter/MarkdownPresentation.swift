import AppKit

/// The document, undo manager, find bar and outline always share the same source
/// offsets. Only attributes change during typesetting, never the characters.
@MainActor
final class MarkdownPresentation {
    private static let fenceKey = NSAttributedString.Key("KongWriterMarkdownFence")
    private static let inline = try! NSRegularExpression(pattern:
        #"(?<!\\)(?:(`+)([^`\r\n]+?)\1|(!?\[)([^\]\r\n]+)\]\(([^()\r\n]*(?:\([^()\r\n]*\)[^()\r\n]*)*)\)|(\*{1,3}|_{1,3}|~~)(?!\s)([^\r\n]+?)(?<!\s)\6)"#)
    private static let list = try! NSRegularExpression(pattern: #"^(?:[-+*]|\d{1,9}[.)])[ \t]+(?:\[[xX ]\][ \t]+)?"#)
    private var size: CGFloat = 0
    private var focused = false
    private var previousSelection: NSRange?
    private var changing = false
    private var dirty: NSRange?
    private var full = true
    private var queued = false

    func willEdit(_ range: NSRange, replacement: String?) {
        guard !changing else { return }
        if dirty != nil || replacement == nil { full = true }
        dirty = NSRange(location: range.location, length: replacement?.utf16.count ?? 0)
    }

    func schedule(_ view: WritingTextView, changed: Bool = false) {
        guard !changing else { return }
        if changed && dirty == nil { full = true }
        guard !queued else { return }
        queued = true
        Task { @MainActor [weak self, weak view] in
            guard let self, let view else { return }
            self.queued = false
            self.refresh(view)
        }
    }

    func configure(_ view: WritingTextView, size: CGFloat, immersive: Bool, focusParagraph: Bool = false, reset: Bool = false) {
        let dimOthers = immersive && focusParagraph
        guard reset || size != self.size || view.immersive != immersive || focused != dimOthers else { return }
        self.size = size
        focused = dimOthers
        view.immersive = immersive
        view.updateMargins()
        full = true
        refresh(view)
        view.scrollRangeToVisible(view.selectedRange())
    }

    func refresh(_ view: WritingTextView) {
        guard !changing, !view.hasMarkedText(), let storage = view.textStorage, size > 0 else { return }
        let selection = view.selectedRange()
        guard selection.location != NSNotFound, NSMaxRange(selection) <= storage.length else { return }
        guard full || dirty != nil || selection != previousSelection else { return }
        if !(view is MarkdownTextView), !focused, !full, dirty == nil { return }
        changing = true
        defer { changing = false }
        let text = storage.string as NSString
        let active = text.lineRange(for: selection)
        let markdown = view is MarkdownTextView
        let plainLayout = !markdown && !view.immersive
        let base = plainLayout ? NSFont.monospacedSystemFont(ofSize: size, weight: .regular) : NSFont.systemFont(ofSize: size)
        let paragraph = NSMutableParagraphStyle()
        if !plainLayout {
            paragraph.lineSpacing = size * 0.35
            paragraph.paragraphSpacing = size * 0.28
        }
        let normal: [NSAttributedString.Key: Any] = [
            .font: base, .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph
        ]
        var scopes = [active]
        if full {
            scopes = [NSRange(location: 0, length: text.length)]
        } else {
            if let dirty, NSMaxRange(dirty) <= text.length {
                scopes.append(text.lineRange(for: dirty))
            }
            if let old = previousSelection, old.location <= text.length {
                scopes.append(text.lineRange(for: NSRange(location: old.location, length: min(old.length, text.length - old.location))))
            }
        }
        previousSelection = selection
        full = false
        dirty = nil
        storage.beginEditing()
        // Plain text never goes through Markdown parsing or delimiter hiding.
        if !markdown {
            for scope in scopes where scope.length > 0 {
                storage.setAttributes(normal, range: scope)
                if focused {
                    storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor.withAlphaComponent(0.52), range: scope)
                }
            }
            if focused && active.length > 0 {
                storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: active)
            }
            storage.endEditing()
            view.typingAttributes = normal
            return
        }
        var renderedThrough = 0
        for scope in scopes.sorted(by: { $0.location < $1.location }) {
            var start = max(scope.location, renderedThrough)
            var propagate = false
            while start < text.length && (start < NSMaxRange(scope) || propagate) {
                var end = 0, contentEnd = 0
                text.getLineStart(nil, end: &end, contentsEnd: &contentEnd, for: NSRange(location: start, length: 0))
                guard end > start else { break }
                let range = NSRange(location: start, length: end - start)
                let line = text.substring(with: NSRange(location: start, length: contentEnd - start))
                let existing = storage.attribute(Self.fenceKey, at: end - 1, effectiveRange: nil) as? String
                let previous = start > 0 ? storage.attribute(Self.fenceKey, at: start - 1, effectiveRange: nil) as? String : nil
                let dim = focused && NSIntersectionRange(active, range).length == 0
                let fence = style(line, range: range, previous: previous, selection: selection,
                                  dim: dim, normal: normal, in: storage)
                if let fence { storage.addAttribute(Self.fenceKey, value: fence, range: range) }
                // A changed opening/closing fence may affect the following paragraphs.
                propagate = existing != fence
                start = end
            }
            renderedThrough = start
        }
        storage.endEditing()
        view.typingAttributes = normal
    }

    private func style(_ line: String, range: NSRange, previous: String?, selection: NSRange,
                       dim: Bool, normal: [NSAttributedString.Key: Any], in storage: NSTextStorage) -> String? {
        let offset = range.location
        let content = line.drop(while: { $0 == " " || $0 == "\t" })
        let indent = line.utf16.count - content.utf16.count
        let start = offset + indent
        let body = String(content)
        let count = body.utf16.count
        let ink = dim ? NSColor.secondaryLabelColor.withAlphaComponent(0.52) : NSColor.textColor
        let accent = dim ? ink : NSColor.controlAccentColor
        var attributes = normal
        attributes[.foregroundColor] = ink
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = size * 0.35
        paragraph.paragraphSpacing = size * 0.28
        var font = NSFont.systemFont(ofSize: size)
        var fence = previous
        var boundary = false
        if let first = content.first, first == "`" || first == "~" {
            let token = String(content.prefix { $0 == first })
            if token.count >= 3 {
                if let previous {
                    if token.hasPrefix(previous), content.dropFirst(token.count).allSatisfy(\.isWhitespace) {
                        fence = nil
                        boundary = true
                    }
                } else {
                    fence = token
                    boundary = true
                }
            }
        }
        if boundary || previous != nil {
            attributes[.font] = NSFont.monospacedSystemFont(ofSize: size * 0.94, weight: .regular)
            attributes[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.09)
            if boundary {
                attributes[.foregroundColor] = dim ? ink : NSColor.secondaryLabelColor
                if !NSLocationInRange(selection.location, range) && NSMaxRange(range) != selection.location {
                    attributes[.foregroundColor] = NSColor.clear
                    attributes[.font] = NSFont.systemFont(ofSize: 3)
                }
            }
            storage.setAttributes(attributes, range: range)
            return fence
        }
        // Reveal a delimiter while the insertion point is inside it, or while
        // selecting a link destination. This keeps the original syntax editable.
        func hide(_ marker: NSRange) {
            guard marker.length > 0 else { return }
            if (selection.location > marker.location && selection.location < NSMaxRange(marker))
                || (selection.length > 0 && NSIntersectionRange(marker, selection).length == selection.length) {
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: marker)
            } else {
                storage.addAttributes([.foregroundColor: NSColor.clear, .font: NSFont.systemFont(ofSize: 0.1)], range: marker)
            }
        }
        if count >= 3, let first = content.first, "-*_".contains(first),
           content.allSatisfy({ $0 == first }) {
            attributes[.foregroundColor] = dim ? ink : NSColor.separatorColor
            attributes[.kern] = size * 0.65
            attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            storage.setAttributes(attributes, range: range)
            return nil
        }
        let level = content.prefix { $0 == "#" }.count
        var prefix = 0
        var listWidth = 0
        if (1...6).contains(level), content.dropFirst(level).first?.isWhitespace == true {
            prefix = level + 1
            font = .systemFont(ofSize: size * [1.85, 1.55, 1.32, 1.2, 1.1, 1.0][level - 1], weight: .bold)
            paragraph.paragraphSpacingBefore = size * 0.6
            paragraph.paragraphSpacing = size * 0.45
        } else if content.first == ">" {
            prefix = content.hasPrefix("> ") ? 2 : 1
            paragraph.firstLineHeadIndent = size * 1.4
            paragraph.headIndent = paragraph.firstLineHeadIndent
            attributes[.backgroundColor] = NSColor.controlAccentColor.withAlphaComponent(0.075)
            if !dim { attributes[.foregroundColor] = NSColor.secondaryLabelColor }
        } else if let match = Self.list.firstMatch(in: body, range: NSRange(location: 0, length: count)) {
            listWidth = match.range.length
            paragraph.headIndent = size * (listWidth > 4 ? 2.65 : 1.35)
        } else if content.first == "|" && content.last == "|" {
            font = .monospacedSystemFont(ofSize: size, weight: .regular)
            attributes[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.06)
        }
        attributes[.font] = font
        attributes[.paragraphStyle] = paragraph
        storage.setAttributes(attributes, range: range)
        if prefix > 0, count > prefix { hide(NSRange(location: start, length: prefix)) }
        if listWidth > 0 {
            storage.addAttribute(.foregroundColor, value: accent, range: NSRange(location: start, length: listWidth))
            if body.prefix(listWidth).lowercased().contains("[x]") {
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                                     range: NSRange(location: start + listWidth, length: count - listWidth))
            }
        }
        let skip = max(prefix, listWidth)
        guard count > skip, count < 32768 else { return nil }
        for match in Self.inline.matches(in: body, range: NSRange(location: skip, length: count - skip)) {
            let code = match.range(at: 1).location != NSNotFound
            let link = match.range(at: 3).location != NSNotFound
            let part = match.range(at: code ? 2 : link ? 4 : 7)
            let inside = NSRange(location: start + part.location, length: part.length)
            let opening = NSRange(location: start + match.range.location, length: part.location - match.range.location)
            let closing = NSRange(location: NSMaxRange(inside), length: NSMaxRange(match.range) - NSMaxRange(part))
            if code {
                storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular),
                                       .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.13)], range: inside)
            } else if link {
                storage.addAttributes([.foregroundColor: accent, .underlineStyle: NSUnderlineStyle.single.rawValue], range: inside)
            } else {
                let symbol = (body as NSString).substring(with: match.range(at: 6))
                if symbol.first == "_", let span = Range(match.range, in: body),
                   span.lowerBound > body.startIndex, span.upperBound < body.endIndex,
                   body[body.index(before: span.lowerBound)].isLetter, body[span.upperBound].isLetter {
                    continue
                }
                if symbol == "~~" {
                    storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: inside)
                } else {
                    if symbol.count >= 2 {
                        storage.addAttribute(.font, value: NSFont.systemFont(ofSize: font.pointSize, weight: .bold), range: inside)
                    }
                    if symbol.count != 2 { storage.addAttribute(.obliqueness, value: 0.22, range: inside) }
                }
            }
            hide(opening)
            hide(closing)
        }
        return nil
    }
}
