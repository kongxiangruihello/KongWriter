import AppKit
import Foundation
import PDFKit
import UniformTypeIdentifiers

enum SourceVerification {
    @MainActor
    static func run() throws {
        let text = "《論語》𠮷\r\nCafe\u{301}\n"
        for encoding in SourceBytes.Encoding.allCases {
            let bytes = try SourceBytes.encode(text, as: encoding)
            let (decoded, detected) = try SourceBytes.decode(bytes)
            let rewritten = try SourceBytes.encode(decoded, as: detected)
            guard decoded == text, detected == encoding, rewritten == bytes else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        do {
            _ = try SourceBytes.decode(Data([0x00, 0xFF, 0xAA]))
            throw CocoaError(.fileReadCorruptFile)
        } catch let error as CocoaError where error.code == .fileReadInapplicableStringEncoding {}

        let original = FileWrapper(regularFileWithContents: Data(text.utf8))
        var draft = try SourceFile(original)
        draft.text += "新内容"
        guard try draft.write(existing: original).regularFileContents == Data(draft.text.utf8) else {
            throw CocoaError(.fileWriteUnknown)
        }
        do {
            let changed = FileWrapper(regularFileWithContents: Data("外部改动".utf8))
            _ = try draft.write(existing: changed)
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.incompatible {}

        let markdown = "# 論語\n\n**經學** [出處](https://example.com)\n\n| 甲 | 乙 |\n|---|---|\n| 1 | 2 |"
        let parsed = SourceMarkup.blocks(markdown, kind: .markdown)
        guard parsed.first?.style == .heading(1), parsed.last?.style == .table,
              parsed.contains(where: { String($0.text.characters).contains("經學 出處") }),
              parsed.allSatisfy({ $0.text.runs.allSatisfy { $0.link == nil } }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let html = """
        <!doctype html><html><head><title>hidden-title</title></head>
        <body><h1>先秦文獻</h1><p><strong>經學</strong> &amp; &#x8AD6;</p>
        <script>hidden-script</script><iframe src="https://example.com">hidden-frame</iframe>
        <img src="file:///tmp/test.png"><a href="javascript:alert(1)">可見文字</a>
        <table><tr><th>書目</th><td>卷一</td></tr></table>
        </body></html>
        """
        let rendered = SourceMarkup.blocks(html, kind: .html)
        let visible = rendered.map { String($0.text.characters) }.joined(separator: "\n")
        guard rendered.first?.style == .heading(1), rendered.last?.style == .table,
              visible.contains("經學 & 論"), visible.contains("可見文字"), !visible.contains("hidden-"),
              rendered.allSatisfy({ $0.text.runs.allSatisfy { $0.link == nil } }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let blank = try DocxTransfer.openOriginal(DocxTransfer.blankDocument())
        guard let word = blank.original, word.canEdit, word.text.length == 0,
              word.footnotes.isEmpty, word.canSetParagraphDefaults else {
            throw WordTransferError.incompatible("空白 Word 文档不可编辑或包含占位内容。")
        }
        try word.updateText("論語𠮷")
        let formatted = try word.encoded(format: .bold(true), selection: NSRange(location: 0, length: 2))
        guard try DocxTransfer.openOriginal(formatted).original?.text.string == "論語𠮷" else {
            throw WordTransferError.incompatible("新建 DOCX 首次输入或设置格式失败。")
        }
        print("Blank DOCX is editable, preserves Unicode and supports formatting the first run.")
        try verifyPlainTextTools()
        try verifyMarkupTools()
        try verifyLiveMarkdown()
        try HTMLVerification.run()
        print("Source format encoding, safe markup preview and headings passed.")
    }

    @MainActor
    private static func verifyLiveMarkdown() throws {
        let source = "# 論語\r\n**經學𠮷** *修己* [出處](https://example.org)\n~~~\n# 原樣\n~~~\n末段"
        let ns = source as NSString
        let view = MarkdownTextView(usingTextLayoutManager: true)
        view.isRichText = false
        view.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        view.string = source
        let selected = ns.range(of: "經學𠮷")
        view.setSelectedRange(selected)
        view.presentation.configure(view, size: 16, immersive: false)
        guard let storage = view.textStorage else { throw CocoaError(.fileReadUnknown) }
        func size(_ token: String) -> CGFloat {
            (storage.attribute(.font, at: ns.range(of: token).location, effectiveRange: nil) as? NSFont)?.pointSize ?? -1
        }
        guard view.string.utf8.elementsEqual(source.utf8), view.selectedRange() == selected,
              size("論語") > 16, size("#") < 1, size("**") < 1, size("https") < 1,
              size("# 原樣") > 10, size("末段") == 16,
              storage.attribute(.obliqueness, at: ns.range(of: "修己").location, effectiveRange: nil) != nil,
              let bold = storage.attribute(.font, at: selected.location, effectiveRange: nil) as? NSFont,
              NSFontManager.shared.traits(of: bold).contains(.boldFontMask) else {
            throw WordTransferError.incompatible("Markdown 原位排版或选区有误。")
        }
        view.presentation.configure(view, size: 16, immersive: true)
        let last = ns.range(of: "末段").location
        guard view.immersive, view.textContainerInset.width >= 100,
              storage.attribute(.foregroundColor, at: last, effectiveRange: nil) as? NSColor == NSColor.textColor else {
            throw WordTransferError.incompatible("沉浸式写作默认应清晰显示全文。")
        }
        view.presentation.configure(view, size: 16, immersive: true, focusParagraph: true)
        let dimmed = storage.attribute(.foregroundColor, at: last, effectiveRange: nil) as? NSColor
        view.setSelectedRange(NSRange(location: last, length: 0))
        view.presentation.refresh(view)
        guard view.immersive, view.textContainerInset.width >= 100,
              dimmed != storage.attribute(.foregroundColor, at: last, effectiveRange: nil) as? NSColor,
              view.string == source else { throw WordTransferError.incompatible("沉浸式写作段落聚焦错误。") }
        view.presentation.configure(view, size: 16, immersive: false)
        view.setSelectedRange(selected)
        view.applyMarkdown(.bold)
        guard view.string == source.replacingOccurrences(of: "**", with: "") else { throw CocoaError(.fileWriteUnknown) }
        view.applyMarkdown(.bold)
        guard view.string == source, view.selectedRange() == selected,
              MarkupTools.edit(.heading(2), kind: .markdown, source: source, selection: ns.range(of: "論語"))?.text == "## 論語\r\n",
              MarkupTools.edit(.heading(0), kind: .markdown, source: source, selection: ns.range(of: "論語"))?.text == "論語\r\n" else {
            throw WordTransferError.incompatible("Markdown 快捷命令未保留正文。")
        }
        print("Live Markdown styling, focus movement, source integrity and formatting toggles passed.")
    }

    @MainActor
    private static func verifyMarkupTools() throws {
        let selection = NSRange(location: 0, length: 4)
        let list = MarkupTools.edit(.ordered, kind: .markdown, source: "甲\r\n乙", selection: selection)
        let title = MarkupTools.edit(.heading(2), kind: .markdown, source: "論語", selection: NSRange(location: 0, length: 2))
        let code = MarkupTools.edit(.codeBlock, kind: .html, source: "<tag>&", selection: NSRange(location: 0, length: 6))
        let html = WriterSourceKind.html.initialText
        guard list?.text == "1. 甲\r\n2. 乙", title?.text == "## 論語",
              code?.text == "<pre><code>&lt;tag&gt;&amp;</code></pre>",
              let caret = MarkupTools.bodyStart(in: html),
              (html as NSString).substring(to: caret).hasSuffix("<body>\n"),
              MarkupTools.markdownHeadings(in: "# 第一章\n\n~~~\n# 不在目录\n~~~\n## 第二节").map(\.title) == ["第一章", "第二节"] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let formatted = try MarkupTools.exportText("# 標題\n\n**正文**", kind: .markdown)
        let visibleHTML = try MarkupTools.exportText("<h2>論語</h2><script>hidden</script><p>經學</p>", kind: .html)
        guard formatted.string == "標題\n正文",
              formatted.attribute(.writerParagraphStyle, at: 0, effectiveRange: nil) as? String == "heading1",
              visibleHTML.string == "論語\n經學" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("Markdown and HTML toolbar commands, outline, and inert formatted export passed.")
    }

    @MainActor
    private static func verifyPlainTextTools() throws {
        let text = "甲𠮷\r\n\r\n乙"
        let first = NSRange(location: 0, length: 3)
        let second = NSRange(location: 7, length: 1)
        let moved = PlainTextTools.paragraph(.down, text: text, selection: first)
        let raised = PlainTextTools.paragraph(.up, text: text, selection: second)
        let merged = PlainTextTools.paragraph(.merge, text: text, selection: first)
        let split = PlainTextTools.paragraph(.split, text: text, selection: first)
        guard moved?.text == "乙\r\n\r\n甲𠮷", moved?.selection == NSRange(location: 5, length: 3),
              raised?.text == moved?.text, raised?.selection == NSRange(location: 0, length: 1),
              merged?.range == NSRange(location: 3, length: 4), merged?.text == " ",
              split?.text == "\r\n\r\n", split?.selection.location == 4,
              PlainTextTools.paragraph(.up, text: text, selection: first) == nil,
              PlainTextTools.joinLines("  甲 \r\n乙\t\r\n\r\nbook-\r\nmark  here", dehyphenate: true, compactSpaces: true)
                == "甲乙\r\n\r\nbookmark here" else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: directory) }
        let pdf = directory.appendingPathComponent("plain.pdf")
        let word = directory.appendingPathComponent("plain.docx")
        try PlainTextTools.ExportFormat.pdf.write("纯文本导出\n第二行", to: pdf)
        try PlainTextTools.ExportFormat.word.write("纯文本导出\n第二行", to: word)
        guard PDFDocument(url: pdf)?.string?.contains("纯文本导出") == true,
              try DocxTransfer.read(word).text.string.contains("第二行") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        do {
            try PlainTextTools.ExportFormat.word.write("覆盖", to: word)
            throw CocoaError(.fileWriteUnknown)
        } catch WordTransferError.cannotOverwrite {}
        print("Plain text paragraph tools, paste cleanup, and protected PDF/DOCX export passed.")
    }
}


@MainActor
enum SourceWindowVerification {
    static func run(in directory: URL) async {
        let receipt = directory.appendingPathComponent("source-windows.txt")
        do {
            try await Task.sleep(for: .milliseconds(350))
            try await verifySoftwareUpdateMenu()
            try await verifyNewWordDocument(in: directory)
            var results: [String] = []
            for kind in WriterSourceKind.allCases {
                log("Creating " + kind.rawValue)
                let created = KongWriterSourceDocument.create(kind)
                log("Created native document " + kind.rawValue)
                try await Task.sleep(for: .milliseconds(300))
                let createdKind = try created.verifyVisibleEditor()
                results.append("new-" + createdKind.rawValue)
                created.close()

                let url = directory.appendingPathComponent("sample." + kind.suffix)
                log("Opening " + kind.rawValue)
                let opened = try KongWriterSourceDocument.open(url, as: kind)
                log("Opened native document " + kind.rawValue)
                try await Task.sleep(for: .milliseconds(300))
                let openedKind = try opened.verifyVisibleEditor()
                results.append("open-" + openedKind.rawValue)
                let editor = try opened.verificationEditor()
                let before = editor.string
                let originalFrame = editor.window?.frame
                if kind != .html {
                    guard let md = editor as? WritingTextView, let window = md.window,
                          window.makeFirstResponder(md) else { throw CocoaError(.fileReadUnknown) }
                    func command(_ key: String, code: UInt16) throws {
                        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                                          timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                          characters: key, charactersIgnoringModifiers: key,
                                                          isARepeat: false, keyCode: code),
                              window.performKeyEquivalent(with: event) else {
                            throw WordTransferError.incompatible("快捷键未送达写作编辑区。")
                        }
                    }
                    md.setSelectedRange(NSRange(location: 0, length: 4))
                    if kind == .markdown {
                        try command("b", code: 11)
                        try await Task.sleep(for: .milliseconds(80))
                        guard md.string.hasPrefix("**Kong**") else { throw CocoaError(.fileWriteUnknown) }
                        try command("b", code: 11)
                    } else if md is MarkdownTextView { throw CocoaError(.fileReadUnknown) }
                    let originalSelection = md.selectedRange()
                    try command("d", code: 2)
                    try await waitForScreen(window, full: true)
                    guard md.immersive, md.string == before, md.selectedRange() == originalSelection,
                          try opened.verificationEditor() === md else {
                        throw WordTransferError.incompatible("进入沉浸式写作后编辑状态未保留。")
                    }
                }
                let caret = min(4, before.utf16.count)
                editor.setSelectedRange(NSRange(location: caret, length: 0))
                editor.insertText("续写𠮷", replacementRange: editor.selectedRange())
                if kind == .html {
                    guard let html = editor as? HTMLTextView else { throw CocoaError(.fileReadUnknown) }
                    try await HTMLVerification.verifyWindow(html)
                    html.setSelectedRange(NSRange(location: html.string.utf16.count, length: 0))
                    html.insertText("""
                    <meta charset="utf-8"><link rel="stylesheet" href="./page.css">
                    <p>浏览器预览𠮷</p>
                    <script>
                    window.addEventListener("load", () => {
                        const style = getComputedStyle(document.querySelector(".note"));
                        document.body.dataset.preview = style.display + "|" + style.color;
                    });
                    </script>
                    """, replacementRange: html.selectedRange())
                    let preview = try await html.browserPreviewURL()
                    guard preview.standardizedFileURL == url.standardizedFileURL.resolvingSymlinksInPath(),
                          try String(contentsOf: preview, encoding: .utf8) == html.string else {
                        throw WordTransferError.incompatible("浏览器预览未使用最新 HTML 内容或原始路径。")
                    }
                    log("Saved HTML browser preview uses the original URL with the latest edits.")
                }
                let expected = editor.string
                guard expected != before else { throw CocoaError(.fileWriteUnknown) }
                let deadline = Date().addingTimeInterval(9)
                while Date() < deadline {
                    if (try? String(contentsOf: url, encoding: .utf8)) == expected { break }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard try String(contentsOf: url, encoding: .utf8) == expected else { throw CocoaError(.fileWriteUnknown) }
                if let md = editor as? WritingTextView, let window = md.window, let originalFrame {
                    let selection = md.selectedRange()
                    guard let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                        isARepeat: false, keyCode: 53) else { throw CocoaError(.fileReadUnknown) }
                    window.sendEvent(escape)
                    try await waitForScreen(window, full: false)
                    guard !md.immersive, md.string == expected, md.selectedRange() == selection,
                          abs(window.frame.width - originalFrame.width) < 2,
                          abs(window.frame.height - originalFrame.height) < 2 else {
                        throw WordTransferError.incompatible("退出沉浸式写作后窗口大小或选区未恢复。")
                    }
                    log(kind.rawValue + " immersive writing entered full screen, autosaved, and restored the window and selection on Escape.")
                }
                editor.setSelectedRange(NSRange(location: caret, length: 0))
                WriterWorkspace.shared.persist()
                opened.close()
                let resumed = try KongWriterSourceDocument.open(url, as: kind)
                try await Task.sleep(for: .milliseconds(300))
                let resumedEditor = try resumed.verificationEditor()
                guard resumedEditor.selectedRange().location == caret, resumedEditor.string == expected else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                resumed.close()
            }
            // Finish the editor checks before handing focus to a fresh browser.
            let browserDocument = KongWriterSourceDocument.create(.html)
            try await Task.sleep(for: .milliseconds(350))
            try await verifyBrowserLaunch(browserDocument)
            try Data(results.joined(separator: "\n").utf8).write(to: receipt, options: .atomic)
        } catch {
            try? Data(error.localizedDescription.utf8).write(to: receipt, options: .atomic)
        }
    }

    private static func verifyNewWordDocument(in directory: URL) async throws {
        let url = directory.appendingPathComponent("新建讲稿.docx")
        let type = UTType.wordOpenXML.identifier
        let document = try KongWriterWordDocument.create()
        try await Task.sleep(for: .milliseconds(300))
        let editor = try document.verifyEditorWindow(enterEditing: false)
        guard document.fileURL == nil, document.fileType == type, !document.isDocumentEdited,
              editor.string.isEmpty, editor.isEditable, editor.window?.isVisible == true else {
            throw WordTransferError.incompatible("新建 DOCX 未直接进入空白正文编辑状态。")
        }
        let title = "论语导读"
        editor.insertText(title, replacementRange: NSRange(location: 0, length: 0))
        guard document.verificationText() == title, document.isDocumentEdited else {
            throw WordTransferError.incompatible("未记录新建 DOCX 的首次输入。")
        }
        try document.apply(.bold(true), to: NSRange(location: 0, length: title.utf16.count))
        try await document.save(to: url, ofType: type, for: .saveAsOperation)
        try await Task.sleep(for: .milliseconds(120))
        guard document.fileURL?.lastPathComponent == url.lastPathComponent,
              WriterWorkspace.shared.entry(for: url)?.opened != nil else {
            throw WordTransferError.incompatible("首次保存后未在最近文件中找到 DOCX。")
        }
        let text = title + " 𠮷 & <学而>"
        try document.editText(text)
        try await document.save(to: url, ofType: type, for: .saveOperation)
        document.close()
        let reopened = try KongWriterWordDocument.open(url)
        defer { reopened.close() }
        guard reopened.verificationText() == text else {
            throw WordTransferError.incompatible("重新打开新建 DOCX 后内容不一致。")
        }
        log("New DOCX opened in edit mode, accepted typing, saved twice, appeared in Recents and reopened.")
    }

    private static func verifyBrowserLaunch(_ document: KongWriterSourceDocument) async throws {
        guard let html = try document.verificationEditor() as? HTMLTextView else {
            throw CocoaError(.fileReadUnknown)
        }
        var failure: String?
        let target = try await html.openBrowserPreview(activate: false) { failure = $0 }
        guard document.fileURL == nil, !document.isDocumentEdited,
              try SourceBytes.decode(Data(contentsOf: target.page)).0 == WriterSourceKind.html.initialText,
              let browserID = Bundle(url: target.browser)?.bundleIdentifier else {
            throw WordTransferError.incompatible("未命名 HTML 浏览器预览改变了文稿状态或未找到浏览器。")
        }
        // On a fresh Mac the browser can be waiting for first-run setup.
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(200))
            if let failure { throw WordTransferError.incompatible(failure) }
            if !NSRunningApplication.runningApplications(withBundleIdentifier: browserID).isEmpty {
                log("Default browser launched for untitled HTML without changing document state: " + browserID)
                return
            }
        }
        throw WordTransferError.incompatible("默认浏览器未启动。")
    }

    private static func verifySoftwareUpdateMenu() async throws {
        func chooseUpdate() throws {
            guard let menu = NSApp.mainMenu?.items.first?.submenu else { throw CocoaError(.fileReadUnknown) }
            menu.update()
            let entries = menu.items.filter { !$0.isHidden && ($0.title.hasPrefix("检查更新") || $0.title.hasPrefix("软件更新")) }
            guard entries.count == 1, let item = entries.first, item.title == "软件更新…", item.isEnabled else {
                log("App menu titles: " + menu.items.map(\.title).joined(separator: " / "))
                throw WordTransferError.incompatible("应用菜单应只有一个可用的软件更新入口。")
            }
            menu.performActionForItem(at: menu.index(of: item))
        }
        func updateWindows() -> [NSWindow] {
            NSApp.windows.filter { $0.isVisible && $0.title.contains("软件更新") }
        }
        try chooseUpdate()
        let deadline = Date().addingTimeInterval(4)
        while updateWindows().isEmpty && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        guard let window = updateWindows().first else {
            log("Visible windows: " + NSApp.windows.filter(\.isVisible).map(\.title).joined(separator: " / "))
            throw WordTransferError.incompatible("软件更新窗口未打开。")
        }
        defer { window.close() }
        try chooseUpdate()
        try await Task.sleep(for: .milliseconds(250))
        guard updateWindows().count == 1, updateWindows().first === window else {
            throw WordTransferError.incompatible("重复选择软件更新打开了多个窗口。")
        }
        log("One software-update menu command opened and reused the same settings window.")
    }

    private static func waitForScreen(_ window: NSWindow, full: Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while window.styleMask.contains(.fullScreen) != full && Date() < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(900))
        guard window.styleMask.contains(.fullScreen) == full else {
            throw WordTransferError.incompatible(full ? "未能进入全屏写作。" : "未能退出全屏写作。")
        }
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }
}
