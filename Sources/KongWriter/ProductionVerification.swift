import AppKit
import PDFKit
import SwiftUI

@MainActor
enum ProductionVerification {
    static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        try verifyHomeBackground()
        try verifyFormatBarLayout()
        try verifySourceToolbarLayout()
        try verifyFormatting(in: root)
        try verifyReferencesAndSnapshots(in: root)
        try verifyLongManuscript()
    }

    static func verifyWordColumns(at url: URL) throws {
        let bytes = try Data(contentsOf: url)
        let imported = try DocxTransfer.openOriginal(bytes)
        guard let original = imported.original, let preview = imported.preview, preview.sections.count == 2,
              preview.sections[0].bands.map({ $0.layout.widths }) == [[336], [120, 192], [336]],
              preview.sections[0].sectionStarts.count == 3,
              preview.sections[0].sectionPageCounts(pageStarts: [0, 1, preview.sections[0].sectionStarts[2]]) == [2, 2, 1],
              preview.sections[0].bands[1].layout.separator, preview.sections[1].bands[0].layout.widths == [156, 156],
              let pdf = PDFDocument(data: try PageComposer.pdf(for: preview)) else {
            throw WordTransferError.incompatible("Incorrect DOCX column geometry")
        }
        let pages = (0..<pdf.pageCount).map { (pdf.page(at: $0)?.string ?? "").filter { !$0.isWhitespace } }
        guard pages.count == 5, pages[0].contains("P1of5S1"), pages[1].isEmpty,
              pages[2].contains("P7of5S3"), pages[3].contains("P8of5S3"), pages[4].contains("P9of5S3"),
              pages[3].contains("BeforePageBreak"), !pages.joined().contains("999") else {
            throw WordTransferError.incompatible("Page counts or break order failed \(pages)")
        }
        func bounds(_ label: String, on index: Int) throws -> CGRect {
            guard let page = pdf.page(at: index), let string = page.string,
                  let range = string.range(of: label),
                  let selection = page.selection(for: NSRange(range, in: string)),
                  pages.joined().components(separatedBy: label).count == 2 else {
                throw WordTransferError.incompatible("Missing or repeated \(label) on page \(index + 1) \(pages)")
            }
            return selection.bounds(for: page)
        }
        let title = try bounds("WideTitle", on: 0)
        let left = try bounds("LeftBlock", on: 0)
        let right = try bounds("RightBlock", on: 0)
        let after = try bounds("WideAgain", on: 0)
        let note = try bounds("ColumnNote", on: 0)
        let manual = try bounds("ManualLeft", on: 2)
        let next = try bounds("ManualRight", on: 2)
        let one = try bounds("AutoOne", on: 4)
        let eight = try bounds("AutoEight", on: 4)
        guard title.minY > left.maxY, left.maxX < right.minX, abs(right.minX - left.minX - 144) < 4,
              after.maxY < right.minY, abs(after.minX - left.minX) < 4, note.maxY < after.minY,
              abs(next.minX - manual.minX - 180) < 4, abs(eight.minX - one.minX - 180) < 4 else {
            throw WordTransferError.incompatible("Wrong column positions \([title, left, right, after, note, manual, next, one, eight])")
        }
        for label in ["Two", "Three", "Four", "Five", "Six", "Seven"] {
            _ = try bounds("Auto" + label, on: 4)
        }
        let edited = original.text.string.replacingOccurrences(of: "RightBlock", with: "RightRevised")
        guard try original.encoded() == bytes, try original.updateText(edited),
              let nextPreview = try DocxTransfer.openOriginal(original.encoded()).preview,
              nextPreview.sections[0].bands[1].layout.widths == [120, 192],
              let revised = PDFDocument(data: try PageComposer.pdf(for: nextPreview)),
              revised.pageCount == 5, revised.page(at: 0)?.string?.contains("RightRevised") == true else {
            throw WordTransferError.incompatible("Column break changed editable text offsets")
        }
        let invalid = try XMLElement(xmlString: "<w:cols xmlns:w=\"\(DocxTransfer.wordNamespace)\" w:num=\"999999999\"/>")
        guard WordColumns(invalid, width: 336).widths == [336] else { throw WordTransferError.malformed }
        print("Word columns verified: 5 pages, equal and custom widths, manual and automatic flow, footnote position, page totals, restart and editing.")
    }

    private static func verifyFigureTools(_ file: WordOriginalFile) throws {
        var stage = "识别原图"
        do {
        guard let target = file.figures.first else { throw WordTransferError.incompatible("未识别原图") }
        let original = try WordFigure.load(file:file,block:target.block,index:target.index,revision:0,area:file.figureWidth)
        guard original.mode == "square", original.alignment == "right" else { throw WordTransferError.incompatible("原图的环绕方式错误") }
        let range = NSRange(location:0,length:0)
        original.width = 52
        original.alignment = "custom"
        original.x = 23
        original.y = 8
        original.caption = "原图"
        stage = "更新原图"
        let revised = try file.applying(.figure(original),to:range)
        stage = "回读原图"
        let redrawn = try WordFigure.load(file:revised,block:target.block,index:0,revision:1,area:file.figureWidth)
        guard redrawn.x == 23, redrawn.y == 8, redrawn.width == 52, redrawn.source == original.source else {
            throw WordTransferError.incompatible("原图或图片位置回读失败。")
        }
        guard let canvas = CGContext(data:nil,width:100,height:80,bitsPerComponent:8,bytesPerRow:400,
                                     space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw WordTransferError.incompatible("无法创建画布") }
        canvas.setFillColor(NSColor.blue.cgColor)
        canvas.fill(CGRect(x:0,y:0,width:100,height:80))
        guard let bitmap = canvas.makeImage(), let data = NSBitmapImageRep(cgImage:bitmap).representation(using:.png,properties:[:])
        else { throw WordTransferError.incompatible("无法生成测试图") }
        let added = try WordFigure(data:data,revision:1,block:revised.figureBlock(at:0),area:file.figureWidth)
        added.crop.left = 20
        added.crop.bottom = 25
        added.width = 64
        added.caption = "示意 & <测试>"
        stage = "嵌入新图"
        let inserted = try revised.applying(.figure(added),to:range)
        guard let first = inserted.figures.first, inserted.figures.count == 2,
              inserted.text.string.contains("图 1　示意 & <测试>"), inserted.text.string.contains("图 2　原图"),
              let inline = try DocxTransfer.openOriginal(inserted.encoded()).preview,
              let section = inline.sections.first else { throw WordTransferError.incompatible("图片或题注编号回读失败。") }
        var match = false
        section.text.enumerateAttribute(.wordInlineImage,in:NSRange(location:0,length:section.text.length)) { value,_,_ in
            if let p = value as? WordPicture, p.image.width == 80, p.image.height == 60, p.size == CGSize(width:64,height:48) { match = true }
        }
        guard match else { throw WordTransferError.incompatible("嵌入图片裁剪回读失败。") }
        stage = "回读新图"
        let again = try WordFigure.load(file:inserted,block:first.block,index:first.index,revision:2,area:file.figureWidth)
        let png = try again.png(cropped:true)
        guard NSBitmapImageRep(data:png)?.pixelsWide == 80 else { throw WordTransferError.incompatible("PNG 像素尺寸错误") }
        again.mode = "above"
        again.alignment = "center"
        stage = "转换为上下环绕"
        let final = try inserted.applying(.figure(again),to:range)
        guard let proof = try DocxTransfer.openOriginal(final.encoded()).preview,
              let image = proof.sections.first?.images.values.flatMap({ $0 }).first(where:{ !$0.wrap }),
              image.alignment == "center", image.image.width == 80, final.footnotes == file.footnotes else {
            throw WordTransferError.incompatible("上下环绕回读失败。")
        }
        stage = "生成校样"
        let pages = try PageComposer.proof(for:proof)
        guard PDFDocument(data:pages.data) != nil,
              pages.pages.joined().contains(where:{ $0.picture && abs($0.rect.width-64)<1 }),
              pages.pages.joined().contains(where:{ $0.picture && abs($0.rect.width-52)<1 }) else {
            throw WordTransferError.incompatible("导出 PDF 时未找到两幅图片。")
        }
        let host = NSHostingView(rootView:WordFigureSheet(figure:again,apply:{}))
        host.frame = NSRect(x:0,y:0,width:735,height:520)
        host.layoutSubtreeIfNeeded()
        } catch { throw WordTransferError.incompatible("\(stage)失败 \(error)") }
        print("Word figures: original bytes, placement, crop, PNG, captions, three wrapping modes and PDF geometry passed.")
    }

    private static func verifyTableTools(_ file: WordOriginalFile) throws {
        let marker = (file.text.string as NSString).range(of:"KeyTitle")
        guard marker.location != NSNotFound else { throw WordTransferError.malformed }
        let draft = try file.tableDraft(at:marker.location,revision:0)
        guard !draft.inserted, draft.rows.count == 33, draft.header, draft.widths.count == 2,
              draft.text(draft.selected) == "KeyTitle" else { throw WordTransferError.incompatible("表格定位失败。") }
        draft.toggleHeader()
        guard !draft.header else { throw WordTransferError.malformed }
        draft.toggleHeader()
        draft.insertRow()
        draft.insertColumn()
        draft.write("新增内容", in:draft.selected)
        draft.remove(row:false)
        draft.remove(row:true)
        guard draft.rows.count == 33, draft.widths.count == 2 else { throw WordTransferError.malformed }
        draft.selectedRow = 1
        draft.mergeRight()
        guard draft.span(draft.selected) == 2, draft.text(draft.selected) == "R001\nV001" else {
            throw WordTransferError.incompatible("合并单元格未保留两段内容。")
        }
        draft.split()
        guard draft.text(draft.cells(1)[1]) == "V001" else { throw WordTransferError.malformed }
        draft.resizeColumn(0,135)
        draft.resizeRow(draft.rows[1],42)
        draft.decorate(fill:"DFEBFA",border:"double",alignment:.center)
        draft.write("书稿 & 𠮷 <2026>",in:draft.selected)
        draft.selectedRow = 2
        draft.mergeRight()
        let edited = try file.applying(.table(draft),to:marker)
        let roundtrip = try DocxTransfer.openOriginal(edited.encoded())
        guard let reopened = roundtrip.original, let preview = roundtrip.preview,
              let section = preview.sections.first, section.rows.count == 33, section.images.count == 1,
              reopened.text.string.contains("书稿 & 𠮷 <2026>"), !reopened.text.string.contains("新增内容"),
              reopened.text.string.contains("R002\nV002"), file.text.string.contains("R001"),
              let row = section.rows.values.first(where:{ $0.minHeight == 42 }),
              row.cells.first?.weight == 2700, row.cells.first?.style.edges["top"]?.kind == "double",
              row.cells.first?.style.fill != nil, section.rows.values.contains(where:{ $0.cells.count == 1 }),
              let pdf = PDFDocument(data:try PageComposer.pdf(for:preview)) else {
            throw WordTransferError.incompatible("表格结构、内容、行高或样式回读失败。")
        }
        let pages = (0..<pdf.pageCount).compactMap { pdf.page(at:$0)?.string }
        guard pages.filter({ $0.contains("KeyTitle") }).count >= 2 else { throw WordTransferError.malformed }
        let location = (file.text.string as NSString).range(of:"AfterTable")
        let added = try file.tableDraft(at:location.location,revision:0)
        guard added.inserted else { throw WordTransferError.malformed }
        added.write("新表格",in:added.selected)
        let created = try file.applying(.table(added),to:location)
        guard created.text.string.contains("新表格"), !file.text.string.contains("新表格") else {
            throw WordTransferError.incompatible("新建表格失败。")
        }
        let host = NSHostingView(rootView:WordTableSheet(draft:added,apply:{}))
        host.frame = NSRect(x:0,y:0,width:740,height:520)
        host.layoutSubtreeIfNeeded()
        print("Word table tools: insert, edit, resize, merge, split, row and column changes, formatting and repeated headers passed.")
    }

    static func verifyWordFlow(at url: URL) throws {
        let bytes = try Data(contentsOf: url)
        let imported = try DocxTransfer.openOriginal(bytes)
        guard let preview = imported.preview, let original = imported.original,
              preview.sections.count == 2, let section = preview.sections.first,
              let picture = section.images.values.first?.first, picture.wrap, picture.alignment == "right",
              picture.size == CGSize(width: 72, height: 52), section.rows.count == 33,
              section.rows.values.filter({ $0.header }).count == 1 else {
            throw WordTransferError.incompatible("Missing DOCX table, embedded picture or continuous section")
        }
        let attrs = section.text.attributes(at: 0, effectiveRange: nil)
        guard let style = attrs[.paragraphStyle] as? NSParagraphStyle,
              style.minimumLineHeight == 21, style.maximumLineHeight == 21, style.paragraphSpacing == 12,
              style.lineBreakStrategy.contains(.standard),
              (attrs[.font] as? NSFont)?.pointSize == 12.5, (attrs[.kern] as? NSNumber)?.doubleValue == 0.75,
              attrs[.wordKeepNext] as? Bool == true, attrs[.wordPreviewKeepLines] as? Bool == true,
              attrs[.wordWidowControl] as? Bool == true, attrs[.writerParagraphStyle] == nil else {
            throw WordTransferError.incompatible("Word typography or pagination properties lost")
        }
        guard let pdf = PDFDocument(data: try PageComposer.pdf(for: preview)) else { throw WordTransferError.malformed }
        let pages = (0..<pdf.pageCount).map { index in
            (pdf.page(at: index)?.string ?? "").filter { !$0.isWhitespace }
        }
        let all = pages.joined()
        guard pages.count >= 5, pages.count.isMultiple(of: 2) == false,
              pages[0].contains("Wrappedtext"), pages[0].contains("FirstI"),
              pages[1] == "EvenII", pages[2].contains("OddIII"), pages[2].contains("Tablebegins"),
              pages.last?.contains("LastSection") == true, all.contains("AfterTable") else {
            throw WordTransferError.incompatible("Incorrect section or page fields \(pages.map { String($0.prefix(70)) })")
        }
        let tablePages = pages.filter { $0.contains("KeyTitle") && $0.contains("ValueTitle") }
        guard tablePages.count >= 2 else { throw WordTransferError.incompatible("No repeating DOCX table header") }
        for row in 1...32 {
            for key in ["R", "V"] {
                let label = key + String(format: "%03d", row)
                guard all.components(separatedBy: label).count == 2,
                      tablePages.contains(where: { $0.contains(label) }) else {
                    throw WordTransferError.incompatible("Lost or duplicated table data \(label)")
                }
            }
        }
        try verifyTableTools(original)
        try verifyFigureTools(original)
        let unchanged = try original.encoded()
        let edited = original.text.string.replacingOccurrences(of: "AfterTable", with: "CheckedTable")
        guard unchanged == bytes, try original.updateText(edited),
              let next = try DocxTransfer.openOriginal(original.encoded()).preview,
              next.sections.first?.rows.count == 33, next.sections.first?.images.count == 1,
              next.sections.first?.text.string.contains("CheckedTable") == true else {
            throw WordTransferError.incompatible("DOCX preview changed editing offsets or original objects")
        }
        print("Word flow verified: typography, continuous and odd sections, blank page, PAGE fields, wrapped picture, \(tablePages.count) table pages and lossless editing.")
    }

    static func verifyWordPreview(at url: URL) throws {
        func expect(_ condition: Bool, _ message: String) throws {
            guard condition else { throw WordTransferError.incompatible(message) }
        }
        let imported = try DocxTransfer.read(url)
        guard imported.readOnly, let preview = imported.preview, let section = preview.sections.first,
              let pdf = PDFDocument(data: try PageComposer.pdf(for: preview)) else {
            throw WordTransferError.incompatible("DOCX compatibility preview was not generated")
        }
        let titleStyle = section.text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        let titleFont = section.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        try expect(titleFont?.pointSize == 28, "Word title must inherit its 28-point font")
        try expect(titleStyle?.alignment == .center && titleStyle?.paragraphSpacing == 18,
                   "Word title must keep its alignment and spacing")
        let paragraphBorder = section.text.attribute(.wordPreviewBottomBorder, at: 0, effectiveRange: nil)
        try expect(paragraphBorder is WordPreviewBorder, "Word title must keep its paragraph border")
        let plain = section.text.string as NSString
        let abstract = plain.range(of: "摘要")
        try expect(abstract.location != NSNotFound, "Word preview omitted the abstract")
        let paragraph = section.text.attribute(.paragraphStyle, at: abstract.location, effectiveRange: nil) as? NSParagraphStyle
        try expect(paragraph?.firstLineHeadIndent == 24 && paragraph?.lineHeightMultiple == 1.5,
                   "Word body must keep first-line indent and line spacing")
        try expect(section.textArea.minX == 90 && section.textArea.maxX == 450,
                   "Word preview must use the original asymmetric margins")
        try expect(pdf.pageCount == 2 && pdf.page(at: 0)?.bounds(for: .mediaBox).size == CGSize(width: 504, height: 684),
                   "Word preview must keep the original paper size and explicit page break")
        try expect(pdf.page(at: 0)?.string?.contains("First page") == true &&
                   pdf.page(at: 1)?.string?.contains("Second page") == true,
                   "Word preview must put the content on the intended pages")
        try expect(pdf.page(at: 0)?.string?.contains("KongWriter fixture 1") == true &&
                   pdf.page(at: 1)?.string?.contains("KongWriter fixture 2") == true,
                   "Word preview must update the PAGE field in the footer")
        guard let note = preview.notes[1] else { throw WordTransferError.incompatible("Word preview omitted the footnote") }
        let noteRange = (note.string as NSString).range(of: "Fixture footnote")
        try expect(noteRange.location != NSNotFound, "Word preview omitted the footnote text")
        let noteFont = note.attribute(.font, at: noteRange.location, effectiveRange: nil) as? NSFont
        try expect(noteFont?.pointSize == 9 && pdf.page(at: 0)?.string?.contains("Fixture footnote") == true,
                   "Word preview must render the footnote with its inherited size on the referenced page")
        print("Word compatibility preview preserved inherited styles, page geometry, breaks and footer.")
    }

    private static func verifyHomeBackground() throws {
        for scheme in [ColorScheme.light, .dark] {
            let root = WriterHome().frame(width: 780, height: 530).environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: root)
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 530),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFrontRegardless()
            defer { window.close() }
            host.layoutSubtreeIfNeeded()
            host.displayIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                throw CocoaError(.fileReadUnknown)
            }
            host.cacheDisplay(in: host.bounds, to: bitmap)
            // The suite uses a warm sidebar and an ink-blue banner even in Dark Aqua.
            let banner = (0..<bitmap.pixelsHigh).filter { y in
                guard let color = bitmap.colorAt(x: bitmap.pixelsWide * 3 / 4, y: y)?.usingColorSpace(.sRGB) else { return false }
                return color.blueComponent > color.redComponent + 0.12 && color.redComponent < 0.35
            }
            guard banner.count > bitmap.pixelsHigh / 6 else {
                throw WordTransferError.incompatible("首页未显示 KongOffice 墨蓝横幅。")
            }
            for x in [0.05, 0.85] {
                let column = Int(Double(bitmap.pixelsWide) * x)
                let whites = (0..<bitmap.pixelsHigh).filter { y in
                    guard let color = bitmap.colorAt(x: column, y: y)?.usingColorSpace(.sRGB) else { return false }
                    return min(color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent) > (x < 0.2 ? 0.90 : 0.94)
                }
                guard whites.count > bitmap.pixelsHigh / 2 else {
                    throw WordTransferError.incompatible("首页导航或文稿区未显示暖白底色。")
                }
            }
            if let output = ProcessInfo.processInfo.environment["KONGWRITER_TOOLBAR_SCREENSHOTS"] {
                let directory = URL(fileURLWithPath: output, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let name = scheme == .dark ? "home-dark.png" : "home-light.png"
                guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
                try png.write(to: directory.appendingPathComponent(name))
            }
        }
    }

    private static func verifyFormatBarLayout() throws {
        let editor = WriterTextView(usingTextLayoutManager: true)
        for width in [380.0, 600.0, 868.0, 1100.0, 1350.0] {
            let view = NSHostingView(rootView: TallFormatBarProposal(width: width) {
                FormatBar(editor: editor, selection: NSRange(location: 0, length: 0))
            })
            let fitted = view.fittingSize
            guard fitted.width <= width + 1, abs(fitted.height - FormatBar.height) < 1 else {
                throw WordTransferError.incompatible("格式工具栏超出 \(width) pt 宽度或改变了双排高度。")
            }
        }
        guard FormatBar.displayName(of: .systemFont(ofSize: 15)) == "系统字体",
              FormatBar.displayName(of: nil) == "系统字体" else {
            throw WordTransferError.incompatible("工具栏显示了系统字体的内部名称。")
        }
        print("Format bar stays at \(FormatBar.height) pt under tall narrow and wide proposals.")
    }

    private static func verifySourceToolbarLayout() throws {
        for kind in WriterSourceKind.allCases {
            let source = SourceEditor(document: .constant(SourceFile(kind)), kind: kind, fileURL: nil, save: {})
            for width in [420.0, 570.0, 868.0, 1100.0] {
                let view = NSHostingView(rootView: TallFormatBarProposal(width: width) { source.sourceToolbar })
                let fitted = view.fittingSize
                guard fitted.width <= width + 1, abs(fitted.height - SourceEditor.toolbarHeight) < 1 else {
                    throw WordTransferError.incompatible("\(kind.title) 工具栏超出 \(width) pt 宽度或改变了单排高度。")
                }
            }
        }
        print("TXT, Markdown and HTML toolbars fit window proposals from 420 to 1100 points.")
        try captureToolbarSamples()
    }

    private static func captureToolbarSamples() throws {
        guard let output = ProcessInfo.processInfo.environment["KONGWRITER_TOOLBAR_SCREENSHOTS"] else { return }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for kind in WriterSourceKind.allCases {
            let source = SourceEditor(document: .constant(SourceFile(kind)), kind: kind, fileURL: nil, save: {})
            for width in [420, 868, 1100] {
                try capture(source.sourceToolbar, width: width, height: SourceEditor.toolbarHeight,
                            at: directory.appendingPathComponent("\(kind.rawValue)-\(width).png"))
            }
        }
        let word = WordBodyTextView(usingTextLayoutManager: true)
        let toolbar = WordEditorToolbar(editor: word, text: nil, selection: NSRange(location: 0, length: 2),
                                        save: {}, preview: {}, citation: {}, paragraph: {}, format: { _ in })
        for width in [420, 850] {
            try capture(toolbar, width: width, height: SourceEditor.toolbarHeight + 37,
                        at: directory.appendingPathComponent("docx-editor-\(width).png"))
        }
        let editor = WriterTextView(usingTextLayoutManager: true)
        let format = FormatBar(editor: editor, selection: NSRange(location: 0, length: 0))
        let draft = DraftWindow(document: .constant(DraftDocument()), fileURL: nil)
        for width in [600, 868, 1100] {
            try capture(VStack(spacing: 0) { draft.editorToolbar; format }, width: width,
                        height: SourceEditor.toolbarHeight + FormatBar.height,
                        at: directory.appendingPathComponent("manuscript-\(width).png"))
        }
    }

    private static func capture<Content: View>(_ content: Content, width: Int, height: CGFloat, at url: URL) throws {
        let bounds = NSRect(x: 0, y: 0, width: CGFloat(width), height: height)
        let root = content.frame(width: bounds.width, height: bounds.height).environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: root)
        let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / bounds.width
        let trailing = max(0, bitmap.pixelsWide - Int(44 * scale))
        let inset = max(1, Int(4 * scale))
        let hasTrailingControls = (inset..<max(inset, bitmap.pixelsHigh - inset)).contains { y in
            (trailing..<bitmap.pixelsWide).contains { x in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.alphaComponent > 0.5 && min(color.redComponent, color.greenComponent, color.blueComponent) < 0.55
            }
        }
        guard hasTrailingControls else {
            throw WordTransferError.incompatible("\(url.lastPathComponent) 的右侧没有显示工具。")
        }
        // A right-aligned More button alone used to pass the edge check
        // even with a large empty gap in the middle of the source toolbar.
        if height == SourceEditor.toolbarHeight && width >= 868 {
            var emptyColumns = 0
            for x in 0..<bitmap.pixelsWide {
                let hasInk = (inset..<(bitmap.pixelsHigh - inset)).contains { y in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                    return color.alphaComponent > 0.5 && min(color.redComponent, color.greenComponent, color.blueComponent) < 0.7
                }
                emptyColumns = hasInk ? 0 : emptyColumns + 1
                if CGFloat(emptyColumns) > bounds.width * scale / 7 {
                    throw WordTransferError.incompatible("工具栏中有过大的连续空白：\(url.lastPathComponent)")
                }
            }
        }
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
        try png.write(to: url)
    }

    private static func verifyFormatting(in root: URL) throws {
        let editor = WriterTextView(usingTextLayoutManager: true)
        editor.string = "KongWriter 史料"
        let range = NSRange(location: 0, length: (editor.string as NSString).length)
        editor.setSelectedRange(range)
        editor.applyFont(size: 16)
        editor.toggleCharacterAttribute(.underlineStyle)
        editor.applyColor(.systemRed, key: .foregroundColor)
        editor.formatParagraph { $0.alignment = .center }
        guard let styled = editor.textStorage else { throw CocoaError(.fileReadCorruptFile) }
        let file = root.appendingPathComponent("formatting.docx")
        try DocxTransfer.write(styled, to: file)
        let read = try DocxTransfer.read(file)
        let style = read.text.attributes(at: 0, effectiveRange: nil)
        guard !read.readOnly, read.text.string == editor.string,
              (style[.font] as? NSFont)?.pointSize == 16,
              style[.foregroundColor] is NSColor,
              style[.underlineStyle] as? Int == 1,
              (style[.paragraphStyle] as? NSParagraphStyle)?.alignment == .center else {
            throw WordTransferError.incompatible("工具栏格式未完整往返：\(read.unsupported)")
        }
        print("Toolbar font size, underline, color, alignment and DOCX round trip passed.")
    }

    private static func verifyReferencesAndSnapshots(in root: URL) throws {
        var draft = DraftDocument()
        let noteSource = WriterSource(title: "古籍测试", kind: .classic)
        draft.sources = [noteSource, WriterSource(title: "古籍测试", kind: .classic)]
        draft.notes = [WriterNote(number: 1, text: "待核对来源", sourceID: noteSource.id)]
        let anchor = UUID()
        let heading = NSMutableAttributedString(string: "改名标题", attributes: WriterParagraphStyle.heading2.attributes())
        heading.addAttribute(.writerHeadingReference, value: anchor.uuidString, range: NSRange(location: 0, length: heading.length))
        try draft.chapters[0].update(from: heading)
        var second = WriterChapter(title: "结论", progress: .drafting, memo: "补查出处")
        try second.update(from: NSAttributedString(string: "旧的引用", attributes: [.link: ManuscriptReferences.url(for: anchor)]))
        draft.chapters.insert(second, at: 0)
        let updated = try ManuscriptReferences.refresh(draft)
        guard try updated.chapters[0].attributedText().string.contains("第2章 第1节《改名标题》"),
              CitationAudit.findings(in: updated).count == 3 else { throw CocoaError(.fileReadCorruptFile) }
        let store = try ManuscriptVersions(root: root)
        try store.capture(updated, kind: "每日", retainDays: 30)
        try store.capture(updated, kind: "每日", retainDays: 30)
        try store.capture(updated, kind: "导出前", retainDays: 30)
        try store.capture(updated, kind: "导出前", retainDays: 30)
        guard let id = updated.manuscriptID, try store.list(for: id).count == 2 else { throw CocoaError(.fileReadCorruptFile) }
        guard try DraftDocument.readNative(JSONEncoder().encode(updated)).chapters[0].memo == second.memo else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var removed = updated
        removed.chapters.removeLast()
        guard try ManuscriptReferences.missing(in: removed) == ["结论"] else { throw CocoaError(.fileReadCorruptFile) }
        print("Stable heading references, citation checks, chapter metadata and snapshot deduplication passed.")
    }

    private static func verifyLongManuscript() throws {
        let started = ContinuousClock.now
        var draft = DraftDocument()
        draft.pageLayout = WriterPageLayout(header: "書稿驗收", footer: "交稿版", numbering: .roman, hideFirstNumber: true)
        draft.chapters = []
        let body = String(repeating: "晚清思想史。中文與English 𠮷，經學史料引證。", count: 13)
        for chapterIndex in 0..<20 {
            var chapter = WriterChapter(title: "第\(chapterIndex + 1)章")
            let text = NSMutableAttributedString(string: "")
            for paragraph in 0..<21 {
                text.append(NSAttributedString(string: body, attributes: WriterParagraphStyle.body.attributes()))
                if paragraph < 12 {
                    let note = WriterNote(number: draft.notes.count + 1, text: "史料出处，附两段注释。\n第二段注释。")
                    draft.notes.append(note)
                    text.append(FootnoteAnchors.symbol(note.id))
                }
                text.append(NSAttributedString(string: "\n"))
            }
            try chapter.update(from: text)
            draft.chapters.append(chapter)
        }
        let file = try JSONEncoder().encode(draft)
        let decoded = try DraftDocument.readNative(file)
        let openedAt = ContinuousClock.now
        let hits = ManuscriptSearch.find("晚清思想史", in: decoded, only: nil)
        let searchedAt = ContinuousClock.now
        let data = try PageComposer.pdf(for: decoded)
        let rendered = PDFDocument(data: data)
        guard (try decoded.compiledText()).length >= 100_000,
              decoded.notes.count == 240, hits.count >= 400, let rendered, rendered.pageCount > 20,
              rendered.page(at: 0)?.string?.contains("書稿驗收") == true,
              rendered.page(at: 1)?.string?.contains("ii") == true else {
            throw WordTransferError.incompatible("二十章长稿验证未达到预期。")
        }
        print("Long manuscript: \(decoded.chapters.count) chapters, \(decoded.notes.count) notes, \(rendered.pageCount) pages")
        print("Fixture/open \(started.duration(to: openedAt)); search \(openedAt.duration(to: searchedAt)); pagination \(searchedAt.duration(to: .now))")
    }
}

private struct TallFormatBarProposal: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: width, height: 580)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
