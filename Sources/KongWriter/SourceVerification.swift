import Foundation

enum SourceVerification {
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
        print("Source format encoding, safe markup preview and headings passed.")
    }
}
