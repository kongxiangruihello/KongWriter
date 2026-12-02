import AppKit

private enum ProbeFailure: Error {
    case noTextKit2
    case noFragments
    case missingMeasurements
    case invalidPageHeight
    case missingPageBreak
    case invalidFootnotePlacement
}

private struct Page {
    var lineCount = 0
    var reservedHeight: CGFloat = 0
    var noteIDs: [Int] = []
}

@main
struct KongWriterProbe {
    @MainActor
    static func main() throws {
        let sample = String(repeating: "第一章 經與史。Cafe\u{301} 𠮷 Page layout.\n", count: 24)
        // Build a separate explicitly TextKit 2 stack for layout measurement.
        let storage = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        storage.addTextLayoutManager(layout)
        layout.textContainer = NSTextContainer(size: CGSize(width: 200, height: 10_000))
        guard let textStorage = storage.textStorage else { throw ProbeFailure.noFragments }
        storage.performEditingTransaction {
            textStorage.setAttributedString(NSAttributedString(
                string: sample, attributes: [.font: NSFont.systemFont(ofSize: 15)]
            ))
        }
        layout.ensureLayout(for: storage.documentRange)
        var heights: [CGFloat] = []
        layout.enumerateTextLayoutFragments(from: storage.documentRange.location, options: [.ensuresLayout]) { fragment in
            heights.append(contentsOf: fragment.textLineFragments.map { $0.typographicBounds.height })
            return true
        }
        guard heights.count > 24, heights.allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw ProbeFailure.missingMeasurements
        }

        let editor = NSTextView(usingTextLayoutManager: true)
        editor.string = sample
        guard editor.textLayoutManager != nil, editor.string == sample else {
            throw ProbeFailure.noTextKit2
        }
        let noteLine = 3
        let noteHeight: CGFloat = 36
        let pageHeight = heights.prefix(noteLine + 1).reduce(0, +) + noteHeight / 2
        let pages = try paginate(
            heights: heights, pageHeight: pageHeight, noteLine: noteLine, noteHeight: noteHeight
        )
        guard pages.count > 1, pages.reduce(0, { $0 + $1.lineCount }) == heights.count else {
            throw ProbeFailure.missingPageBreak
        }
        guard pages[0].lineCount == noteLine, pages[0].noteIDs.isEmpty,
              pages[1].noteIDs == [1], pages.filter({ !$0.noteIDs.isEmpty }).count == 1 else {
            throw ProbeFailure.invalidFootnotePlacement
        }
        print("TextKit 2 measured \(heights.count) lines across \(pages.count) pages. A note reservation moved its anchor line.")
    }

    private static func paginate(
        heights: [CGFloat], pageHeight: CGFloat, noteLine: Int, noteHeight: CGFloat
    ) throws -> [Page] {
        var pages = [Page()]
        for (index, lineHeight) in heights.enumerated() {
            let hasNote = index == noteLine
            let requiredHeight = lineHeight + (hasNote ? noteHeight : 0)
            guard requiredHeight <= pageHeight else { throw ProbeFailure.invalidPageHeight }
            if pages[pages.count - 1].reservedHeight + requiredHeight > pageHeight {
                pages.append(Page())
            }
            pages[pages.count - 1].reservedHeight += requiredHeight
            pages[pages.count - 1].lineCount += 1
            if hasNote {
                pages[pages.count - 1].noteIDs.append(1)
            }
        }
        return pages
    }
}
