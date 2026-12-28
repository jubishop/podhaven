// Copyright Justin Bishop, 2026

import SwiftUI

struct FlowLayout: Layout {
  var horizontalSpacing: CGFloat
  var verticalSpacing: CGFloat

  init(horizontalSpacing: CGFloat = 8, verticalSpacing: CGFloat = 8) {
    self.horizontalSpacing = horizontalSpacing
    self.verticalSpacing = verticalSpacing
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(in: proposal, subviews: subviews).size
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    let result = arrange(
      in: ProposedViewSize(width: bounds.width, height: bounds.height),
      subviews: subviews
    )
    for (index, placement) in result.placements.enumerated() {
      subviews[index]
        .place(
          at: CGPoint(
            x: bounds.minX + placement.position.x,
            y: bounds.minY + placement.position.y
          ),
          proposal: placement.proposal
        )
    }
  }

  private func arrange(in proposal: ProposedViewSize, subviews: Subviews) -> (
    placements: [(position: CGPoint, proposal: ProposedViewSize)], size: CGSize
  ) {
    var placements: [(position: CGPoint, proposal: ProposedViewSize)] = []
    var x: CGFloat = 0
    var y: CGFloat = 0
    var rowHeight: CGFloat = 0
    var maxLineWidth: CGFloat = 0
    let maxWidth = proposal.width ?? .greatestFiniteMagnitude

    for subview in subviews {
      var subviewProposal = ProposedViewSize.unspecified
      var size = subview.sizeThatFits(subviewProposal)
      if size.width > maxWidth {
        subviewProposal = ProposedViewSize(width: maxWidth, height: nil)
        size = subview.sizeThatFits(subviewProposal)
      }
      if x + size.width > maxWidth && x > 0 {
        maxLineWidth = max(maxLineWidth, x - horizontalSpacing)
        x = 0
        y += rowHeight + verticalSpacing
        rowHeight = 0
      }
      placements.append((position: CGPoint(x: x, y: y), proposal: subviewProposal))
      x += size.width + horizontalSpacing
      rowHeight = max(rowHeight, size.height)
    }

    maxLineWidth = max(maxLineWidth, x - horizontalSpacing)
    let finalWidth = proposal.width ?? max(maxLineWidth, 0)
    return (placements: placements, size: CGSize(width: finalWidth, height: y + rowHeight))
  }
}
