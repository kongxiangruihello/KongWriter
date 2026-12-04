import SwiftUI

/// Keeps related controls together while distributing unused space between groups.
struct ToolbarGroups: Layout {
    var minimumSpacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let minimumWidth = sizes.reduce(0) { $0 + $1.width } + minimumSpacing * CGFloat(max(0, sizes.count - 1))
        let offeredWidth = proposal.width ?? minimumWidth
        return CGSize(width: offeredWidth.isFinite ? max(minimumWidth, offeredWidth) : minimumWidth,
                      height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let contentWidth = sizes.reduce(0) { $0 + $1.width }
        let gap = sizes.count > 1 ? max(minimumSpacing, (bounds.width - contentWidth) / CGFloat(sizes.count - 1)) : 0
        var leading = bounds.minX
        for (view, size) in zip(subviews, sizes) {
            view.place(at: CGPoint(x: leading, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(size))
            leading += size.width + gap
        }
    }
}
