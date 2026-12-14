import AppKit
import SwiftUI

struct EditorView: NSViewRepresentable {
    @Binding var chapter: WriterChapter
    @Binding var editorView: WriterTextView?
    let didSelect: (NSRange) -> Void
    let openNote: (UUID) -> Void
    let openReference: (UUID) -> Void
    let notesForCopy: ([UUID]) -> [WriterNote]
    let restorePastedNotes: ([WriterNote]) -> Void
    let reportError: (Error) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(editor: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let view = WriterTextView(usingTextLayoutManager: true)
        view.isRichText = true
        view.importsGraphics = false
        view.registerForDraggedTypes([.fileURL])
        view.allowsUndo = true
        view.usesFindBar = true
        view.textContainerInset = NSSize(width: 30, height: 28)
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.frame = NSRect(origin: .zero, size: scroll.contentSize)
        view.setAccessibilityLabel("正文")
        view.delegate = context.coordinator
        view.notesForCopy = { [weak coordinator = context.coordinator] ids in
            coordinator?.editor.notesForCopy(ids) ?? []
        }
        view.receivePastedNotes = { [weak coordinator = context.coordinator] notes in
            coordinator?.editor.restorePastedNotes(notes)
        }
        scroll.documentView = view
        let connection = $editorView
        Task { @MainActor [weak view] in
            guard let view, view.delegate != nil else { return }
            connection.wrappedValue = view
        }
        return scroll
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        guard let view = scroll.documentView as? WriterTextView else { return }
        view.detachFromEditor()
        view.notesForCopy = nil
        view.receivePastedNotes = nil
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
        guard let view = scroll.documentView as? WriterTextView else { return }
        context.coordinator.apply(chapter, to: view)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: EditorView
        private var displayedChapter: WriterChapter?
        private var isLoading = false

        init(editor: EditorView) {
            self.editor = editor
        }

        func apply(_ chapter: WriterChapter, to view: WriterTextView) {
            guard displayedChapter != chapter else { return }
            if displayedChapter?.id == chapter.id && view.hasMarkedText() { return }
            isLoading = true
            defer { isLoading = false }
            do {
                let snapshot = try chapter.attributedText()
                view.textStorage?.setAttributedString(snapshot)
                if snapshot.length == 0 {
                    view.typingAttributes = [.font: NSFont.systemFont(ofSize: 15)]
                }
                view.metrics.reset(snapshot.string)
                displayedChapter = chapter
            } catch {
                editor.reportError(error)
            }
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let id = FootnoteAnchors.id(from: link) { editor.openNote(id); return true }
            if let id = ManuscriptReferences.id(from: link) { editor.openReference(id); return true }
            return false
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isLoading, let view = notification.object as? WriterTextView else { return }
            let range = view.selectedRange()
            Task { @MainActor in editor.didSelect(range) }
        }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            if let view = textView as? WriterTextView {
                view.metrics.prepare(view.string as NSString, range: range, replacement: replacementString)
            }
            return true
        }

        func textDidChange(_ notification: Notification) {
            guard !isLoading, let view = notification.object as? WriterTextView,
                  !view.hasMarkedText(), let text = view.textStorage else { return }
            do {
                view.metrics.commit(text.string as NSString)
                var snapshot = editor.chapter
                try snapshot.update(from: text)
                displayedChapter = snapshot
                editor.chapter = snapshot
            } catch {
                editor.reportError(error)
            }
        }
    }
}

final class WriterTextView: WordDropTextView {
    let metrics = WritingMetrics()
    private static let noteType = NSPasteboard.PasteboardType("com.kongwriter.footnote-clipboard")
    var notesForCopy: (([UUID]) -> [WriterNote])?
    var receivePastedNotes: (([WriterNote]) -> Void)?

    private func notePayload() -> Data? {
        let range = selectedRange()
        guard range.length > 0, let textStorage,
              NSMaxRange(range) <= textStorage.length else { return nil }
        let selection = textStorage.attributedSubstring(from: range)
        let ids = FootnoteAnchors.locations(in: selection).map { $0.0 }
        guard !ids.isEmpty, let notes = notesForCopy?(ids), !notes.isEmpty else { return nil }
        return try? JSONEncoder().encode(notes)
    }

    override func copy(_ sender: Any?) {
        let payload = notePayload()
        super.copy(sender)
        if let payload { NSPasteboard.general.setData(payload, forType: Self.noteType) }
    }

    override func cut(_ sender: Any?) {
        let payload = notePayload()
        super.cut(sender)
        if let payload { NSPasteboard.general.setData(payload, forType: Self.noteType) }
    }

    override func paste(_ sender: Any?) {
        let payload = NSPasteboard.general.data(forType: Self.noteType)
        super.paste(sender)
        guard let payload, payload.count <= 4 * 1024 * 1024, let textStorage,
              let notes = try? JSONDecoder().decode([WriterNote].self, from: payload) else { return }
        let active = Set(FootnoteAnchors.locations(in: textStorage).map { $0.0 })
        receivePastedNotes?(notes.filter { active.contains($0.id) })
    }

    @objc func toggleWriterBold(_ sender: Any?) {
        toggleFontTrait(.boldFontMask)
    }

    @objc func toggleWriterItalic(_ sender: Any?) {
        toggleFontTrait(.italicFontMask)
    }

    func useStyle(_ style: WriterParagraphStyle) {
        guard let textStorage else { return }
        let location = selectedRange()
        let attributes = style.attributes()
        let paragraph = (string as NSString).paragraphRange(for: location)
        typingAttributes = attributes
        guard paragraph.length > 0, shouldChangeText(in: paragraph, replacementString: nil) else { return }
        textStorage.addAttributes(attributes, range: paragraph)
        didChangeText()
    }

    func resetFormatting() {
        guard let textStorage else { return }
        let selection = selectedRange()
        let attributes = WriterParagraphStyle.body.attributes()
        typingAttributes = attributes
        guard selection.length > 0, shouldChangeText(in: selection, replacementString: nil) else { return }
        let copy = textStorage.attributedSubstring(from: selection)
        let anchors = FootnoteAnchors.locations(in: copy)
        textStorage.setAttributes(attributes, range: selection)
        for (id, local) in anchors {
            let destination = NSRange(location: selection.location + local.location, length: local.length)
            textStorage.replaceCharacters(in: destination, with: FootnoteAnchors.symbol(id, attributes: attributes))
        }
        copy.enumerateAttribute(.reviewThreads, in: NSRange(location: 0, length: copy.length)) { value, range, _ in
            if let value {
                textStorage.addAttribute(.reviewThreads, value: value,
                                         range: NSRange(location: selection.location + range.location, length: range.length))
            }
        }
        didChangeText()
    }

    func updateFormatting(font: NSFont, lineSpacing: CGFloat, paragraphSpacing: CGFloat,
                          paragraphBefore: CGFloat = 0, leftIndent: CGFloat? = nil) {
        guard let textStorage else { return }
        let selection = selectedRange()
        let original = (typingAttributes[.paragraphStyle] as? NSParagraphStyle) ?? .default
        let style = original.mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacing = paragraphSpacing
        style.paragraphSpacingBefore = paragraphBefore
        if let leftIndent {
            style.headIndent = leftIndent
            style.firstLineHeadIndent = leftIndent
        }
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: style]
        for (key, value) in attributes { typingAttributes[key] = value }
        guard selection.length > 0, shouldChangeText(in: selection, replacementString: nil) else { return }
        textStorage.addAttributes(attributes, range: selection)
        didChangeText()
    }

    override func insertNewline(_ sender: Any?) {
        let styleID = typingAttributes[.writerParagraphStyle] as? String
        let isHeading = styleID.flatMap(WriterParagraphStyle.init(rawValue:)).map { $0.headingLevel > 0 } ?? false
        super.insertNewline(sender)
        if isHeading, !hasMarkedText() { typingAttributes = WriterParagraphStyle.body.attributes() }
    }

    func navigate(_ range: NSRange) {
        guard range.location <= (string as NSString).length,
              range.length <= (string as NSString).length - range.location else { return }
        setSelectedRange(range)
        scrollRangeToVisible(range)
        window?.makeFirstResponder(self)
    }

    private func toggleFontTrait(_ trait: NSFontTraitMask) {
        let range = selectedRange()
        let defaultFont = NSFont.systemFont(ofSize: 15)
        let manager = NSFontManager.shared
        guard let textStorage else { return }
        let currentFont = range.length == 0
            ? (typingAttributes[.font] as? NSFont ?? defaultFont)
            : (textStorage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? defaultFont)
        let removeTrait = manager.traits(of: currentFont).contains(trait)
        func converted(_ font: NSFont) -> NSFont {
            removeTrait ? manager.convert(font, toNotHaveTrait: trait)
                        : manager.convert(font, toHaveTrait: trait)
        }
        if range.length == 0 {
            typingAttributes[.font] = converted(currentFont)
            return
        }

        guard shouldChangeText(in: range, replacementString: nil) else { return }
        let edited = NSMutableAttributedString(attributedString: textStorage.attributedSubstring(from: range))
        let localRange = NSRange(location: 0, length: edited.length)
        let original = NSAttributedString(attributedString: edited)
        original.enumerateAttribute(.font, in: localRange) { value, span, _ in
            edited.addAttribute(.font, value: converted(value as? NSFont ?? defaultFont), range: span)
        }
        textStorage.replaceCharacters(in: range, with: edited)
        didChangeText()
    }
}
