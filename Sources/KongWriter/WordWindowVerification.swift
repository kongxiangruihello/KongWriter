import AppKit

extension KongWriterWordDocument {
    func verificationText() -> String? { model.content?.text.string }

    func verificationParagraphSettings(at location: Int) -> WordParagraphSettings? {
        model.content?.paragraphSettings(at: location)
    }

    func verificationFootnote(_ number: Int) -> String? { model.content?.footnotes[number] }

    func verifyFootnoteNavigation(_ number: Int) throws {
        let editor = try verifyEditorWindow()
        guard let content = model.content, let anchor = content.footnoteRange(for: number),
              editor.window != nil else {
            throw WordTransferError.incompatible("脚注标记未显示在编辑器中。")
        }
        editor.scrollRangeToVisible(anchor)
        let bounds = editor.firstRect(forCharacterRange: anchor, actualRange: nil).standardized
        guard !bounds.isEmpty else {
            throw WordTransferError.incompatible("无法定位脚注上标的单击位置。")
        }
        let point = NSPoint(x: bounds.midX, y: bounds.midY)
        let follow = editor.followFootnote
        defer { editor.followFootnote = follow }
        var clickedNumber: Int?
        var clickedAnchor: NSRange?
        editor.followFootnote = { number, range in
            clickedNumber = number
            clickedAnchor = range
            follow?(number, range)
        }
        guard editor.activateFootnote(atScreenPoint: point),
              clickedNumber == number, clickedAnchor == anchor else {
            throw WordTransferError.incompatible("单击正文上标未打开对应脚注。")
        }
        // Exercise the pane's return action with a different row, then switch back.
        let other = content.footnotes.keys.sorted().first { $0 != number }
        for target in [other, number].compactMap({ $0 }) {
            let preferred = target == number ? anchor : nil
            clickedNumber = nil
            clickedAnchor = nil
            guard let expected = content.footnoteRange(for: target, preferred: preferred),
                  editor.navigateToFootnote(target, in: content, preferred: preferred),
                  editor.selectedRange() == expected, clickedNumber == target, clickedAnchor == expected else {
                throw WordTransferError.incompatible("点击脚注后，列表高亮与正文上标未同步。")
            }
        }
    }

    func verificationPreview() throws -> Data? {
        try model.refreshPreview()
        return model.pdf
    }

    @discardableResult
    func verifyEditorWindow(enterEditing: Bool = true) throws -> WordBodyTextView {
        if enterEditing { model.isEditing = true }
        let deadline = Date().addingTimeInterval(4)
        func findEditor(in view: NSView) -> WordBodyTextView? {
            if let text = view as? WordBodyTextView, text.isEditable { return text }
            return view.subviews.lazy.compactMap(findEditor).first
        }
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            if let root = windowControllers.first?.window?.contentView,
               let editor = findEditor(in: root), editor.window != nil,
               editor.string.utf16.elementsEqual(model.content?.text.string.utf16 ?? "".utf16) {
                root.layoutSubtreeIfNeeded()
                return editor
            }
        } while Date() < deadline
        throw WordTransferError.incompatible("DOCX 编辑窗口没有显示正文编辑器。")
    }
}
