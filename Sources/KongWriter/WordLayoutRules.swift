import AppKit
import CoreText

extension NSAttributedString.Key {
    static let wordLayoutIndex = NSAttributedString.Key("KongWriter.WordLayoutIndex")
}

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

    static func isHan(_ unit: UInt32) -> Bool {
        (0x3400...0x9FFF).contains(unit) || (0xF900...0xFAFF).contains(unit) || (0x20000...0x323AF).contains(unit)
    }

    @MainActor
    func space(_ text: NSMutableAttributedString, plain: NSString, range: NSRange,
               settings: WordParagraphSettings, snap: Bool) {
        let letters = settings.switches["autoSpaceDE"] != false
        let digits = settings.switches["autoSpaceDN"] != false
        let punctuation = compress != "doNotCompress" && settings.switches["kinsoku"] != false
        let extra = snap ? tracking : 0
        guard letters || digits || punctuation || extra != 0 else { return }
        func western(_ unit: UInt32) -> Bool {
            if digits && (48...57).contains(unit) { return true }
            guard letters else { return false }
            if unit < 128 { return (65...90).contains(unit) || (97...122).contains(unit) }
            // Include accented Latin and pinyin without spacing symbols such as × and ÷.
            guard (0xC0...0x24F).contains(unit) || (0x1E00...0x1EFF).contains(unit),
                  let scalar = Unicode.Scalar(unit) else { return false }
            return CharacterSet.letters.contains(scalar)
        }
        func closing(_ unit: UInt32) -> Bool {
            switch unit {
            case 0xFE50, 0xFE51, 0xFE52, 0xFF61, 0xFF63, 0xFF64, 0x3001, 0x3002, 0xFF0C, 0xFF1B, 0xFF1A, 0xFF01, 0xFF1F, 0x201D, 0x2019, 0x300B, 0xFF09, 0x300D,
                 0x3009, 0x300F, 0x3011, 0x3015, 0x3017, 0x3019, 0x301B, 0xFF3D, 0xFF5D: true
            default: false
            }
        }
        func opening(_ unit: UInt32) -> Bool {
            switch unit {
            case 0xFF62, 0x2018, 0x201C, 0x3008, 0x300A, 0x300C, 0x300E, 0x3010, 0x3014, 0x3016,
                 0x3018, 0x301A, 0xFF08, 0xFF3B, 0xFF5B: true
            default: false
            }
        }
        let end = NSMaxRange(range)
        guard range.length > 0 else { return }
        func scalar(at i: Int) -> UInt32 {
            guard i < end else { return 0 }
            let high = UInt32(plain.character(at: i))
            guard (0xD800...0xDBFF).contains(high), i + 1 < end else { return high }
            let low = UInt32(plain.character(at: i + 1))
            guard (0xDC00...0xDFFF).contains(low) else { return high }
            return 0x10000 + ((high - 0xD800) << 10) + (low - 0xDC00)
        }
        var i = range.location
        var unit = scalar(at: i)
        while i < end {
            let width = unit > 0xFFFF ? 2 : 1
            let next = scalar(at: i + width)
            let han = Self.isHan(unit)
            var em: CGFloat = 0
            if (han && western(next)) || (western(unit) && Self.isHan(next)) { em = 0.2 }
            if punctuation && ((closing(unit) && (closing(next) || opening(next))) ||
                               (opening(unit) && opening(next))) {
                em = -0.25
            }
            if em != 0 || (han && extra != 0) {
                let attrs = text.attributes(at: i, effectiveRange: nil)
                if attrs[.wordPreviewFootnote] == nil,
                   (i + width >= end || text.attribute(.wordPreviewFootnote, at: i + width, effectiveRange: nil) == nil),
                   let font = attrs[.font] as? NSFont {
                    let original = (attrs[.kern] as? NSNumber)?.doubleValue ?? 0
                    let kern = CGFloat(original) + em * font.pointSize + (han ? extra : 0)
                    text.addAttribute(.kern, value: max(-font.pointSize * 0.6, kern), range: NSRange(location: i, length: width))
                }
            }
            i += width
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
    func typography(_ result: NSMutableAttributedString, editorBase: Int? = nil) {
        let string = text.string as NSString
        var offset = 0
        var nextBefore: CGFloat?
        while offset < text.length {
            let range = string.paragraphRange(for: NSRange(location: offset, length: 0))
            guard NSMaxRange(range) > offset else { break }
            let rule = layoutRules[ruleIndex(offset)]
            let settings = text.attribute(.wordParagraphSettings, at: offset, effectiveRange: nil) as? WordParagraphSettings ?? .init()
            let snap = settings.switches["snapToGrid"] != false
            if let style = text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle {
                if let adjusted = style.mutableCopy() as? NSMutableParagraphStyle {
                    let id = text.attribute(.wordParagraphStyleID, at: offset, effectiveRange: nil) as? String
                    let contextual = settings.switches["contextualSpacing"] == true
                    adjusted.paragraphSpacingBefore = nextBefore ?? style.paragraphSpacingBefore
                    nextBefore = nil
                    let next = NSMaxRange(range)
                    if next < text.length,
                       let following = text.attribute(.paragraphStyle, at: next, effectiveRange: nil) as? NSParagraphStyle {
                        let after = style.paragraphSpacing
                        let before = following.paragraphSpacingBefore
                        var gap = max(after, before)
                        if let id, (text.attribute(.wordParagraphStyleID, at: next, effectiveRange: nil) as? String) == id {
                            let options = text.attribute(.wordParagraphSettings, at: next, effectiveRange: nil) as? WordParagraphSettings
                            // Subtract each contextual side from the normal inter-paragraph gap.
                            if contextual { gap -= after }
                            if options?.switches["contextualSpacing"] == true { gap -= before }
                            adjusted.paragraphSpacing = contextual ? 0 : max(0, min(after, gap))
                            if let border = text.attribute(.wordPreviewBottomBorder, at: offset, effectiveRange: nil) as? WordPreviewBorder {
                                adjusted.paragraphSpacing = max(adjusted.paragraphSpacing, border.width + border.distance)
                            }
                        }
                        nextBefore = max(0, gap - adjusted.paragraphSpacing)
                    }
                    if snap, let pitch = rule.pitch, adjusted.maximumLineHeight == 0 {
                        adjusted.minimumLineHeight = max(pitch, adjusted.minimumLineHeight)
                    }
                    if !style.isEqual(adjusted) { result.addAttribute(.paragraphStyle, value: adjusted, range: range) }
                }
            }
            if let editorBase {
                result.addAttribute(.wordLayoutIndex, value: editorBase + ruleIndex(offset), range: range)
            } else {
                rule.space(result, plain: string, range: range, settings: settings, snap: snap)
            }
            offset = NSMaxRange(range)
        }
    }

    @MainActor
    func prepare(_ result: NSMutableAttributedString) -> [Int: WordNoteLayout] {
        typography(result)
        var band = 0
        var rulesByID: [Int: WordNoteLayout] = [:]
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
            if rulesByID[id] == nil { rulesByID[id] = rule }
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
