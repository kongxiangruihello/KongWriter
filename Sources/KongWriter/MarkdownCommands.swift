import AppKit

extension MarkupTools {
    // All offsets are UTF-16 source offsets, including CRLF and composed characters.
    static func markdownToggle(_ command: Command, source: String, selection: NSRange) -> PlainTextTools.Edit? {
        let text = source as NSString
        let end = NSMaxRange(selection)
        let selected = text.substring(with: selection)
        switch command {
        case .heading(let level):
            guard (0...6).contains(level) else { return nil }
            let scope = text.lineRange(for: selection)
            let prefix = level == 0 ? "" : String(repeating: "#", count: level) + " "
            var cursor = scope.location
            var output = ""
            var delta = 0
            var trailing = 0
            repeat {
                var stop = 0, contentEnd = 0
                text.getLineStart(nil, end: &stop, contentsEnd: &contentEnd, for: NSRange(location: cursor, length: 0))
                let line = text.substring(with: NSRange(location: cursor, length: stop - cursor))
                let existing = (line as NSString).range(of: #"^#{1,6}[ \t]+"#, options: .regularExpression).length
                if cursor == scope.location { delta = prefix.utf16.count - existing }
                output += prefix + (line as NSString).substring(from: existing)
                trailing = stop - contentEnd
                cursor = stop
            } while cursor < NSMaxRange(scope)
            let start = scope.location + prefix.utf16.count
            let target = selection.length == 0
                ? NSRange(location: max(start, selection.location + delta), length: 0)
                : NSRange(location: start, length: max(0, output.utf16.count - prefix.utf16.count - trailing))
            return .init(range: scope, text: output, selection: target)
        case .bold, .italic, .inlineCode:
            let marker = command == .bold ? "**" : command == .italic ? "*" : "\u{60}"
            let width = marker.utf16.count
            func allows(_ offset: Int) -> Bool {
                offset < 0 || offset >= text.length || text.character(at: offset) != (marker as NSString).character(at: 0)
            }
            // Preserve the other trait when toggling inside a ***combined*** run.
            let combined = selection.location >= 3 && end + 3 <= text.length && marker != "\u{60}"
                && text.substring(with: NSRange(location: selection.location - 3, length: 3)) == "***"
                && text.substring(with: NSRange(location: end, length: 3)) == "***"
            if selection.location >= width, end + width <= text.length,
               combined || (allows(selection.location - width - 1) && allows(end + width)),
               text.substring(with: NSRange(location: selection.location - width, length: width)) == marker,
               text.substring(with: NSRange(location: end, length: width)) == marker {
                let start = selection.location - width
                return .init(range: NSRange(location: start, length: selection.length + 2 * width),
                             text: selected, selection: NSRange(location: start, length: selection.length))
            }
            if selection.length > 2 * width, selected.hasPrefix(marker), selected.hasSuffix(marker),
               allows(selection.location + width), allows(end - width - 1) {
                let inner = (selected as NSString).substring(with: NSRange(location: width, length: selection.length - 2 * width))
                return .init(range: selection, text: inner, selection: NSRange(location: selection.location, length: inner.utf16.count))
            }
            return nil
        case .link:
            let label = selected.isEmpty ? "链接文字" : selected
            let target = "https://"
            return .init(range: selection, text: "[\(label)](\(target))",
                         selection: NSRange(location: selection.location + label.utf16.count + 3, length: target.utf16.count))
        default: return nil
        }
    }
}

@MainActor
class WritingTextView: WordDropTextView {
    var toggleFocus: (() -> Void)?
    var immersive = false
    let presentation = MarkdownPresentation()

    override func cancelOperation(_ sender: Any?) {
        if immersive && !hasMarkedText() && enclosingScrollView?.isFindBarVisible != true { toggleFocus?() }
        else { super.cancelOperation(sender) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateMargins()
    }

    func updateMargins() {
        let inset = immersive || self is MarkdownTextView
            ? NSSize(width: max(20, (bounds.width - (immersive ? 680 : 840)) / 2), height: immersive ? 52 : 20)
            : NSSize(width: 20, height: 18)
        if textContainerInset != inset { textContainerInset = inset }
    }
}

@MainActor
final class MarkdownTextView: WritingTextView {
    func applyMarkdown(_ command: MarkupTools.Command) {
        guard !hasMarkedText(), isEditable,
              let edit = MarkupTools.edit(command, kind: .markdown, source: string, selection: selectedRange()) else { return }
        breakUndoCoalescing()
        insertText(edit.text, replacementRange: edit.range)
        setSelectedRange(edit.selection)
        breakUndoCoalescing()
        window?.makeFirstResponder(self)
    }

    @objc func toggleWriterBold(_ sender: Any?) { applyMarkdown(.bold) }
    @objc func toggleWriterItalic(_ sender: Any?) { applyMarkdown(.italic) }

    func handleMarkdownKey(_ event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !hasMarkedText(),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return false
        }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == .command {
            switch key {
            case "b": applyMarkdown(.bold)
            case "i": applyMarkdown(.italic)
            case "k": applyMarkdown(.link)
            case "0", "1", "2", "3", "4", "5", "6": applyMarkdown(.heading(Int(key) ?? 0))
            default: return false
            }
            return true
        }
        if flags == [.command, .shift] {
            switch key {
            case "c": applyMarkdown(.inlineCode)
            case "u": applyMarkdown(.unordered)
            case "o": applyMarkdown(.ordered)
            case "t": applyMarkdown(.task)
            case "j": applyMarkdown(.quote)
            default: return false
            }
            return true
        }
        return false
    }

}

// Dispatch before SwiftUI menus claim e.g. ⌘B. Leave sheets, search fields,
// other document types and unhandled keys on the standard responder chain.
@MainActor
final class SourceDocumentNSWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53, attachedSheet == nil,
           event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty,
           let editor = firstResponder as? WritingTextView, editor.immersive,
           !editor.hasMarkedText(), editor.enclosingScrollView?.isFindBarVisible != true {
            if !event.isARepeat { editor.cancelOperation(nil) }
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if attachedSheet == nil, let editor = firstResponder as? WritingTextView, !editor.hasMarkedText() {
            if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
               event.charactersIgnoringModifiers?.lowercased() == "d" {
                if !event.isARepeat { editor.toggleFocus?() }
                return true
            }
            if let md = editor as? MarkdownTextView, md.handleMarkdownKey(event) { return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}
