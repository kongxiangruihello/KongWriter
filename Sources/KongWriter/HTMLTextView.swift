import AppKit
import SwiftUI

@MainActor
final class HTMLTextView: WordDropTextView {
    let browserFile = HTMLPreviewFile()
    private var coloring: Task<Void, Never>?
    private var applyingColor = false
    private var popup: NSHostingView<HTMLCompletionList>?
    private var anchor = NSNotFound
    private var choices: [HTMLSyntax.Suggestion] = []
    private var current = 0
    private var manualCompletion = false
    var hasSuggestions: Bool { popup != nil }

    func scheduleColors() {
        guard !applyingColor else { return }
        coloring?.cancel()
        guard !hasMarkedText() else { dismissCompletion(); return }
        let source = string
        coloring = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            let worker = Task.detached(priority: .userInitiated) { HTMLSyntax.tokens(source) }
            let tokens = await withTaskCancellationHandler {
                await worker.value
            } onCancel: { worker.cancel() }
            guard let self, !Task.isCancelled, !self.hasMarkedText(),
                  self.string.utf16.elementsEqual(source.utf16) else { return }
            self.applyColors(tokens)
        }
    }

    func applyColors(_ tokens: [HTMLSyntax.Token]) {
        guard let storage = textStorage, !hasMarkedText(), !applyingColor else { return }
        applyingColor = true
        defer { applyingColor = false }
        storage.beginEditing()
        storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
        for token in tokens where NSMaxRange(token.range) <= storage.length {
            let color: NSColor
            switch token.kind {
            case .tag: color = .systemBlue
            case .attribute: color = .systemPurple
            case .value: color = .systemRed
            case .comment: color = .systemGreen
            case .declaration: color = .systemPink
            case .entity: color = .systemOrange
            case .punctuation: color = .secondaryLabelColor
            case .cssSelector: color = .systemIndigo
            case .cssProperty: color = .systemPurple
            case .cssValue: color = .systemTeal
            case .cssNumber: color = .systemOrange
            case .cssRule: color = .systemPink
            }
            storage.addAttribute(.foregroundColor, value: color, range: token.range)
        }
        storage.endEditing()
        typingAttributes[.foregroundColor] = NSColor.textColor
    }

    func stopEditingHTML() {
        coloring?.cancel()
        dismissCompletion()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let input = (string as? String) ?? (string as? NSAttributedString)?.string
        let selection = selectedRange()
        let direct = !hasMarkedText() && selection.length == 0 &&
            (replacementRange.location == NSNotFound || replacementRange == selection)
        dismissCompletion()
        if direct, let input, ["{", "}", ";"].contains(input),
           let pair = HTMLSyntax.cssPunctuation(self.string, at: selection.location, input: input) {
            if !pair.isEmpty {
                breakUndoCoalescing()
                super.insertText(pair, replacementRange: selection)
                breakUndoCoalescing()
            }
            setSelectedRange(NSRange(location: selection.location + 1, length: 0))
            return
        }
        if direct, input == ">", let suffix = HTMLSyntax.closingSuffix(self.string, at: selection.location) {
            breakUndoCoalescing()
            super.insertText(">" + suffix, replacementRange: selection)
            setSelectedRange(NSRange(location: selection.location + 1, length: 0))
            breakUndoCoalescing()
            return
        }
        super.insertText(string, replacementRange: replacementRange)
        guard direct, let input, input.utf16.count == 1, let char = input.first,
              char.isLetter || char.isNumber || "</ -:.$_#@".contains(char) else { return }
        showCompletions()
    }

    func requestCompletion() {
        guard !hasMarkedText() else { return }
        window?.makeFirstResponder(self)
        showCompletions(manual: true)
    }

    private func showCompletions(manual: Bool = false) {
        dismissCompletion()
        guard isEditable, let window, window.firstResponder === self,
              !hasMarkedText(), selectedRange().length == 0 else { return }
        manualCompletion = manual
        anchor = selectedRange().location
        choices = HTMLSyntax.suggestions(string, at: anchor, manual: manualCompletion)
        guard !choices.isEmpty else { return }
        current = 0
        displayChoices()
    }

    private func displayChoices() {
        guard let window, let host = window.contentView, let scroll = enclosingScrollView else { return }
        let caret = window.convertFromScreen(firstRect(forCharacterRange: selectedRange(), actualRange: nil))
        let area = scroll.convert(scroll.bounds, to: nil)
        let height = CGFloat(choices.count) * 25 + 10
        let width = min(285, area.width - 8)
        guard width > 60, area.height > height else { return }
        let x = max(area.minX + 4, min(caret.minX, area.maxX - width - 4))
        let y = caret.minY - height - 3 > area.minY ? caret.minY - height - 3 : min(caret.maxY + 3, area.maxY - height)
        let menu = HTMLCompletionList(items: choices, current: current) { [weak self] index in self?.accept(index) }
        let view = popup ?? NSHostingView(rootView: menu)
        view.rootView = menu
        view.frame = host.convert(NSRect(x: x, y: y, width: width, height: height), from: nil)
        if view.superview == nil { host.addSubview(view, positioned: .above, relativeTo: nil) }
        popup = view
    }

    func checkCompletionPosition() {
        if selectedRange().location != anchor || selectedRange().length != 0 || hasMarkedText() { dismissCompletion() }
    }

    private func dismissCompletion() {
        popup?.removeFromSuperview()
        popup = nil
        choices = []
        anchor = NSNotFound
    }

    private func accept(_ index: Int) {
        guard choices.indices.contains(index), !hasMarkedText(), isEditable,
              selectedRange() == NSRange(location: anchor, length: 0),
              HTMLSyntax.suggestions(string, at: anchor, manual: manualCompletion) == choices else { dismissCompletion(); return }
        let item = choices[index]
        dismissCompletion()
        breakUndoCoalescing()
        super.insertText(item.insertion, replacementRange: item.range)
        setSelectedRange(NSRange(location: item.range.location + item.cursor, length: 0))
        breakUndoCoalescing()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else { dismissCompletion(); super.keyDown(with: event); return }
        let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
        if flags == .option && event.keyCode == 53 { requestCompletion(); return }
        if hasSuggestions && flags.isEmpty {
            switch event.keyCode {
            case 125, 126:
                current = (current + (event.keyCode == 125 ? 1 : -1) + choices.count) % choices.count
                displayChoices()
                return
            case 36, 48, 76: accept(current); return
            case 53: dismissCompletion(); return
            case 51:
                dismissCompletion()
                super.keyDown(with: event)
                showCompletions()
                return
            default: break
            }
        }
        dismissCompletion()
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        dismissCompletion()
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        dismissCompletion()
        super.scrollWheel(with: event)
    }

    override func resignFirstResponder() -> Bool {
        dismissCompletion()
        return super.resignFirstResponder()
    }
}

private struct HTMLCompletionList: View {
    let items: [HTMLSyntax.Suggestion]
    let current: Int
    let pick: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { index in
                Button { pick(index) } label: {
                    HStack(spacing: 7) {
                        Text(verbatim: items[index].label).font(.system(size: 13, design: .monospaced)).lineLimit(1)
                        Spacer(minLength: 0)
                        if index == current { Image(systemName: "return").font(.caption) }
                    }
                    .foregroundStyle(index == current ? Color.white : Color.primary)
                    .padding(.horizontal, 8).frame(height: 25)
                    .background(index == current ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).focusable(false)
            }
        }
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(.secondary.opacity(0.3)))
        .accessibilityLabel("HTML、CSS 与 JavaScript 代码补全")
    }
}
