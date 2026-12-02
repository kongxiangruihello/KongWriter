import AppKit
import CoreText
import PDFKit
import SwiftUI

@MainActor
enum PageComposer {
    private static let paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)

    static func pdf(for document: DraftDocument) throws -> Data {
        let numbers = FootnoteAnchors.numbers(for: document)
        let printableNotes = document.notes.compactMap { note -> WriterNote? in
            guard let number = numbers[note.id] else { return nil }
            var entry = note
            entry.number = number
            return entry
        }
        let supportsSections = document.chapters.contains { $0.restartPageNumber != nil }
        let includeContents = document.includeContentsInPDF ?? false
        if !supportsSections && !includeContents {
            return try render(FootnoteAnchors.printable(document.compiledText(), numbers: numbers), notes: printableNotes, margin: CGFloat(document.margin), firstPage: 1).data
        }

        let output = PDFDocument()
        func append(_ result: Rendered) throws {
            guard let document = PDFDocument(data: result.data) else { throw CocoaError(.fileReadCorruptFile) }
            for index in 0..<document.pageCount {
                guard let page = document.page(at: index)?.copy() as? PDFPage else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                output.insert(page, at: output.pageCount)
            }
        }
        let margin = CGFloat(document.margin)
        var folios: [(title: String, level: Int, page: Int, label: Int)] = []
        var chapters: [Rendered] = []
        // On explicit section breaks, page numbering may restart. PDF outline destinations remain physical.
        var nextPage = 1
        for chapter in document.chapters {
            let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = NSMutableAttributedString(string: title + "\n", attributes: WriterParagraphStyle.heading1.attributes())
            text.append(try FootnoteAnchors.printable(chapter.attributedText(), numbers: numbers))
            let startPage = chapter.restartPageNumber ?? nextPage
            let rendered = try render(text, notes: printableNotes, margin: margin, firstPage: startPage)
            let value = text.string as NSString
            var location = 0
            while location < text.length {
                let range = value.paragraphRange(for: NSRange(location: location, length: 0))
                let level = DocxTransfer.semanticStyle(in: text, at: location).headingLevel
                if level > 0 {
                    let heading = value.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                    let localPage = rendered.starts.lastIndex(where: { $0 <= location }) ?? 0
                    if !heading.isEmpty { folios.append((heading, level, chapters.reduce(0) { $0 + $1.starts.count } + localPage, startPage + localPage)) }
                }
                location = NSMaxRange(range)
            }
            chapters.append(rendered)
            nextPage = startPage + rendered.starts.count
        }

        var contentsPageCount = 0
        if includeContents && !folios.isEmpty {
            let lines = folios.map { item in
                String(repeating: "　", count: item.level - 1) + "\(item.title)  ·  \(item.label)"
            }
            let contents = NSAttributedString(string: "目录\n\n" + lines.joined(separator: "\n"),
                                              attributes: WriterParagraphStyle.body.attributes())
            let rendered = try render(contents, notes: [], margin: margin, firstPage: 1)
            try append(rendered)
            contentsPageCount = rendered.starts.count
        }
        for chapter in chapters { try append(chapter) }
        let outline = PDFOutline()
        for item in folios {
            guard let page = output.page(at: contentsPageCount + item.page) else { continue }
            let entry = PDFOutline()
            entry.label = item.title
            entry.destination = PDFDestination(page: page, at: CGPoint(x: margin, y: paper.maxY - margin))
            outline.insertChild(entry, at: outline.numberOfChildren)
        }
        output.outlineRoot = outline
        guard let data = output.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private struct Rendered {
        let data: Data
        let starts: [Int]
    }

    private static func render(_ manuscript: NSAttributedString, notes: [WriterNote], margin: CGFloat,
                               firstPage: Int) throws -> Rendered {
        let text = NSMutableAttributedString(attributedString: manuscript)
        let full = NSRange(location: 0, length: text.length)
        text.addAttribute(.foregroundColor, value: NSColor.black, range: full)
        var page = paper
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let textArea = page.insetBy(dx: margin, dy: margin)
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let marker = try NSRegularExpression(pattern: "〔注([0-9]+)〕")
        let noteByNumber = Dictionary(uniqueKeysWithValues: notes.map { ($0.number, $0.text) })
        var included = Set<Int>()
        let pending = NSMutableAttributedString(string: "")
        var cursor = 0
        var pageNumber = firstPage
        var starts: [Int] = []
        repeat {
            starts.append(cursor)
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
            context.textPosition = CGPoint(x: page.midX - CGFloat(width) / 2, y: max(14, margin / 2))
            CTLineDraw(line, context)
            context.endPDFPage()
            cursor += visible.length
            pageNumber += 1
        } while cursor < text.length || pending.length > 0
        context.closePDF()
        return Rendered(data: data as Data, starts: starts)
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
