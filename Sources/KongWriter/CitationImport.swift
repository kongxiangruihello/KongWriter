import Foundation

enum CitationImport {
    static func read(_ text: String, extension suffix: String) throws -> [WriterSource] {
        let sources = suffix.lowercased() == "ris" ? ris(text) : try bibtex(text)
        guard !sources.isEmpty else {
            throw WordTransferError.incompatible("未找到带标题的文献条目。")
        }
        return sources
    }

    private static func ris(_ text: String) -> [WriterSource] {
        var results: [WriterSource] = []
        var fields = [String: [String]]()
        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("TY  -"), !fields.isEmpty {
                if let source = makeRIS(fields) { results.append(source) }
                fields.removeAll()
            }
            guard let delimiter = line.range(of: "  -"), delimiter.lowerBound == line.index(line.startIndex, offsetBy: 2, limitedBy: line.endIndex) else { continue }
            let key = String(line[..<delimiter.lowerBound])
            let value = line[delimiter.upperBound...].trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { fields[key, default: []].append(value) }
            if key == "ER" {
                if let source = makeRIS(fields) { results.append(source) }
                fields.removeAll()
            }
        }
        if let source = makeRIS(fields) { results.append(source) }
        return results
    }

    private static func makeRIS(_ fields: [String: [String]]) -> WriterSource? {
        guard let title = fields["TI"]?.first ?? fields["T1"]?.first else { return nil }
        let edition = ["JO", "JF", "PB", "PY"].compactMap { fields[$0]?.first }.joined(separator: "，")
        let pages = ["SP", "EP"].compactMap { fields[$0]?.first }.joined(separator: "–")
        return WriterSource(author: (fields["AU"] ?? fields["A1"] ?? []).joined(separator: "、"),
                            title: title, volume: fields["VL"]?.first ?? "", edition: edition,
                            page: pages, url: fields["UR"]?.first ?? "", kind: fields["TY"]?.first == "JOUR" ? .article : .book)
    }

    private static func bibtex(_ text: String) throws -> [WriterSource] {
        let input = text[...]
        let entries = try NSRegularExpression(pattern: #"(?m)^\s*@([a-zA-Z]+)\s*[\{(]\s*[^,\r\n]*,"#)
        let headers = entries.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var result: [WriterSource] = []
        for (index, entry) in headers.enumerated() {
            guard let header = Range(entry.range, in: text), let kind = Range(entry.range(at: 1), in: text) else { continue }
            let end = index + 1 < headers.count ? Range(headers[index + 1].range, in: text)?.lowerBound ?? text.endIndex : text.endIndex
            let fields = bibtexFields(input[header.upperBound..<end])
            guard let title = fields["title"], !title.isEmpty else { continue }
            let edition = ["journal", "booktitle", "publisher", "edition", "year"].compactMap { fields[$0] }.joined(separator: "，")
            result.append(WriterSource(author: (fields["author"] ?? "").replacingOccurrences(of: " and ", with: "、"),
                                       title: title, volume: fields["volume"] ?? "", edition: edition,
                                       page: fields["pages"] ?? "", url: fields["url"] ?? "",
                                       kind: text[kind].lowercased() == "article" ? .article : .book))
        }
        return result
    }

    private static func bibtexFields(_ input: Substring) -> [String: String] {
        var rest = input
        var fields: [String: String] = [:]
        func trim() { while rest.first?.isWhitespace == true { rest.removeFirst() } }
        while !rest.isEmpty {
            trim()
            if rest.first == "," { rest.removeFirst(); trim() }
            let name = rest.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            guard !name.isEmpty else { break }
            rest.removeFirst(name.count)
            trim()
            guard rest.first == "=" else { break }
            rest.removeFirst()
            trim()
            let first = rest.first
            if first == "{" || first == "\"" {
                rest.removeFirst()
                var value = ""
                var depth = 0
                while let next = rest.popFirst() {
                    if next == "\\" {
                        value.append(next)
                        if let escaped = rest.popFirst() { value.append(escaped) }
                        continue
                    }
                    if first == "{" && next == "}" && depth == 0 || first == "\"" && next == "\"" && depth == 0 { break }
                    if next == "{" { depth += 1 }
                    if next == "}" && depth > 0 { depth -= 1 }
                    if next != "{" && next != "}" { value.append(next) }
                }
                fields[name.lowercased()] = value.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                let value = rest.prefix { $0 != "," && $0 != "}" && $0 != ")" && !$0.isWhitespace }
                fields[name.lowercased()] = String(value)
                rest.removeFirst(value.count)
            }
        }
        return fields
    }
}
