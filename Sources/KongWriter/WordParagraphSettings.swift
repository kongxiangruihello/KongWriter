import AppKit

extension NSAttributedString.Key {
    static let wordParagraphSettings = NSAttributedString.Key("KongWriter.WordParagraphSettings")
}

struct WordParagraphSettings: Hashable {
    struct Measure: Hashable {
        var value: Double = 0
        var relative = false
    }

    struct TabStop: Hashable {
        var position: Double
        var alignment: String = "left"
        var leader: String = "none"
    }

    enum LineMode: String, CaseIterable, Identifiable {
        case single, oneAndHalf, double, atLeast, exact, multiple
        var id: Self { self }
        var title: String {
            switch self {
            case .single: "单倍行距"
            case .oneAndHalf: "1.5 倍行距"
            case .double: "双倍行距"
            case .atLeast: "最小值"
            case .exact: "固定值"
            case .multiple: "多倍行距"
            }
        }
    }

    struct Switch: Identifiable {
        let id: String
        let title: String
        var defaultValue = false
    }

    static let layoutSwitches = [
        Switch(id: "mirrorIndents", title: "对称缩进"),
        Switch(id: "adjustRightInd", title: "按文档网格调整右缩进", defaultValue: true),
        Switch(id: "contextualSpacing", title: "同样式段落不增加段距"),
        Switch(id: "snapToGrid", title: "按文档网格对齐", defaultValue: true)
    ]
    static let paginationSwitches = [
        Switch(id: "widowControl", title: "孤行控制", defaultValue: true),
        Switch(id: "keepNext", title: "与下段同页"),
        Switch(id: "keepLines", title: "段中不分页"),
        Switch(id: "pageBreakBefore", title: "段前分页"),
        Switch(id: "suppressLineNumbers", title: "抑制行号"),
        Switch(id: "suppressAutoHyphens", title: "禁止自动断字")
    ]
    static let eastAsianSwitches = [
        Switch(id: "kinsoku", title: "按中文避头尾规则换行", defaultValue: true),
        Switch(id: "wordWrap", title: "允许西文在单词中间换行"),
        Switch(id: "overflowPunct", title: "允许标点溢出边界", defaultValue: true),
        Switch(id: "topLinePunct", title: "允许行首标点压缩"),
        Switch(id: "autoSpaceDE", title: "自动调整中文与西文间距", defaultValue: true),
        Switch(id: "autoSpaceDN", title: "自动调整中文与数字间距", defaultValue: true)
    ]

    var alignment = "left"
    var outline = 9
    var collapsed = false
    var left = Measure()
    var right = Measure()
    var special = "none"
    var offset = Measure()
    var before = Measure()
    var after = Measure()
    var lineMode: LineMode = .single
    var lineValue: Double = 1
    mutating func selectLineMode(_ mode: LineMode, em: Double) {
        guard mode != lineMode else { return }
        let points = max(1, em)
        let absolute = lineMode == .exact || lineMode == .atLeast
        switch mode {
        case .single: lineValue = 1
        case .oneAndHalf: lineValue = 1.5
        case .double: lineValue = 2
        case .multiple:
            if absolute { lineValue = min(10, max(0.1, (lineValue / points * 100).rounded() / 100)) }
        case .exact, .atLeast:
            if !absolute { lineValue = max(1, (points * lineValue * 20).rounded() / 20) }
        }
        lineMode = mode
    }

    var switches: [String: Bool] = [:]
    var textAlignment = "auto"
    var tabs: [TabStop] = []

    @MainActor
    static func read(_ layers: [XMLElement]) -> Self {
        var result = Self()
        func leaf(_ key: String) -> String? { WordPreviewStyles.value(key, in: layers) }
        func measure(_ name: String, _ keys: [String], _ relativeKeys: [String], signed: Bool = false) -> Measure? {
            for layer in layers.reversed() {
                for (keys, unit) in [(relativeKeys, 100.0), (keys, 20.0)] {
                    if let raw = WordPreviewStyles.value(name, keys: keys, in: [layer]),
                       let value = Int(raw), abs(Double(value)) <= 65536 {
                        return Measure(value: (signed ? Double(value) : max(0, Double(value))) / unit, relative: unit == 100)
                    }
                }
            }
            return nil
        }
        result.alignment = ["start": "left", "end": "right"][leaf("jc") ?? ""] ?? leaf("jc") ?? "left"
        result.outline = min(9, max(0, leaf("outlineLvl").flatMap(Int.init) ?? 9))
        for layer in layers.reversed() {
            if let flag = DocxTransfer.elements(layer).first(where: { $0.localName == "collapsed" && $0.uri == WordParagraphChange.word15 }) {
                let value = flag.attribute(forLocalName: "val", uri: WordParagraphChange.word15)?.stringValue ?? "1"
                result.collapsed = !["0", "false", "off"].contains(value)
                break
            }
        }
        result.left = measure("ind", ["start", "left"], ["startChars", "leftChars"], signed: true) ?? Measure()
        result.right = measure("ind", ["end", "right"], ["endChars", "rightChars"], signed: true) ?? Measure()
        for layer in layers.reversed() {
            if let key = ["hanging", "firstLine"].first(where: {
                WordPreviewStyles.value("ind", keys: [$0, $0 + "Chars"], in: [layer]) != nil
            }), let value = measure("ind", [key], [key + "Chars"]) {
                result.special = value.value == 0 ? "none" : key
                result.offset = value
                break
            }
        }
        result.before = measure("spacing", ["before"], ["beforeLines"]) ?? Measure()
        result.after = measure("spacing", ["after"], ["afterLines"]) ?? Measure()
        if let raw = WordPreviewStyles.value("spacing", keys: ["line"], in: layers).flatMap(Int.init), raw > 0 {
            switch WordPreviewStyles.value("spacing", keys: ["lineRule"], in: layers) {
            case "atLeast": result.lineMode = .atLeast; result.lineValue = Double(raw) / 20
            case "exact": result.lineMode = .exact; result.lineValue = Double(raw) / 20
            default:
                result.lineMode = [240: LineMode.single, 360: .oneAndHalf, 480: .double][raw] ?? .multiple
                result.lineValue = Double(raw) / 240
            }
        }
        for option in layoutSwitches + paginationSwitches + eastAsianSwitches {
            let elements = layers.flatMap { DocxTransfer.wordChildren($0, named: option.id) }
            result.switches[option.id] = elements.last.map {
                !["0", "false", "off"].contains(DocxTransfer.attribute("val", of: $0) ?? "1")
            } ?? option.defaultValue
        }
        result.textAlignment = leaf("textAlignment") ?? "auto"

        var tabs: [Int: TabStop] = [:]
        for layer in layers {
            let group = DocxTransfer.wordChildren(layer, named: "tabs").first
            for tab in DocxTransfer.wordChildren(group, named: "tab") {
                guard let position = DocxTransfer.attribute("pos", of: tab).flatMap(Int.init) else { continue }
                let alignment = DocxTransfer.attribute("val", of: tab) ?? "left"
                tabs[position] = alignment == "clear" ? nil : TabStop(position: Double(position) / 20, alignment: alignment,
                    leader: DocxTransfer.attribute("leader", of: tab) ?? "none")
            }
        }
        result.tabs = tabs.values.sorted { $0.position < $1.position }
        return result
    }
}

@MainActor
struct WordParagraphChange {
    static let word15 = "http://schemas.microsoft.com/office/word/2012/wordml"
    let initial: WordParagraphSettings
    let current: WordParagraphSettings
    var makeDefault = false

    func apply(to properties: XMLElement, force: Bool = false) throws {
        // WordprocessingML orders the children of w:pPr.
        let order = ["pStyle", "keepNext", "keepLines", "pageBreakBefore", "framePr", "widowControl", "numPr",
                     "suppressLineNumbers", "pBdr", "shd", "tabs", "suppressAutoHyphens", "kinsoku", "wordWrap",
                     "overflowPunct", "topLinePunct", "autoSpaceDE", "autoSpaceDN", "bidi", "adjustRightInd",
                     "snapToGrid", "spacing", "ind", "contextualSpacing", "mirrorIndents", "suppressOverlap",
                     "jc", "textDirection", "textAlignment", "textboxTightWrap", "outlineLvl", "divId", "cnfStyle",
                     "rPr", "sectPr", "pPrChange"]
        func property(_ name: String) -> XMLElement {
            WordFormat.child(name, in: properties, before: Set(order.drop { $0 != name }.dropFirst()))
        }
        func value(_ name: String, _ next: String, previous: String) {
            if force || next != previous { WordFormat.set("val", next, on: property(name)) }
        }
        func remove(_ keys: [String], from element: XMLElement) {
            for key in keys { element.attribute(forLocalName: key, uri: DocxTransfer.wordNamespace)?.detach() }
        }
        func number(_ amount: Double, scale: Double) throws -> Int {
            guard amount.isFinite, abs(amount * scale) <= 65536 else {
                throw WordTransferError.incompatible("段落数值超出范围，请检查缩进、间距或制表位。")
            }
            return Int((amount * scale).rounded())
        }
        func measure(_ amount: WordParagraphSettings.Measure, absolute: String, relative: String,
                     element: XMLElement, aliases: [String] = []) throws {
            remove([absolute, relative] + aliases, from: element)
            if amount.relative {
                WordFormat.set(relative, String(try number(amount.value, scale: 100)), on: element)
            } else {
                WordFormat.set(absolute, String(try number(amount.value, scale: 20)), on: element)
            }
        }

        value("jc", current.alignment, previous: initial.alignment)
        value("outlineLvl", String(current.outline), previous: String(initial.outline))
        value("textAlignment", current.textAlignment, previous: initial.textAlignment)
        for option in WordParagraphSettings.layoutSwitches + WordParagraphSettings.paginationSwitches + WordParagraphSettings.eastAsianSwitches {
            let currentValue = current.switches[option.id] ?? option.defaultValue
            let initialValue = initial.switches[option.id] ?? option.defaultValue
            value(option.id, currentValue ? "1" : "0", previous: initialValue ? "1" : "0")
        }
        if force || current.left != initial.left {
            try measure(current.left, absolute: "left", relative: "leftChars", element: property("ind"), aliases: ["start", "startChars"])
        }
        if force || current.right != initial.right {
            try measure(current.right, absolute: "right", relative: "rightChars", element: property("ind"), aliases: ["end", "endChars"])
        }
        if force || current.special != initial.special || current.offset != initial.offset {
            let indent = property("ind")
            remove(["hanging", "hangingChars", "firstLine", "firstLineChars"], from: indent)
            let key = current.special == "hanging" ? "hanging" : "firstLine"
            try measure(current.special == "none" ? .init() : current.offset, absolute: key, relative: key + "Chars", element: indent)
        }
        for (key, next, previous) in [("before", current.before, initial.before), ("after", current.after, initial.after)]
            where force || next != previous {
            guard next.value >= 0 else { throw WordTransferError.incompatible("段前和段后间距不能为负数。") }
            let spacing = property("spacing")
            try measure(next, absolute: key, relative: key + "Lines", element: spacing)
            WordFormat.set(key + "Autospacing", "0", on: spacing)
        }
        if force || current.lineMode != initial.lineMode || current.lineValue != initial.lineValue {
            let spacing = property("spacing")
            let rule = current.lineMode == .exact ? "exact" : current.lineMode == .atLeast ? "atLeast" : "auto"
            let presets: [WordParagraphSettings.LineMode: Int] = [.single: 240, .oneAndHalf: 360, .double: 480]
            if presets[current.lineMode] == nil {
                guard current.lineValue >= 0.05, rule != "auto" || current.lineValue <= 10 else {
                    throw WordTransferError.incompatible("行距至少为 0.05，多倍行距最大为 10 倍。")
                }
            }
            let line = try presets[current.lineMode] ?? number(current.lineValue, scale: rule == "auto" ? 240 : 20)
            WordFormat.set("line", String(line), on: spacing)
            WordFormat.set("lineRule", rule, on: spacing)
        }
        if force || current.tabs != initial.tabs {
            let group = property("tabs")
            let priorPositions = try Set(initial.tabs.map { try number($0.position, scale: 20) })
            let entries = try current.tabs.map { tab in
                (try number(tab.position, scale: 20), tab.alignment, tab.leader)
            }
            let removed = priorPositions.subtracting(entries.map { $0.0 })
            for (position, alignment, leader) in (entries + removed.map { ($0, "clear", "none") }).sorted(by: { $0.0 < $1.0 }) {
                let existing = DocxTransfer.wordChildren(group, named: "tab").first {
                    DocxTransfer.attribute("pos", of: $0) == String(position)
                }
                let tab = existing ?? XMLElement(name: "w:tab", uri: DocxTransfer.wordNamespace)
                WordFormat.set("pos", String(position), on: tab)
                WordFormat.set("val", alignment, on: tab)
                WordFormat.set("leader", leader, on: tab)
                if existing == nil { group.addChild(tab) }
            }
        }
        if current.collapsed != initial.collapsed {
            for node in DocxTransfer.elements(properties) where node.uri == Self.word15 && node.localName == "collapsed" {
                node.detach()
            }
            let compatibility = "http://schemas.openxmlformats.org/markup-compatibility/2006"
            let xml = """
            <w15:collapsed xmlns:w15="\(Self.word15)" xmlns:mc="\(compatibility)" mc:Ignorable="w15" w15:val="\(current.collapsed ? "1" : "0")"/>
            """
            let node = try XMLElement(xmlString: xml)
            if let index = properties.children?.firstIndex(where: { $0.localName == "pPrChange" }) {
                properties.insertChild(node, at: index)
            } else {
                properties.addChild(node)
            }
        }
    }
}
