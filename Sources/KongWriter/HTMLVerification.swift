import AppKit

@MainActor
enum HTMLVerification {
    static func run() throws {
        let plain = WritingTextView(usingTextLayoutManager: true)
        plain.frame = NSRect(x: 0, y: 0, width: 1080, height: 520)
        plain.isRichText = false
        let literal = "# 标题 **𠮷**\r\n第二段"
        plain.string = literal
        plain.setSelectedRange(NSRange(location: 2, length: 2))
        plain.presentation.configure(plain, size: 16, immersive: true, focusParagraph: true)
        guard let buffer = plain.textStorage,
              (buffer.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.pointSize == 16,
              (buffer.attribute(.font, at: 5, effectiveRange: nil) as? NSFont)?.pointSize == 16,
              buffer.attribute(.foregroundColor, at: buffer.length - 1, effectiveRange: nil) as? NSColor != NSColor.textColor,
              plain.textContainerInset.width >= 150 else { throw CocoaError(.fileReadUnknown) }
        plain.presentation.configure(plain, size: 16, immersive: false)
        guard plain.string.utf8.elementsEqual(literal.utf8), plain.selectedRange() == NSRange(location: 2, length: 2),
              plain.textContainerInset.width == 20 else { throw CocoaError(.fileReadUnknown) }

        let source = "<!DOCTYPE html>\r\n<!--𠮷 <img>--><p title=\"甲>乙\">经学&amp;史</p><script>let a = '<em>'</script>"
        let html = HTMLTextView(usingTextLayoutManager: true)
        html.isRichText = false
        html.string = source
        let selected = (source as NSString).range(of: "经学")
        html.setSelectedRange(selected)
        let tokens = HTMLSyntax.tokens(source)
        html.applyColors(tokens)
        func color(_ text: String) -> NSColor? {
            let index = (source as NSString).range(of: text).location
            return html.textStorage?.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
        }
        guard html.string.utf8.elementsEqual(source.utf8), html.selectedRange() == selected,
              color("<!DOCTYPE") == .systemPink, color("<img>") == .systemGreen, color("p title") == .systemBlue,
              color("title") == .systemPurple, color("甲") == .systemRed, color("&amp;") == .systemOrange,
              color("<em>") == .textColor else { throw WordTransferError.incompatible("HTML 着色或选区发生错误。") }

        func first(_ input: String) -> String? {
            HTMLSyntax.suggestions(input, at: input.utf16.count).first?.insertion
        }
        func suffix(_ input: String) -> String? { HTMLSyntax.closingSuffix(input, at: input.utf16.count) }
        guard first("𠮷<di") == "div></div>", first("<article><section></") == "section>",
              first("<a hr") == "href=\"\"", first("<div cl") == "class=\"\"",
              first("<img") == "img>", first("<script>let x = '<di") == nil,
              first("<!-- <di") == nil, first("<a title=\"<di") == nil,
              suffix("<br") == nil, suffix("<img src='pic.png'") == nil, suffix("<custom-card /") == nil,
              suffix("<p title=\"1>0\"") == "</p>", suffix("</p") == nil,
              HTMLSyntax.closingSuffix("<div</div>", at: 4) == nil else {
            throw WordTransferError.incompatible("HTML 标签、属性或闭合识别错误。")
        }
        try verifyJavaScript()
        print("Plain text literal markers, HTML token colors, tag pairing and attribute suggestions passed.")
    }

    private static func verifyJavaScript() throws {
        func first(_ code: String, after: String = "", manual: Bool = false) -> HTMLSyntax.Suggestion? {
            HTMLSyntax.suggestions(code + after, at: code.utf16.count, manual: manual).first
        }
        let script = "𠮷<script>"
        guard first(script + "console.lo")?.insertion == "log()",
              first(script + "console.lo")?.cursor == 4,
              first(script + "console.lo", after: "g('原文')")?.insertion == "log",
              first(script + "console.lo", after: "g('原文')")?.range.length == 3,
              first(script + "document.getEl")?.insertion == "getElementById()",
              first(script + "document.querySelector('#a')?.classL")?.insertion == "classList",
              first(script + "const node = document.getElementById('id'); node.addE")?.insertion == "addEventListener()",
              first(script + "const rows = [1,2]; rows.ma")?.insertion == "map()",
              first(script + "const config = { title: '经学', count: 1 }; config.ti")?.insertion == "title",
              first(script + "let 课程名称 = '经学'; 课程")?.insertion == "课程名称",
              first(script + "function renderNotes(){} ren")?.insertion == "renderNotes()",
              first(script + "const note = 1; " + "</script><script>not")?.insertion == "note",
              first("<script type='module'>JSON.str")?.insertion == "stringify()",
              first("<button onclick=\"event.pre")?.insertion == "preventDefault()",
              first("<input oninput='this.val")?.insertion == "value",
              first("<button oncli")?.insertion == "onclick=\"\"",
              first(script + "const title = `书名 ${document.ti")?.insertion == "title",
              first(script + " ", manual: true) != nil,
              first(script + "console.")?.insertion == "log()" else {
            throw WordTransferError.incompatible("JavaScript 上下文、对象成员或替换范围错误。")
        }
        for code in [script + "// console.lo", script + "/* document.qu", script + "let a = 'console.lo",
                     script + "`document.qu", script + "let r = /console.lo", "<p>console.lo",
                     "<style>console.lo", "<script type='application/ld+json'>console.lo",
                     "<script src='external.js'>console.lo", "<div title='console.lo", "<!-- <script>console.lo",
                     script + "/* const phantom = 1 */ pha", script + "const str = 'let phantom'; pha",
                     script + "</script>console.lo"] {
            guard first(code) == nil else { throw WordTransferError.incompatible("非脚本区域触发了 JavaScript 补全。") }
        }
        guard first(script + "</sc")?.insertion == "script>",
              first(script + "console.log(1)</script><di")?.insertion == "div></div>" else {
            throw WordTransferError.incompatible("脚本结束后未切回 HTML 补全。")
        }
        print("JavaScript globals, DOM, members, local names, event handlers and suppression checks passed.")
    }

    static func verifyWindow(_ view: HTMLTextView) async throws {
        guard let window = view.window, window.makeFirstResponder(view) else { throw CocoaError(.fileReadUnknown) }
        func type(_ text: String) {
            for ch in text { view.insertText(String(ch), replacementRange: view.selectedRange()) }
        }
        func key(_ char: String, _ code: UInt16) throws {
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                windowNumber: window.windowNumber, context: nil, characters: char,
                                                charactersIgnoringModifiers: char, isARepeat: false, keyCode: code)
                else { throw CocoaError(.fileReadUnknown) }
            view.keyDown(with: event)
        }
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        type("<di")
        guard view.hasSuggestions else { throw WordTransferError.incompatible("标签建议列表没有显示。") }
        try key("\t", 48)
        type("中文𠮷")
        guard view.string.hasSuffix("<div>中文𠮷</div>") else { throw CocoaError(.fileWriteUnknown) }
        view.setSelectedRange(NSRange(location: (view.string as NSString).range(of: "<div>").location + 4, length: 0))
        type(" cl")
        guard view.hasSuggestions else { throw WordTransferError.incompatible("属性建议列表没有显示。") }
        try key("\r", 36)
        type("note")
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        type("<p>")
        try await Task.sleep(for: .milliseconds(350))
        let tag = (view.string as NSString).range(of: "div class")
        guard view.string.hasSuffix("<div class=\"note\">中文𠮷</div><p></p>"), tag.location != NSNotFound,
              view.textStorage?.attribute(.foregroundColor, at: tag.location, effectiveRange: nil) as? NSColor == .systemBlue
            else { throw WordTransferError.incompatible("HTML 窗口代码着色、标签补全或属性补全失败。") }
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        type("<script>console.lo")
        guard view.hasSuggestions else { throw WordTransferError.incompatible("脚本补全列表未显示。") }
        try key("\t", 48)
        type("'讲稿𠮷'")
        guard view.string.hasSuffix("<script>console.log('讲稿𠮷')</script>") else {
            throw WordTransferError.incompatible("JavaScript 补全后光标未进入括号。")
        }
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        type("<button onclick=\"document.que")
        try key("\r", 36)
        type("'#notes'")
        guard view.string.hasSuffix("<button onclick=\"document.querySelector('#notes')") else {
            throw WordTransferError.incompatible("行内事件的函数补全失败。")
        }
        view.setSelectedRange(NSRange(location: view.string.utf16.count, length: 0))
        type("\">")
        guard view.string.hasSuffix("\"></button>") else { throw CocoaError(.fileWriteUnknown) }
        FileHandle.standardError.write(Data("JavaScript popup, Tab, Return, Unicode, inline handler and HTML handoff passed.\n".utf8))
        print("HTML window Tab, Return, auto-close, Unicode and live color passed.")
    }
}
