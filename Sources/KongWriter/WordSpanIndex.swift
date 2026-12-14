import Foundation

/// Fenwick tree of suffix shifts. Range locations in the XML snapshot never move.
struct WordSpanIndex {
    private var shifts: [Int]
    init(count: Int) { shifts = Array(repeating: 0, count: count + 1) }
    mutating func shift(after index: Int, by delta: Int) {
        var i = index + 2
        while i < shifts.count {
            shifts[i] += delta
            i += i & -i
        }
    }
    func offset(_ index: Int) -> Int {
        var i = index + 1, total = 0
        while i > 0 {
            total += shifts[i]
            i -= i & -i
        }
        return total
    }
}
