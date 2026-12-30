import AppKit
import PDFKit

@MainActor
enum PaperVerification {
    static func run(_ url: URL, key: String) throws {
        let bytes = try Data(contentsOf: url)
        let doc = try DocxTransfer.openOriginal(bytes)
        guard let original = doc.original, let preview = doc.preview, let section = preview.sections.first else {
            throw WordTransferError.malformed
        }
        let proof = try PageComposer.proof(for: preview)
        guard let pdf = PDFDocument(data: proof.data), proof.pages.count == pdf.pageCount,
              try original.encoded() == bytes else { throw WordTransferError.malformed }
        let pages = (0..<pdf.pageCount).map { (pdf.page(at: $0)?.string ?? "").filter { !$0.isWhitespace } }
        let all = pages.joined()
        var failures: [String] = []
        func check(_ test: Bool, _ reason: String) throws {
            if !test {
                failures.append(reason)
            }
        }
        func once(_ label: String) throws {
            try check(all.components(separatedBy: label).count == 2, "missing or repeated \(label)")
        }
        func box(_ label: String, _ n: Int = 0) throws -> CGRect {
            guard let page = pdf.page(at: n), let text = page.string, let range = text.range(of: label),
                  let selection = page.selection(for: NSRange(range, in: text)) else {
                throw WordTransferError.incompatible("Paper missing \(label) \(pages.map { String($0.prefix(100)) })")
            }
            return selection.bounds(for: page)
        }
        if key == "chinese" {
            let editor = NSMutableAttributedString(attributedString: original.text)
            original.applySpacing(to: editor)
            let prepared = NSMutableAttributedString(attributedString: section.text)
            _ = section.prepare(prepared)
            func spacing(_ text: NSAttributedString, _ i: Int) -> Double {
                (text.attribute(.kern, at: i, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
            }
            for i in [0, 1, 2, 4] {
                try check(spacing(editor, i) == spacing(prepared, i), "spacing mismatch at \(i)")
            }
            try check(spacing(editor, 0) > 0 && spacing(editor, 4) < 0, "mixed text or nested punctuation")
            original.applySpacing(to: editor, near: NSRange(location: 1, length: 1))
            try check(spacing(editor, 0) == spacing(prepared, 0), "spacing compounded after edit")
            let style = editor.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            try check(style?.minimumLineHeight == 20, "editor grid")
            guard let paper = original.paper else { throw WordTransferError.malformed }
            try check(abs(paper.inset(850).width - paper.sheetOrigin(850) - 60) < 0.1, "left margin")
            for (id, label) in [(1, "SourceOne"), (2, "SourceTwo")] {
                try once(label)
                guard let range = original.footnoteRange(for: id), let anchor = proof.line(at: range.location),
                      let page = pages.firstIndex(where: { $0.contains(label) }) else { throw WordTransferError.malformed }
                try check(anchor.page == page, "footnote \(id) on \(page), anchor on \(anchor.page)")
            }
            for i in 0..<38 { try once(String(format: "Long%03d", i)) }
            let source = original.text.string as NSString
            let start = source.range(of: "阅读《论语》").location
            let title = source.range(of: "经学与思想史").location
            try check(start != NSNotFound && proof.line(at: start)?.page == proof.line(at: title)?.page, "heading orphan")
            var counts: [Int] = []
            for page in proof.pages {
                let lines = page.filter { $0.running == nil && $0.note == nil && $0.range.location >= start }
                if !lines.isEmpty { counts.append(lines.count) }
                for line in lines where line.range.location < source.length {
                    let span = NSIntersectionRange(line.range, NSRange(location: 0, length: source.length))
                    let value = source.substring(with: span).trimmingCharacters(in: .whitespacesAndNewlines)
                    if let first = value.first, let last = value.last {
                        try check(!"。，》”）".contains(first) && !"《“（".contains(last), "bad Chinese break: \(value)")
                    }
                }
            }
            try check(counts.count > 1 && counts.allSatisfy { $0 >= 2 }, "widow/orphan \(counts)")
            print("Chinese layout passed: \(counts) body lines per page, nested punctuation, editor grid and note anchors.")
        } else if key == "objects" {
            let prepared = NSMutableAttributedString(attributedString: section.text)
            _ = section.prepare(prepared)
            let style = prepared.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
            func kern(_ i: Int) -> Double {
                (prepared.attribute(.kern, at: i, effectiveRange: nil) as? NSNumber)?.doubleValue ?? 0
            }
            try check(style?.minimumLineHeight == 20 && kern(0) > 0.25 && kern(2) > 0.25 && kern(4) < 0, "grid or spacing \(String(describing: style?.minimumLineHeight)) \(kern(0)), \(kern(2)), \(kern(4))")
            guard let row = section.rows.values.min(by: { $0.range.location < $1.range.location }),
                  let pictures = section.images.values.first, pictures.count == 2 else { throw WordTransferError.malformed }
            let bounds = row.style.bounds(in: section.textArea)
            try check(row.cells.count == 2 && bounds.width == 300 && bounds.minX == 75 &&
                      row.cells[0].style.fill != nil && row.style.edges["insideV"]?.kind == "dashed", "cell geometry")
            try check(pictures[0].fitted.width == 28 && pictures[0].distances.top == 2 &&
                      pictures[1].verticalOffset == 6 && pictures[1].offset == 280, "anchor geometry")
            let before = try box("BeforePic"), after = try box("AfterPic")
            try check(after.minX - before.maxX > 18 && abs(before.midY - after.midY) < 3, "inline position")
            let v = try box("Vertical")
            let top = try box("Band1"), bottom = try box("Band2")
            try check(top.midY > v.midY && v.midY > bottom.midY, "vertical merge")
            try check(pdf.pageCount >= 3, "row did not split")
            for label in ["WideCell", "Vertical", "ShortCell", "OtherCell", "AfterTable"] { try once(label) }
            for n in 0..<80 { try once(String(format: "Line%03d", n)) }
            guard let first = pdf.page(at: 0) else { throw WordTransferError.malformed }
            let colors = try raster(first)
            try check(colors.red > 1800 && colors.green > 900 && colors.blue > 100, "rendered images, shading or lines \(colors)")
            let source = original.text.string
            try check(source.contains("BeforePicAfterPic") && !source.contains("\u{FFFC}"), "editor projection")
            try check(proof.pages.joined().filter(\.picture).count == 2, "floating objects missing from map")
            for label in ["BeforePic", "AfterPic", "Vertical", "Line073", "AfterTable"] {
                let target = (source as NSString).range(of: label)
                guard target.location != NSNotFound, let p = pages.firstIndex(where: { $0.contains(label) }),
                      let forward = proof.line(at: target.location) else { throw WordTransferError.malformed }
                let actual = try box(label, p)
                let back = proof.hit(page: p, point: CGPoint(x: actual.midX, y: actual.midY))
                try check(forward.page == p && forward.rect.intersects(actual) && back == forward,
                          "map \(label) \(target) \(forward) vs \(actual) \(String(describing: back))")
            }
            let changed = source.replacingOccurrences(of: "AfterPic", with: "CheckedPic")
            guard try original.updateText(changed),
                  let reopened = try DocxTransfer.openOriginal(original.encoded()).preview,
                  let result = PDFDocument(data: try PageComposer.pdf(for: reopened)) else { throw WordTransferError.malformed }
            try check(result.page(at: 0)?.string?.contains("CheckedPic") == true &&
                      reopened.sections.first?.images.values.first?.count == 2, "post-image edit")
            print("Paper objects measured: inline and two anchors, pixel coverage \(colors), grid, spacing, merged cells and 80 row lines across \(pdf.pageCount) pages.")
        } else {
            let rule = section.layoutRules[0].notes
            try check(rule.columns == 2 && rule.separator.left == 10 && rule.separator.right == 110 &&
                      rule.separator.gap == 7 && rule.label(2, onPage: 1) == "II" &&
                      rule.label(3, onPage: 0) == "I", "footnote settings")
            try check(preview.sections.count == 3 && preview.sections[1].layoutRules[0].notes.label(4, onPage: 0) == "①" &&
                      preview.sections[2].layoutRules[0].notes.label(6, onPage: 0) == "①", "restart by section")
            try check(pages.count >= 5 && pages[0].contains("Note1") && pages[0].contains("Note2") &&
                      pages[1].contains("Note3") && pages[2].contains("Note4"), "note page")
            let left = try box("Note1"), right = try box("Note2")
            try check(right.minX - left.minX > 140, "note columns")
            for id in 1...6 { try once("Note\(id)") }
            for n in 0..<85 { try once(String(format: "Long%03d", n)) }
            try check(pages[0].contains("II") && pages[1].contains("I") && !pages[1].contains("III"), "Roman restart")
            for id in 1...6 {
                let key = "Note\(id)"
                guard let p = pages.firstIndex(where: { $0.contains(key) }),
                      let anchor = original.footnoteRange(for: id) else { throw WordTransferError.malformed }
                let rect = try box(key, p)
                let hit = proof.hit(page: p, point: CGPoint(x: rect.midX, y: rect.midY))
                try check(hit?.note == id && hit?.range == anchor, "map \(key) \(anchor) vs \(String(describing: hit))")
            }
            try check(proof.labels[3] == "I" && proof.labels[4] == "①" && proof.labels[6] == "①", "map note labels")
            let changed = try original.editingFootnote(3, source: "RevisedNote")
            try check(changed.footnotes[3] == "RevisedNote" && changed.footnotes[1] == original.footnotes[1], "stable note IDs")
            print("Paper notes measured: 6 distinct notes, per-page and per-section restart, 2 columns, separator, 85 continuation lines and editing.")
        }
        if !failures.isEmpty {
            throw WordTransferError.incompatible("Paper \(key) \(failures) \(pages.map { String($0.prefix(105)) })")
        }
    }

    private static func raster(_ page: PDFPage) throws -> (red: Int, green: Int, blue: Int) {
        guard let cg = page.pageRef, let ctx = CGContext(data: nil, width: 450, height: 540,
            bitsPerComponent: 8, bytesPerRow: 1800, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let data = ctx.data else {
            throw WordTransferError.malformed
        }
        ctx.drawPDFPage(cg)
        let rgb = data.assumingMemoryBound(to: UInt8.self)
        var red = 0, green = 0, blue = 0
        for i in stride(from: 0, to: 450 * 540 * 4, by: 4) {
            if rgb[i] > 175 && rgb[i+1] < 90 && rgb[i+2] < 90 { red += 1 }
            if rgb[i+1] > 175 && rgb[i] < 90 && rgb[i+2] < 90 { green += 1 }
            if rgb[i+2] > 150 && rgb[i] < 100 && rgb[i+1] < 100 { blue += 1 }
        }
        return (red, green, blue)
    }
}
