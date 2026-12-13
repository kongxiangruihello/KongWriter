import Foundation

/// Local source inspection only. Never loads referenced scripts or evaluates code.
enum JavaScriptCompletion {
    private static let globals = """
    console document window const let function return if else for while switch case break continue default
    var new class extends constructor this super static get set instanceof typeof void delete in of do
    async await try catch finally throw import export from as yield debugger true false null undefined NaN Infinity
    setTimeout() clearTimeout() setInterval() clearInterval() requestAnimationFrame() cancelAnimationFrame()
    addEventListener() removeEventListener() alert() confirm() prompt() fetch() parseInt() parseFloat()
    isNaN() isFinite() encodeURIComponent() decodeURIComponent() encodeURI() decodeURI() queueMicrotask()
    Math JSON Array Object String Number Boolean Date RegExp Error TypeError Promise Set Map WeakMap WeakSet
    Intl URL URLSearchParams FormData Event CustomEvent Image Node HTMLElement DOMParser MutationObserver
    IntersectionObserver AbortController localStorage sessionStorage location history navigator performance event
    """
    private static let members = [
        "console": "log() error() warn() info() table() debug() dir() clear() assert() count() group() groupEnd() time() timeEnd() trace()",
        "document": "querySelector() getElementById() querySelectorAll() createElement() addEventListener() body documentElement head title readyState createTextNode() createDocumentFragment() removeEventListener() getElementsByClassName() getElementsByTagName() forms activeElement location cookie",
        "window": "addEventListener() removeEventListener() document location history navigator localStorage sessionStorage setTimeout() clearTimeout() setInterval() clearInterval() requestAnimationFrame() cancelAnimationFrame() fetch() alert() confirm() prompt() innerWidth innerHeight scrollTo() scrollBy() getComputedStyle() matchMedia() open() close() print()",
        "element": "addEventListener() textContent innerHTML classList style value id className dataset setAttribute() getAttribute() removeAttribute() hasAttribute() removeEventListener() querySelector() querySelectorAll() appendChild() append() prepend() removeChild() replaceChildren() remove() children parentElement firstElementChild nextElementSibling childNodes innerText outerHTML href src checked disabled hidden focus() blur() click() closest() matches() contains() getBoundingClientRect() scrollIntoView()",
        "classList": "add() remove() toggle() contains() replace() length",
        "style": "display color backgroundColor fontSize fontWeight fontFamily lineHeight width height margin padding border opacity visibility transform transition position top left textAlign setProperty() removeProperty()",
        "event": "preventDefault() stopPropagation() target currentTarget type key code button clientX clientY detail stopImmediatePropagation()",
        "Math": "round() floor() ceil() random() max() min() abs() pow() sqrt() trunc() sign() sin() cos() tan() log() PI E",
        "JSON": "parse() stringify()",
        "Object": "keys() values() entries() assign() create() freeze() fromEntries() hasOwn() is() getOwnPropertyNames()",
        "Array": "isArray() from() of()",
        "Number": "isFinite() isInteger() isNaN() parseInt() parseFloat() MAX_SAFE_INTEGER",
        "Date": "now() parse() UTC()",
        "String": "fromCharCode() fromCodePoint() raw()",
        "Promise": "all() allSettled() any() race() reject() resolve()",
        "promise": "then() catch() finally()",
        "storage": "getItem() setItem() removeItem() clear() key() length",
        "navigator": "language languages userAgent onLine clipboard geolocation",
        "location": "href pathname origin search hash host reload() assign() replace()",
        "history": "back() forward() go() pushState() replaceState() length state",
        "performance": "now() mark() measure()",
        "list": "forEach() length item() entries() keys() values()",
        "array": "map() filter() forEach() reduce() find() findIndex() includes() some() every() push() pop() shift() unshift() slice() splice() join() length indexOf() sort() reverse() concat() flat() flatMap() at()",
        "string": "length trim() split() includes() replace() replaceAll() slice() substring() startsWith() endsWith() indexOf() toLowerCase() toUpperCase() match() search() charAt() padStart() padEnd()",
        "map": "get() set() has() delete() clear() keys() values() entries() forEach() size",
        "set": "add() has() delete() clear() values() entries() forEach() size"
    ]
    private static let returns = [
        "getElementById": "element", "querySelector": "element", "createElement": "element", "closest": "element",
        "querySelectorAll": "list", "getElementsByClassName": "list", "getElementsByTagName": "list",
        "map": "array", "filter": "array", "split": "array", "from": "array", "Array": "array",
        "trim": "string", "String": "string", "toUpperCase": "string", "toLowerCase": "string",
        "Set": "set", "Map": "map", "fetch": "promise", "then": "promise", "Promise": "promise"
    ]
    private static let properties = [
        "body": "element", "documentElement": "element", "parentElement": "element", "target": "element",
        "currentTarget": "element", "this": "element", "e": "event", "evt": "event",
        "localStorage": "storage", "sessionStorage": "storage", "value": "string", "textContent": "string",
        "innerText": "string", "innerHTML": "string", "className": "string"
    ]

    private struct Binding {
        var name: String
        var type: String?
        var keys: [String] = []
    }

    private static func identifier(_ c: unichar) -> Bool {
        if c < 128 { return c == 36 || c == 95 || (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) }
        guard let scalar = UnicodeScalar(c) else { return false }
        return CharacterSet.alphanumerics.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar)
    }

    /// Return nil inside an unfinished string, comment, regexp or template literal.
    /// Nested interpolation expressions switch back to ordinary JavaScript.
    private static func lex(_ source: NSString, _ range: NSRange) -> [String]? {
        let end = NSMaxRange(range)
        var i = range.location
        var tokens = [String]()
        var interpolation = [Int]()
        var depth = 0
        var template = false
        func at(_ position: Int) -> unichar { position < end ? source.character(at: position) : 0 }
        while i < end {
            let c = at(i)
            let next = at(i + 1)
            i += 1
            if template {
                if c == 92 { i += 1 }
                else if c == 96 { template = false; tokens.append("#string") }
                else if c == 36 && next == 123 {
                    i += 1
                    interpolation.append(depth)
                    template = false
                    tokens.append("(")
                }
                continue
            }
            if c <= 32 { continue }
            if c == 47 && next == 47 {
                while i < end && ![10, 13, 8232, 8233].contains(at(i)) { i += 1 }
                if i == end { return nil }
                continue
            }
            if c == 47 && next == 42 {
                i += 1
                while i < end && !(at(i) == 42 && at(i + 1) == 47) { i += 1 }
                if i >= end { return nil }
                i += 2
                continue
            }
            if c == 96 { template = true; continue }
            if c == 125 && interpolation.last == depth {
                interpolation.removeLast()
                template = true
                tokens.append(")")
                continue
            }
            let regex = c == 47 && ["", "=", "(", ",", ":", "[", "!", "return", ";", "?"].contains(tokens.last ?? "")
            if c == 34 || c == 39 || regex {
                var inClass = false
                var closed = false
                while i < end {
                    let ch = at(i)
                    i += 1
                    if ch == 92 { i += 1; continue }
                    if regex && ch == 91 { inClass = true }
                    if regex && ch == 93 { inClass = false }
                    if ch == c && !inClass { closed = true; break }
                    if ch == 10 || ch == 13 { closed = true; break }
                }
                guard closed else { return nil }
                tokens.append(regex ? "#regexp" : "#string")
                continue
            }
            if c == 123 { depth += 1 }
            if c == 125 { depth = max(0, depth - 1) }
            let start = i - 1
            if identifier(c) { while i < end && identifier(at(i)) { i += 1 } }
            else if c >= 128 { continue }
            tokens.append(source.substring(with: NSRange(location: start, length: i - start)))
        }
        return template ? nil : tokens
    }

    private static func type(of name: String, in locals: [String: Binding]) -> String? {
        if let local = locals[name] { return local.type }
        if name == "#string" { return "string" }
        return properties[name] ?? (members[name] != nil ? name : nil)
    }

    private static func collect(_ tokens: [String], into locals: inout [String: Binding]) {
        var scopes = [[String: Binding]]()
        func word(_ index: Int) -> String { tokens.indices.contains(index) ? tokens[index] : "" }
        for (i, token) in tokens.enumerated() {
            if token == "{" { scopes.append(locals); continue }
            if token == "}" {
                if let outer = scopes.popLast() { locals = outer }
                continue
            }
            guard ["let", "var", "const", "function", "class"].contains(token) else { continue }
            let name = word(i + 1)
            guard let first = name.utf16.first, identifier(first) else { continue }
            var binding = Binding(name: token == "function" ? name + "()" : name)
            if word(i + 2) == "=" {
                var start = i + 3
                if word(start) == "new" { start += 1 }
                let initial = word(start)
                if initial == "[" { binding.type = "array" }
                else if initial == "{" {
                    var level = 1
                    var j = start + 1
                    while level > 0 && j < tokens.count {
                        let key = word(j)
                        if level == 1, ["{", ","].contains(word(j - 1)), let ch = key.utf16.first, identifier(ch) {
                            binding.keys.append(key + (word(j + 1) == "(" ? "()" : ""))
                        }
                        if ["{", "[", "("].contains(key) { level += 1 }
                        if ["}", "]", ")"].contains(key) { level -= 1 }
                        j += 1
                    }
                } else {
                    var last = start
                    while word(last + 1) == "." && last + 2 < tokens.count { last += 2 }
                    if word(last + 1) == "(" { binding.type = returns[word(last)] }
                    else { binding.type = type(of: word(last), in: locals) }
                }
            }
            locals[name] = binding
        }
    }

    private static func options(for tokens: [String], locals: [String: Binding]) -> [String] {
        guard tokens.last == "." else {
            return locals.keys.sorted().compactMap { locals[$0]?.name } + globals.split(whereSeparator: \.isWhitespace).map(String.init)
        }
        var index = tokens.count - 2
        if index >= 0 && tokens[index] == "?" { index -= 1 }
        guard index >= 0 else { return [] }
        let receiver = tokens[index]
        var kind: String?
        if receiver == ")" {
            var depth = 1
            while index > 0 && depth > 0 {
                index -= 1
                if tokens[index] == ")" { depth += 1 }
                if tokens[index] == "(" { depth -= 1 }
            }
            if depth == 0 && index > 0 { kind = returns[tokens[index - 1]] }
        } else if receiver == "]" { kind = "array" }
        else if let binding = locals[receiver], !binding.keys.isEmpty { return binding.keys }
        else { kind = type(of: receiver, in: locals) }
        guard let kind, let list = members[kind] else { return [] }
        return list.split(separator: " ").map(String.init)
    }

    static func suggestions(in text: NSString, from start: Int, caret: Int, previous: [NSRange],
                            manual: Bool) -> [HTMLSyntax.Suggestion] {
        var lower = caret
        var upper = caret
        while lower > start && identifier(text.character(at: lower - 1)) { lower -= 1 }
        while upper < text.length && identifier(text.character(at: upper)) { upper += 1 }
        let prefix = text.substring(with: NSRange(location: lower, length: caret - lower))
        guard manual || !prefix.isEmpty || (lower > start && text.character(at: lower - 1) == 46),
              let tokens = lex(text, NSRange(location: start, length: lower - start)) else { return [] }
        if let last = tokens.last, ["const", "let", "var", "class", "function"].contains(last) { return [] }
        var locals = [String: Binding]()
        for range in previous {
            if let words = lex(text, range) { collect(words, into: &locals) }
        }
        collect(tokens, into: &locals)
        let folded = prefix.lowercased()
        var seen = Set<String>()
        var ranked: [[String]] = [[], [], []]
        for suggestion in options(for: tokens, locals: locals) {
            let name = suggestion.hasSuffix("()") ? String(suggestion.dropLast(2)) : suggestion
            guard name.lowercased().hasPrefix(folded), seen.insert(name).inserted else { continue }
            let rank = name == prefix ? 0 : name.hasPrefix(prefix) ? 1 : 2
            ranked[rank].append(suggestion)
        }
        var following = upper
        while following < text.length && [32, 9].contains(text.character(at: following)) { following += 1 }
        let hasCall = following < text.length && text.character(at: following) == 40
        return ranked.flatMap { $0 }.prefix(7).map { label in
            let method = label.hasSuffix("()")
            let insertion = method && hasCall ? String(label.dropLast(2)) : label
            let cursor = insertion.utf16.count - (method && !hasCall ? 1 : 0)
            return HTMLSyntax.Suggestion(label: label, range: NSRange(location: lower, length: upper - lower),
                                         insertion: insertion, cursor: cursor)
        }
    }
}
