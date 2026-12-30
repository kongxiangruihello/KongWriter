import AppKit

/// Geometry in the editor's flipped coordinate space. One native text storage
/// owns all pages, so margins never become characters in the DOCX or pasteboard.
struct WordPaper: Equatable {
    let width: CGFloat
    let height: CGFloat
    let top: CGFloat
    let bottom: CGFloat
    let side: CGFloat
    let left: CGFloat
    let gap: CGFloat = 18
    var stride: CGFloat { height + gap }
    var bodyHeight: CGFloat { height - top - bottom }

    init?(_ section: WordPreviewDocument.Section) {
        let page = section.page, area = section.textArea
        guard area.width >= 128, area.height >= 120 else { return nil }
        width = page.width
        height = page.height
        top = page.maxY - area.maxY
        bottom = area.minY
        left = area.minX - page.minX
        side = (page.width - area.width) / 2
    }

    func paperWidth(_ available: CGFloat) -> CGFloat { min(width, max(128, available - 28)) }
    // NSTextView uses symmetric insets. Offset the paper instead of
    // modifying paragraph indents (which would also move the ruler).
    func sheetOrigin(_ available: CGFloat) -> CGFloat {
        let sheet = paperWidth(available)
        let center = max(0, (available - sheet) / 2)
        return min(2 * center, max(0, center + (side - left) * sheet / width))
    }

    func inset(_ available: CGFloat) -> NSSize {
        let sheet = paperWidth(available)
        return NSSize(width: max(0, (available - sheet) / 2 + side * sheet / width), height: top + gap)
    }

    @MainActor func exclusions(_ count: Int) -> [NSBezierPath] {
        (0..<count).map { index in
            NSBezierPath(rect: NSRect(x: -2, y: CGFloat(index) * stride + bodyHeight,
                                      width: width + 4, height: stride - bodyHeight))
        }
    }
}
