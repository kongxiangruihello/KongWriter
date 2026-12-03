import AppKit
import CoreText
import PDFKit
import SwiftUI

@MainActor
enum PageComposer {
    private static let paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)

    static func pdf(for source: DraftDocument) throws -> Data {
        var document = source
        if document.includeContentsInPDF == true, document.chapters.contains(where: { $0.isGeneratedContents != true }) {
            document.chapters.removeAll { $0.isGeneratedContents == true }
        }
        let numbers = FootnoteAnchors.numbers(for: document)
        func notes(numbered numbers: [UUID: Int]) -> [WriterNote] {
            document.notes.compactMap { note in
                guard let number = numbers[note.id] else { return nil }
                var entry = note
                entry.number = number
                return entry
            }
        }
        let restartNotes = document.restartFootnotesByChapter == true
        let supportsSections = restartNotes || document.chapters.contains { $0.restartPageNumber != nil || $0.pageLayout != nil }
        let includeContents = document.includeContentsInPDF ?? false
        if !supportsSections && !includeContents {
            return try render(FootnoteAnchors.printable(document.compiledText(), numbers: numbers), notes: notes(numbered: numbers), margin: CGFloat(document.margin), firstPage: 1, pageLayout: document.pageLayout ?? .init()).data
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
        var folios: [(title: String, level: Int, page: Int, label: String)] = []
        var chapters: [Rendered] = []
        // On explicit section breaks, page numbering may restart. PDF outline destinations remain physical.
        var nextPage = 1
        for chapter in document.chapters {
            let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = NSMutableAttributedString(string: title + "\n", attributes: WriterParagraphStyle.heading1.attributes())
            let contents = try chapter.attributedText()
            let chapterNumbers = restartNotes ? FootnoteAnchors.numbers(in: contents) : numbers
            text.append(FootnoteAnchors.printable(contents, numbers: chapterNumbers))
            let startPage = chapter.restartPageNumber ?? nextPage
            let layout = chapter.pageLayout ?? document.pageLayout ?? .init()
            let rendered = try render(text, notes: notes(numbered: chapterNumbers), margin: margin, firstPage: startPage, pageLayout: layout)
            let value = text.string as NSString
            var location = 0
            while location < text.length {
                let range = value.paragraphRange(for: NSRange(location: location, length: 0))
                let level = DocxTransfer.semanticStyle(in: text, at: location).headingLevel
                if level > 0 {
                    let heading = value.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                    let localPage = rendered.starts.lastIndex(where: { $0 <= location }) ?? 0
                    if !heading.isEmpty { folios.append((heading, level, chapters.reduce(0) { $0 + $1.starts.count } + localPage, layout.numbering.label(startPage + localPage))) }
                }
                location = NSMaxRange(range)
            }
            chapters.append(rendered)
            nextPage = startPage + rendered.starts.count
        }

        var contentsPageCount = 0
        var contentsLinks: [ContentsLink] = []
        if includeContents && !folios.isEmpty {
            let lines = folios.map { item in
                String(repeating: "　", count: item.level - 1) + "\(item.title)  ·  \(item.label)"
            }
            var body = "目录\n\n"
            var offsets: [Int: Int] = [:]
            for (index, line) in lines.enumerated() {
                offsets[body.utf16.count] = index
                body += line + "\n"
            }
            let contents = NSAttributedString(string: body, attributes: WriterParagraphStyle.body.attributes())
            let rendered = try render(contents, notes: [], margin: margin, firstPage: 1, contentsOffsets: offsets)
            try append(rendered)
            contentsPageCount = rendered.starts.count
            contentsLinks = rendered.links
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
        for link in contentsLinks {
            guard let contentsPage = output.page(at: link.page),
                  let destination = output.page(at: contentsPageCount + folios[link.folio].page) else { continue }
            let annotation = PDFAnnotation(bounds: link.rect, forType: .link, withProperties: nil)
            annotation.destination = PDFDestination(page: destination, at: CGPoint(x: margin, y: paper.maxY - margin))
            contentsPage.addAnnotation(annotation)
        }
        output.outlineRoot = outline
        guard let data = output.dataRepresentation() else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private struct ContentsLink {
        let page: Int
        let folio: Int
        let rect: CGRect
    }

    private struct Rendered {
        let data: Data
        let starts: [Int]
        let links: [ContentsLink]
    }

    private static func render(_ manuscript: NSAttributedString, notes: [WriterNote], margin: CGFloat,
                               firstPage: Int, pageLayout: WriterPageLayout = .init(),
                               contentsOffsets: [Int: Int] = [:]) throws -> Rendered {
        let text = NSMutableAttributedString(attributedString: manuscript)
        let full = NSRange(location: 0, length: text.length)
        manuscript.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
            if value == nil || (value as? NSColor) == .textColor {
                text.addAttribute(.foregroundColor, value: NSColor.black, range: range)
            }
        }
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
        var links: [ContentsLink] = []
        let plain = text.string as NSString
        func bodyFrame(start: Int, rect: CGRect) -> CTFrame {
            let layout = frame(framesetter, start: start, rect: rect)
            let length = CTFrameGetVisibleStringRange(layout).length
            let stop = start + length
            guard stop < text.length, length > 0 else { return layout }
            let last = plain.paragraphRange(for: NSRange(location: stop - 1, length: 0))
            if last.location > start, NSMaxRange(last) == stop,
               DocxTransfer.semanticStyle(in: text, at: last.location).headingLevel > 0 {
                return frame(framesetter, start: start, length: last.location - start, rect: rect)
            }
            return layout
        }
        repeat {
            starts.append(cursor)
            let isContinuation = pending.length > 0
            var reservation: CGFloat = isContinuation ? 140 : 0
            var noteIDs: [Int] = []
            var body = bodyFrame(start: cursor, rect: textArea)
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
                body = bodyFrame(start: cursor, rect: reduced)
                visible = CTFrameGetVisibleStringRange(body)
            }
            if reservation > 0 && cursor < text.length {
                let reduced = CGRect(x: textArea.minX, y: textArea.minY + reservation,
                                     width: textArea.width, height: textArea.height - reservation)
                body = bodyFrame(start: cursor, rect: reduced)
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
            if cursor < text.length {
                CTFrameDraw(body, context)
                if !contentsOffsets.isEmpty {
                    let lines = CTFrameGetLines(body) as? [CTLine] ?? []
                    var origins = [CGPoint](repeating: .zero, count: lines.count)
                    if !lines.isEmpty {
                        origins.withUnsafeMutableBufferPointer {
                            CTFrameGetLineOrigins(body, CFRange(location: 0, length: 0), $0.baseAddress!)
                        }
                    }
                    for (index, line) in lines.enumerated() {
                        let range = CTLineGetStringRange(line)
                        guard let link = contentsOffsets[range.location] else { continue }
                        let rect = CGRect(x: textArea.minX, y: textArea.minY + reservation + origins[index].y - 3,
                                          width: textArea.width, height: 18)
                        links.append(ContentsLink(page: starts.count - 1, folio: link, rect: rect))
                    }
                }
            }
            if pending.length > 0 {
                let noteArea = CGRect(x: textArea.minX, y: textArea.minY, width: textArea.width,
                                      height: isContinuation ? 109 : 124)
                if isContinuation {
                    let continued = NSAttributedString(string: "脚注续", attributes: [
                        .font: NSFont.boldSystemFont(ofSize: 9), .foregroundColor: NSColor.black
                    ])
                    context.textPosition = CGPoint(x: noteArea.minX, y: noteArea.maxY + 4)
                    CTLineDraw(CTLineCreateWithAttributedString(continued), context)
                }
                let noteFrame = frame(CTFramesetterCreateWithAttributedString(pending), start: 0, rect: noteArea)
                let used = CTFrameGetVisibleStringRange(noteFrame).length
                guard used > 0 else { throw WordTransferError.incompatible("脚注无法放入当前页面。") }
                CTFrameDraw(noteFrame, context)
                pending.deleteCharacters(in: NSRange(location: 0, length: used))
            }
            drawRunningText(pageLayout.header, in: context, center: page.midX, y: page.maxY - max(19, margin / 2),
                            width: textArea.width)
            let numeral = pageLayout.hideFirstNumber && pageNumber == firstPage ? "" : pageLayout.numbering.label(pageNumber)
            let footer = [pageLayout.footer, numeral].filter { !$0.isEmpty }.joined(separator: "   ·   ")
            drawRunningText(footer, in: context, center: page.midX, y: max(14, margin / 2), width: textArea.width)
            context.endPDFPage()
            cursor += visible.length
            pageNumber += 1
        } while cursor < text.length || pending.length > 0
        context.closePDF()
        return Rendered(data: data as Data, starts: starts, links: links)
    }

    private static func drawRunningText(_ label: String, in context: CGContext, center: CGFloat, y: CGFloat, width: CGFloat) {
        guard !label.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black]
        let oneLine = label.components(separatedBy: .newlines).joined(separator: " ")
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: oneLine, attributes: attributes))
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let fitted = CTLineCreateTruncatedLine(line, Double(width), .end, ellipsis) ?? line
        let measured = CTLineGetTypographicBounds(fitted, nil, nil, nil)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: center - CGFloat(measured) / 2, y: y)
        CTLineDraw(fitted, context)
    }

    private static func frame(_ setter: CTFramesetter, start: Int, length: Int = 0, rect: CGRect) -> CTFrame {
        CTFramesetterCreateFrame(setter, CFRange(location: start, length: length), CGPath(rect: rect, transform: nil), nil)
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
