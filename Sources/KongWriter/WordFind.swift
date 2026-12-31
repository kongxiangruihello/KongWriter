import Foundation

struct WordFindQuery: Equatable, Sendable {
    var text = ""
    var replacement = ""
    var notes = false
    var exactCase = false
    var whole = false
    var regex = false
}

struct WordFindHit: Sendable {
    let note: Int?
    let range: NSRange
    let replacement: String
}

struct WordFindResult: Sendable {
    let query: WordFindQuery
    let revision: UInt64
    let hits: [WordFindHit]
    let sources: [Int: String]

    static func search(_ query: WordFindQuery, revision: UInt64, sources: [Int: String]) throws -> Self {
        var pattern = query.regex ? query.text : NSRegularExpression.escapedPattern(for: query.text)
        if query.whole { pattern = #"\b(?:"# + pattern + #")\b"# }
        var options: NSRegularExpression.Options = [.useUnicodeWordBoundaries]
        if !query.exactCase { options.insert(.caseInsensitive) }
        guard let expression = try? NSRegularExpression(pattern: pattern, options: options) else {
            throw WordTransferError.incompatible("正则表达式无效，请检查括号和转义字符。")
        }
        var results: [WordFindHit] = []
        var timedOut = false
        var zeroWidth = false
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        for key in sources.keys.sorted() {
            try Task.checkCancellation()
            guard let value = sources[key], !value.isEmpty else { continue }
            let full = NSRange(location: 0, length: value.utf16.count)
            expression.enumerateMatches(in: value, options: [.reportProgress], range: full) { match, _, stop in
                if match == nil || results.count.isMultiple(of: 256) {
                    timedOut = ProcessInfo.processInfo.systemUptime > deadline
                    if Task.isCancelled || timedOut { stop.pointee = true; return }
                }
                guard let match else { return }
                guard match.range.length > 0 else { zeroWidth = true; return }
                let replacement = query.regex ? expression.replacementString(for: match, in: value,
                    offset: 0, template: query.replacement) : query.replacement
                results.append(WordFindHit(note: query.notes ? key : nil, range: match.range, replacement: replacement))
            }
            try Task.checkCancellation()
            if timedOut { throw WordTransferError.incompatible("搜索耗时过长，请简化表达式。") }
        }
        if zeroWidth { throw WordTransferError.incompatible("表达式匹配了空位置，请改为匹配实际文字。") }
        return Self(query: query, revision: revision, hits: results, sources: sources)
    }

    @MainActor
    func applying(to file: WordOriginalFile, index: Int?) throws -> (WordOriginalFile, Int) {
        let stale = WordTransferError.incompatible("文稿已变化，请等待搜索更新。")
        guard index.map({ hits.indices.contains($0) }) ?? true else { throw stale }
        let selection = index.map { hits[$0...$0] } ?? hits[...]
        var count = 0
        var edits: [WordTextReplacement] = []
        var changed: [Int: NSMutableString] = [:]
        let body = file.text.string
        guard query.notes ? file.footnotes == sources : sources[0]?.utf8.elementsEqual(body.utf8) == true else { throw stale }
        for hit in selection.reversed() {
            let key = hit.note ?? 0
            guard let source = sources[key], let range = Range(hit.range, in: source) else {
                throw WordTransferError.incompatible("匹配范围切开了组合字符，请调整搜索内容。")
            }
            if source[range].utf8.elementsEqual(hit.replacement.utf8) { continue }
            guard hit.replacement.unicodeScalars.allSatisfy({
                ($0.value >= 32 && $0.value != 0xffff && $0.value != 0xfffe) || [9,10].contains($0.value)
            }) else { throw WordTransferError.malformed }
            let buffer = changed[key] ?? NSMutableString(string: source)
            buffer.replaceCharacters(in: hit.range, with: hit.replacement)
            changed[key] = buffer
            if hit.note == nil { edits.append(.init(range: hit.range, value: hit.replacement)) }
            count += 1
        }
        guard count > 0 else { return (file, 0) }
        if query.notes {
            return (try file.editingFootnotes(changed.mapValues { $0 as String }), count)
        }
        let snapshot = try file.snapshot()
        guard var working = try DocxTransfer.openOriginal(snapshot.original, replacing: snapshot.replacements).original,
              let expected = changed[0] else { throw WordTransferError.malformed }
        for edit in edits {
            if edit.value.contains("\n") || (body as NSString).substring(with: edit.range).contains("\n") {
                let next = (working.text.string as NSString).replacingCharacters(in: edit.range, with: edit.value)
                working = try working.structuralEdit(edit, expected: next)
            } else {
                try working.replaceValidated(edit)
            }
        }
        guard let checked = try DocxTransfer.openOriginal(working.encoded()).original,
              checked.text.string.utf8.elementsEqual((expected as String).utf8), checked.footnotes == file.footnotes else {
            throw WordTransferError.incompatible("替换后的文稿未通过回读校验，已保留原文。")
        }
        return (checked, count)
    }
}
