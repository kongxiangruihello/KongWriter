import AppKit
import CoreText

struct WordLayoutRules {
    let notes: WordNoteLayout
    let pitch: CGFloat?
    let tracking: CGFloat
    let compress: String

    @MainActor
    init(_ section: XMLElement?, settings: XMLElement?, footnotes: XMLElement?, firstID: Int) {
        notes = WordNoteLayout(settings: settings, section: section, notes: footnotes, firstID: firstID)
        let grid = DocxTransfer.wordChildren(section, named: "docGrid").first
        func value(_ key: String) -> String? { grid.flatMap { DocxTransfer.attribute(key, of: $0) } }
        let mode = value("type") ?? "default"
        if mode != "default", let n = Int(value("linePitch") ?? ""), (80...2880).contains(n) {
            pitch = CGFloat(n) / 20
        } else { pitch = nil }
        let space = Int(value("charSpace") ?? "") ?? 0
        tracking = ["linesAndChars", "snapToChars"].contains(mode) && (-32768...131072).contains(space)
            ? CGFloat(space) / 4096 : 0
        compress = DocxTransfer.wordChildren(settings, named: "characterSpacingControl").first
            .flatMap { DocxTransfer.attribute("val", of: $0) } ?? "compressPunctuation"
    }

    static func isHan(_ unit: UInt16) -> Bool {
        (0x3400...0x9FFF).contains(unit) || (0xF900...0xFAFF).contains(unit)
    }

    @MainActor
    func space(_ text: NSMutableAttributedString, plain: NSString, range: NSRange,
               settings: WordParagraphSettings, snap: Bool) {
        let letters = settings.switches["autoSpaceDE"] != false
        let digits = settings.switches["autoSpaceDN"] != false
        let punctuation = compress != "doNotCompress" && settings.switches["kinsoku"] != false
        let extra = snap ? tracking : 0
        guard letters || digits || punctuation || extra != 0 else { return }
        func western(_ unit: UInt16) -> Bool {
            (letters && ((65...90).contains(unit) || (97...122).contains(unit))) || (digits && (48...57).contains(unit))
        }
        func closing(_ unit: UInt16) -> Bool {
            switch unit {
            case 0x3001, 0x3002, 0xFF0C, 0xFF1B, 0xFF1A, 0xFF01, 0xFF1F, 0x201D, 0x2019, 0x300B, 0xFF09, 0x300D: true
            default: false
            }
        }
        var unit = plain.character(at: range.location)
        for i in range.location..<NSMaxRange(range) {
            let next: UInt16 = i + 1 < NSMaxRange(range) ? plain.character(at: i + 1) : 0
            let han = Self.isHan(unit)
            var em: CGFloat = 0
            if (han && western(next)) || (western(unit) && Self.isHan(next)) { em = 0.2 }
            if punctuation && closing(unit) && (closing(next) || [0x201C, 0x300A, 0xFF08, 0x300C].contains(next)) {
                em = -0.25
            }
            if em != 0 || (han && extra != 0) {
                let attrs = text.attributes(at: i, effectiveRange: nil)
                if attrs[.wordPreviewFootnote] == nil, let font = attrs[.font] as? NSFont {
                    let original = (attrs[.kern] as? NSNumber)?.doubleValue ?? 0
                    let kern = CGFloat(original) + em * font.pointSize + (han ? extra : 0)
                    text.addAttribute(.kern, value: max(-font.pointSize * 0.6, kern), range: NSRange(location: i, length: 1))
                }
            }
            unit = next
        }
    }
}

extension WordPreviewDocument.Section {
    func ruleIndex(_ position: Int) -> Int {
        var low = 0, high = sectionStarts.count
        while low < high {
            let mid = (low + high) / 2
            if sectionStarts[mid] <= position { low = mid + 1 } else { high = mid }
        }
        return max(0, low - 1)
    }

    @MainActor
    func prepare(_ result: NSMutableAttributedString) -> [Int: WordNoteLayout] {
        let string = text.string as NSString
        var offset = 0
        var previous: CGFloat = 0
        var band = 0
        var rulesByID: [Int: WordNoteLayout] = [:]
        while offset < text.length {
            let range = string.paragraphRange(for: NSRange(location: offset, length: 0))
            guard NSMaxRange(range) > offset else { break }
            let rule = layoutRules[ruleIndex(offset)]
            let settings = text.attribute(.wordParagraphSettings, at: offset, effectiveRange: nil) as? WordParagraphSettings ?? .init()
            let snap = settings.switches["snapToGrid"] != false
            if let style = text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle {
                if let adjusted = style.mutableCopy() as? NSMutableParagraphStyle {
                    adjusted.paragraphSpacingBefore = max(0, style.paragraphSpacingBefore - previous)
                    if snap, let pitch = rule.pitch, adjusted.maximumLineHeight == 0 {
                        adjusted.minimumLineHeight = max(pitch, adjusted.minimumLineHeight)
                    }
                    if !style.isEqual(adjusted) { result.addAttribute(.paragraphStyle, value: adjusted, range: range) }
                }
                previous = style.paragraphSpacing
            }
            rule.space(result, plain: string, range: range, settings: settings, snap: snap)
            offset = NSMaxRange(range)
        }
        let full = NSRange(location: 0, length: text.length)
        text.enumerateAttribute(.wordInlineImage, in: full) { object, range, _ in
            guard let picture = object as? WordPicture else { return }
            while band + 1 < bands.count && bands[band + 1].start <= range.location { band += 1 }
            let width = bands[band].layout.widths.min() ?? textArea.width
            let scale = min(1, width * 0.98 / picture.fitted.width, textArea.height * 0.48 / picture.fitted.height)
            let size = CGSize(width: picture.fitted.width * scale, height: picture.fitted.height * scale)
            for i in range.location..<NSMaxRange(range) {
                WordInline(size: size, image: picture.image, font: .systemFont(ofSize: 10)).install(on: result, at: i)
            }
        }
        text.enumerateAttribute(.wordPreviewFootnote, in: full) { value, range, _ in
            guard let id = value as? Int else { return }
            let rule = layoutRules[ruleIndex(range.location)].notes
            rulesByID[id] = rule
            guard rule.custom else { return }
            let attrs = text.attributes(at: range.location, effectiveRange: nil)
            let font = attrs[.font] as? NSFont ?? .systemFont(ofSize: 8)
            let rise = CGFloat((attrs[.baselineOffset] as? NSNumber)?.doubleValue ?? 0)
            let sample = rule.label(id, onPage: min(id - 1, 7))
            let width = (sample as NSString).size(withAttributes: [.font: font]).width
            let size = CGSize(width: max(width, font.pointSize * 0.7), height: font.ascender + rise)
            // Preserve UTF-16 lengths for row, section, image and manual-break offsets.
            result.replaceCharacters(in: range, with: "\u{FFFC}" + String(repeating: "\u{200B}", count: range.length - 1))
            WordInline(size: size, note: id, font: font, rise: rise).install(on: result, at: range.location)
        }
        return rulesByID
    }
}
