// By Dennis Müller

import CoreGraphics

public extension TesseraTile {
  /// Keep whole intervals of a straight edge, even when both ends are outside
  /// but a narrow part of the opening crosses the middle. Distances are in tile
  /// units. Return parameters in the original direction so dash phase is stable.
  func visibleIntervals(from a: CGPoint, to b: CGPoint, clearance: CGFloat) -> [ClosedRange<CGFloat>] {
    let dx = b.x - a.x, dy = b.y - a.y
    let length = hypot(dx, dy)
    guard length.isFinite, length > 0 else { return [] }

    var runs: [ClosedRange<CGFloat>] = []
    func sample(_ t: CGFloat) -> CGFloat { gap(a.x + dx * t, a.y + dy * t) - clearance }
    func visit(_ start: CGFloat, _ end: CGFloat, _ left: CGFloat, _ right: CGFloat, _ depth: Int) {
      // A signed distance can change by at most the length travelled.
      // If the two guaranteed clear spans cover this segment, stop here.
      let span = (end - start) * length
      if left + right < -span { return }
      if left + right >= span {
        if let last = runs.last, last.upperBound == start {
          runs[runs.count - 1] = last.lowerBound...end
        } else { runs.append(start...end) }
        return
      }
      guard depth < 9, span > 0.2 else { return }

      let mid = (start + end) / 2
      let value = sample(mid)
      visit(start, mid, left, value, depth + 1)
      visit(mid, end, value, right, depth + 1)
    }
    visit(0, 1, sample(0), sample(1), 0)
    return runs
  }
}
