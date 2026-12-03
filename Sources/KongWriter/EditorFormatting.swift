import AppKit

extension WriterTextView {
    enum CaseChange { case uppercase, lowercase, capitalized }
    enum ListStyle {
        case bullet, decimal, outline

        var marker: NSTextList.MarkerFormat {
            switch self {
            case .bullet: .disc
            case .decimal, .outline: .decimal
            }
        }
    }

    var formattingAttributes: [NSAttributedString.Key: Any] {
        let range = selectedRange()
        guard range.length > 0, let textStorage, range.location < textStorage.length else { return typingAttributes }
        return textStorage.attributes(at: range.location, effectiveRange: nil)
    }

    func applyFont(family: String? = nil, size: Double? = nil) {
        modifyCharacters { attributes in
            let old = attributes[.font] as? NSFont ?? .systemFont(ofSize: 15)
            let manager = NSFontManager.shared
            let converted = family.map { manager.convert(old, toFamily: $0) } ?? old
            attributes[.font] = size.map { manager.convert(converted, toSize: CGFloat($0)) } ?? converted
        }
    }

    func toggleCharacterAttribute(_ key: NSAttributedString.Key, value: Int = 1) {
        let isEnabled = (formattingAttributes[key] as? Int) == value
        modifyCharacters { $0[key] = isEnabled ? nil : value }
    }

    func applyColor(_ color: NSColor?, key: NSAttributedString.Key) {
        modifyCharacters { $0[key] = color }
    }

    func formatParagraph(_ transform: (NSMutableParagraphStyle) -> Void) {
        guard !hasMarkedText(), let textStorage else { return }
        let selected = selectedRange()
        let target = (string as NSString).paragraphRange(for: selected)
        if target.length == 0 {
            modifyCharacters { attributes in
                let style = (attributes[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
                transform(style)
                attributes[.paragraphStyle] = style
            }
            return
        }
        let replacement = NSMutableAttributedString(attributedString: textStorage.attributedSubstring(from: target))
        let plain = replacement.string as NSString
        var position = 0
        while position < replacement.length {
            let paragraph = plain.paragraphRange(for: NSRange(location: position, length: 0))
            let style = (replacement.attribute(.paragraphStyle, at: position, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            transform(style)
            replacement.addAttribute(.paragraphStyle, value: style, range: paragraph)
            position = NSMaxRange(paragraph)
        }
        applyFormatting(replacement, at: target, selection: selected)
    }

    func adjustIndent(_ amount: CGFloat) {
        formatParagraph { paragraph in
            paragraph.headIndent = max(0, paragraph.headIndent + amount)
            paragraph.firstLineHeadIndent = max(0, paragraph.firstLineHeadIndent + amount)
        }
    }

    func applyList(_ style: ListStyle?) {
        let list = style.map { NSTextList(markerFormat: $0.marker, options: []) }
        let sublist = style == .outline ? NSTextList(markerFormat: .decimal, options: []) : nil
        formatParagraph { paragraph in
            paragraph.textLists = [list, sublist].compactMap { $0 }
            let indentation: CGFloat = style == nil ? 0.0 : (style == .outline ? 36.0 : 20.0)
            paragraph.headIndent = indentation
            paragraph.firstLineHeadIndent = indentation
        }
    }

    func changeCase(_ change: CaseChange) {
        guard !hasMarkedText(), let storage = textStorage else { return }
        let range = selectedRange()
        guard range.length > 0 else { return }
        let replacement = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        let original = replacement.string
        var runs: [(NSRange, String)] = []
        replacement.enumerateAttributes(in: NSRange(location: 0, length: replacement.length)) { attributes, span, _ in
            guard attributes[.link] == nil else { return }
            let string = (original as NSString).substring(with: span)
            let changed = switch change {
            case .uppercase: string.uppercased()
            case .lowercase: string.lowercased()
            case .capitalized: string.capitalized
            }
            if changed != string { runs.append((span, changed)) }
        }
        guard !runs.isEmpty else { return }
        for (span, value) in runs.reversed() { replacement.replaceCharacters(in: span, with: value) }
        applyFormatting(replacement, at: range, selection: NSRange(location: range.location, length: replacement.length))
    }

    private func modifyCharacters(_ transform: (inout [NSAttributedString.Key: Any]) -> Void) {
        guard !hasMarkedText() else { return }
        let range = selectedRange()
        if range.length == 0 {
            var attributes = typingAttributes
            transform(&attributes)
            typingAttributes = attributes
        } else if let storage = textStorage {
            let replacement = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
            var segments: [(NSRange, [NSAttributedString.Key: Any])] = []
            replacement.enumerateAttributes(in: NSRange(location: 0, length: replacement.length)) { values, span, _ in
                var attributes = values
                transform(&attributes)
                segments.append((span, attributes))
            }
            for (span, attributes) in segments { replacement.setAttributes(attributes, range: span) }
            applyFormatting(replacement, at: range, selection: range)
        }
    }

    private func applyFormatting(_ replacement: NSAttributedString, at range: NSRange, selection: NSRange) {
        guard shouldChangeText(in: range, replacementString: replacement.string) else { return }
        textStorage?.replaceCharacters(in: range, with: replacement)
        didChangeText()
        setSelectedRange(selection)
    }
}
