import Foundation

/// All ranges are UTF-16 offsets into the original HTML buffer.
enum CSSSyntax {
    struct Region {
        let start: Int
        let inline: Bool
    }

    static func styleInsertion(in source: String) -> PlainTextTools.Edit {
        let text = source as NSString
        let newline = source.first(where: \.isNewline).map(String.init) ?? "\n"
        var offset = 0
        for token in HTMLSyntax.tokens(source) {
            let range = token.range
            if token.kind == .declaration, text.substring(with: range).lowercased().hasPrefix("<!doctype") {
                offset = NSMaxRange(range)
            }
            guard token.kind == .tag else { continue }
            let name = text.substring(with: range).lowercased()
            let closing = text.character(at: range.location - 1) == 47
            if (closing && name == "head") || (!closing && name == "body") {
                offset = range.location - (closing ? 2 : 1)
                break
            }
        }
        let prefix = offset > 0 && ![10, 13].contains(text.character(at: offset - 1)) ? newline : ""
        let before = prefix + "<style>" + newline + "  "
        return PlainTextTools.Edit(range: NSRange(location: offset, length: 0),
                                   text: before + newline + "</style>" + newline,
                                   selection: NSRange(location: offset + before.utf16.count, length: 0))
    }

    private struct Context {
        var declarations: Bool
        var property: String?
        var word = ""
        var atRule = ""
        var parentheses = 0
        var blocked = false
        var tokens: [HTMLSyntax.Token] = []
    }

    private static let properties = """
    color background-color font-size font-family font-weight line-height text-align display margin padding
    width height max-width min-width max-height min-height box-sizing background background-image
    background-repeat background-position background-size background-attachment background-clip
    border border-radius border-width border-color border-style border-top border-bottom border-left border-right
    border-collapse border-spacing box-shadow outline outline-color outline-offset opacity visibility
    margin-top margin-bottom margin-left margin-right margin-inline margin-block padding-top padding-bottom
    padding-left padding-right padding-inline padding-block position top left right bottom inset z-index
    overflow overflow-x overflow-y object-fit object-position aspect-ratio float clear vertical-align
    font font-style font-variant font-stretch letter-spacing word-spacing text-decoration text-transform
    text-indent text-shadow text-overflow text-wrap white-space word-break overflow-wrap writing-mode
    list-style list-style-type columns column-count column-width column-gap row-gap gap
    flex flex-flow flex-wrap flex-grow flex-shrink flex-basis flex-direction justify-content justify-items
    justify-self align-items align-content align-self place-items place-content order grid grid-area
    grid-template-columns grid-template-rows grid-template-areas grid-column grid-row grid-auto-flow
    grid-auto-columns grid-auto-rows transform transform-origin transition transition-property transition-duration
    transition-timing-function animation animation-name animation-duration animation-delay animation-iteration-count
    animation-timing-function animation-fill-mode cursor pointer-events user-select content filter backdrop-filter
    scroll-behavior resize accent-color caret-color fill stroke stroke-width break-after break-before break-inside
    page-break-after page-break-before page-break-inside print-color-adjust
    """.split(whereSeparator: \.isWhitespace).map(String.init)

    private static let valueOptions: [String: String] = [
        "display": "flex grid block inline inline-block inline-flex inline-grid none contents table flow-root",
        "position": "relative absolute fixed sticky static",
        "text-align": "center left right justify start end",
        "text-decoration": "none underline line-through overline",
        "text-transform": "none uppercase lowercase capitalize",
        "text-overflow": "ellipsis clip",
        "white-space": "normal nowrap pre pre-line pre-wrap break-spaces",
        "word-break": "normal break-all keep-all",
        "font-family": "system-ui serif sans-serif monospace Georgia Arial",
        "font-size": "medium small large smaller larger clamp()",
        "font-weight": "bold normal lighter bolder 400 500 600 700",
        "font-style": "italic normal oblique",
        "line-height": "normal 1.5 1.6 1.8 2",
        "flex-direction": "row column row-reverse column-reverse",
        "flex-wrap": "wrap nowrap wrap-reverse",
        "grid-template-columns": "repeat() minmax() auto none",
        "grid-template-rows": "repeat() minmax() auto none",
        "box-sizing": "border-box content-box",
        "transform": "translate() translateX() translateY() scale() rotate() skew() none",
        "cursor": "pointer default text grab move not-allowed",
        "visibility": "visible hidden collapse",
        "object-fit": "cover contain fill scale-down none",
        "background-size": "cover contain auto",
        "background-repeat": "no-repeat repeat repeat-x repeat-y",
        "background-position": "center top bottom left right",
        "list-style-type": "none disc circle square decimal lower-alpha upper-roman",
        "border-style": "solid dashed dotted double none",
        "filter": "blur() brightness() contrast() grayscale() saturate() none",
        "user-select": "none text auto all"
    ]
    private static let containers: Set<String> = [
        "media", "supports", "keyframes", "-webkit-keyframes", "layer", "container", "scope", "starting-style"
    ]

    private static func isName(_ c: unichar) -> Bool {
        c == 45 || c == 95 || (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c >= 128
    }

    private static func scan(_ text: NSString, region: Region, end: Int, color: Bool) -> Context {
        var result = Context(declarations: region.inline)
        var stack: [Bool] = []
        var i = region.start
        func at(_ j: Int) -> unichar { j < end ? text.character(at: j) : 0 }
        func emit(_ kind: HTMLSyntax.Kind, _ start: Int) {
            guard color, i > start else { return }
            result.tokens.append(.init(kind: kind, range: NSRange(location: start, length: i - start)))
        }
        func reset() {
            result.property = nil
            result.word = ""
            result.atRule = ""
            result.parentheses = 0
        }
        while i < end {
            if Task.isCancelled { break }
            let start = i
            let c = at(i)
            i += 1
            if c <= 32 { continue }
            if c == 47 && at(i) == 42 {
                i += 1
                while i < end && !(at(i) == 42 && at(i + 1) == 47) { i += 1 }
                if i == end { result.blocked = true } else { i += 2 }
                emit(.comment, start)
                continue
            }
            if c == 34 || c == 39 {
                var closed = false
                while i < end {
                    let ch = at(i)
                    i += 1
                    if ch == 92 { i = min(i + 1, end); continue }
                    if ch == c { closed = true; break }
                    if ch == 10 || ch == 13 { closed = true; break }
                }
                if !closed { result.blocked = true }
                emit(.value, start)
                continue
            }
            if c == 64 {
                while isName(at(i)) { i += 1 }
                result.atRule = text.substring(with: NSRange(location: start + 1, length: i - start - 1)).lowercased()
                emit(.cssRule, start)
                continue
            }
            if c == 40 { result.parentheses += 1 }
            if c == 41 { result.parentheses = max(0, result.parentheses - 1) }
            if result.parentheses == 0 {
                if c == 123 {
                    stack.append(result.declarations)
                    result.declarations = !containers.contains(result.atRule)
                    reset()
                } else if c == 125 {
                    result.declarations = stack.popLast() ?? region.inline
                    reset()
                } else if c == 59 {
                    reset()
                } else if c == 58 && result.declarations && result.property == nil {
                    result.property = result.word.lowercased()
                }
            }
            if isName(c) || c == 35 || c == 46 {
                while isName(at(i)) { i += 1 }
                if at(i) == 37 { i += 1 }
                let word = text.substring(with: NSRange(location: start, length: i - start))
                if !result.declarations { emit(.cssSelector, start) }
                else if result.property == nil { result.word = word; emit(.cssProperty, start) }
                else if c == 35 || (48...57).contains(c) || c == 46 { emit(.cssNumber, start) }
                else { emit(.cssValue, start) }
            } else { emit(.punctuation, start) }
        }
        return result
    }

    static func canPair(_ text: NSString, region: Region, caret: Int) -> Bool {
        let context = scan(text, region: region, end: caret, color: false)
        return !context.blocked && context.parentheses == 0
    }

    static func tokens(_ text: NSString, region: Region, end: Int) -> [HTMLSyntax.Token] {
        scan(text, region: region, end: end, color: true).tokens
    }

    private static func values(for property: String) -> [String] {
        let list: String
        if let known = valueOptions[property] { list = known }
        else if property.contains("color") || property == "fill" || property == "stroke" {
            list = "transparent currentColor black white red blue green gray orange purple navy teal rgb() rgba() hsl() hsla()"
        } else if property.hasPrefix("background") { list = "transparent none linear-gradient() radial-gradient() rgb() rgba() hsl()" }
        else if property.hasPrefix("align-") || property.hasPrefix("justify-") || property.hasPrefix("place-") {
            list = "center flex-start flex-end space-between space-around space-evenly stretch start end baseline"
        } else if property.hasPrefix("overflow") { list = "auto hidden scroll visible clip" }
        else if property.hasPrefix("border") { list = "solid dashed dotted double none" }
        else { list = "auto none normal calc() min() max() clamp()" }
        return list.split(separator: " ").map(String.init) + ["var()", "inherit", "initial", "unset", "revert"]
    }

    static func suggestions(_ text: NSString, region: Region, caret: Int, manual: Bool) -> [HTMLSyntax.Suggestion] {
        let context = scan(text, region: region, end: caret, color: false)
        guard !context.blocked else { return [] }
        var start = caret, end = caret
        while start > region.start && isName(text.character(at: start - 1)) { start -= 1 }
        while end < text.length && isName(text.character(at: end)) { end += 1 }
        let prefix = text.substring(with: NSRange(location: start, length: caret - start)).lowercased()
        let before = start > region.start ? text.character(at: start - 1) : 0
        var candidates: [String]
        var propertyName = false
        if before == 64 {
            candidates = ["media", "supports", "keyframes", "font-face", "container", "layer", "page", "import"]
        } else if let property = context.property {
            guard before != 35 && context.parentheses == 0 else { return [] }
            candidates = values(for: property)
        } else if context.declarations {
            guard manual || !prefix.isEmpty else { return [] }
            propertyName = true
            candidates = properties
        } else if before == 58 {
            candidates = ["hover", "focus", "active", "visited", "first-child", "last-child", "nth-child()", "before", "after", "root", "not()", "is()", "focus-visible"]
        } else if before == 46 || before == 35 {
            candidates = selectors(in: text, classes: before == 46)
        } else {
            guard manual || !prefix.isEmpty else { return [] }
            candidates = ["body", "html", "p", "div", "span", "a", "h1", "h2", "h3", "h4", "h5", "h6", "article", "section", "header", "footer", "main", "nav", "aside", "ul", "ol", "li", "table", "tr", "th", "td", "img", "button", "input", "blockquote", "code", "pre", "strong", "em"]
        }
        var following = end
        while following < text.length && [9, 32].contains(text.character(at: following)) { following += 1 }
        let next: unichar = following < text.length ? text.character(at: following) : 0
        let range = NSRange(location: start, length: end - start)
        candidates = candidates.filter { $0.lowercased().hasPrefix(prefix) }
        if let exact = candidates.firstIndex(of: prefix) { candidates.insert(candidates.remove(at: exact), at: 0) }
        return candidates.prefix(7).map { item in
            var insertion = item
            var cursor = insertion.utf16.count
            if propertyName && next != 58 {
                cursor += 2
                insertion += next == 59 ? ": " : ": ;"
            } else if item.hasSuffix("()") {
                if next == 40 { insertion = String(item.dropLast(2)); cursor -= 2 }
                else { cursor -= 1 }
            }
            return .init(label: item, range: range, insertion: insertion, cursor: cursor)
        }
    }

    private static func selectors(in text: NSString, classes: Bool) -> [String] {
        let name = classes ? "class" : "id"
        let pattern = "(?i)\\s" + name + #"\s*=\s*["']([^"']+)["']"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        var result = [String](), seen = Set<String>()
        for match in regex.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
            let names = text.substring(with: match.range(at: 1))
            for word in names.split(whereSeparator: \.isWhitespace).map(String.init)
                where word.utf16.allSatisfy(isName) && seen.insert(word).inserted { result.append(word) }
        }
        return result
    }
}
