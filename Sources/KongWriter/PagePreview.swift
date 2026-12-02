import AppKit
import CoreText
import PDFKit
import SwiftUI

@MainActor
enum PageComposer {
    private static let paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)

    static func pdf(for document: DraftDocument) throws -> Data {
        let manuscript = try document.compiledText()
        let text = NSMutableAttributedString(attributedString: manuscript)
        let full = NSRange(location: 0, length: text.length)
        text.addAttribute(.foregroundColor, value: NSColor.black, range: full)
        var page = paper
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let margin = CGFloat(document.margin)
        let textArea = page.insetBy(dx: margin, dy: margin)
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let marker = try NSRegularExpression(pattern: "〔注([0-9]+)〕")
        let noteByNumber = Dictionary(uniqueKeysWithValues: document.notes.map { ($0.number, $0.text) })
        var included = Set<Int>()
        var pending = NSMutableAttributedString()
        var cursor = 0
        var pageNumber = 1
        repeat {
            var reservation: CGFloat = pending.length > 0 ? 140 : 0
            var noteIDs: [Int] = []
            var body = frame(framesetter, start: cursor, rect: textArea)
            var visible = CTFrameGetVisibleStringRange(body)
            while cursor < text.length {
                let capacity = NSRange(location: cursor, length: visible.length)
                noteIDs = marker.matches(in: text.string, range: capacity).compactMap { match in
                    let number = Int((text.string as NSString).substring(with: match.range(at: 1)))
                    return number.flatMap { included.contains($0) || noteByNumber[$0] == nil ? nil : $0 }
                }
                guard !noteIDs.isEmpty, reservation == 0 else { break }
                reservation = 140
                let reduced = CGRect(x: textArea.minX, y: textArea.minY + reservation,
                                     width: textArea.width, height: textArea.height - reservation)
                body = frame(framesetter, start: cursor, rect: reduced)
                visible = CTFrameGetVisibleStringRange(body)
            }
            if reservation > 0 && cursor < text.length {
                let reduced = CGRect(x: textArea.minX, y: textArea.minY + reservation,
                                     width: textArea.width, height: textArea.height - reservation)
                body = frame(framesetter, start: cursor, rect: reduced)
                visible = CTFrameGetVisibleStringRange(body)
                let capacity = NSRange(location: cursor, length: visible.length)
                noteIDs = marker.matches(in: text.string, range: capacity).compactMap { match in
                    Int((text.string as NSString).substring(with: match.range(at: 1))).flatMap {
                        included.contains($0) || noteByNumber[$0] == nil ? nil : $0
                    }
                }
            }
            guard cursor >= text.length || visible.length > 0 else {
                throw WordTransferError.incompatible("有一行正文无法放入当前页面，请缩小字号或页边距。")
            }
            for id in noteIDs where included.insert(id).inserted {
                let note = "[\(id)] \(noteByNumber[id] ?? "")\n"
                pending.append(NSAttributedString(string: note, attributes: [
                    .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black
                ]))
            }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            if cursor < text.length { CTFrameDraw(body, context) }
            if pending.length > 0 {
                let noteArea = CGRect(x: textArea.minX, y: textArea.minY, width: textArea.width, height: 124)
                let noteFrame = frame(CTFramesetterCreateWithAttributedString(pending), start: 0, rect: noteArea)
                let used = CTFrameGetVisibleStringRange(noteFrame).length
                guard used > 0 else { throw WordTransferError.incompatible("脚注无法放入当前页面。") }
                CTFrameDraw(noteFrame, context)
                pending.deleteCharacters(in: NSRange(location: 0, length: used))
            }
            let label = NSAttributedString(string: String(pageNumber), attributes: [
                .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black
            ])
            let line = CTLineCreateWithAttributedString(label)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            context.textPosition = CGPoint(x: page.midX - width / 2, y: max(14, margin / 2))
            CTLineDraw(line, context)
            context.endPDFPage()
            cursor += visible.length
            pageNumber += 1
        } while cursor < text.length || pending.length > 0
        context.closePDF()
        return data as Data
    }

    private static func frame(_ setter: CTFramesetter, start: Int, rect: CGRect) -> CTFrame {
        CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: rect, transform: nil), nil)
    }
}

struct PagePreview: NSViewRepresentable {
    let data: Data
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = PDFDocument(data: data)
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {}
}
