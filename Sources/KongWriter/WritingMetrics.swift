import AppKit

@MainActor
final class WritingMetrics {
    private(set) var count = 0
    private var length = 0
    private var edit: (NSRange, Int, Int)?
    static func measure(_ value: String) -> Int {
        value.reduce(0) { $0 + ($1.isWhitespace || $1.isPunctuation ? 0 : 1) }
    }
    func reset(_ value: String) {
        count = Self.measure(value)
        length = value.utf16.count
        edit = nil
    }
    func prepare(_ value: NSString, range: NSRange, replacement: String?) {
        edit = nil
        guard let replacement, value.length == length, range.location >= 0, range.location <= length,
              range.length >= 0, range.length <= length - range.location else { return }
        // Include neighbours so combining marks, emoji and CRLF are counted together.
        let start = max(0, range.location - 2)
        let stop = min(length, NSMaxRange(range) + 2)
        let context = value.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: stop - start))
        let delta = replacement.utf16.count - range.length
        edit = (context, delta, Self.measure(value.substring(with: context)))
    }
    func commit(_ value: NSString) {
        guard let (range, delta, removed) = edit, value.length == length + delta,
              range.length + delta >= 0, NSMaxRange(range) + delta <= value.length else {
            reset(value as String)
            return
        }
        let span = NSRange(location: range.location, length: range.length + delta)
        count += Self.measure(value.substring(with: span)) - removed
        length = value.length
        edit = nil
    }
}
