import AppKit

/// Direct formatting overrides for the edited Word run or paragraph.
@MainActor
enum WordFormat {
    case font(String)
    case size(Int)
    case bold(Bool)
    case italic(Bool)
    case underline(Bool)
    case alignment(NSTextAlignment)
    case paragraph(WordParagraphChange)

    var formatsParagraph: Bool {
        switch self {
        case .alignment, .paragraph: true
        default: false
        }
    }

    func apply(to container: XMLElement) throws {
        switch self {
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
            case .alignment, .paragraph: break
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
