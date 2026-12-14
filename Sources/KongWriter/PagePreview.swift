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

    static func pdf(for preview: WordPreviewDocument) throws -> Data {
        let output = PDFDocument()
        var firstPage = 1
        for section in preview.sections {
            firstPage = section.firstPage ?? firstPage
            let rendered = try render(section.text, notes: [], margin: 0, firstPage: firstPage,
                                      wordSection: section, wordNotes: preview.notes)
            guard let part = PDFDocument(data: rendered.data) else { throw CocoaError(.fileReadCorruptFile) }
            for index in 0..<part.pageCount {
                guard let page = part.page(at: index)?.copy() as? PDFPage else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                output.insert(page, at: output.pageCount)
            }
            firstPage += part.pageCount
        }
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
                               contentsOffsets: [Int: Int] = [:], wordSection: WordPreviewDocument.Section? = nil,
                               wordNotes: [Int: NSAttributedString] = [:]) throws -> Rendered {
        let text = NSMutableAttributedString(attributedString: manuscript)
        let full = NSRange(location: 0, length: text.length)
        manuscript.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
            if value == nil || (value as? NSColor) == .textColor {
                text.addAttribute(.foregroundColor, value: NSColor.black, range: range)
            }
        }
        var page = wordSection?.page ?? paper
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let textArea = wordSection?.textArea ?? page.insetBy(dx: margin, dy: margin)
        let breaks = wordSection?.breaks.filter { $0 > 0 && $0 < text.length } ?? []
        var nextBreak = 0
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
            while nextBreak < breaks.count && breaks[nextBreak] <= start { nextBreak += 1 }
            let limit = nextBreak < breaks.count ? breaks[nextBreak] : text.length
            let layout = frame(framesetter, start: start, length: limit - start, rect: rect)
            let length = CTFrameGetVisibleStringRange(layout).length
            let stop = start + length
            guard stop < limit, length > 0 else { return layout }
            let last = plain.paragraphRange(for: NSRange(location: stop - 1, length: 0))
            if wordSection != nil {
                var boundary = stop
                if NSMaxRange(last) > stop, last.location > start,
                   text.attribute(.wordPreviewKeepLines, at: last.location, effectiveRange: nil) as? Bool == true {
                    boundary = last.location
                }
                if boundary == stop, NSMaxRange(last) > stop,
                   text.attribute(.wordWidowControl, at: last.location, effectiveRange: nil) as? Bool == true,
                   let lines = CTFrameGetLines(layout) as? [CTLine], let final = lines.last {
                    let lineStart = CTLineGetStringRange(final).location
                    if lineStart == last.location, last.location > start {
                        boundary = last.location
                    } else if lineStart > start && lineStart > last.location,
                              min(limit, NSMaxRange(last)) > stop {
                        let remaining = frame(framesetter, start: stop,
                            length: min(limit, NSMaxRange(last)) - stop, rect: rect)
                        let tail = CTFrameGetVisibleStringRange(remaining)
                        if CFArrayGetCount(CTFrameGetLines(remaining)) == 1, stop + tail.length >= NSMaxRange(last) {
                            let prior = lines.dropLast().last.map { CTLineGetStringRange($0).location }
                            boundary = prior == last.location && last.location > start ? last.location : lineStart
                        }
                    }
                }
                while boundary > start {
                    let previous = plain.paragraphRange(for: NSRange(location: boundary - 1, length: 0))
                    guard previous.location > start, NSMaxRange(previous) == boundary,
                          DocxTransfer.semanticStyle(in: text, at: previous.location).headingLevel > 0 else { break }
                    boundary = previous.location
                }
                if boundary < stop { return frame(framesetter, start: start, length: boundary - start, rect: rect) }
            } else if last.location > start, NSMaxRange(last) == stop,
                      DocxTransfer.semanticStyle(in: text, at: last.location).headingLevel > 0 {
                return frame(framesetter, start: start, length: last.location - start, rect: rect)
            }
            return layout
        }
        func noteNumbers(in range: NSRange) -> [Int] {
            if wordSection != nil {
                var numbers: [Int] = []
                text.enumerateAttribute(.wordPreviewFootnote, in: range) { value, _, _ in
                    if let number = value as? Int, !included.contains(number) { numbers.append(number) }
                }
                return numbers
            }
            return marker.matches(in: text.string, range: range).compactMap { match in
                let number = Int(plain.substring(with: match.range(at: 1)))
                return number.flatMap { included.contains($0) || noteByNumber[$0] == nil ? nil : $0 }
            }
        }
        func noteText(_ number: Int) -> NSAttributedString {
            if let styled = wordNotes[number] { return styled }
            return NSAttributedString(string: "[\(number)] \(noteByNumber[number] ?? "")\n", attributes: [
                .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black
            ])
        }
        repeat {
            starts.append(cursor)
            let isContinuation = pending.length > 0
            let maximumReservation = min(140, textArea.height * 0.4)
            var reservation: CGFloat = 0
            var body = bodyFrame(start: cursor, rect: textArea)
            var visible = CTFrameGetVisibleStringRange(body)
            var noteIDs = noteNumbers(in: NSRange(location: cursor, length: visible.length))
            if isContinuation || !noteIDs.isEmpty {
                reservation = maximumReservation
                if wordSection != nil {
                    let candidate = NSMutableAttributedString(attributedString: pending)
                    var measured = Set<Int>()
                    for id in noteIDs where measured.insert(id).inserted { candidate.append(noteText(id)) }
                    let fit = CTFramesetterSuggestFrameSizeWithConstraints(
                        CTFramesetterCreateWithAttributedString(candidate), CFRange(location: 0, length: 0),
                        nil, CGSize(width: textArea.width, height: .greatestFiniteMagnitude), nil
                    )
                    reservation = min(maximumReservation, ceil(fit.height) + (isContinuation ? 31 : 16))
                }
                let reduced = CGRect(x: textArea.minX, y: textArea.minY + reservation,
                                     width: textArea.width, height: textArea.height - reservation)
                body = bodyFrame(start: cursor, rect: reduced)
                visible = CTFrameGetVisibleStringRange(body)
                noteIDs = noteNumbers(in: NSRange(location: cursor, length: visible.length))
            }
            guard cursor >= text.length || visible.length > 0 else {
                throw WordTransferError.incompatible("有一行正文无法放入当前页面，请缩小字号或页边距。")
            }
            for id in noteIDs where included.insert(id).inserted { pending.append(noteText(id)) }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            if cursor < text.length {
                CTFrameDraw(body, context)
                if wordSection != nil {
                    drawWordBorders(in: body, text: text, context: context)
                }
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
                                      height: max(1, reservation - (isContinuation ? 31 : 16)))
                if isContinuation {
                    let continued = NSAttributedString(string: "脚注续", attributes: [
                        .font: NSFont.boldSystemFont(ofSize: 9), .foregroundColor: NSColor.black
                    ])
                    context.textPosition = CGPoint(x: noteArea.minX, y: noteArea.maxY + 4)
                    CTLineDraw(CTLineCreateWithAttributedString(continued), context)
                }
                if wordSection != nil && !isContinuation {
                    context.saveGState()
                    context.setStrokeColor(NSColor.black.cgColor)
                    context.setLineWidth(0.5)
                    context.move(to: CGPoint(x: noteArea.minX, y: noteArea.maxY + 5))
                    context.addLine(to: CGPoint(x: noteArea.minX + min(108, noteArea.width), y: noteArea.maxY + 5))
                    context.strokePath()
                    context.restoreGState()
                }
                let noteFrame = frame(CTFramesetterCreateWithAttributedString(pending), start: 0, rect: noteArea)
                let used = CTFrameGetVisibleStringRange(noteFrame).length
                guard used > 0 else { throw WordTransferError.incompatible("脚注无法放入当前页面。") }
                CTFrameDraw(noteFrame, context)
                pending.deleteCharacters(in: NSRange(location: 0, length: used))
            }
            if let wordSection {
                let header = wordSection.header.replacingOccurrences(of: WordPreviewDocument.pageToken, with: String(pageNumber))
                let footer = wordSection.footer.replacingOccurrences(of: WordPreviewDocument.pageToken, with: String(pageNumber))
                drawRunningText(header, in: context, center: textArea.midX,
                                y: page.maxY - wordSection.headerDistance - wordSection.headerSize, width: textArea.width,
                                fontSize: wordSection.headerSize)
                drawRunningText(footer, in: context, center: textArea.midX,
                                y: wordSection.footerDistance, width: textArea.width, fontSize: wordSection.footerSize)
            } else {
                drawRunningText(pageLayout.header, in: context, center: page.midX, y: page.maxY - max(19, margin / 2),
                                width: textArea.width)
                let numeral = pageLayout.hideFirstNumber && pageNumber == firstPage ? "" : pageLayout.numbering.label(pageNumber)
                let footer = [pageLayout.footer, numeral].filter { !$0.isEmpty }.joined(separator: "   ·   ")
                drawRunningText(footer, in: context, center: page.midX, y: max(14, margin / 2), width: textArea.width)
            }
            context.endPDFPage()
            cursor += visible.length
            pageNumber += 1
        } while cursor < text.length || pending.length > 0
        context.closePDF()
        return Rendered(data: data as Data, starts: starts, links: links)
    }

    private static func drawWordBorders(in frame: CTFrame, text: NSAttributedString, context: CGContext) {
        guard let lines = CTFrameGetLines(frame) as? [CTLine], !lines.isEmpty else { return }
        let area = CTFrameGetPath(frame).boundingBox
        let plain = text.string as NSString
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        origins.withUnsafeMutableBufferPointer {
            if let start = $0.baseAddress { CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), start) }
        }
        context.saveGState()
        for (index, line) in lines.enumerated() {
            let range = CTLineGetStringRange(line)
            let end = range.location + range.length - 1
            guard range.location >= 0, end >= range.location, end < text.length,
                  plain.character(at: end) == 0x0A,
                  let border = text.attribute(.wordPreviewBottomBorder, at: end, effectiveRange: nil) as? WordPreviewBorder else {
                continue
            }
            let layout = text.attribute(.paragraphStyle, at: end, effectiveRange: nil) as? NSParagraphStyle
            var descent: CGFloat = 0
            CTLineGetTypographicBounds(line, nil, &descent, nil)
            let y = area.minY + origins[index].y - descent - border.distance - border.width / 2
            context.setStrokeColor(border.color.cgColor)
            context.setLineWidth(border.width)
            context.move(to: CGPoint(x: area.minX + (layout?.headIndent ?? 0), y: y))
            context.addLine(to: CGPoint(x: area.maxX + (layout?.tailIndent ?? 0), y: y))
            context.strokePath()
        }
        context.restoreGState()
    }

    private static func drawRunningText(_ label: String, in context: CGContext, center: CGFloat, y: CGFloat,
                                        width: CGFloat, fontSize: CGFloat = 10) {
        guard !label.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: fontSize), .foregroundColor: NSColor.black]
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
    final class Coordinator {
        var data: Data?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        guard context.coordinator.data != data else { return }
        context.coordinator.data = data
        view.document = PDFDocument(data: data)
    }
}
