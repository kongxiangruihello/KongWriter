import AppKit
import SwiftUI

struct WordBodyEditor: NSViewRepresentable {
    let content: WordOriginalFile
    let tracking: Bool
    let currentContent: () -> WordOriginalFile?
    let editing: Bool
    let paper: Bool
    @Binding var editorView: WordBodyTextView?
    @Binding var selection: NSRange
    let find: () -> Void
    let pasteFigure: () -> Void
    let edit: (String, WordTextReplacement?) throws -> WordTextReplacement?
    let transfer: (WordSelectionTransfer) throws -> NSRange
    let followFootnote: (Int, NSRange) -> Void
    let format: (WordFormat, NSRange) throws -> Void
    let citation: (NSRange) -> Void
    let report: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.appearance = NSAppearance(named: .aqua)
        let view = WordBodyTextView(usingTextLayoutManager: true)
        view.isRichText = true
        view.usesFindBar = true
        view.importsGraphics = false
        view.usesFontPanel = false
        view.allowsUndo = !tracking
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width: 24, height: 18)
        view.frame = NSRect(origin: .zero, size: scroll.contentSize)
        view.setAccessibilityLabel("Word 正文")
        view.registerForDraggedTypes([.fileURL])
        view.delegate = context.coordinator
        context.coordinator.observeUndo(view)
        view.followFootnote = { [weak coordinator = context.coordinator] number, range in
            coordinator?.editor.followFootnote(number, range)
        }
        // Capture the selection on the receiving text view even while the
        // window's SwiftUI editor binding is still being installed.
        view.formatCommand = { [weak coordinator = context.coordinator, weak view] command in
            guard let view, let coordinator else { return }
            view.scheduleFormat(command, apply: coordinator.editor.format) { [weak coordinator] error in
                coordinator?.editor.report(error?.localizedDescription ?? "")
                if error != nil { NSSound.beep() }
            }
        }
        view.pasteFigure = { [weak coordinator = context.coordinator] in coordinator?.editor.pasteFigure() }
        view.findCommand = { [weak coordinator = context.coordinator] in coordinator?.editor.find() }
        view.transferCommand = { [weak coordinator = context.coordinator, weak view] request in
            guard let coordinator, let view, view.isEditable, !view.hasMarkedText(),
                  let live = coordinator.editor.currentContent(), live.text.string.utf8.elementsEqual(view.string.utf8) else { return }
            view.breakUndoCoalescing()
            do {
                var range = try coordinator.editor.transfer(request)
                guard let updated = coordinator.editor.currentContent() else { return }
                coordinator.load(view, content: updated)
                if case .paste = request.source { range = NSRange(location: NSMaxRange(range), length: 0) }
                view.setSelectedRange(range)
                view.scrollRangeToVisible(range)
                view.window?.makeFirstResponder(view)
                coordinator.editor.report("")
            } catch {
                coordinator.editor.report(error.localizedDescription)
                NSSound.beep()
            }
        }
        view.citationCommand = { [weak coordinator = context.coordinator, weak view] in
            guard let view else { return }
            coordinator?.editor.citation(view.selectedRange())
        }
        scroll.documentView = view
        view.isEditable = editing
        view.configurePaper(paper ? content.paper : nil)
        context.coordinator.load(view, content: content)
        let binding = $editorView
        Task { @MainActor [weak view] in
            guard let view, view.isEditable, view.delegate != nil else { return }
            binding.wrappedValue = view
            view.window?.makeFirstResponder(view)
        }
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let view = scroll.documentView as? WordBodyTextView else { return }
        NotificationCenter.default.removeObserver(coordinator)
        view.detachFromEditor()
        view.followFootnote = nil
        view.formatCommand = nil
        view.findCommand = nil
        view.pasteFigure = nil
        view.transferCommand = nil
        view.stopTrackingSelection()
        view.hideSelectionBar()
        view.citationCommand = nil
        scroll.documentView = nil
        let binding = coordinator.editor.editorView
        let connection = coordinator.editor.$editorView
        if binding === view {
            Task { @MainActor [weak view] in
                if connection.wrappedValue === view { connection.wrappedValue = nil }
            }
        }
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.editor = self
        guard let view = scroll.documentView as? WordBodyTextView else { return }
        if view.allowsUndo == tracking {
            view.breakUndoCoalescing()
            view.allowsUndo = !tracking
        }
        view.isEditable = editing
        if !editing { view.stopTrackingSelection(); view.hideSelectionBar() }
        view.configurePaper(paper ? content.paper : nil)
        context.coordinator.load(view, content: content)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: WordBodyEditor
        private weak var displayed: WordOriginalFile?
        private var restoring = false
        private var proposed: WordTextReplacement?

        init(_ editor: WordBodyEditor) { self.editor = editor }

        private weak var observed: WordBodyTextView?
        private var beforeUndo: String?

        func observeUndo(_ view: WordBodyTextView) {
            observed = view
            let center = NotificationCenter.default
            for name in [Notification.Name.NSUndoManagerWillUndoChange, Notification.Name.NSUndoManagerWillRedoChange] {
                center.addObserver(self, selector: #selector(beginHistory(_:)), name: name, object: nil)
            }
            for name in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
                center.addObserver(self, selector: #selector(finishHistory(_:)), name: name, object: nil)
            }
        }

        @objc private func beginHistory(_ note: Notification) {
            guard let view = observed, let manager = note.object as? UndoManager,
                  manager === view.undoManager else { return }
            beforeUndo = view.string
        }

        @objc private func finishHistory(_ note: Notification) {
            guard let view = observed, let manager = note.object as? UndoManager,
                  manager === view.undoManager else { return }
            defer { beforeUndo = nil }
            // TextKit can restore storage without a textDidChange callback.
            // Only reconcile native text edits. Format/page undo may have
            // installed a new DOCX revision that SwiftUI has yet to display.
            guard let beforeUndo, !restoring, !view.hasMarkedText(),
                  !beforeUndo.utf8.elementsEqual(view.string.utf8),
                  let current = editor.currentContent(), current === displayed,
                  !current.text.string.utf8.elementsEqual(view.string.utf8) else { return }
            proposed = nil
            commit(view, change: nil)
        }

        func load(_ view: NSTextView, content: WordOriginalFile) {
            guard displayed !== content, let storage = view.textStorage else { return }
            if let body = view as? WordBodyTextView {
                body.stopTrackingSelection()
                body.hideSelectionBar()
            }
            displayed = content
            restoring = true
            defer { restoring = false }

            let previous = view.selectedRange()
            let next = content.text
            if next.length == 0 { view.typingAttributes = WriterParagraphStyle.body.attributes() }
            if storage.string.utf16.elementsEqual(next.string.utf16) {
                // A format change leaves the text and selection in place. Replacing the whole
                // backing string here can invalidate the live layout while a menu is closing.
                storage.beginEditing()
                next.enumerateAttributes(in: NSRange(location: 0, length: next.length)) { attributes, range, _ in
                    storage.setAttributes(attributes, range: range)
                }
                storage.endEditing()
            } else {
                storage.setAttributedString(next)
            }
            content.applySpacing(to: storage)
            next.enumerateAttribute(.wordReviewInsertion,in:NSRange(location:0,length:next.length)) { value,range,_ in
                if value != nil {
                    storage.addAttributes([.foregroundColor:NSColor.systemBlue,.underlineStyle:NSUnderlineStyle.single.rawValue],range:range)
                }
            }
            if let body = view as? WordBodyTextView, let marker = body.afterCitation {
                body.afterCitation = nil
                let end = NSMaxRange(marker)
                if end <= next.length, content.footnoteNumber(at: marker.location) != nil {
                    body.setSelectedRange(NSRange(location: end, length: 0))
                    let preceding = marker.location - 1
                    if preceding >= 0, content.footnoteNumber(at: preceding) == nil {
                        body.typingAttributes = next.attributes(at: preceding, effectiveRange: nil)
                    } else {
                        body.typingAttributes = WriterParagraphStyle.body.attributes()
                    }
                    body.scrollRangeToVisible(marker)
                    return
                }
            }
            let position = min(previous.location, next.length)
            let selection = NSRange(location: position, length: min(previous.length, next.length - position))
            if selection != view.selectedRange() { view.setSelectedRange(selection) }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !restoring, let view = notification.object as? WordBodyTextView else { return }
            view.hideSelectionBar()
            let range = view.selectedRange()
            Task { @MainActor [weak view] in
                guard let view, view.delegate === self, view.selectedRange() == range else { return }
                editor.selection = range
            }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            proposed = replacementString.map { WordTextReplacement(range: range, value: $0) }
            return true
        }

        func textDidChange(_ notification: Notification) {
            let change = proposed
            proposed = nil
            guard !restoring, let view = notification.object as? WordBodyTextView, !view.hasMarkedText() else { return }
            commit(view, change: change)
        }

        private func commit(_ view: WordBodyTextView, change: WordTextReplacement?) {
            do {
                let resolved = try editor.edit(view.string, change)
                if let resolved, let current = editor.currentContent(), current === displayed,
                   let storage = view.textStorage, !view.hasMarkedText() {
                    restoring = true
                    current.applySpacing(to: storage, near: NSRange(location: resolved.range.location,
                                                                   length: resolved.value.utf16.count))
                    restoring = false
                }
                editor.report("")
            } catch {
                let caret = view.selectedRange().location
                restoring = true
                view.undoManager?.disableUndoRegistration()
                let saved = editor.currentContent() ?? editor.content
                view.textStorage?.setAttributedString(saved.text)
                if let storage = view.textStorage { saved.applySpacing(to: storage) }
                view.setSelectedRange(NSRange(location: min(caret, saved.text.length), length: 0))
                view.undoManager?.enableUndoRegistration()
                restoring = false
                editor.report(error.localizedDescription)
                NSSound.beep()
            }
        }
    }
}

@MainActor
class WordDropTextView: NSTextView {
    func detachFromEditor() {
        delegate = nil
        unregisterDraggedTypes()
        breakUndoCoalescing()
        undoManager?.removeAllActions(withTarget: self)
        if window?.firstResponder === self { window?.makeFirstResponder(nil) }
    }

    private func wordURLs(_ sender: any NSDraggingInfo) -> [URL] {
        let items = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (items as? [URL] ?? []).filter(KongWriterWordDocument.accepts)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        wordURLs(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        wordURLs(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        !wordURLs(sender).isEmpty || super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        KongWriterWordDocument.openDropped(wordURLs(sender)) || super.performDragOperation(sender)
    }
}

final class WordBodyTextView: WordDropTextView {
    private(set) var paper: WordPaper?
    private var reserved = 0

    func configurePaper(_ next: WordPaper?) {
        guard paper != next else { return }
        paper = next
        reserved = 0
        drawsBackground = next == nil
        enclosingScrollView?.backgroundColor = next == nil ? .white : .windowBackgroundColor
        textContainer?.lineFragmentPadding = next == nil ? 5 : 0
        minSize = NSSize(width: 0, height: next.map { $0.height + 2 * $0.gap } ?? 0)
        if next == nil {
            textContainer?.exclusionPaths = []
            textContainerInset = NSSize(width: 24, height: 18)
        } else {
            updatePaper()
        }
        needsDisplay = true
    }

    private func updatePaper() {
        guard let paper, bounds.width >= 128 else { return }
        let inset = paper.inset(bounds.width)
        if textContainerInset != inset { textContainerInset = inset }
        // Grow geometrically so typing never rebuilds a path per keystroke.
        let required = Int(ceil(bounds.height / paper.stride)) + 2
        if required > reserved {
            reserved = max(8, required + required / 2)
            textContainer?.exclusionPaths = paper.exclusions(reserved)
        }
    }

    override func layout() {
        super.layout()
        updatePaper()
    }

    override func draw(_ dirtyRect: NSRect) {
        if let paper {
            NSColor.windowBackgroundColor.setFill()
            dirtyRect.fill()
            let width = paper.paperWidth(bounds.width)
            let start = max(0, Int(dirtyRect.minY / paper.stride))
            let end = max(start, Int(dirtyRect.maxY / paper.stride))
            for index in start...end {
                let rect = NSRect(x: paper.sheetOrigin(bounds.width), y: CGFloat(index) * paper.stride + paper.gap,
                                  width: width, height: paper.height)
                NSColor.white.setFill()
                rect.fill()
                NSColor.black.withAlphaComponent(0.13).setStroke()
                NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5)).stroke()
            }
        }
        super.draw(dirtyRect)
    }

    var mouseSession: WordMouse?
    var selectionBar: NSVisualEffectView?
    var pasteFigure: (() -> Void)?
    var findCommand: (() -> Void)?
    var transferCommand: ((WordSelectionTransfer) -> Void)?
    let brush = WordBrush()
    var formatCommand: ((WordFormat) -> Void)?

    func useBrush(repeatUse: Bool = false) {
        guard isEditable, !hasMarkedText(), let storage = textStorage, storage.length > 0 else { return }
        hideSelectionBar()
        if brush.continuous && !repeatUse { brush.cancel(); return }
        if brush.sample != nil && !repeatUse {
            if selectedRange().length == 0 { brush.cancel() } else { brush.apply(to: self) }
        } else {
            brush.capture(storage.attributes(at: min(selectedRange().location, storage.length - 1), effectiveRange: nil), repeatUse: repeatUse)
            window?.makeFirstResponder(self)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if mouseSession != nil { stopTrackingSelection(); return }
        if selectionBar != nil { hideSelectionBar(); return }
        if brush.sample != nil { brush.cancel(); return }
        super.cancelOperation(sender)
    }

    override func mouseUp(with event: NSEvent) {
        if mouseSession != nil { endSelection(event) } else { super.mouseUp(with: event) }
        finishMouseSelection()
    }

    private func finishMouseSelection() {
        if brush.sample != nil { brush.apply(to: self) }
        else { showSelectionBar() }
    }

    override func mouseDragged(with event: NSEvent) {
        if mouseSession != nil { dragSelection(event) } else { super.mouseDragged(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        hideSelectionBar()
        super.scrollWheel(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 && (selectionBar != nil || mouseSession != nil) {
            stopTrackingSelection()
            hideSelectionBar()
            return
        }
        hideSelectionBar()
        super.keyDown(with: event)
    }
    var citationCommand: (() -> Void)?

    @objc func toggleWriterBold(_ sender: Any?) { toggleStyle(.bold) }
    @objc func toggleWriterItalic(_ sender: Any?) { toggleStyle(.italic) }

    private func toggleStyle(_ style: WordTextStyle) {
        let range = selectedRange()
        guard isEditable, !hasMarkedText(), let storage = textStorage,
              range.length > 0, range.location < storage.length else { NSSound.beep(); return }
        formatCommand?(style.toggled(storage.attributes(at: range.location, effectiveRange: nil)))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, isEditable, !hasMarkedText(),
              let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if flags == [.command, .option], key == "v" { pasteSourceFormat(); return true }
        if flags == [.command, .option], key == "f" { citationCommand?(); return true }
        if flags == [.command, .shift] {
            if key == "v" { smartPaste(); return true }
            if key == "x" { toggleStyle(.strike); return true }
            if key == "=" || key == "+" { toggleStyle(.raised); return true }
        }
        if flags == .command {
            switch key {
            case "f": findCommand?()
            case "1": formatCommand?(.lineSpacing(240))
            case "5": formatCommand?(.lineSpacing(360))
            case "2": formatCommand?(.lineSpacing(480))
            case "b": toggleStyle(.bold)
            case "i": toggleStyle(.italic)
            case "u": toggleStyle(.underline)
            case "=": toggleStyle(.lowered)
            case "l": formatCommand?(.alignment(.left))
            case "r": formatCommand?(.alignment(.right))
            case "e": formatCommand?(.alignment(.center))
            case "j": formatCommand?(.alignment(.justified))
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    var afterCitation: NSRange?
    var followFootnote: ((Int, NSRange) -> Void)?

    override func mouseDown(with event: NSEvent) {
        stopTrackingSelection()
        hideSelectionBar()
        if event.clickCount == 1, event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
           let window, activateFootnote(atScreenPoint: window.convertPoint(toScreen: event.locationInWindow)) {
            return
        }
        if beginSelection(event) { return }
        super.mouseDown(with: event)
        if NSEvent.pressedMouseButtons == 0 { finishMouseSelection() }
    }

    func activateFootnote(atScreenPoint point: NSPoint) -> Bool {
        guard isEditable, !hasMarkedText(), let followFootnote,
              let anchor = footnote(atScreenPoint: point) else { return false }
        followFootnote(anchor.number, anchor.range)
        return true
    }

    private func footnote(atScreenPoint point: NSPoint) -> (number: Int, range: NSRange)? {
        guard let storage = textStorage, storage.length > 0 else { return nil }
        let index = characterIndex(for: point)
        guard index != NSNotFound else { return nil }
        // The returned insertion position can be on either side of the clicked glyph.
        for candidate in [index, index - 1] where candidate >= 0 && candidate < storage.length {
            var range = NSRange()
            if let number = storage.attribute(.wordPreviewFootnote, at: candidate, effectiveRange: &range) as? Int,
               firstRect(forCharacterRange: range, actualRange: nil).standardized.contains(point) {
                return (number, range)
            }
        }
        return nil
    }

    @discardableResult
    func navigateToFootnote(_ number: Int, in content: WordOriginalFile, preferred: NSRange?) -> Bool {
        guard !hasMarkedText(), let range = content.footnoteRange(for: number, preferred: preferred),
              NSMaxRange(range) <= string.utf16.count,
              textStorage?.attribute(.wordPreviewFootnote, at: range.location, effectiveRange: nil) as? Int == number else {
            return false
        }
        window?.makeFirstResponder(self)
        setSelectedRange(range)
        scrollRangeToVisible(range)
        followFootnote?(number, range)
        return true
    }


    func scheduleFormat(_ command: WordFormat, apply: @escaping (WordFormat, NSRange) throws -> Void,
                        completed: @escaping (Error?) -> Void) {
        let selection = selectedRange()
        let text = string
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isEditable, self.window != nil, !self.hasMarkedText(),
                  self.string == text else { return }
            do {
                try apply(command, selection)
                completed(nil)
            } catch {
                completed(error)
            }
        }
    }

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() { super.insertNewline(sender); return }
        insertText(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? "\u{2028}" : "\n",
                   replacementRange: selectedRange())
    }

    override func insertLineBreak(_ sender: Any?) {
        insertText("\u{2028}", replacementRange: selectedRange())
    }

    func smartPaste() {
        guard isEditable, !hasMarkedText(), let plain = NSPasteboard.general.string(forType: .string) else { return }
        brush.cancel()
        window?.makeFirstResponder(self)
        insertText(WordSmartPaste.joined(plain), replacementRange: selectedRange())
    }

    override func paste(_ sender: Any?) {
        if isEditable, !hasMarkedText(), let pasteFigure,
           NSPasteboard.general.string(forType:.string) == nil,
           NSPasteboard.general.availableType(from:[.png,.tiff]) != nil {
            pasteFigure()
            return
        }
        guard let plain = NSPasteboard.general.string(forType: .string) else { pasteAsPlainText(sender); return }
        brush.cancel()
        insertText(WordSmartPaste.normalized(plain), replacementRange: selectedRange())
    }
}
