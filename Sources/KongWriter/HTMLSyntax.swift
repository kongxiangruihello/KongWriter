import Foundation

/// HTML source only. No WebView, script execution, or resource loading.
/// Both coloring and completions use UTF-16 offsets into the same source.
enum HTMLSyntax {
    enum Kind: Sendable { case declaration, comment, tag, attribute, value, entity, punctuation, cssSelector, cssProperty, cssValue, cssNumber, cssRule }
    struct Token: Sendable {
        let kind: Kind
        let range: NSRange
    }
    struct Suggestion: Equatable {
        let label: String
        let range: NSRange
        let insertion: String
        let cursor: Int
    }
    private struct Partial {
        var name: String
        var closing: Bool
        var nameStart: Int
        var attributeStart: Int?
        var attributes = Set<String>()
    }
    private struct Scan {
        var tokens = [Token]()
        var stack = [String]()
        var partial: Partial?
        var css: CSSSyntax.Region?
        var javascriptStart: Int?
        var priorScripts: [NSRange] = []
    }

    private static let tags = """
    div p span a img section article header footer main nav h1 h2 h3 h4 h5 h6 html head body title meta link style script
    strong em ul ol li table thead tbody tfoot tr th td caption col colgroup blockquote cite q abbr dfn code pre br hr
    figure figcaption aside address time details summary mark small sub sup b i u s del ins kbd samp var wbr ruby rt rp
    form label input textarea button select option optgroup datalist output fieldset legend progress meter dialog template
    video audio source track picture canvas iframe object embed map area base noscript search hgroup menu dl dt dd
    """.split(whereSeparator: \.isWhitespace).map(String.init)
    private static let voids: Set<String> = [
        "area","base","br","col","embed","hr","img","input","link","meta","param","source","track","wbr"
    ]
    private static let raw: Set<String> = ["script", "style", "textarea", "title"]
    private static let common = ["class","id","style","title","lang","dir","role","aria-label","aria-hidden",
                                 "data-","tabindex","hidden","contenteditable","draggable"]
    private static let events = [
        "onclick", "oninput", "onchange", "onsubmit", "onload", "onkeydown", "onkeyup", "onfocus", "onblur",
        "onmouseover", "onmouseout", "onmouseenter", "onmouseleave", "onmousedown", "onmouseup", "onmousemove",
        "onpointerdown", "onpointerup", "ontouchstart", "ontouchend", "ondblclick", "onerror", "onreset",
        "onresize", "onscroll", "onwheel", "onplay", "onpause", "onended", "ondragstart", "ondrop", "oncontextmenu"
    ]
    private static let scriptTypes: Set<String> = [
        "", "module", "text/javascript", "application/javascript", "text/ecmascript", "application/ecmascript"
    ]
    private static let attributes = [
        "a": ["href","target","rel","download"], "img": ["src","alt","width","height","loading","srcset"],
        "link": ["rel","href","type","media"], "script": ["src","type","defer","async"],
        "meta": ["charset","name","content","http-equiv"], "form": ["action","method","enctype"],
        "input": ["type","name","placeholder","value","required","checked","disabled","readonly","autocomplete"],
        "textarea": ["name","rows","cols","placeholder","required"], "label": ["for"],
        "button": ["type","name","value","disabled"], "video": ["src","controls","autoplay","loop","muted","poster"],
        "audio": ["src","controls","autoplay","loop"], "source": ["src","type","srcset"],
        "iframe": ["src","width","height","loading"], "td": ["colspan","rowspan"], "th": ["scope","colspan","rowspan"]
    ]
    private static let flags: Set<String> = [
        "hidden","checked","required","disabled","readonly","defer","async","controls","loop","muted","autoplay"
    ]

    private static func letter(_ c: unichar) -> Bool { (65...90).contains(c) || (97...122).contains(c) }
    private static func nameChar(_ c: unichar) -> Bool {
        letter(c) || (48...57).contains(c) || c == 45 || c == 58 || c == 95 || c == 46
    }

    static func tokens(_ source: String) -> [Token] {
        let text = source as NSString
        return scan(text, end: text.length, color: true).tokens
    }

    private static func scan(_ text: NSString, end: Int, color: Bool) -> Scan {
        var output = Scan()
        var styleStart: Int?
        var scriptStart: Int?
        var module = false
        var i = 0
        func at(_ index: Int) -> unichar { index < end ? text.character(at: index) : 0 }
        func token(_ kind: Kind, _ start: Int, _ stop: Int) {
            if color && stop > start { output.tokens.append(Token(kind: kind, range: NSRange(location: start, length: stop - start))) }
        }
        func substring(_ start: Int, _ stop: Int) -> String {
            text.substring(with: NSRange(location: start, length: stop - start))
        }
        func skipSpaces() { while i < end && at(i) <= 32 { i += 1 } }
        func until(_ needle: String) -> Int {
            let found = text.range(of: needle, options: [], range: NSRange(location: i, length: end - i))
            return found.location == NSNotFound ? end : NSMaxRange(found)
        }
        func style(_ start: Int, _ stop: Int, inline: Bool, open: Bool) {
            let region = CSSSyntax.Region(start: start, inline: inline)
            if color { output.tokens += CSSSyntax.tokens(text, region: region, end: stop) }
            else if open { output.css = region }
        }
        while i < end {
            if Task.isCancelled { return output }
            if let last = output.stack.last, raw.contains(last) {
                // Only a matching closing tag ends raw text, even when it contains '<'.
                let target = "</" + last
                let found = text.range(of: target, options: .caseInsensitive, range: NSRange(location: i, length: end - i))
                if found.location == NSNotFound {
                    let tail = text.range(of: "</", options: .backwards, range: NSRange(location: i, length: end - i))
                    if !color, tail.location != NSNotFound, target.hasPrefix(substring(tail.location, end).lowercased()) {
                        output.partial = Partial(name: substring(NSMaxRange(tail), end), closing: true, nameStart: NSMaxRange(tail))
                    } else if let styleStart, last == "style" {
                        style(styleStart, end, inline: false, open: true)
                    } else if !color, last == "script" {
                        output.javascriptStart = scriptStart
                    }
                    break
                }
                if nameChar(at(NSMaxRange(found))) { i = NSMaxRange(found); continue }
                if let start = styleStart, last == "style" {
                    style(start, found.location, inline: false, open: false)
                }
                styleStart = nil
                if let start = scriptStart, last == "script", !module {
                    output.priorScripts.append(NSRange(location: start, length: found.location - start))
                }
                scriptStart = nil
                i = found.location
            }
            let start = i
            if at(i) == 38 {
                i += 1
                if at(i) == 35 { i += 1 }
                while nameChar(at(i)) && i - start < 40 { i += 1 }
                if at(i) == 59 && i > start + 1 { i += 1; token(.entity, start, i) }
                continue
            }
            guard at(i) == 60 else { i += 1; continue }
            i += 1
            if at(i) == 33 || at(i) == 63 {
                let comment = at(i) == 33 && at(i + 1) == 45 && at(i + 2) == 45
                i = until(comment ? "-->" : ">")
                token(comment ? .comment : .declaration, start, i)
                continue
            }
            let closing = at(i) == 47
            if closing { i += 1 }
            guard i == end || letter(at(i)) else { continue }
            token(.punctuation, start, i)
            let nameStart = i
            while nameChar(at(i)) { i += 1 }
            let name = substring(nameStart, i)
            let lower = name.lowercased()
            token(.tag, nameStart, i)
            var tag = Partial(name: name, closing: closing, nameStart: nameStart)
            var contentType = ""
            if i == end { output.partial = tag; break }
            while i < end {
                skipSpaces()
                if i == end { tag.attributeStart = i; output.partial = tag; break }
                if at(i) == 60 { break }
                if at(i) == 47 || at(i) == 62 {
                    let slash = at(i) == 47
                    let opening = i
                    if slash { i += 1 }
                    if at(i) != 62 { continue }
                    i += 1
                    token(.punctuation, opening, i)
                    if closing {
                        if let match = output.stack.lastIndex(of: lower) { output.stack.removeSubrange(match...) }
                    } else if !slash && !voids.contains(lower) {
                        output.stack.append(lower)
                        if lower == "style", contentType.isEmpty || contentType == "text/css" {
                            styleStart = i
                            if i == end { style(i, i, inline: false, open: true) }
                        }
                        if !color, lower == "script", !tag.attributes.contains("src"), scriptTypes.contains(contentType) {
                            scriptStart = i
                            module = contentType == "module"
                            if i == end { output.javascriptStart = i }
                        }
                    }
                    break
                }
                let key = i
                while i < end, at(i) > 32, at(i) != 61, at(i) != 62, at(i) != 47, at(i) != 60 { i += 1 }
                if key == i { i += 1; continue }
                token(.attribute, key, i)
                if i == end { tag.attributeStart = key; output.partial = tag; break }
                let attribute = substring(key, i).lowercased()
                tag.attributes.insert(attribute)
                skipSpaces()
                if i == end { tag.attributeStart = i; output.partial = tag; break }
                if at(i) != 61 { continue }
                token(.punctuation, i, i + 1)
                i += 1
                skipSpaces()
                guard i < end else { break }
                let value = i
                let quote = at(i)
                if quote == 34 || quote == 39 {
                    i += 1
                    while i < end && at(i) != quote { i += 1 }
                    if i == end {
                        token(.value, value, i)
                        if attribute == "style" { style(value + 1, i, inline: true, open: true) }
                        if !color, events.contains(attribute) { output.javascriptStart = value + 1 }
                        break
                    }
                    i += 1
                } else {
                    while i < end, at(i) > 32, at(i) != 62, at(i) != 60 { i += 1 }
                }
                token(.value, value, i)
                let quoted = quote == 34 || quote == 39
                if attribute == "style" {
                    style(value + (quoted ? 1 : 0), i - (quoted ? 1 : 0), inline: true, open: !quoted && i == end)
                }
                if (lower == "script" || lower == "style"), attribute == "type" {
                    let valueText = substring(value + (quoted ? 1 : 0), i - (quoted ? 1 : 0))
                    contentType = valueText.components(separatedBy: ";")[0].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                }
                if i == end {
                    if !color, !quoted, events.contains(attribute) { output.javascriptStart = value }
                    else { tag.attributeStart = nil; output.partial = tag }
                }
            }
        }
        return output
    }

    private static func nextIs(_ text: NSString, _ offset: Int, _ value: String) -> Bool {
        let length = value.utf16.count
        return offset + length <= text.length &&
            text.compare(value, options: .caseInsensitive, range: NSRange(location: offset, length: length)) == .orderedSame
    }

    static func cssPunctuation(_ source: String, at caret: Int, input: String) -> String? {
        let text = source as NSString
        guard (1...1_000_000).contains(caret), caret <= text.length,
              let region = scan(text, end: caret, color: false).css,
              CSSSyntax.canPair(text, region: region, caret: caret) else { return nil }
        if input == "{", !region.inline, !nextIs(text, caret, "}") { return "{}" }
        if (input == "}" || input == ";"), nextIs(text, caret, input) { return "" }
        return nil
    }

    static func closingSuffix(_ source: String, at caret: Int) -> String? {
        let text = source as NSString
        guard (1...1_000_000).contains(caret), caret <= text.length,
              let tag = scan(text, end: caret, color: false).partial, !tag.closing,
              !tag.name.isEmpty, !voids.contains(tag.name.lowercased()),
              !nextIs(text, caret, ">"), !nextIs(text, caret, "/>"),
              !nextIs(text, caret, "</\(tag.name)>") else { return nil }
        return "</\(tag.name)>"
    }

    static func suggestions(_ source: String, at caret: Int, manual: Bool = false) -> [Suggestion] {
        let text = source as NSString
        guard (1...1_000_000).contains(caret), caret <= text.length else { return [] }
        let result = scan(text, end: caret, color: false)
        if let region = result.css {
            return CSSSyntax.suggestions(text, region: region, caret: caret, manual: manual)
        }
        if let start = result.javascriptStart {
            return JavaScriptCompletion.suggestions(in: text, from: start, caret: caret,
                                                    previous: result.priorScripts, manual: manual)
        }
        guard let tag = result.partial else { return [] }
        let attribute = tag.attributeStart != nil
        let start = tag.attributeStart ?? tag.nameStart
        if attribute && tag.closing { return [] }
        let prefix = text.substring(with: NSRange(location: start, length: caret - start)).lowercased()
        if !attribute && prefix != tag.name.lowercased() { return [] }
        var end = caret
        while end < text.length && nameChar(text.character(at: end)) { end += 1 }
        let range = NSRange(location: start, length: end - start)
        var names: [String]
        if attribute {
            names = ((attributes[tag.name.lowercased()] ?? []) + common + events).filter { !tag.attributes.contains($0) }
        } else if tag.closing {
            names = Array(result.stack.reversed()) + tags
        } else { names = tags }
        var seen = Set<String>()
        names = names.filter { $0.hasPrefix(prefix) && seen.insert($0).inserted }
        if let exact = names.firstIndex(of: prefix) { names.insert(names.remove(at: exact), at: 0) }
        return names.prefix(7).map { name in
            var insertion = name
            var cursor = name.utf16.count
            if attribute {
                if !flags.contains(name), name != "data-", !nextIs(text, end, "=") {
                    insertion += "=\"\""
                    cursor += 2
                }
            } else if !nextIs(text, end, ">"), !nextIs(text, end, "/>"),
                      end == text.length || text.character(at: end) != 32 {
                insertion += ">"
                cursor += 1
                if !tag.closing, !voids.contains(name), !nextIs(text, end, "</\(name)>") {
                    insertion += "</\(name)>"
                }
            }
            return Suggestion(label: attribute ? insertion : "<" + (tag.closing ? "/" : "") + name + ">",
                              range: range, insertion: insertion, cursor: cursor)
        }
    }
}
