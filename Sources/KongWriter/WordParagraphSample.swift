import AppKit
import SwiftUI

@MainActor
enum WordParagraphSample {
    /// Resolve an isolated paragraph through the same OOXML cascade as the document.
    static func render(_ draft: WordParagraphSettings, sample: String, em: Double) throws -> NSAttributedString {
        let ns = DocxTransfer.wordNamespace
        let size = min(200, max(1, em))
        let defaults = try XMLElement(xmlString: """
        <w:styles xmlns:w="\(ns)"><w:docDefaults><w:rPrDefault><w:rPr>
        <w:sz w:val="\(Int((size * 2).rounded()))"/>
        </w:rPr></w:rPrDefault></w:docDefaults></w:styles>
        """)
        let properties = try XMLElement(xmlString: "<w:pPr xmlns:w=\"\(ns)\"/>")
        try WordParagraphChange(initial: .init(), current: draft).apply(to: properties, force: true)
        let resolver = WordPreviewStyles(styles: defaults, theme: nil, settings: nil)
        var attributes = resolver.paragraph(properties).attributes
        attributes[.font] = NSFont.systemFont(ofSize: CGFloat(size))
        attributes[.foregroundColor] = NSColor.labelColor
        let content = sample.isEmpty ? "当前段落示例，中文与 Word 2026 混合排版。" : sample
        let paragraph = NSMutableAttributedString(string: content + "\n", attributes: attributes)
        let rules = WordLayoutRules(nil, settings: nil, footnotes: nil, firstID: 1)
        rules.space(paragraph, plain: paragraph.string as NSString,
                    range: NSRange(location: 0, length: paragraph.length), settings: draft, snap: false)
        let context: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10),
                                                      .foregroundColor: NSColor.secondaryLabelColor]
        let result = NSMutableAttributedString(string: "上一段\n", attributes: context)
        result.append(paragraph)
        result.append(NSAttributedString(string: "下一段", attributes: context))
        return result
    }
}

struct WordSampleView: NSViewRepresentable {
    let value: NSAttributedString
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? NSTextView {
            view.drawsBackground = false
            view.isEditable = false
            view.isSelectable = false
            view.textContainer?.widthTracksTextView = true
            view.textContainerInset = NSSize(width: 4, height: 4)
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        view.textStorage?.setAttributedString(value)
        view.scrollToBeginningOfDocument(nil)
    }
}
