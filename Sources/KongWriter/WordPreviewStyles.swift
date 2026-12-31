import AppKit
import CoreText

extension NSAttributedString.Key {
    static let wordParagraphStyleID = NSAttributedString.Key("KongWriter.WordParagraphStyleID")
}

/// Resolves the style cascade for the read-only display of a Word document.
@MainActor
final class WordPreviewStyles {
    struct Paragraph {
        let attributes: [NSAttributedString.Key: Any]
        let runProperties: [XMLElement]
        let pageBreakBefore: Bool
    }

    struct Run {
        let attributes: [NSAttributedString.Key: Any]
        let western: String
        let eastAsian: String
        let size: CGFloat
        let bold: Bool
        let italic: Bool
        let vertical: String?
    }

    private struct FontKey: Hashable {
        let family: String
        let size: CGFloat
        let asian: Bool
        let bold: Bool
        let italic: Bool
    }

    private var fonts: [FontKey: NSFont] = [:]
    private let asianLanguage: String
    private let defaults: XMLElement?
    private let defaultParagraph: String?
    private let styles: [String: XMLElement]
    private let themeFonts: [String: String]
    private let themeColors: [String: String]

    init(styles: XMLElement?, theme: XMLElement?, settings: XMLElement?) {
        let definitions = DocxTransfer.wordChildren(styles, named: "style")
        var indexed: [String: XMLElement] = [:]
        for style in definitions {
            if let id = Self.attribute("styleId", style) { indexed[id] = style }
        }
        self.styles = indexed
        defaults = DocxTransfer.wordChildren(styles, named: "docDefaults").first
        defaultParagraph = definitions.first {
            Self.attribute("type", $0) == "paragraph" && Self.enabled(Self.attribute("default", $0))
        }.flatMap { Self.attribute("styleId", $0) }

        let language = Self.child("themeFontLang", settings).flatMap { Self.attribute("eastAsia", $0) } ?? "zh-CN"
        asianLanguage = language
        let locale = language.lowercased()
        let script: String
        if locale.hasPrefix("ja") { script = "Jpan" }
        else if locale.hasPrefix("ko") { script = "Hang" }
        else if ["zh-tw", "zh-hk", "zh-mo", "zh-hant"].contains(where: { locale.hasPrefix($0) }) { script = "Hant" }
        else { script = "Hans" }

        let elements = DocxTransfer.elements(theme).first { $0.localName == "themeElements" }
        let scheme = DocxTransfer.elements(elements).first { $0.localName == "fontScheme" }
        var fonts: [String: String] = [:]
        for key in ["major", "minor"] {
            let group = DocxTransfer.elements(scheme).first { $0.localName == key + "Font" }
            let members = DocxTransfer.elements(group)
            let latin = members.first { $0.localName == "latin" }?.attribute(forName: "typeface")?.stringValue
            let asian = members.first { $0.localName == "ea" }?.attribute(forName: "typeface")?.stringValue
            let supplemental = members.first { $0.attribute(forName: "script")?.stringValue == script }?
                .attribute(forName: "typeface")?.stringValue
            fonts[key + "Ascii"] = latin
            fonts[key + "HAnsi"] = latin
            fonts[key + "EastAsia"] = [asian, supplemental].compactMap { $0 }.first { !$0.isEmpty }
        }
        themeFonts = fonts

        let colors = DocxTransfer.elements(elements).first { $0.localName == "clrScheme" }
        var palette: [String: String] = [:]
        for color in DocxTransfer.elements(colors) {
            guard let key = color.localName, let definition = DocxTransfer.elements(color).first else { continue }
            palette[key] = definition.attribute(forName: "lastClr")?.stringValue ??
                definition.attribute(forName: "val")?.stringValue
        }
        themeColors = palette
    }

    func paragraph(_ direct: XMLElement?) -> Paragraph {
        let styleID = Self.value("pStyle", in: [direct].compactMap { $0 }) ?? defaultParagraph
        let chain = inheritedStyles(styleID)
        let inherited = Self.child("pPr", Self.child("pPrDefault", defaults))
        let properties = ([inherited] + chain.map { Self.child("pPr", $0) } + [direct]).compactMap { $0 }
        let runDefault = Self.child("rPr", Self.child("rPrDefault", defaults))
        let runProperties = ([runDefault] + chain.map { Self.child("rPr", $0) }).compactMap { $0 }

        let layout = NSMutableParagraphStyle()
        let justification = Self.value("jc", in: properties)
        let alignments: [String: NSTextAlignment] = [
            "left": .left, "start": .left, "right": .right, "end": .right,
            "center": .center, "both": .justified, "distribute": .justified
        ]
        layout.alignment = alignments[justification ?? ""] ?? .natural
        let size = pointSize(runProperties)
        func indent(_ points: [String], characters: [String]) -> CGFloat? {
            for layer in properties.reversed() {
                if let raw = Self.value("ind", keys: characters, in: [layer]), let number = Self.measure(raw, units: 100) {
                    return number * size
                }
                if let raw = Self.value("ind", keys: points, in: [layer]) { return Self.measure(raw) }
            }
            return nil
        }
        layout.headIndent = indent(["start", "left"], characters: ["startChars", "leftChars"]) ?? 0
        let right = indent(["end", "right"], characters: ["endChars", "rightChars"]) ?? 0
        layout.tailIndent = -max(0, right)
        // A derived hanging indent replaces a base first-line indent, and vice versa.
        for layer in properties.reversed() {
            if let hanging = indentValue("hanging", layer: layer, size: size) {
                layout.firstLineHeadIndent = layout.headIndent - hanging
                break
            }
            if let first = indentValue("firstLine", layer: layer, size: size) {
                layout.firstLineHeadIndent = layout.headIndent + first
                break
            }
            layout.firstLineHeadIndent = layout.headIndent
        }
        func spacing(_ key: String) -> CGFloat {
            for layer in properties.reversed() {
                if let lines = Self.value("spacing", keys: [key + "Lines"], in: [layer]),
                   let amount = Self.measure(lines, units: 100) { return max(0, amount * max(size, layout.minimumLineHeight, size * layout.lineHeightMultiple)) }
                if let raw = Self.value("spacing", keys: [key], in: [layer]), let points = Self.measure(raw) { return max(0, points) }
            }
            return 0
        }
        if let raw = Self.value("spacing", keys: ["line"], in: properties) {
            switch Self.value("spacing", keys: ["lineRule"], in: properties) {
            case "exact":
                if let line = Self.measure(raw), line > 0 {
                    layout.minimumLineHeight = line
                    layout.maximumLineHeight = line
                }
            case "atLeast": layout.minimumLineHeight = max(0, Self.measure(raw) ?? 0)
            default: layout.lineHeightMultiple = min(10, max(0, Self.measure(raw, units: 240) ?? 0))
            }
        }

        layout.paragraphSpacingBefore = spacing("before")
        layout.paragraphSpacing = spacing("after")
        var settings = WordParagraphSettings.read(properties)
        // Character wrapping also splits Chinese opening/closing punctuation.
        if settings.switches["kinsoku"] == true {
            layout.lineBreakStrategy = .standard
        } else if settings.switches["wordWrap"] == true {
            layout.lineBreakMode = .byCharWrapping
        }
        if settings.switches["suppressAutoHyphens"] == true { layout.hyphenationFactor = 0 }
        if !settings.tabs.isEmpty {
            layout.tabStops = settings.tabs.compactMap { tab in
                let alignments: [String: NSTextAlignment] = ["left": .left, "start": .left, "center": .center,
                                                             "right": .right, "end": .right, "decimal": .right]
                guard let alignment = alignments[tab.alignment] else { return nil }
                let options: [NSTextTab.OptionKey: Any] = tab.alignment == "decimal"
                    ? [.columnTerminators: CharacterSet(charactersIn: ".")] : [:]
                return NSTextTab(textAlignment: alignment, location: CGFloat(tab.position), options: options)
            }
        }

        let level = Self.value("outlineLvl", in: properties).flatMap(Int.init)
        var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: layout, .wordParagraphSettings: settings,
                                                       .wordParagraphStyleID: styleID ?? ""]
        if Self.value("widowControl", in: properties).map({ Self.enabled($0) }) ?? true {
            attributes[.wordWidowControl] = true
        }
        let namedHeading = styleID?.lowercased().hasPrefix("heading") == true &&
            styleID?.last?.wholeNumberValue.map { (1...9).contains($0) } == true
        let heading = level.map { (0...8).contains($0) } ?? namedHeading
        if heading {
            for key in ["keepLines", "keepNext"] where Self.value(key, in: properties) == nil {
                settings.switches[key] = true
            }
            attributes[.wordParagraphSettings] = settings
        }
        if settings.switches["keepLines"] == true { attributes[.wordPreviewKeepLines] = true }
        if settings.switches["keepNext"] == true { attributes[.wordKeepNext] = true }
        if heading {
            let depth = level.map { $0 + 1 } ?? styleID?.last?.wholeNumberValue ?? 1
            if let match = WriterParagraphStyle.allCases.first(where: { $0.headingLevel == depth }) {
                attributes[.writerParagraphStyle] = match.rawValue
            }
        }
        if let border = properties.reversed().compactMap({ Self.child("bottom", Self.child("pBdr", $0)) }).first,
           let kind = Self.attribute("val", border), !["none", "nil"].contains(kind) {
            let width = min(12, max(0.25, Self.measure(Self.attribute("sz", border), units: 8) ?? 0.5))
            let distance = min(30, max(0, Self.measure(Self.attribute("space", border), units: 1) ?? 1))
            attributes[.wordPreviewBottomBorder] = WordPreviewBorder(width: width, distance: distance,
                color: color(border, value: "color") ?? .black)
            layout.paragraphSpacing = max(layout.paragraphSpacing, distance + width)
        }
        return Paragraph(attributes: attributes, runProperties: runProperties,
                         pageBreakBefore: Self.enabled(Self.value("pageBreakBefore", in: properties)))
    }

    func run(_ direct: XMLElement?, in paragraph: Paragraph) -> Run {
        let directLayers = [direct].compactMap { $0 }
        let characterStyle = Self.value("rStyle", in: directLayers)
        let properties = paragraph.runProperties + inheritedStyles(characterStyle).compactMap { Self.child("rPr", $0) } + directLayers
        var attributes = paragraph.attributes
        if let element = properties.reversed().compactMap({ Self.child("color", $0) }).first {
            attributes[.foregroundColor] = color(element, value: "val")
        }
        if let fill = Self.value("shd", keys: ["fill"], in: properties), let background = DocxTransfer.rgb(fill) {
            attributes[.backgroundColor] = background
        }
        if let name = Self.value("highlight", in: properties), let mark = WordPalette.highlight(name) {
            attributes[.wordHighlight] = name
            attributes[.backgroundColor] = mark
        }
        if let underline = Self.value("u", in: properties), !["none", "nil"].contains(underline) {
            attributes[.underlineStyle] = underline == "double" ? NSUnderlineStyle.double.rawValue : NSUnderlineStyle.single.rawValue
        }
        if Self.enabled(Self.value("strike", in: properties)) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        if let spacing = Self.measure(Self.value("spacing", in: properties)) {
            attributes[.kern] = min(100, max(-pointSize(properties) * 0.8, spacing))
        }
        if let shift = Self.measure(Self.value("position", in: properties), units: 2), abs(shift) <= 200 {
            attributes[.baselineOffset] = shift
        }

        func fontFamily(theme: [String], literal: [String]) -> String? {
            for layer in properties.reversed() {
                if let alias = Self.value("rFonts", keys: theme, in: [layer]), let family = themeFonts[alias] { return family }
                if let family = Self.value("rFonts", keys: literal, in: [layer]), !family.isEmpty { return family }
            }
            return nil
        }
        let latin = fontFamily(theme: ["asciiTheme", "hAnsiTheme"], literal: ["ascii", "hAnsi"]) ?? "Times New Roman"
        let asian = fontFamily(theme: ["eastAsiaTheme"], literal: ["eastAsia"]) ?? latin
        return Run(attributes: attributes, western: latin, eastAsian: asian, size: pointSize(properties),
                   bold: Self.enabled(Self.value("b", in: properties)), italic: Self.enabled(Self.value("i", in: properties)),
                   vertical: Self.value("vertAlign", in: properties))
    }

    func append(_ text: String, style: Run, to target: NSMutableAttributedString,
                footnote: Int? = nil, superscript: Bool = false) {
        guard !text.isEmpty else { return }
        let raised = footnote != nil || superscript || style.vertical == "superscript"
        let lowered = style.vertical == "subscript"
        let size = raised || lowered ? style.size * 0.70 : style.size
        var attributes = style.attributes
        attributes[.wordLatinFamily] = style.western
        attributes[.wordAsianFamily] = style.eastAsian
        attributes[.wordSourceSize] = style.size
        attributes[.wordItalic] = style.italic
        attributes[.wordVertical] = style.vertical
        if raised || lowered { attributes[.baselineOffset] = style.size * (raised ? 0.32 : -0.18) }
        if let footnote { attributes[.wordPreviewFootnote] = footnote }

        var start = text.startIndex
        var asian = Self.isEastAsian(text[start])
        for index in text.indices {
            let next = Self.isEastAsian(text[index])
            guard next != asian else { continue }
            apply(text[start..<index], asian: asian)
            start = index
            asian = next
        }
        apply(text[start...], asian: asian)

        func apply(_ value: Substring, asian: Bool) {
            let family = asian ? style.eastAsian : style.western
            let font = resolvedFont(family, size: size, asian: asian, bold: style.bold, italic: style.italic)
            attributes[.font] = font
            attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = asian ? asianLanguage : nil
            attributes[.strokeWidth] = style.bold && !font.fontDescriptor.symbolicTraits.contains(.bold) ? -2.5 : nil
            target.append(NSAttributedString(string: String(value), attributes: attributes))
        }
    }

    private func resolvedFont(_ family: String, size: CGFloat, asian: Bool, bold: Bool, italic: Bool) -> NSFont {
        let key = FontKey(family: family, size: size, asian: asian, bold: bold, italic: italic)
        if let cached = fonts[key] { return cached }
        let aliases: [String: [String]] = [
            "宋体": ["SimSun", "Songti SC"], "simsun": ["宋体", "Songti SC"],
            "新宋体": ["NSimSun", "Songti SC"], "nsimsun": ["新宋体", "Songti SC"],
            "等线": ["DengXian", "PingFang SC"], "dengxian": ["等线", "PingFang SC"],
            "黑体": ["SimHei", "Heiti SC", "PingFang SC"], "simhei": ["黑体", "Heiti SC", "PingFang SC"],
            "楷体": ["KaiTi", "Kaiti SC"], "kaiti": ["楷体", "Kaiti SC"],
            "仿宋": ["FangSong", "STFangsong", "Songti SC"], "fangsong": ["仿宋", "STFangsong", "Songti SC"],
            "微软雅黑": ["Microsoft YaHei", "PingFang SC"], "microsoft yahei": ["微软雅黑", "PingFang SC"]
        ]
        let normalized = family.lowercased().replacingOccurrences(of: "_gb2312", with: "")
            .replacingOccurrences(of: "-gb2312", with: "").replacingOccurrences(of: " gb2312", with: "")
        let alternatives: [String: [String]] = [
            "华文宋体": ["STSong", "Songti SC"], "中宋": ["STZhongsong", "Songti SC"],
            "华文中宋": ["STZhongsong", "Songti SC"], "方正小标宋简体": ["Songti SC", "STSong"],
            "华文楷体": ["STKaiti", "Kaiti SC"], "华文仿宋": ["STFangsong", "Songti SC"],
            "华文黑体": ["STHeiti", "Heiti SC", "PingFang SC"], "宋體": ["Songti TC", "Songti SC"],
            "標楷體": ["BiauKai", "Kaiti TC", "Kaiti SC"], "細明體": ["MingLiU", "Songti TC"]
        ]
        let names = [family] + (aliases[normalized] ?? alternatives[normalized] ?? []) + (asian ? ["Songti SC", "PingFang SC"] : [])
        let manager = NSFontManager.shared
        let base = names.lazy.compactMap { name -> NSFont? in
            guard let font = manager.font(withFamily: name, traits: [], weight: 5, size: size) ??
                    NSFont(name: name, size: size),
                  !asian || font.coveredCharacterSet.contains("中".unicodeScalars.first!) else { return nil }
            return font
        }.first ?? NSFont.systemFont(ofSize: size, weight: bold ? .bold : .regular)
        var resolved = bold ? manager.convert(base, toHaveTrait: .boldFontMask) : base
        if italic && !resolved.fontDescriptor.symbolicTraits.contains(.italic) {
            let slanted = manager.convert(resolved, toHaveTrait: .italicFontMask)
            let traits = slanted.fontDescriptor.symbolicTraits
            if traits.contains(.italic) && (!resolved.fontDescriptor.symbolicTraits.contains(.bold) || traits.contains(.bold)) {
                resolved = slanted
            } else {
                let matrix: [CGFloat] = [size, 0, size * 0.22, size, 0, 0]
                let name = resolved.fontName
                resolved = matrix.withUnsafeBufferPointer { buffer in
                    buffer.baseAddress.flatMap { NSFont(name: name, matrix: $0) }
                } ?? resolved
            }
        }
        fonts[key] = resolved
        return resolved
    }

    private func inheritedStyles(_ start: String?) -> [XMLElement] {
        var id = start
        var visited = Set<String>()
        var chain: [XMLElement] = []
        while let key = id, chain.count < 64, visited.insert(key).inserted, let style = styles[key] {
            chain.append(style)
            id = Self.value("basedOn", in: [style])
        }
        return Array(chain.reversed())
    }

    private func pointSize(_ properties: [XMLElement]) -> CGFloat {
        guard let raw = Self.value("sz", in: properties) ?? Self.value("szCs", in: properties),
              let number = Double(raw), (2...400).contains(number) else { return 11 }
        return CGFloat(number / 2)
    }

    private func indentValue(_ name: String, layer: XMLElement, size: CGFloat) -> CGFloat? {
        if let characters = Self.measure(Self.value("ind", keys: [name + "Chars"], in: [layer]), units: 100) {
            return characters * size
        }
        return Self.measure(Self.value("ind", keys: [name], in: [layer]))
    }

    private func color(_ element: XMLElement, value: String) -> NSColor? {
        let alias = Self.attribute("themeColor", element).map { [
            "dark1": "dk1", "light1": "lt1", "dark2": "dk2", "light2": "lt2",
            "hyperlink": "hlink", "followedHyperlink": "folHlink", "text1": "dk1", "background1": "lt1",
            "text2": "dk2", "background2": "lt2"
        ][$0] ?? $0 }
        let stored = DocxTransfer.rgb(Self.attribute(value, element))
        // Word stores the resolved color alongside theme transforms.
        if Self.attribute("themeTint", element) != nil || Self.attribute("themeShade", element) != nil, let stored {
            return stored
        }
        return alias.flatMap { themeColors[$0] }.flatMap { DocxTransfer.rgb($0) } ?? stored
    }

    private static func isEastAsian(_ character: Character) -> Bool {
        guard let code = character.unicodeScalars.first?.value else { return false }
        return [0x2014, 0x2018, 0x2019, 0x201C, 0x201D, 0x2026].contains(code) ||
            (0x2E80...0x9FFF).contains(code) || (0xAC00...0xD7FF).contains(code) ||
            (0xF900...0xFAFF).contains(code) || (0xFF00...0xFFEF).contains(code) ||
            (0x20000...0x323AF).contains(code)
    }

    private static func child(_ name: String, _ parent: XMLElement?) -> XMLElement? {
        DocxTransfer.wordChildren(parent, named: name).first
    }

    private static func attribute(_ name: String, _ element: XMLElement) -> String? {
        DocxTransfer.attribute(name, of: element)
    }

    static func value(_ property: String, keys: [String] = ["val"], in parents: [XMLElement]) -> String? {
        for parent in parents.reversed() {
            guard let element = child(property, parent) else { continue }
            if let value = keys.lazy.compactMap({ attribute($0, element) }).first { return value }
            if keys == ["val"], ["b", "i", "strike", "pageBreakBefore", "keepNext", "keepLines", "widowControl"].contains(property) { return "1" }
        }
        return nil
    }

    private static func enabled(_ value: String?) -> Bool {
        value.map { ["1", "true", "on"].contains($0) } ?? false
    }

    private static func measure(_ value: String?, units: CGFloat = 20) -> CGFloat? {
        guard let value, let number = Int(value), (-57600...57600).contains(number) else { return nil }
        return CGFloat(number) / units
    }
}
