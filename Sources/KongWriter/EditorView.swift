import AppKit
import SwiftUI

struct EditorView: NSViewRepresentable {
    @Binding var document: DraftDocument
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
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.editor = self
        guard let view = scroll.documentView as? WriterTextView else { return }
        context.coordinator.apply(document.rtf, to: view)
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: EditorView
        private var displayedRTF: Data?
        private var isLoading = false

        init(editor: EditorView) {
            self.editor = editor
        }

        func apply(_ data: Data, to view: WriterTextView) {
            guard displayedRTF != data else { return }
            isLoading = true
            defer { isLoading = false }
            do {
                let snapshot = try DraftDocument.decode(data)
                view.textStorage?.setAttributedString(snapshot)
                if snapshot.length == 0 {
                    view.typingAttributes = [.font: NSFont.systemFont(ofSize: 15)]
                }
                displayedRTF = data
            } catch {
                editor.reportError(error)
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isLoading, let view = notification.object as? WriterTextView,
                  !view.hasMarkedText(), let text = view.textStorage else { return }
            do {
                let snapshot = try DraftDocument.encode(text)
                displayedRTF = snapshot
                editor.document.rtf = snapshot
            } catch {
                editor.reportError(error)
            }
        }
    }
}

final class WriterTextView: NSTextView {
    @objc func toggleWriterBold(_ sender: Any?) {
        toggleFontTrait(.boldFontMask)
    }

    @objc func toggleWriterItalic(_ sender: Any?) {
        toggleFontTrait(.italicFontMask)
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
