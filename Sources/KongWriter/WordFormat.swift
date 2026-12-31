import AppKit

/// Direct formatting overrides for the edited Word run or paragraph.
@MainActor
enum WordFormat {
    case style(String, Int)
    case indent(String, Int)
    case structure(WordStructureAction)
    case table(WordTableDraft)
    case figure(WordFigure)
    case notes(WordNoteCommand)
    case review(WordReviewAction,String)
    case setup(WordPageSetup, WordPageSetup.Action)
    case font(String)
    case ink(String), highlight(String), clear, paint([WordFormat])
    case families(String, String), halfPoints(Int), lineSpacing(Int)
    case size(Int)
    case bold(Bool)
    case italic(Bool)
    case underline(Bool)
    case strike(Bool)
    case vertical(Vertical)
    enum Vertical: String { case baseline, superscript, subscriptText = "subscript" }
    case alignment(NSTextAlignment)
    case paragraph(WordParagraphChange)

    var formatsParagraph: Bool {
        switch self {
        case .alignment, .paragraph, .lineSpacing, .style, .indent: true
        default: false
        }
    }

    func apply(to container: XMLElement) throws {
        switch self {
        case .structure, .table, .figure, .setup, .notes, .review: throw WordTransferError.malformed
        case .style(let id, let depth):
            let p = Self.child("pPr", in: container, first: true)
            Self.set("val", id, on: Self.child("pStyle", in: p, first: true))
            for node in DocxTransfer.wordChildren(p, named: "outlineLvl") { node.detach() }
            if depth >= 0 {
                Self.set("val", String(depth > 0 ? depth - 1 : 9), on: Self.child("outlineLvl", in: p, before: ["divId","cnfStyle","rPr","sectPr","pPrChange"]))
            }
        case .indent(let key, let value):
            let p = Self.child("pPr", in: container, first: true)
            let indent = Self.child("ind", in: p, before: ["contextualSpacing","mirrorIndents","suppressOverlap","jc","textDirection","textAlignment","textboxTightWrap","outlineLvl","divId","cnfStyle","rPr","sectPr","pPrChange"])
            let aliases = key == "left" ? ["start","startChars","left","leftChars"] :
                key == "right" ? ["end","endChars","right","rightChars"] : ["firstLine","firstLineChars","hanging","hangingChars"]
            for alias in aliases { indent.attribute(forLocalName: alias, uri: DocxTransfer.wordNamespace)?.detach() }
            Self.set(key + "Chars", String(value), on: indent)
        case .paint(let commands):
            for command in commands { try command.apply(to: container) }
        case .lineSpacing(let units):
            let properties = Self.child("pPr", in: container, first: true)
            let spacing = Self.child("spacing", in: properties, before: [
                "ind", "contextualSpacing", "mirrorIndents", "suppressOverlap", "jc", "textDirection",
                "textAlignment", "textboxTightWrap", "outlineLvl", "divId", "cnfStyle", "rPr", "sectPr", "pPrChange"
            ])
            Self.set("line", String(units), on: spacing)
            Self.set("lineRule", "auto", on: spacing)
        case .paragraph(let change):
            try change.apply(to: Self.child("pPr", in: container, first: true))
        case .alignment(let alignment):
            let properties = Self.child("pPr", in: container, first: true)
            let justification = Self.child("jc", in: properties, before: [
                "textDirection", "textAlignment", "textboxTightWrap", "outlineLvl", "divId",
                "cnfStyle", "rPr", "sectPr", "pPrChange"
            ])
            let value = [NSTextAlignment.left: "left", .center: "center", .right: "right", .justified: "both"]
            Self.set("val", value[alignment] ?? "left", on: justification)
        default:
            let properties = Self.child("rPr", in: container, first: true)
            let order = ["rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps", "strike",
                         "dstrike", "outline", "shadow", "emboss", "imprint", "noProof", "snapToGrid", "vanish",
                         "webHidden", "color", "spacing", "w", "kern", "position", "sz", "szCs", "highlight",
                         "u", "effect", "bdr", "shd", "fitText", "vertAlign", "rtl", "cs", "em", "lang",
                         "eastAsianLayout", "specVanish", "oMath", "rPrChange"]
            func property(_ name: String) -> XMLElement {
                let following = order.drop { $0 != name }.dropFirst()
                return Self.child(name, in: properties, before: Set(following))
            }
            switch self {
            case .clear:
                let removable: Set<String> = ["rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps",
                    "strike", "dstrike", "color", "spacing", "w", "kern", "position", "sz", "szCs",
                    "highlight", "u", "shd", "vertAlign", "outline", "shadow", "emboss", "imprint"]
                for node in DocxTransfer.elements(properties) where node.uri == DocxTransfer.wordNamespace
                    && removable.contains(node.localName ?? "") { node.detach() }
            case .ink(let hex):
                let color = property("color")
                for key in ["themeColor", "themeTint", "themeShade"] {
                    color.attribute(forLocalName: key, uri: DocxTransfer.wordNamespace)?.detach()
                }
                Self.set("val", hex, on: color)
            case .highlight(let name): Self.set("val", name, on: property("highlight"))
            case .families(let latin, let asian):
                let fonts = property("rFonts")
                for key in ["ascii", "hAnsi", "eastAsia"] { Self.set(key, key == "eastAsia" ? asian : latin, on: fonts) }
            case .halfPoints(let points):
                for key in ["sz", "szCs"] { Self.set("val", String(points), on: property(key)) }
            case .font(let name):
                let fonts = property("rFonts")
                for key in ["ascii", "hAnsi", "eastAsia", "cs"] {
                    Self.set(key, name, on: fonts)
                    fonts.attribute(forLocalName: key + "Theme", uri: DocxTransfer.wordNamespace)?.detach()
                }
                fonts.attribute(forLocalName: "cstheme", uri: DocxTransfer.wordNamespace)?.detach()
            case .size(let points):
                for key in ["sz", "szCs"] { Self.set("val", String(points * 2), on: property(key)) }
            case .bold(let enabled):
                for key in ["b", "bCs"] { Self.set("val", enabled ? "1" : "0", on: property(key)) }
            case .italic(let enabled):
                for key in ["i", "iCs"] { Self.set("val", enabled ? "1" : "0", on: property(key)) }
            case .underline(let enabled): Self.set("val", enabled ? "single" : "none", on: property("u"))
            case .strike(let enabled):
                Self.set("val", enabled ? "1" : "0", on: property("strike"))
                for item in DocxTransfer.wordChildren(properties, named: "dstrike") { item.detach() }
            case .vertical(let position): Self.set("val", position.rawValue, on: property("vertAlign"))
            case .alignment, .paragraph, .paint, .lineSpacing, .style, .indent, .structure, .table, .figure, .setup, .notes, .review: break
            }
        }
    }

    static func child(_ name: String, in parent: XMLElement, first: Bool = false,
                              before following: Set<String> = []) -> XMLElement {
        if let existing = DocxTransfer.wordChildren(parent, named: name).first { return existing }
        let node = XMLElement(name: "w:" + name, uri: DocxTransfer.wordNamespace)
        if first { parent.insertChild(node, at: 0) }
        else if let index = parent.children?.firstIndex(where: { $0.uri == DocxTransfer.wordNamespace && following.contains($0.localName ?? "") }) {
            parent.insertChild(node, at: index)
        } else {
            parent.addChild(node)
        }
        return node
    }

    static func set(_ name: String, _ value: String, on element: XMLElement) {
        if let attribute = element.attribute(forLocalName: name, uri: DocxTransfer.wordNamespace) {
            attribute.stringValue = value
        } else if let attribute = XMLNode.attribute(withName: "w:" + name, uri: DocxTransfer.wordNamespace, stringValue: value) as? XMLNode {
            element.addAttribute(attribute)
        }
    }
}

extension NSAttributedString.Key {
    static let wordItalic = NSAttributedString.Key("KongWriter.WordItalic")
    static let wordVertical = NSAttributedString.Key("KongWriter.WordVertical")
}

enum WordTextStyle: String, CaseIterable {
    case bold = "粗体", italic = "斜体", underline = "下划线", strike = "删除线"
    case raised = "上标", lowered = "下标"

    var hint: String {
        switch self {
        case .bold: "⌘B"
        case .italic: "⌘I"
        case .underline: "⌘U"
        case .strike: "⇧⌘X"
        case .raised: "⇧⌘="
        case .lowered: "⌘="
        }
    }

    @MainActor
    func active(_ a: [NSAttributedString.Key: Any]) -> Bool {
        let traits = (a[.font] as? NSFont)?.fontDescriptor.symbolicTraits
        switch self {
        case .bold: return traits?.contains(.bold) == true || (a[.strokeWidth] as? Double ?? 0) < 0
        case .italic: return (a[.wordItalic] as? Bool) ?? (traits?.contains(.italic) == true)
        case .underline: return (a[.underlineStyle] as? Int ?? 0) > 0
        case .strike: return (a[.strikethroughStyle] as? Int ?? 0) > 0
        case .raised: return a[.wordVertical] as? String == "superscript"
        case .lowered: return a[.wordVertical] as? String == "subscript"
        }
    }

    @MainActor
    func toggled(_ a: [NSAttributedString.Key: Any]) -> WordFormat {
        let enable = !active(a)
        switch self {
        case .bold: return .bold(enable)
        case .italic: return .italic(enable)
        case .underline: return .underline(enable)
        case .strike: return .strike(enable)
        case .raised: return .vertical(enable ? .superscript : .baseline)
        case .lowered: return .vertical(enable ? .subscriptText : .baseline)
        }
    }
}
