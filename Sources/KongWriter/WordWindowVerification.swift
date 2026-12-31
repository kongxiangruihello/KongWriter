import AppKit
import PDFKit
import SwiftUI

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

    private func verifyChineseLayoutAndNotes() throws {
        let ns = DocxTransfer.wordNamespace
        let noteDocument = try XMLDocument(xmlString: """
        <w:footnote xmlns:w="\(ns)" w:id="1"><w:p>
        <w:r><w:footnoteRef/><w:tab/></w:r><w:r><w:t>甲</w:t></w:r>
        <w:r><w:rPr><w:b/></w:rPr><w:t>《万国公报》</w:t></w:r><w:r><w:t>乙</w:t></w:r>
        </w:p></w:footnote>
        """)
        guard let note = noteDocument.rootElement() else { throw WordTransferError.malformed }
        try WordCitation.update(note, lines: ["𠮷《万国公报》卷三"])
        let nodes = try note.nodes(forXPath: ".//*[local-name()='t']")
        let bold = try note.nodes(forXPath: ".//*[local-name()='r'][.//*[local-name()='b']]/*[local-name()='t']")
        guard nodes.compactMap({ $0.stringValue }) == ["𠮷", "《万国公报》", "卷三"],
              bold.first?.stringValue == "《万国公报》",
              try note.nodes(forXPath: ".//*[local-name()='tab']").count == 1,
              try note.nodes(forXPath: ".//*[local-name()='footnoteRef']").count == 1 else {
            throw WordTransferError.incompatible("脚注多处校订未保留原书名格式或编号。")
        }
        let xml = ["Body", "Body", "Other"].map { id in
            """
            <w:p><w:pPr><w:pStyle w:val="\(id)"/><w:spacing w:before="240" w:after="160"/>
            <w:contextualSpacing/><w:autoSpaceDE/><w:autoSpaceDN/></w:pPr><w:r><w:t>A𠮷1</w:t></w:r></w:p>
            """
        }.joined()
        let bodyDocument = try XMLDocument(xmlString: "<w:body xmlns:w=\"\(ns)\">\(xml)</w:body>", options: [])
        guard let body = bodyDocument.rootElement() else { throw WordTransferError.malformed }
        let preview = WordPreviewDocument(body: body, paragraphs: DocxTransfer.wordChildren(body, named: "p"),
            styles: nil, theme: nil, settings: nil, footnotes: nil, endnotes: nil, recordEdits: false,
            imagePart: { _ in nil }, runningPart: { _, _ in nil })
        guard let section = preview.sections.first else { throw WordTransferError.malformed }
        let rendered = NSMutableAttributedString(attributedString: section.text)
        _ = section.prepare(rendered)
        func style(_ i: Int) -> NSParagraphStyle? {
            rendered.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle
        }
        func kern(_ i: Int) -> Double {
            (rendered.attribute(.kern, at: i, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
        }
        guard rendered.length >= 14, rendered.string == section.text.string,
              kern(0) > 0, kern(1) > 0, kern(1) == kern(2),
              style(0)?.paragraphSpacingBefore == 12, style(0)?.paragraphSpacing == 0,
              style(5)?.paragraphSpacingBefore == 0, style(5)?.paragraphSpacing == 8,
              style(10)?.paragraphSpacingBefore == 4 else {
            throw WordTransferError.incompatible("扩展汉字间距或同样式段距不正确。")
        }
    }

    private func verifyParagraphTools(_ file: WordOriginalFile) throws {
        var settings = WordParagraphSettings()
        settings.selectLineMode(.oneAndHalf, em: 12)
        settings.selectLineMode(.exact, em: 12)
        guard settings.lineValue == 18 else { throw WordTransferError.malformed }
        settings.before = .init(value: 6)
        settings.after = .init(value: 0.5, relative: true)
        settings.special = "firstLine"
        settings.offset = .init(value: 2, relative: true)
        let sample = try WordParagraphSample.render(settings, sample: "汉É字2026", em: 12)
        let i = (sample.string as NSString).range(of: "汉").location
        guard i != NSNotFound, let layout = sample.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle,
              layout.minimumLineHeight == 18, layout.maximumLineHeight == 18,
              layout.firstLineHeadIndent == 24, layout.paragraphSpacingBefore == 6, layout.paragraphSpacing == 9,
              (sample.attribute(.kern, at: i, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0 > 0
        else { throw WordTransferError.incompatible("行距、首行缩进、段距或中西文预览不一致。") }
        let first = NSRange(location: 0, length: 0)
        for mode in [WordParagraphSettings.LineMode.exact, .atLeast, .multiple] {
            settings.selectLineMode(mode, em: 12)
            if mode == .multiple { settings.lineValue = 1.25 }
            let change = WordParagraphChange(initial: file.paragraphSettings(at: 0), current: settings)
            let next = try file.applying(.paragraph(change), to: first)
            guard let saved = try DocxTransfer.openOriginal(next.encoded()).original,
                  saved.paragraphSettings(at: 0).lineMode == mode,
                  saved.paragraphSettings(at: 0).lineValue == settings.lineValue,
                  saved.text.string == file.text.string, saved.footnotes == file.footnotes
            else { throw WordTransferError.incompatible("行距回读失败。") }
        }
        let resolver = WordPreviewStyles(styles: nil, theme: nil, settings: nil)
        let heading = try XMLElement(xmlString: "<w:pPr xmlns:w=\"\(DocxTransfer.wordNamespace)\"><w:outlineLvl w:val=\"1\"/></w:pPr>")
        let attrs = resolver.paragraph(heading).attributes
        guard let initial = attrs[.wordParagraphSettings] as? WordParagraphSettings,
              initial.switches["keepNext"] == true, initial.switches["keepLines"] == true else { throw WordTransferError.malformed }
        var detached = initial
        detached.switches["keepNext"] = false
        detached.switches["keepLines"] = false
        try WordParagraphChange(initial: initial, current: detached).apply(to: heading)
        let changed = resolver.paragraph(heading).attributes
        guard changed[.wordKeepNext] == nil, changed[.wordPreviewKeepLines] == nil else { throw WordTransferError.malformed }

        let view = WordBodyTextView(usingTextLayoutManager: true)
        view.isEditable = true
        view.textStorage?.setAttributedString(file.text)
        var applications = 0
        view.formatCommand = { _ in applications += 1 }
        view.setSelectedRange(NSRange(location: 0, length: 1))
        view.useBrush(repeatUse: true)
        view.brush.apply(to: view)
        view.brush.apply(to: view)
        guard applications == 2, view.brush.continuous else { throw WordTransferError.malformed }
        view.cancelOperation(nil)
        guard view.brush.sample == nil, !view.brush.continuous else { throw WordTransferError.malformed }
        view.useBrush()
        view.brush.apply(to: view)
        guard applications == 3, view.brush.sample == nil else { throw WordTransferError.malformed }
        Swift.print("Word paragraph tools: preview, spacing roundtrip, heading pagination and continuous brush passed.")
    }

    private func verifyEditingTools(_ file: WordOriginalFile) throws {
        let first = NSRange(location: 0, length: 1)
        let target = NSRange(location: file.text.length - 1, length: 1)
        let tinted = try file.applying(.ink("C00000"), to: first)
        let marked = try tinted.applying(.highlight("yellow"), to: first)
        let brush = WordBrush()
        brush.capture(marked.text.attributes(at: 0, effectiveRange: nil))
        guard let paint = brush.sample else { throw WordTransferError.malformed }
        let probe = KongWriterWordDocument()
        defer { probe.close() }
        probe.model.content = marked
        let undo = UndoManager()
        undo.groupsByEvent = false
        probe.undoManager = undo
        undo.beginUndoGrouping()
        try probe.apply(paint, to: target)
        undo.endUndoGrouping()
        guard let painted = probe.model.content, undo.canUndo else { throw WordTransferError.malformed }
        undo.undo()
        guard probe.model.content === marked else { throw WordTransferError.incompatible("格式刷撤销失败。") }
        undo.redo()
        guard probe.model.content === painted else { throw WordTransferError.incompatible("格式刷重做失败。") }
        let spaced = try painted.applying(.lineSpacing(360), to: first)
        guard let saved = try DocxTransfer.openOriginal(spaced.encoded()).original,
              saved.footnotes == file.footnotes, saved.text.string == file.text.string,
              saved.paragraphSettings(at: 0).lineMode == .oneAndHalf,
              saved.text.attribute(.wordHighlight, at: target.location, effectiveRange: nil) as? String == "yellow",
              DocxTransfer.rgbHex(saved.text.attribute(.foregroundColor, at: target.location, effectiveRange: nil) as? NSColor) == "C00000"
        else { throw WordTransferError.incompatible("格式刷或行距回读失败。") }
        let clear = try saved.applying(.clear, to: target)
        guard clear.text.attribute(.wordHighlight, at: target.location, effectiveRange: nil) == nil,
              clear.text.attribute(.wordHighlight, at: 0, effectiveRange: nil) as? String == "yellow",
              clear.paragraphSettings(at: 0).lineMode == .oneAndHalf,
              WordSmartPaste.joined("林乐\r\n知。\n第二段\n\nNew\nYork") == "林乐知。\n第二段\n\nNew York",
              WordSmartPaste.joined("甲\t乙\n丙\t丁\n  缩进") == "甲\t乙\n丙\t丁\n  缩进",
              WordSmartPaste.normalized("甲\r\n乙") == "甲\n乙" else { throw WordTransferError.malformed }
    }

    private func verifyStructure(_ file: WordOriginalFile) throws {
        let original = file.text.string
        let extra = "\n引言\n缘起\n材料\n结语"
        let append = WordTextReplacement(range: NSRange(location: file.text.length, length: 0), value: extra)
        var book = try file.structuralEdit(append, expected: original + extra)
        for (name, depth) in [("引言", 1), ("缘起", 2), ("材料", 3), ("结语", 1)] {
            let range = (book.text.string as NSString).range(of: name)
            book = try book.applying(.style("Heading\(depth)", depth), to: range)
        }
        let first = NSRange(location: 0, length: 0)
        book = try book.applying(.indent("firstLine", 200), to: first)
        guard book.paragraphSettings(at: 0).offset.value == 2, book.paragraphSettings(at: 0).offset.relative
        else { throw WordTransferError.incompatible("首行缩进未按字符保存。") }
        let numbered = try book.applying(.structure(.number), to: first)
        let contents = try numbered.applying(.structure(.contents), to: first)
        let again = try contents.applying(.structure(.number), to: first)
        let updated = try again.applying(.structure(.contents), to: first)
        guard let saved = try DocxTransfer.openOriginal(updated.encoded()).original,
              saved.text.string == contents.text.string, saved.footnotes == file.footnotes,
              saved.text.string.hasPrefix("目录\n1　引言\n1.1　缘起\n1.1.1　材料\n2　结语\n"),
              WordOutlineItem.read(saved.text, proof: nil).map(\.depth) == [1, 2, 3, 1]
        else { throw WordTransferError.incompatible("目录和标题编号回读失败。") }
        let outline = WordChapterIndex(saved.text)
        func change(_ source: WordOriginalFile, _ edit: WordChapter.Edit) throws -> WordOriginalFile {
            let chapter = WordChapter(depths: WordChapterIndex(source.text).depths, edit: edit)
            let next = try source.applying(.structure(.chapter(chapter)), to: first)
            guard let reopened = try DocxTransfer.openOriginal(next.encoded()).original else { throw WordTransferError.malformed }
            return reopened
        }
        let moved = try change(saved, .move(0, 3))
        let restored = try change(moved, .move(1, 0))
        let nested = try change(saved, .level(3, 1))
        guard outline.visible([0]) == [0, 3], outline.counts[0] > outline.counts[1],
              outline.total == WritingMetrics.measure(saved.text.string),
              moved.text.string.hasPrefix("目录\n1　结语\n2　引言\n2.1　缘起\n2.1.1　材料\n"),
              restored.text.string == saved.text.string,
              WordChapterIndex(nested.text).depths == [1, 2, 3, 2],
              try change(nested, .level(3, -1)).text.string == saved.text.string,
              (try? change(saved, .move(0, 2))) == nil, (try? change(saved, .level(0, 1))) == nil
        else { throw WordTransferError.incompatible("大纲移动、层级、统计或自动目录校验失败。") }
        var annotated = book
        for name in ["引言", "结语"] {
            let anchor = (annotated.text.string as NSString).range(of: name)
            let data = try annotated.encoded(selection: anchor, citation: name + "注")
            guard let next = try DocxTransfer.openOriginal(data).original else { throw WordTransferError.malformed }
            annotated = next
        }
        let reordered = try change(annotated, .move(3, 0))
        guard reordered.footnotes[annotated.footnotes.count] == "引言注",
              reordered.footnotes[annotated.footnotes.count - 1] == "结语注",
              try change(reordered, .move(0, 1)).text.string == annotated.text.string
        else { throw WordTransferError.incompatible("章节脚注未同步移动。") }
        Swift.print("Word navigation: subtree moves, levels, counts, numbering, TOC and note identity passed.")
        let split = WordTextReplacement(range: NSRange(location: saved.text.length, length: 0), value: "\n续文")
        let continued = try saved.structuralEdit(split, expected: saved.text.string + split.value)
        guard WordOutlineItem.read(continued.text, proof: nil).count == 4 else { throw WordTransferError.malformed }
        let clean = try saved.applying(.structure(.removeContents), to: first).applying(.structure(.unnumber), to: first)
        guard clean.text.string == original + extra, clean.footnotes == file.footnotes else {
            throw WordTransferError.incompatible("移除目录和编号时正文发生变化。")
        }
    }

    private func verifyInlineFormatting(_ file: WordOriginalFile) throws {
        let full = NSRange(location: 0, length: file.text.length)
        let marked = try file.applying(.strike(true), to: full)
        let first = NSRange(location: 0, length: 1)
        let raised = try marked.applying(.vertical(.superscript), to: first)
        let lowered = try raised.applying(.vertical(.subscriptText), to: first)
        let normal = try lowered.applying(.vertical(.baseline), to: first)
        guard let saved = try DocxTransfer.openOriginal(normal.encoded()).original,
              saved.text.string == file.text.string, saved.footnotes == file.footnotes,
              WordTextStyle.raised.active(raised.text.attributes(at: 0, effectiveRange: nil)),
              WordTextStyle.lowered.active(lowered.text.attributes(at: 0, effectiveRange: nil)),
              !WordTextStyle.lowered.active(saved.text.attributes(at: 0, effectiveRange: nil)),
              WordTextStyle.strike.active(saved.text.attributes(at: 0, effectiveRange: nil)),
              WordTextStyle.strike.active(saved.text.attributes(at: full.length - 1, effectiveRange: nil)),
              let number = saved.footnotes.keys.first, let marker = saved.footnoteRange(for: number),
              !WordTextStyle.strike.active(saved.text.attributes(at: marker.location, effectiveRange: nil))
        else { throw WordTransferError.incompatible("正文格式或脚注保护校验失败。") }
    }

    private func verifyContinuousPaper() throws {
        let doc = try KongWriterWordDocument.create()
        defer { doc.close() }
        let view = try doc.verifyEditorWindow()
        guard let paper = view.paper, let manager = view.textLayoutManager,
              let undo = view.undoManager, view.textContainer?.exclusionPaths.isEmpty == false else {
            throw WordTransferError.incompatible("新文稿未启用连续纸张。")
        }
        let sample = (1...90).map { "第\($0)段 学而时习之" }.joined(separator: "\n")
        view.insertText(sample, replacementRange: NSRange(location: 0, length: 0))
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        manager.ensureLayout(for: manager.documentRange)
        var previous: CGFloat = 0
        var boundary: Int?
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: [.ensuresLayout]) { fragment in
            let y = fragment.layoutFragmentFrame.minY
            if y - previous > 0.6 * (paper.stride - paper.bodyHeight) {
                boundary = manager.offset(from: manager.documentRange.location, to: fragment.rangeInElement.location)
                return false
            }
            previous = y
            return true
        }
        guard let boundary, boundary > 3, boundary + 2 < sample.utf16.count, doc.verificationText() == sample else {
            throw WordTransferError.incompatible("连续正文没有跨过纸张页边距。")
        }
        let range = NSRange(location: boundary - 3, length: 5)
        // The command-line probe runs without NSApplication.run. End the synthetic
        // paste event explicitly before exercising the independent user deletion.
        view.breakUndoCoalescing()
        undo.removeAllActions()
        view.setSelectedRange(range)
        view.deleteBackward(nil)
        let expected = (sample as NSString).replacingCharacters(in: range, with: "")
        guard doc.verificationText() == expected else { throw WordTransferError.incompatible("跨页删除未写回。") }
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        view.breakUndoCoalescing()
        guard undo.canUndo else { throw WordTransferError.incompatible("正文删除未登记撤销操作。") }
        undo.undo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard doc.verificationText() == sample, view.string == sample else {
            throw WordTransferError.incompatible("跨页撤销未恢复，编辑器 \(view.string.utf16.count)，文稿 \(doc.verificationText()?.utf16.count ?? -1)，预期 \(sample.utf16.count)。")
        }
        undo.redo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard doc.verificationText() == expected, view.string == expected else {
            throw WordTransferError.incompatible("跨页重做未同步。")
        }
        undo.undo()
        RunLoop.current.run(until: Date().addingTimeInterval(0.15))
        guard let restored = doc.model.content, view.string == sample,
              try DocxTransfer.openOriginal(restored.encoded()).original?.text.string == sample else {
            throw WordTransferError.incompatible("撤销后 DOCX 与屏幕内容不一致。")
        }
        view.setSelectedRange(NSRange(location: boundary, length: 0))
        let current = NSRange(location: NSNotFound, length: 0)
        view.setMarkedText("xue", selectedRange: NSRange(location: 3, length: 0), replacementRange: current)
        guard view.hasMarkedText(), doc.verificationText() == sample else { throw WordTransferError.malformed }
        view.insertText("学", replacementRange: current)
        let result = (sample as NSString).replacingCharacters(in: NSRange(location: boundary, length: 0), with: "学")
        guard doc.verificationText() == result, let content = doc.model.content,
              try DocxTransfer.openOriginal(content.encoded()).original?.text.string == result else {
            throw WordTransferError.incompatible("跨页中文输入或 DOCX 回读失败。")
        }
        guard let window = view.window, window.makeFirstResponder(view),
              let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                  windowNumber: window.windowNumber, context: nil, characters: "f", charactersIgnoringModifiers: "f",
                  isARepeat: false, keyCode: 3) else { throw WordTransferError.malformed }
        let oldWidth = view.bounds.width
        guard view.performKeyEquivalent(with: event) else { throw WordTransferError.incompatible("查找快捷键未响应。") }
        let deadline = Date().addingTimeInterval(3)
        while view.bounds.width >= oldWidth - 150 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        guard view.bounds.width < oldWidth - 150, view.string == result else {
            throw WordTransferError.incompatible("查找面板未显示或影响正文。")
        }
        Swift.print("Word find panel opened with Command-F and preserved the editor.")
        Swift.print("Continuous paper: native page gap, cross-page delete, undo, IME commit and DOCX readback passed.")
    }

    private func verifyMouseTransfer(_ file: WordOriginalFile, withNote noted: WordOriginalFile) throws {
        let range = NSRange(location: 1, length: 3)
        let transfer = WordSelectionTransfer(source: .selection(range, copy: false),
                                             destination: NSRange(location: file.text.length, length: 0))
        let (moved, selected) = try transfer.apply(to: file)
        guard moved.text.string == "甲乙林乐知", selected == NSRange(location: 2, length: 3),
              WordTextStyle.bold.active(moved.text.attributes(at: 2, effectiveRange: nil)),
              file.text.string == "甲林乐知乙" else { throw WordTransferError.incompatible("移动文字后选区或格式有误。") }
        let copy = WordSelectionTransfer(source: .selection(selected, copy: true),
                                         destination: NSRange(location: 0, length: 0))
        let (copied, _) = try copy.apply(to: moved)
        guard copied.text.string == "林乐知甲乙林乐知", let anchor = noted.footnoteRange(for: 1) else {
            throw WordTransferError.incompatible("复制文字失败。")
        }
        do {
            let bad = WordSelectionTransfer(source: .selection(anchor, copy: false),
                                            destination: NSRange(location: 0, length: 0))
            _ = try bad.apply(to: noted)
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}
        let rtf = NSMutableAttributedString(string: "学术\n𠮷A", attributes: [.font: NSFont.systemFont(ofSize: 14)])
        rtf.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 14), range: NSRange(location: 5, length: 1))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(try rtf.data(from: NSRange(location: 0, length: rtf.length),
                                   documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]), forType: .rtf)
        guard let value = WordSelectionTransfer.richText(from: board) else { throw WordTransferError.malformed }
        let paste = WordSelectionTransfer(source: .paste(value), destination: range)
        let (pasted, _) = try paste.apply(to: file)
        guard let result = try DocxTransfer.openOriginal(pasted.encoded()).original,
              result.text.string == "甲学术\n𠮷A乙",
              WordTextStyle.bold.active(result.text.attributes(at: 6, effectiveRange: nil)) else {
            throw WordTransferError.incompatible("保留源格式粘贴未通过 DOCX 回读。")
        }
        let doc = KongWriterWordDocument()
        defer { doc.close() }
        doc.model.content = file
        let undo = UndoManager()
        undo.groupsByEvent = false
        doc.undoManager = undo
        undo.beginUndoGrouping()
        _ = try doc.transferText(transfer)
        undo.endUndoGrouping()
        undo.undo()
        guard doc.model.content === file else { throw WordTransferError.incompatible("移动撤销未还原原件。") }
        undo.redo()
        guard doc.verificationText() == moved.text.string else { throw WordTransferError.malformed }
        Swift.print("Word selection transfer passed: styled move, copy, footnote protection, rich paste, undo and redo.")
    }

    private func verifyMouseSelection(_ view: WordBodyTextView) throws {
        guard let window = view.window else { throw WordTransferError.malformed }
        let sample = "KongWriter 中文𠮷 " + String(repeating: "学而时习之", count: 26) + "\n第二段"
        let text = sample as NSString
        let probe = WordBodyTextView(usingTextLayoutManager: true)
        probe.frame = NSRect(x: 0, y: 0, width: 320, height: 460)
        probe.textContainerInset = NSSize(width: 30, height: 14)
        probe.textContainer?.widthTracksTextView = true
        probe.isEditable = true
        probe.textStorage?.setAttributedString(NSAttributedString(string: sample, attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        guard let root = window.contentView else { throw WordTransferError.malformed }
        root.addSubview(probe)
        defer { probe.stopTrackingSelection(); probe.removeFromSuperview(); window.makeFirstResponder(view) }
        root.layoutSubtreeIfNeeded()
        if let manager = probe.textLayoutManager { manager.ensureLayout(for: manager.documentRange) }
        let word = probe.wordSpan(at: 2)
        let line = probe.visualLine(at: 2)
        let para = text.paragraphRange(for: NSRange(location: 2, length: 0))
        guard text.substring(with: word) == "KongWriter", line.location == 0,
              line.length > word.length, line.length < para.length else {
            throw WordTransferError.incompatible("单词或折行选区有误：\(word) / \(line) / \(para)")
        }
        let glyph = probe.firstRect(forCharacterRange: NSRange(location: 2, length: 1), actualRange: nil)
        var point = window.convertPoint(fromScreen: NSPoint(x: glyph.midX, y: glyph.midY))
        for (count, expected) in [(2, word), (3, para), (1, line)] {
            if count == 1 { point.x = probe.convert(NSPoint(x: 10, y: 0), to: nil).x }
            guard let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                       timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: count, pressure: 1),
                  probe.beginSelection(event), probe.selectedRange() == expected else {
                throw WordTransferError.incompatible("鼠标选区失败：\(count) / \(probe.selectedRange()) / \(expected)")
            }
            probe.stopTrackingSelection()
            probe.showSelectionBar()
            guard probe.selectionBar?.subviews.count == 6 else { throw WordTransferError.incompatible("浮动格式栏未显示。") }
            probe.hideSelectionBar()
        }
        var request: WordSelectionTransfer?
        probe.transferCommand = { request = $0 }
        probe.setSelectedRange(word)
        let from = window.convertPoint(fromScreen: NSPoint(x: glyph.midX, y: glyph.midY))
        let end = probe.firstRect(forCharacterRange: NSRange(location: text.length - 1, length: 1), actualRange: nil)
        let to = window.convertPoint(fromScreen: NSPoint(x: end.midX, y: end.midY))
        for copy in [false, true] {
            request = nil
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: type == .leftMouseDown ? from : to,
                       modifierFlags: copy ? [.option] : [], timestamp: 0, windowNumber: window.windowNumber,
                       context: nil, eventNumber: 2, clickCount: 1, pressure: 1) else { throw WordTransferError.malformed }
                switch type {
                case .leftMouseDown:
                    guard probe.beginSelection(event) else { throw WordTransferError.incompatible("拖动未开始。") }
                case .leftMouseDragged: probe.dragSelection(event)
                default: probe.endSelection(event)
                }
            }
            guard let request, case .selection(let selected, let duplicate) = request.source,
                  selected == word, copy == duplicate, request.destination.location >= NSMaxRange(para) else {
                throw WordTransferError.incompatible("鼠标拖动目标或复制模式有误。")
            }
        }
        Swift.print("Word mouse selection passed: word, paragraph, wrapped visual line and six selection tools.")
    }

    private func verifyWordFind(_ file: WordOriginalFile) throws {
        let doc = KongWriterWordDocument()
        defer { doc.close() }
        doc.model.content = file
        let undo = UndoManager()
        doc.undoManager = undo
        undo.groupsByEvent = false
        func run(_ query: WordFindQuery) throws -> WordFindResult {
            guard let current = doc.model.content else { throw WordTransferError.malformed }
            return try WordFindResult.search(query, revision: doc.model.searchRevision,
                sources: query.notes ? current.footnotes : [0: current.text.string])
        }
        let long = String(repeating: "𠮷 ABC abc xabc 甲乙\n", count: 2000)
        let exact = try WordFindResult.search(.init(text: "abc", exactCase: true, whole: true),
                                               revision: 0, sources: [0: long])
        let folded = try WordFindResult.search(.init(text: "abc", whole: true),
                                                revision: 0, sources: [0: long])
        guard exact.hits.count == 2000, folded.hits.count == 4000,
              exact.hits.last?.range == NSRange(location: long.utf16.count - "abc xabc 甲乙\n".utf16.count, length: 3) else {
            throw WordTransferError.incompatible("长文全字、大小写或 UTF-16 偏移错误。")
        }
        do {
            _ = try run(.init(text: "(", regex: true))
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}
        let protected = try run(.init(text: "1|乙", replacement: "改", regex: true))
        guard protected.hits.count == 2 else { throw WordTransferError.malformed }
        do {
            _ = try doc.replaceMatches(protected, index: nil)
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}
        guard doc.model.content === file, !undo.canUndo else { throw WordTransferError.malformed }
        let both = try run(.init(text: "(甲|乙)", replacement: "【$1】", regex: true))
        undo.beginUndoGrouping()
        let count = try doc.replaceMatches(both, index: nil)
        undo.endUndoGrouping()
        guard count == 2, doc.verificationText() == "【甲】林乐知1【乙】",
              let revised = doc.model.content, revised.footnotes == file.footnotes,
              WordTextStyle.bold.active(revised.text.attributes(at: 3, effectiveRange: nil)) else {
            throw WordTransferError.incompatible("批量替换丢失了格式或脚注。")
        }
        undo.undo()
        guard doc.model.content === file else { throw WordTransferError.incompatible("全部替换未一次撤销。") }
        do {
            _ = try doc.replaceMatches(both, index: 0)
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}
        undo.redo()
        guard doc.model.content === revised else { throw WordTransferError.malformed }
        let note = try run(.init(text: "万国公报", replacement: "万国公报·选刊", notes: true))
        guard note.hits.count == 1, note.hits.first?.note == 1 else { throw WordTransferError.malformed }
        undo.beginUndoGrouping()
        let changed = try doc.replaceMatches(note, index: 0)
        undo.endUndoGrouping()
        guard let updated = doc.model.content, changed == 1,
              let reopened = try DocxTransfer.openOriginal(updated.encoded()).original,
              reopened.text.string == revised.text.string, reopened.footnotes[1] == "《万国公报·选刊》" else {
            throw WordTransferError.incompatible("脚注替换未通过独立回读。")
        }
        undo.undo()
        guard doc.model.content === revised else { throw WordTransferError.malformed }
        Swift.print("Word find passed: 4000 matches, whole word, case, regex groups, stale results, protected rollback, notes, undo and redo.")
    }

    private func verifyWordNotes(_ file: WordOriginalFile) throws {
        let cursor = NSRange(location:6,length:0)
        var settings = WordNoteCommand()
        settings.edits = [1:"《万国公报》，卷二"]
        settings.numbering = "decimalEnclosedCircle"
        settings.start = 2
        settings.restart = "eachPage"
        settings.spacing = 300
        settings.size = 21
        settings.font = "Songti SC"
        settings.separator = "double"
        let styled = try file.applying(.notes(settings),to:cursor)
        let proof = try PageComposer.proof(for:DocxTransfer.previewOnly(styled.snapshot()))
        guard proof.labels[1] == "②", styled.footnotes[1] == settings.edits[1] else {
            throw WordTransferError.incompatible("脚注格式或编号回读异常。")
        }
        var link = WordNoteCommand()
        link.reference = 1
        let linked = try styled.applying(.notes(link),to:cursor)
        let mapped = try PageComposer.proof(for:DocxTransfer.previewOnly(linked.snapshot()))
        guard linked.footnoteNumber(at:6) == 1, mapped.labels == proof.labels,
              linked.footnotes.count == 1 else { throw WordTransferError.incompatible("交叉引用异常。") }
        var convert = WordNoteCommand()
        convert.conversion = "endnote"
        let end = try linked.applying(.notes(convert),to:cursor)
        guard end.footnotes.isEmpty, end.text.string.contains("《万国公报》，卷二") else {
            throw WordTransferError.incompatible("尾注转换异常。")
        }
        convert.conversion = "footnote"
        let back = try end.applying(.notes(convert),to:cursor)
        guard back.footnotes == linked.footnotes, back.text.string == linked.text.string, back.footnoteNumber(at:6) == 1 else {
            throw WordTransferError.incompatible("脚注往返转换异常。")
        }
        let long = try file.editingFootnote(1,source:String(repeating:"《万国公报》版本考证。",count:550))
        let pages = try PageComposer.proof(for:DocxTransfer.previewOnly(long.snapshot()))
        guard pages.pages.filter({ $0.contains(where:{ $0.note == 1 }) }).count >= 2 else {
            throw WordTransferError.incompatible("长脚注续排异常。")
        }
        Swift.print("Word notes: numbering, formatting, NOTEREF, conversion and continuation passed.")
    }

    private func verifyWordReview(_ file: WordOriginalFile) throws {
        let selected = (file.text.string as NSString).range(of:"林乐知")
        let original = file.text.string
        func review(_ file:WordOriginalFile, _ command:WordReviewAction) throws -> WordOriginalFile {
            let revised = try file.applying(.review(command,"审阅人"),to:selected)
            guard let result = try DocxTransfer.openOriginal(revised.encoded()).original,
                  result.footnotes == file.footnotes else { throw WordTransferError.malformed }
            return result
        }
        func notes(_ file:WordOriginalFile) throws -> [WordReviewItem] {
            let parsed = try WordReview(file)
            parsed.scan()
            return try WordReview.Comments(parsed).list()
        }
        let added = try review(file,.comment("核对《万国公报》 & 原刊"))
        guard let first = try notes(added).first,first.range == selected,first.author == "审阅人",
              first.text.contains("&"),added.text.string == original else { throw WordTransferError.incompatible("批注锚点回读失败。") }
        let edited = try review(added,.edit(first.id,"请补卷期"))
        let replied = try review(edited,.reply(first.id,"已核对"))
        let done = try review(replied,.resolve(first.id,true))
        let thread = try notes(done)
        guard thread.count == 2,thread[0].done,thread[0].text == "请补卷期",thread[1].parent == first.id,
              thread[1].range == selected,thread[1].text == "已核对" else {
            throw WordTransferError.incompatible("批注回复或解决状态没有保留。")
        }
        let active = try review(done,.resolve(first.id,false))
        let single = try review(active,.remove(thread[1].id))
        guard try notes(single).first?.done == false else { throw WordTransferError.malformed }
        let clean = try review(single,.remove(first.id))
        guard try notes(clean).isEmpty,clean.text.string == original else { throw WordTransferError.malformed }

        let probe = KongWriterWordDocument()
        defer { probe.close() }
        probe.model.content = done
        probe.model.tracking = true
        probe.model.reviewAuthor = "校订"
        let history = UndoManager()
        history.groupsByEvent = false
        probe.undoManager = history
        let change = WordTextReplacement(range:selected,value:"传教士")
        let expected = (original as NSString).replacingCharacters(in:selected,with:change.value)
        history.beginUndoGrouping()
        _ = try probe.editText(expected,proposed:change)
        history.endUndoGrouping()
        guard let revised = probe.model.content,history.canUndo else { throw WordTransferError.malformed }
        history.undo()
        guard probe.model.content === done else { throw WordTransferError.incompatible("修订撤销失败。") }
        history.redo()
        guard probe.model.content === revised else { throw WordTransferError.incompatible("修订重做失败。") }
        let parsed = try WordReview(revised)
        parsed.scan()
        guard parsed.items.map(\.kind) == ["del","ins"],parsed.items[0].text == "林乐知",parsed.items[1].text == "传教士",
              parsed.items[1].range == selected else { throw WordTransferError.incompatible("增删修订回读失败。") }
        let restored = try review(revised,.decide(nil,false))
        let accepted = try review(revised,.decide(nil,true))
        let partial = try review(revised,.decide(parsed.items[1].id,false))
        let remaining = try WordReview(partial)
        remaining.scan()
        guard restored.text.string == original,accepted.text.string == expected,
              try notes(restored).count == 2,try notes(accepted).first?.range == selected,
              remaining.items.count == 1,remaining.items.first?.kind == "del",
              WordTextStyle.bold.active(restored.text.attributes(at:selected.location,effectiveRange:nil)),
              WordTextStyle.bold.active(accepted.text.attributes(at:selected.location,effectiveRange:nil)) else {
            throw WordTransferError.incompatible("接受或拒绝修订时未保留批注、格式或正文。")
        }
        let insertion = WordTextReplacement(range:NSRange(location:NSMaxRange(selected),length:0),value:"𠮷")
        let continued = (expected as NSString).replacingCharacters(in:insertion.range,with:insertion.value)
        let next = try WordReview(revised,author:"校订").tracked(insertion,expected:continued)
        guard try review(next,.decide(nil,false)).text.string == original else { throw WordTransferError.malformed }
        let host = NSHostingView(rootView:WordReviewPane(model:probe.model,editor:nil,selection:selected,format:{ _,_ in },close:{}))
        host.frame = NSRect(x:0,y:0,width:280,height:540)
        host.layoutSubtreeIfNeeded()
        Swift.print("Word review: comment ranges, reply, resolve, edit, delete, track, accept, reject, undo, rich text and footnotes passed.")
    }

    private func verifyPageSetup(_ file: WordOriginalFile) throws {
        let extra = "\nSecondLeaf\nThirdLeaf"
        let append = WordTextReplacement(range:NSRange(location:file.text.length,length:0),value:extra)
        let book = try file.structuralEdit(append,expected:file.text.string+extra)
        let first = NSRange(location:0,length:0)
        let setup = try WordPageSetup(file:book,position:0,revision:0)
        setup.values.width = 297
        setup.values.height = 210
        setup.values.left = 28
        setup.values.right = 16
        setup.values.gutter = 6
        setup.values.mirror = true
        setup.values.first = true
        setup.values.even = true
        setup.values.numbering = "upperRoman"
        setup.values.restart = true
        setup.values.start = 3
        setup.values.labels = ["headerfirst":"Cover","headereven":"Even","headerdefault":"Odd",
                               "footerfirst":"P{页码}","footereven":"P{页码}","footerdefault":"P{页码}"]
        let layout = try book.applying(.setup(setup,.layout),to:first)
        let again = try WordPageSetup(file:layout,position:0,revision:1)
        guard again.values.labels == setup.values.labels, again.values.mirror, again.values.first, again.values.even,
              again.values.start == 3, again.values.landscape, again.values.numbering == "upperRoman" else {
            throw WordTransferError.incompatible("节属性、页码或页眉页脚未能完整回读。")
        }
        let host = NSHostingView(rootView:WordSetupSheet(draft:again,apply:{}))
        host.frame = NSRect(x:0,y:0,width:720,height:540)
        host.layoutSubtreeIfNeeded()
        var paged = layout
        for label in ["SecondLeaf","ThirdLeaf"] {
            let range = (paged.text.string as NSString).range(of:label)
            let split = try WordPageSetup(file:paged,position:range.location,revision:2)
            paged = try paged.applying(.setup(split,.page),to:range)
        }
        guard let preview = try DocxTransfer.openOriginal(paged.encoded()).preview,
              let section = preview.sections.first,
              abs(section.page.width-297*72/25.4) < 0.1, abs(section.page.height-210*72/25.4) < 0.1,
              abs(section.area(on:1).minX-34*72/25.4) < 0.1, abs(section.area(on:2).minX-16*72/25.4) < 0.1
        else { throw WordTransferError.incompatible("纸张尺寸或装订边距回读失败。") }
        let proof = try PageComposer.proof(for:preview)
        guard let pdf = PDFDocument(data:proof.data), pdf.pageCount == 3 else { throw WordTransferError.incompatible("手动分页未生成三页。") }
        for (i,expected) in [["Cover","PIII"],["Even","PIV"],["Odd","PV"]].enumerated() {
            let text = (pdf.page(at:i)?.string ?? "").filter { !$0.isWhitespace }
            guard expected.allSatisfy({ text.contains($0) }),
                  let header = proof.pages[i].first(where: { $0.running == "header" }),
                  abs(header.rect.minX-section.area(on:i+1).minX) < 0.1 else {
                throw WordTransferError.incompatible("页眉、页码或镜像页定位异常，第 \(i+1) 页。")
            }
        }
        let split = try layout.applying(.setup(again,.section),to:first)
        let second = (split.text.string as NSString).range(of:"SecondLeaf")
        let local = try WordPageSetup(file:split,position:second.location,revision:3)
        guard local.ordinal == 1, !local.values.restart else { throw WordTransferError.incompatible("新节没有续前节编号。") }
        local.values.width = 176
        local.values.height = 250
        local.values.labels["headerfirst"] = "Appendix"
        let revised = try split.applying(.setup(local,.layout),to:second)
        guard let final = try DocxTransfer.openOriginal(revised.encoded()).preview, final.sections.count == 2,
              final.sections[0].page.width > final.sections[1].page.width,
              final.sections[0].running["headerfirst"]?.label == "Cover",
              final.sections[1].running["headerfirst"]?.label == "Appendix",
              revised.text.string == book.text.string, revised.footnotes == book.footnotes else {
            throw WordTransferError.incompatible("分节设置未隔离或改变了正文。")
        }
        Swift.print("Word page setup: landscape, mirrored gutter, PAGE fields, running variants, manual breaks and independent sections passed.")
    }

    private func verifyMultiplePageChanges() throws {
        let sample = "甲林乐知乙"
        let base = try DocxTransfer.openOriginal(DocxTransfer.blankDocument())
        guard let original = base.original else { throw WordTransferError.malformed }
        let introduction = WordTextReplacement(range: NSRange(location: 0, length: 0), value: sample)
        let populated = try original.structuralEdit(introduction, expected: sample + original.text.string)
        let formatted = try populated.applying(.bold(true), to: NSRange(location: 1, length: 3))
        let withNote = try formatted.encoded(selection: NSRange(location: 4, length: 0), citation: "《万国公报》")
        guard let file = try DocxTransfer.openOriginal(withNote).original,
              !file.footnotes.isEmpty else { throw WordTransferError.malformed }
        try verifyWordFind(file)
        try verifyMouseTransfer(formatted, withNote: file)
        let headed = try file.editingRunning("header", value: "初稿")
        let revised = try headed.editingRunning("header", value: "林乐知 & 晚清")
        let finished = try revised.editingRunning("footer", value: "授课稿")
        let reopened = try DocxTransfer.openOriginal(finished.encoded())
        guard reopened.original?.footnotes == file.footnotes, reopened.original?.text.string == file.text.string,
              let layout = reopened.preview, layout.sections.first?.running["headerdefault"]?.label == "林乐知 & 晚清",
              layout.sections.first?.running["footerdefault"]?.label == "授课稿" else {
            throw WordTransferError.incompatible("页眉页脚写回后内容异常。")
        }
        let mapped = try PageComposer.proof(for: layout)
        guard mapped.count > 0, mapped.pages.first?.compactMap(\.running) == ["header", "footer"],
              mapped.line(at: 0)?.running == nil else { throw WordTransferError.malformed }
        try verifyInlineFormatting(file)
        try verifyParagraphTools(file)
        try verifyEditingTools(file)
        try verifyStructure(file)
        try verifyPageSetup(file)
        try verifyWordReview(file)
        try verifyWordNotes(file)
        let source = file.text.string
        let replacement = source.replacingOccurrences(of: "甲", with: "前言")
            .replacingOccurrences(of: "乙", with: "结语")
        let edits = try WordTextReplacement.pageChanges(from: source, to: replacement, base: 0)
        guard edits.count == 2 else { throw WordTransferError.malformed }
        try file.replaceValidated(edits[0])
        let first = try file.snapshot()
        try file.replaceValidated(edits[1])
        let latest = try file.snapshot()
        let repeated = try file.snapshot()
        let proof = try DocxTransfer.previewOnly(latest)
        let complete = try DocxTransfer.openOriginal(latest.original, replacing: latest.replacements)
        let intermediate = (source as NSString).replacingCharacters(in: edits[0].range, with: edits[0].value)
        guard first.replacements != latest.replacements, repeated.replacements == latest.replacements,
              try DocxTransfer.openOriginal(first.build()).original?.text.string == intermediate,
              let full = complete.preview, proof.editableSpans.isEmpty, !full.editableSpans.isEmpty,
              proof.sections.map({ $0.text.string }) == full.sections.map({ $0.text.string }),
              proof.footnoteIDs == full.footnoteIDs, !proof.notes.isEmpty,
              proof.notes.mapValues({ $0.string }) == full.notes.mapValues({ $0.string }) else {
            throw WordTransferError.incompatible("分页预览、恢复副本和当前编辑版本不一致。")
        }
        guard let check = try DocxTransfer.openOriginal(file.encoded()).original,
              check.text.string == replacement, check.footnotes == file.footnotes,
              let font = check.text.attribute(.font, at: 2, effectiveRange: nil) as? NSFont,
              font.fontDescriptor.symbolicTraits.contains(.bold) else {
            throw WordTransferError.incompatible("多处校订未保留中间的粗体和脚注。")
        }
        let cases = [("甲𠀀👩‍🏫乙", "新𠀀👩‍🏫尾"), ("甲甲丙乙乙", "乙丙甲"), ("e\u{301}中甲", "é中乙"),
                     ("甲" + String(repeating: "学", count: 9000) + "乙",
                      "左" + String(repeating: "学", count: 9000) + "右")]
        for (old, new) in cases {
            let reconstructed = NSMutableString(string: "前" + old + "后")
            for change in try WordTextReplacement.pageChanges(from: old, to: new, base: 1) {
                reconstructed.replaceCharacters(in: change.range, with: change.value)
            }
            guard (reconstructed as String).utf8.elementsEqual(("前" + new + "后").utf8) else {
                throw WordTransferError.malformed
            }
        }
        Swift.print("Multi-range page edits preserved bold text, footnotes and Unicode.")
    }

    func verifyPairedProof(_ editor: WordBodyTextView) throws {
        try verifyChineseLayoutAndNotes()
        try verifyMouseSelection(editor)
        try verifyMultiplePageChanges()
        try verifyContinuousPaper()
        guard let root = editor.window?.contentView else { throw WordTransferError.malformed }
        func find(_ view: NSView) -> WordProofView? {
            if let surface = view as? WordProofView { return surface }
            return view.subviews.lazy.compactMap(find).first
        }
        let initial = model.proof?.id
        model.paired = true
        defer { model.paired = false }
        model.invalidatePreview()
        model.invalidatePreview()
        let deadline = Date().addingTimeInterval(20)
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            if let failure = model.previewFailure { throw WordTransferError.incompatible(failure) }
            if !model.previewNeedsRefresh, find(root)?.proof?.id == model.proof?.id { break }
        } while Date() < deadline
        guard !model.previewNeedsRefresh, let proof = model.proof, proof.id != initial,
              let pane = find(root), pane.proof?.id == proof.id,
              let target = proof.line(at: (editor.string as NSString).range(of: "Second page").location),
              let page = pane.document?.page(at: target.page), page.string?.contains("Second page") == true else {
            throw WordTransferError.incompatible("同步预览未显示第二页新内容。")
        }
        for (i,mode) in [PDFDisplayMode.singlePageContinuous,.singlePage,.twoUp,.twoUpContinuous].enumerated() {
            pane.layoutPaper(zoom:0,gaps:true,arrangement:i)
            guard pane.displayMode == mode else { throw WordTransferError.incompatible("纸张预览模式切换失败。") }
        }
        pane.layoutPaper(zoom: 125, gaps: false)
        guard !pane.displaysPageBreaks, abs(pane.scaleFactor - 1.25) < 0.01 else {
            throw WordTransferError.incompatible("页面缩放或页间留白设置未生效。")
        }
        pane.layoutPaper(zoom: 0, gaps: true)
        pane.activate(page: target.page, point: CGPoint(x: target.rect.midX, y: target.rect.midY))
        // jumpBack schedules finishJump on the main actor. Wait for its selection
        // on busy CI machines without changing the expected document offset.
        let jumpDeadline = Date().addingTimeInterval(4)
        repeat {
            RunLoop.current.run(until: Date().addingTimeInterval(0.04))
            if let failure = model.previewFailure { throw WordTransferError.incompatible(failure) }
        } while editor.selectedRange().location != target.range.location && Date() < jumpDeadline
        guard editor.selectedRange().location == target.range.location else {
            throw WordTransferError.incompatible("预览未定位到正文。目标位置 \(target.range.location)，实际位置 \(editor.selectedRange().location)。")
        }
        let selected = NSRange(location: target.range.location, length: 2)
        editor.setSelectedRange(selected)
        let undo = editor.undoManager
        let canUndo = undo?.canUndo
        model.isEditing = false
        RunLoop.current.run(until: Date().addingTimeInterval(0.18))
        guard !editor.isEditable else { throw WordTransferError.malformed }
        model.isEditing = true
        guard try verifyEditorWindow(enterEditing: false) === editor, editor.selectedRange() == selected,
              editor.undoManager === undo, undo?.canUndo == canUndo else {
            throw WordTransferError.incompatible("切换预览后编辑状态丢失。")
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
        try model.exportPDF(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        var refused = false
        do { try model.exportPDF(to: url) } catch { refused = true }
        guard refused, try Data(contentsOf: url) == proof.data else {
            throw WordTransferError.incompatible("预览导出内容或保护已有文件的行为异常。")
        }
        let baseline = SaveBaseline()
        let oldBytes = Data("original".utf8), copyBytes = Data("copy".utf8)
        baseline.accept(oldBytes)
        try baseline.checkAndStage(existing: nil, output: copyBytes)
        guard baseline.confirm(copyBytes, commit: false), baseline.accepts(oldBytes),
              !baseline.accepts(copyBytes) else { throw WordTransferError.malformed }
        let before = editor.string
        let span = (before as NSString).range(of: "Second page")
        let line = WordProof.Hit(page: target.page, range: span, rect: target.rect, note: nil, picture: false)
        try editOnPage(line, revision: proof.id, value: "Second page 校订")
        guard let content = model.content,
              try DocxTransfer.openOriginal(content.encoded()).original?.text.string.contains("Second page 校订") == true
        else { throw WordTransferError.incompatible("页面修改未写回 DOCX。") }
        do {
            try editOnPage(line, revision: proof.id, value: "旧页")
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}
        guard let undoManager, undoManager.canUndo else { throw WordTransferError.malformed }
        undoManager.undo()
        guard model.content?.text.string == before else { throw WordTransferError.incompatible("页面修改撤销失败。") }
        try WordRecovery.flushAll()
        let long = String(repeating: "学术段落中的春秋经传。", count: 900)
        let expanded = before.replacingOccurrences(of: "Second page", with: long)
        try editText(expanded)
        try model.refreshPreview()
        let source = expanded as NSString
        let paragraph = source.range(of: long)
        guard let pages = model.proof, let first = pages.line(at: paragraph.location),
              let last = pages.line(at: NSMaxRange(paragraph) - 3), first.page < last.page,
              let range = WordProofPane.editRange(last.range, in: source, paragraph: true),
              range == paragraph else { throw WordTransferError.incompatible("跨页段落范围错误。") }
        let whole = WordProof.Hit(page: last.page, range: range, rect: last.rect, note: nil, picture: false)
        try editOnPage(whole, revision: pages.id, value: long + "校")
        guard let changed = model.content,
              try DocxTransfer.openOriginal(changed.encoded()).original?.text.string == expanded.replacingOccurrences(of: long, with: long + "校")
        else { throw WordTransferError.malformed }
        try editText(before)
        Swift.print("Cross-page paragraph editing, undo and DOCX reopen passed.")
        Swift.print("Page editing passed: DOCX reopen and stale revision protection.")
        Swift.print("Paired proof passed: background layout, return to source, selection, undo and exact PDF export.")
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
