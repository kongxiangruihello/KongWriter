import AppKit

@MainActor
struct WordSelectionTransfer {
    enum Source {
        case selection(NSRange, copy: Bool)
        case paste(NSAttributedString)
    }

    let source: Source
    let destination: NSRange

    func apply(to file: WordOriginalFile) throws -> (WordOriginalFile, NSRange) {
        let original = file.text.string
        let invalid = WordTransferError.incompatible("选区或目标位置已改变，请重新选择。")
        guard Range(destination, in: original) != nil else { throw invalid }
        let payload: NSAttributedString
        var target = destination
        var revised = file
        switch source {
        case .selection(let range, let copy):
            guard range.length > 0, Range(range, in: original) != nil, target.length == 0,
                  !(range.location...NSMaxRange(range)).contains(target.location) else { throw invalid }
            payload = file.text.attributedSubstring(from: range)
            if !copy {
                let expected = (original as NSString).replacingCharacters(in: range, with: "")
                revised = try file.structuralEdit(.init(range: range, value: ""), expected: expected)
                if target.location > NSMaxRange(range) { target.location -= range.length }
            }
        case .paste(let value):
            payload = value
        }
        guard payload.length > 0, payload.string.unicodeScalars.allSatisfy({
            ($0.value >= 32 && ![0xfffc, 0xfffe, 0xffff].contains($0.value)) || [9, 10].contains($0.value)
        }) else { throw WordTransferError.incompatible("仅支持普通文字。含图片或特殊对象时，请使用匹配格式粘贴。") }
        let expected = (revised.text.string as NSString).replacingCharacters(in: target, with: payload.string)
        let result = try revised.structuralEdit(.init(range: target, value: payload.string),
                                                expected: expected, styled: payload)
        return (result, NSRange(location: target.location, length: payload.length))
    }

    static func richText(from board: NSPasteboard) -> NSAttributedString? {
        guard let data = board.data(forType: .rtf),
              let text = NSMutableAttributedString(rtf: data, documentAttributes: nil) else { return nil }
        let raw = text.mutableString
        for separator in ["\r\n", "\r"] {
            raw.replaceOccurrences(of: separator, with: "\n", options: [], range: NSRange(location: 0, length: raw.length))
        }
        return text
    }
}
