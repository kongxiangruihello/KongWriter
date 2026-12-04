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
            view.place(at: CGPoint(x: leading, y: bounds.midY), anchor: .leading, proposal: .unspecified)
            leading += size.width + gap
        }
    }
}

/// Each command is one layout child. The ideal width is the width required
/// for a regular center-to-center pitch, including space for the More menu.
struct ToolbarItems: Layout {
    private let gap: CGFloat = 8

    private func metrics(_ subviews: Subviews) -> (sizes: [CGSize], ends: CGFloat, pitch: CGFloat) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let ends = ((sizes.first?.width ?? 0) + (sizes.last?.width ?? 0)) / 2
        let pitch = zip(sizes, sizes.dropFirst()).map { ($0.width + $1.width) / 2 + gap }.max() ?? 0
        return (sizes, ends, pitch)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let (sizes, ends, pitch) = metrics(subviews)
        let ideal = ends + pitch * CGFloat(max(0, sizes.count - 1))
        let offered = proposal.width ?? ideal
        return CGSize(width: offered.isFinite ? max(ideal, offered) : ideal, height: sizes.map(\.height).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (sizes, ends, _) = metrics(subviews)
        guard let first = sizes.first else { return }
        let pitch = (bounds.width - ends) / CGFloat(max(1, sizes.count - 1))
        for (index, view) in subviews.enumerated() {
            let center = bounds.minX + first.width / 2 + CGFloat(index) * pitch
            view.place(at: CGPoint(x: center, y: bounds.midY), anchor: .center, proposal: .unspecified)
        }
    }
}
