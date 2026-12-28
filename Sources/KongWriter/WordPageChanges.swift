import Foundation

extension WordTextReplacement {
    /// Compare grapheme clusters, but return UTF-16 ranges in the original document.
    /// Keep unchanged islands (especially note markers and formatted runs) out of edits.
    static func pageChanges(from old: String, to new: String, base: Int) throws -> [Self] {
        guard let outer = resolve(from: old, to: new, proposed: nil) else { return [] }
        let start = base + outer.range.location
        if outer.range.length == 0 || outer.value.isEmpty {
            return [Self(range: NSRange(location: start, length: outer.range.length), value: outer.value)]
        }
        guard let interval = Range(outer.range, in: old) else { throw WordTransferError.malformed }
        let a = Array(old[interval]), b = Array(outer.value)
        // Bounded Myers search. A wholesale rewrite must never silently flatten styles.
        let limit = min(a.count + b.count, 512)
        let zero = limit + 1
        var frontier = Array(repeating: 0, count: 2 * limit + 3)
        var trace: [[Int]] = []
        for depth in 0...limit {
            trace.append(frontier)
            for k in stride(from: -depth, through: depth, by: 2) {
                let i = zero + k
                let down = k == -depth || (k != depth && frontier[i-1] < frontier[i+1])
                var x = down ? frontier[i+1] : frontier[i-1] + 1
                var y = x - k
                while x < a.count, y < b.count, a[x].utf8.elementsEqual(b[y].utf8) {
                    x += 1
                    y += 1
                }
                frontier[i] = x
                guard x == a.count, y == b.count else { continue }
                var offsets = [start]
                for c in a { offsets.append(offsets.last! + c.utf16.count) }
                var endX = x, endY = y
                var changes: [Self] = []
                func emit() {
                    guard x != endX || y != endY else { return }
                    let range = NSRange(location: offsets[x], length: offsets[endX] - offsets[x])
                    changes.append(Self(range: range, value: String(b[y..<endY])))
                }
                for d in stride(from: depth, through: 1, by: -1) {
                    let v = trace[d], diagonal = x - y
                    let j = zero + diagonal
                    let insertion = diagonal == -d || (diagonal != d && v[j-1] < v[j+1])
                    let previous = diagonal + (insertion ? 1 : -1)
                    let px = v[zero + previous], py = px - previous
                    if x > px && y > py {
                        emit()
                        let unchanged = min(x - px, y - py)
                        endX = x - unchanged
                        endY = y - unchanged
                    }
                    x = px
                    y = py
                }
                emit()
                return changes
            }
        }
        throw WordTransferError.incompatible("本次改写范围过大，请分段应用修改，以保留原有格式和脚注。")
    }
}
