import AppKit
import CoreText
import PDFKit
import SwiftUI

@MainActor
enum PageComposer {
    private static let paper = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)

    /// Rendering depends on the starting folio as well as the text. Share only
    /// finished section PDFs within one window, never mutable TextKit objects.
    @MainActor
    final class SectionCache {
        fileprivate struct Key: Equatable {
            let revision: UUID
            let title: String
            let styles: [StyleSpan]
            let layout: WriterPageLayout
            let firstPage: Int
            let margin: CGFloat
        }
        fileprivate struct Section {
            let key: Key
            let pdf: Rendered
            let headings: [(title: String, level: Int, page: Int)]
        }
        private var items: [UUID: Section] = [:]
        private var size = 0
        private var notes: [WriterNote] = []
        private var numbers: [UUID: Int] = [:]
        private var restart = false
        private(set) var reused = 0

        fileprivate func prepare(_ document: DraftDocument, numbers: [UUID: Int], restart: Bool) {
            reused = 0
            if notes != document.notes || self.numbers != numbers || self.restart != restart {
                clear()
                notes = document.notes
                self.numbers = numbers
                self.restart = restart
            }
            let live = Set(document.chapters.map(\.id))
            for id in Array(items.keys) where !live.contains(id) { remove(id) }
        }
        fileprivate func lookup(_ id: UUID, key: Key) -> Section? {
            guard let item = items[id], item.key == key else { return nil }
            reused += 1
            return item
        }
        private func remove(_ id: UUID) {
            if let old = items.removeValue(forKey: id) { size -= old.pdf.data.count }
        }
        fileprivate func store(_ section: Section, for id: UUID) {
            remove(id)
            let cost = section.pdf.data.count
            guard items.count < 64, cost <= 16 * 1024 * 1024 - size else { return }
            items[id] = section
            size += cost
        }
        func clear() {
            items.removeAll()
            size = 0
            notes = []
            numbers = [:]
        }
    }

    static func pdf(for source: DraftDocument, cache: SectionCache? = nil) throws -> Data {
        var document = source
        if document.includeContentsInPDF == true, document.chapters.contains(where: { $0.isGeneratedContents != true }) {
            document.chapters.removeAll { $0.isGeneratedContents == true }
        }
        let restartNotes = document.restartFootnotesByChapter == true
        let numbers = restartNotes ? [:] : FootnoteAnchors.numbers(for: document)
        func notes(numbered numbers: [UUID: Int]) -> [WriterNote] {
            document.notes.compactMap { note in
                guard let number = numbers[note.id] else { return nil }
                var entry = note
                entry.number = number
                return entry
            }
        }
        let supportsSections = restartNotes || document.chapters.contains { $0.restartPageNumber != nil || $0.pageLayout != nil }
        let includeContents = document.includeContentsInPDF ?? false
        if !supportsSections && !includeContents {
            cache?.clear()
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
        var physicalPage = 0
        cache?.prepare(document, numbers: numbers, restart: restartNotes)
        let continuousNotes = restartNotes ? [] : notes(numbered: numbers)
        for chapter in document.chapters {
            let startPage = chapter.restartPageNumber ?? nextPage
            let layout = chapter.pageLayout ?? document.pageLayout ?? .init()
            let key = SectionCache.Key(revision: chapter.rtf.revision, title: chapter.title,
                                       styles: chapter.styles, layout: layout, firstPage: startPage, margin: margin)
            let section: SectionCache.Section
            if let hit = cache?.lookup(chapter.id, key: key) {
                section = hit
            } else {
                section = try autoreleasepool {
                    let title = chapter.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let text = NSMutableAttributedString(string: title + "\n", attributes: WriterParagraphStyle.heading1.attributes())
                    let contents = try chapter.attributedText()
                    let chapterNumbers = restartNotes ? FootnoteAnchors.numbers(in: contents) : numbers
                    text.append(FootnoteAnchors.printable(contents, numbers: chapterNumbers))
                    let annotation = restartNotes ? notes(numbered: chapterNumbers) : continuousNotes
                    let rendered = try render(text, notes: annotation, margin: margin, firstPage: startPage, pageLayout: layout)
                    let value = text.string as NSString
                    var location = 0, pageIndex = 0
                    var headings: [(String, Int, Int)] = []
                    while location < text.length {
                        let range = value.paragraphRange(for: NSRange(location: location, length: 0))
                        let level = DocxTransfer.semanticStyle(in: text, at: location).headingLevel
                        if level > 0 {
                            let heading = value.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
                            while pageIndex + 1 < rendered.starts.count && rendered.starts[pageIndex + 1] <= location {
                                pageIndex += 1
                            }
                            if !heading.isEmpty { headings.append((heading, level, pageIndex)) }
                        }
                        location = NSMaxRange(range)
                    }
                    return SectionCache.Section(key: key, pdf: rendered, headings: headings)
                }
                cache?.store(section, for: chapter.id)
            }
            for h in section.headings {
                folios.append((h.title, h.level, physicalPage + h.page, layout.numbering.label(startPage + h.page)))
            }
            chapters.append(section.pdf)
            physicalPage += section.pdf.starts.count
            nextPage = startPage + section.pdf.starts.count
        }

        var contentsPageCount = 0
        var contentsLinks: [ContentsLink] = []
        if includeContents && !folios.isEmpty {
            let lines = folios.map { item in
                String(repeating: "　", count: item.level - 1) + "\(item.title)  ·  \(item.label)"
            }
            var body = "目录\n\n"
            var offsets: [Int: Int] = [:]
            var length = body.utf16.count
            for (index, line) in lines.enumerated() {
                offsets[length] = index
                length += line.utf16.count + 1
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

    static func proof(for preview: WordPreviewDocument) throws -> WordProof {
        let builder = WordProofBuilder()
        let data = try pdf(for: preview, index: builder)
        return builder.finish(data)
    }

    static func pdf(for preview: WordPreviewDocument, index: WordProofBuilder? = nil) throws -> Data {
        // Finish the body and footnotes once. Page-count fields can only be resolved
        // after every section and any parity padding have been paginated.
        struct Part {
            let section: WordPreviewDocument.Section
            let pdf: CGPDFDocument
            let start: Int
            let padding: Bool
            let physicalStart: Int
            let counts: [Int]
        }
        var parts: [Part] = []
        var total = 0
        var firstPage = 1
        var earlierNotes: [Int:String] = [:]
        for section in preview.sections {
            let parity = ["oddPage": 1, "evenPage": 0][section.start]
            let padding = total > 0 && parity.map { (total + 1) % 2 != $0 } == true
            if padding { total += 1; firstPage += 1 }
            firstPage = section.firstPage ?? firstPage
            index?.begin(section, padding: padding)
            let rendered = try render(section.text, notes: [], margin: 0, firstPage: firstPage,
                                      wordSection: section, wordNotes: preview.notes, index: index, physicalStart: total+1, earlierNotes:earlierNotes)
            earlierNotes.merge(rendered.labels) { first,_ in first }
            guard let provider = CGDataProvider(data: rendered.data as CFData),
                  let part = CGPDFDocument(provider), part.numberOfPages > 0,
                  part.numberOfPages == rendered.starts.count else {
                throw CocoaError(.fileReadCorruptFile)
            }
            parts.append(Part(section: section, pdf: part, start: firstPage, padding: padding,
                              physicalStart: total+1, counts: section.sectionPageCounts(pageStarts: rendered.starts)))
            firstPage += part.numberOfPages
            total += part.numberOfPages
        }

        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for group in parts {
            let wordSection = group.section
            let part = group.pdf
            var page = wordSection.page
            let media = Data(bytes: &page, count: MemoryLayout<CGRect>.size)
            let info = [kCGPDFContextMediaBox as String: media] as CFDictionary
            if group.padding {
                context.beginPDFPage(info)
                context.endPDFPage()
            }
            for index in 1...part.numberOfPages {
                guard let source = part.page(at: index) else { throw CocoaError(.fileReadCorruptFile) }
                context.beginPDFPage(info)
                context.saveGState()
                context.drawPDFPage(source)
                context.restoreGState()
                let textArea = wordSection.area(on:group.physicalStart + index - 1)
                let pageNumber = group.start + index - 1
                let variant = wordSection.specialFirst && index == 1 ? "first" :
                    wordSection.evenOdd && pageNumber.isMultiple(of: 2) ? "even" : "default"
                var number = String(pageNumber)
                switch wordSection.numbering {
                case "lowerRoman": number = WriterPageLayout.Numbering.roman.label(pageNumber)
                case "upperRoman": number = WriterPageLayout.Numbering.roman.label(pageNumber).uppercased()
                case "decimalZero" where pageNumber < 10: number = "0" + number
                default: break
                }
                for kind in ["header", "footer"] {
                    guard let item = wordSection.running[kind + variant] else { continue }
                    let label = item.label
                        .replacingOccurrences(of: WordPreviewDocument.pageToken, with: number)
                        .replacingOccurrences(of: WordPreviewDocument.totalToken, with: String(total))
                        .replacingOccurrences(of: WordPreviewDocument.sectionToken, with: String(group.counts[index - 1]))
                    let y = kind == "header" ? page.maxY - wordSection.headerDistance - item.font.ascender :
                        wordSection.footerDistance - item.font.descender
                    drawRunningText(label, in: context, center: textArea.midX, y: y, width: textArea.width,
                                    font: item.font, alignment: item.alignment)
                }
                context.endPDFPage()
            }
        }
        context.closePDF()
        return data as Data
    }

    fileprivate struct ContentsLink {
        let page: Int
        let folio: Int
        let rect: CGRect
    }

    fileprivate struct Rendered {
        let data: Data
        let starts: [Int]
        let links: [ContentsLink]
        let labels: [Int:String]
    }

    private static func render(_ manuscript: NSAttributedString, notes: [WriterNote], margin: CGFloat,
                               firstPage: Int, pageLayout: WriterPageLayout = .init(),
                               contentsOffsets: [Int: Int] = [:], wordSection: WordPreviewDocument.Section? = nil,
                               wordNotes: [Int: NSAttributedString] = [:], index: WordProofBuilder? = nil, physicalStart: Int = 1, earlierNotes:[Int:String] = [:]) throws -> Rendered {
        let text = NSMutableAttributedString(attributedString: manuscript)
        let full = NSRange(location: 0, length: text.length)
        manuscript.enumerateAttribute(.foregroundColor, in: full) { value, range, _ in
            if value == nil || (value as? NSColor) == .textColor {
                text.addAttribute(.foregroundColor, value: NSColor.black, range: range)
            }
        }
        let noteRules = wordSection?.prepare(text) ?? [:]
        var displayed: [Int: String] = [:]
        var page = wordSection?.page ?? paper
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var textArea = wordSection?.textArea ?? page.insetBy(dx: margin, dy: margin)
        let flow = wordSection.map { WordPageFlow($0, text: text) }
        var nextBreak = 0
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        let marker = try NSRegularExpression(pattern: "〔注([0-9]+)〕")
        let noteByNumber = Dictionary(uniqueKeysWithValues: notes.map { ($0.number, $0.text) })
        var included = Set(earlierNotes.keys)
        let pending = NSMutableAttributedString(string: "")
        var cursor = 0
        var pageNumber = firstPage
        var starts: [Int] = []
        var links: [ContentsLink] = []
        let plain = text.string as NSString
        func bodyFrame(start: Int, limit: Int, path: CGPath) -> CTFrame {
            func fit(_ stop: Int) -> CTFrame {
                CTFramesetterCreateFrame(framesetter, CFRange(location: start, length: stop - start), path, nil)
            }
            let layout = fit(limit)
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
                        // A partial column above a footnote or after a table may
                        // fit just one line. Measure the tail at full page height.
                        var nextColumn = path.boundingBox
                        nextColumn.size.height = textArea.height
                        let remaining = frame(framesetter, start: stop,
                            length: min(limit, NSMaxRange(last)) - stop, rect: nextColumn)
                        let tail = CTFrameGetVisibleStringRange(remaining)
                        if CFArrayGetCount(CTFrameGetLines(remaining)) == 1, stop + tail.length >= NSMaxRange(last) {
                            let prior = lines.dropLast().last.map { CTLineGetStringRange($0).location }
                            // A three-line paragraph at the very top cannot fit two lines
                            // on both pages. Avoid turning a 2+1 split into 1+2.
                            if prior == last.location {
                                if last.location > start { boundary = last.location }
                            } else if prior != start || last.location < start {
                                boundary = lineStart
                            }
                        }
                    }
                }
                while boundary > start {
                    let previous = plain.paragraphRange(for: NSRange(location: boundary - 1, length: 0))
                    guard previous.location > start, NSMaxRange(previous) == boundary,
                          text.attribute(.wordKeepNext, at: previous.location, effectiveRange: nil) as? Bool == true else { break }
                    boundary = previous.location
                }
                if boundary < stop { return fit(boundary) }
            } else if last.location > start, NSMaxRange(last) == stop,
                      DocxTransfer.semanticStyle(in: text, at: last.location).headingLevel > 0 {
                return fit(last.location)
            }
            return layout
        }
        func layoutPage(in area: CGRect) -> WordPageFlow.Body {
            if let flow { return flow.page(start: cursor, breakIndex: nextBreak, area: area, makeFrame: bodyFrame) }
            let frame = bodyFrame(start: cursor, limit: text.length, path: CGPath(rect: area, transform: nil))
            return WordPageFlow.Body(length: CTFrameGetVisibleStringRange(frame).length, frames: [frame])
        }
        func noteNumbers(in range: NSRange) -> [Int] {
            if wordSection != nil {
                var numbers: [Int] = []
                text.enumerateAttribute(.wordPreviewFootnote, in: range) { value, _, _ in
                    if let number = value as? Int, !included.contains(number) { numbers.append(number) }
                }
                return numbers
            }
            let source = text.string
            let characters = source as NSString
            var numbers: [Int] = []
            for match in marker.matches(in: source, range: range) {
                guard let number = Int(characters.substring(with: match.range(at: 1))),
                      !included.contains(number), noteByNumber[number] != nil else { continue }
                numbers.append(number)
            }
            return numbers
        }
        func noteText(_ number: Int, label: String) -> NSAttributedString {
            if let styled = wordNotes[number] {
                if label == String(number) { return styled }
                let copy = NSMutableAttributedString(attributedString: styled)
                let all = NSRange(location: 0, length: styled.length)
                styled.enumerateAttribute(.wordPreviewFootnote, in: all, options: .reverse) { marker, range, _ in
                    if marker as? Int == number { copy.replaceCharacters(in: range, with: label) }
                }
                return copy
            }
            return NSAttributedString(string: "[\(number)] \(noteByNumber[number] ?? "")\n", attributes: [
                .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black
            ])
        }
        func references(_ body: WordPageFlow.Body) -> [Int] {
            var seen = Set<Int>()
            let ids = noteNumbers(in: NSRange(location: cursor, length: body.length)) + body.partialNotes
            return ids.filter { !included.contains($0) && seen.insert($0).inserted }
        }
        func label(_ id: Int, _ index: Int) -> String {
            noteRules[id]?.label(id, onPage: index) ?? String(id)
        }
        repeat {
            if let wordSection { textArea = wordSection.area(on:physicalStart + starts.count) }
            starts.append(cursor)
            let isContinuation = pending.length > 0
            let rules = wordSection.map { $0.layoutRules[$0.ruleIndex(cursor)].notes }
            let columns = wordSection?.bands.last(where: { $0.start <= cursor })?.layout.widths.count ?? 1
            let separator = isContinuation ? rules?.continuation : rules?.separator
            let inset = min(textArea.height * 0.3, (isContinuation ? 26 : 11) + (separator?.gap ?? 5))
            var reservation: CGFloat = 0
            var body = layoutPage(in: textArea)
            var noteIDs = references(body)
            func reduced(_ amount: CGFloat) -> WordPageFlow.Body {
                layoutPage(in: CGRect(x: textArea.minX, y: textArea.minY + amount,
                                      width: textArea.width, height: textArea.height - amount))
            }
            if isContinuation || !noteIDs.isEmpty {
                if let rules {
                    let cap = cursor >= text.length ? textArea.height : textArea.height * (isContinuation ? 0.70 : 0.52)
                    func required(_ ids: [Int]) -> CGFloat {
                        if ids.isEmpty && !isContinuation { return 0 }
                        let candidate = NSMutableAttributedString(attributedString: pending)
                        for (i, id) in ids.enumerated() { candidate.append(noteText(id, label: label(id, i))) }
                        return inset + rules.height(candidate, area: textArea, bodyColumns: columns, limit: cap - inset)
                    }
                    // If a late reference moves off this page, reclaim unused space
                    // without inviting it back into a body with no room for its note.
                    reservation = required(noteIDs)
                    body = reduced(reservation)
                    var finalIDs = references(body)
                    if finalIDs != noteIDs {
                        var low = required(finalIDs)
                        var high = reservation
                        for _ in 0..<8 where high - low > 1 {
                            let amount = (low + high) / 2
                            let trial = reduced(amount)
                            let refs = references(trial)
                            if refs == finalIDs || required(refs) <= amount {
                                high = amount
                                body = trial
                                finalIDs = refs
                            } else { low = amount }
                        }
                        reservation = high
                    }
                    // A capped footnote area can be completely occupied by a
                    // preceding note. Keep a later reference with its first line.
                    if !finalIDs.isEmpty && reservation >= cap - 1 && body.carry == nil {
                        let candidate = NSMutableAttributedString(attributedString: pending)
                        var offsets: [Int] = []
                        for (i, id) in finalIDs.enumerated() {
                            offsets.append(candidate.length)
                            candidate.append(noteText(id, label: label(id, i)))
                        }
                        let setter = CTFramesetterCreateWithAttributedString(candidate)
                        var box = textArea
                        box.size.height = max(1, reservation - inset)
                        let used = rules.frames(setter, length: candidate.length, area: box, bodyColumns: columns).used
                        if let firstHidden = offsets.firstIndex(where: { $0 >= used }) {
                            // Reflow with the same widow and keep-with-next
                            // rules, never cut a run, a table row or a manual break.
                            var low = reservation, high = textArea.height
                            var best: WordPageFlow.Body?
                            for _ in 0..<12 where high - low > 0.25 {
                                let amount = (low + high) / 2
                                let trial = reduced(amount)
                                let ids = references(trial)
                                if ids.count <= firstHidden && finalIDs.starts(with: ids) {
                                    high = amount
                                    if trial.length > 0 && trial.carry == nil { best = trial }
                                } else { low = amount }
                            }
                            if let best {
                                body = best
                                finalIDs = references(best)
                            } else if isContinuation && firstHidden == 0 {
                                // Only pending text advances on this page. Retry
                                // the unchanged body after draining that text.
                                body = WordPageFlow.Body()
                                finalIDs = []
                                reservation = textArea.height
                            }
                        }
                    }
                    noteIDs = finalIDs
                } else {
                    reservation = min(140, textArea.height * 0.4)
                    body = reduced(reservation)
                    noteIDs = references(body)
                }
            }
            let explicitBlank = body.consumedBreaks > 0
            guard cursor >= text.length || body.length > 0 || body.carry != nil || explicitBlank || isContinuation else {
                throw WordTransferError.incompatible("有一行正文无法放入当前页面，请缩小字号或页边距。")
            }
            for (ordinal, id) in noteIDs.enumerated() where included.insert(id).inserted {
                let value = label(id, ordinal)
                displayed[id] = value
                let start = pending.length
                pending.append(noteText(id, label: value))
                if index != nil, pending.length > start {
                    pending.addAttribute(.wordNoteBodyID, value: id, range: NSRange(location: start, length: pending.length - start))
                }
            }
            index?.page(wordSection)
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            if cursor < text.length {
                if wordSection == nil, let frame = body.frames.first {
                    CTFrameDraw(frame, context)
                } else {
                    let pageLabels = earlierNotes.isEmpty ? displayed : earlierNotes.merging(displayed) { first,_ in first }
                    body.draw(in: context, labels: pageLabels, index: index)
                    for frame in body.paragraphFrames {
                        index?.record(frame)
                        drawWordBorders(in: frame, text: text, context: context)
                    }
                }
                if !contentsOffsets.isEmpty, let content = body.frames.first {
                    let lines = CTFrameGetLines(content) as? [CTLine] ?? []
                    var origins = [CGPoint](repeating: .zero, count: lines.count)
                    if !lines.isEmpty {
                        origins.withUnsafeMutableBufferPointer {
                            CTFrameGetLineOrigins(content, CFRange(location: 0, length: 0), $0.baseAddress!)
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
                                      height: max(1, reservation - inset))
                if isContinuation {
                    let continued = NSAttributedString(string: "脚注续", attributes: [
                        .font: NSFont.boldSystemFont(ofSize: 9), .foregroundColor: NSColor.black
                    ])
                    context.textMatrix = .identity
                    context.textPosition = CGPoint(x: noteArea.minX, y: noteArea.maxY + 4 + (separator?.gap ?? 0))
                    CTLineDraw(CTLineCreateWithAttributedString(continued), context)
                }
                let setter = CTFramesetterCreateWithAttributedString(pending)
                if let rules {
                    separator?.draw(in: noteArea, context: context)
                    let output = rules.frames(setter, length: pending.length, area: noteArea, bodyColumns: columns)
                    guard output.used > 0 else { throw WordTransferError.incompatible("脚注无法放入当前页面。") }
                    for part in output.parts {
                        index?.record(part, footnotes: pending)
                        context.textMatrix = .identity
                        CTFrameDraw(part, context)
                    }
                    pending.deleteCharacters(in: NSRange(location: 0, length: output.used))
                } else {
                    let noteFrame = frame(setter, start: 0, rect: noteArea)
                    let used = CTFrameGetVisibleStringRange(noteFrame).length
                    guard used > 0 else { throw WordTransferError.incompatible("脚注无法放入当前页面。") }
                    CTFrameDraw(noteFrame, context)
                    pending.deleteCharacters(in: NSRange(location: 0, length: used))
                }
            }
            if wordSection == nil {
                drawRunningText(pageLayout.header, in: context, center: page.midX, y: page.maxY - max(19, margin / 2),
                                width: textArea.width)
                let numeral = pageLayout.hideFirstNumber && pageNumber == firstPage ? "" : pageLayout.numbering.label(pageNumber)
                let footer = [pageLayout.footer, numeral].filter { !$0.isEmpty }.joined(separator: "   ·   ")
                drawRunningText(footer, in: context, center: page.midX, y: max(14, margin / 2), width: textArea.width)
            }
            context.endPDFPage()
            cursor += body.length
            if body.length > 0 || body.carry != nil { flow?.commit(body, at: cursor) }
            nextBreak += body.consumedBreaks
            pageNumber += 1
        } while cursor < text.length || pending.length > 0
        index?.remember(displayed)
        context.closePDF()
        return Rendered(data: data as Data, starts: starts, links: links, labels:displayed)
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
                                        width: CGFloat, font: NSFont? = nil, alignment: NSTextAlignment = .center) {
        guard !label.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black]
        let oneLine = label.components(separatedBy: .newlines).joined(separator: " ")
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: oneLine, attributes: attributes))
        let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let fitted = CTLineCreateTruncatedLine(line, Double(width), .end, ellipsis) ?? line
        let measured = CTLineGetTypographicBounds(fitted, nil, nil, nil)
        context.textMatrix = .identity
        let slack = width - CGFloat(measured)
        let shift = alignment == .center ? slack / 2 : alignment == .right ? slack : 0
        context.textPosition = CGPoint(x: center - width / 2 + shift, y: y)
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
