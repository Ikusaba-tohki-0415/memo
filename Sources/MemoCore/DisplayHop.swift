import CoreGraphics

/// Where the panel goes when it moves to the next display.
public enum DisplayHop {
  public static let minimumSize = CGSize(width: 280, height: 320)

  /// The panel's frame on the display after the one it is on, counting left to right and wrapping, at the same distance
  /// from the nearer left or right edge and the nearer bottom or top edge. A panel too big for that display shrinks to
  /// fit, down to `minimumSize`, and one still too big keeps its top left corner on screen. `screens` holds each
  /// display's visible frame. Nil when there is no other display.
  public static func frame(of panel: CGRect, among screens: [CGRect]) -> CGRect? {
    let ordered = screens.sorted { ($0.minX, $0.minY) < ($1.minX, $1.minY) }
    guard ordered.count > 1, let here = ordered.indices.max(by: { rank(ordered[$0], panel) < rank(ordered[$1], panel) }) else {
      return nil
    }
    let from = ordered[here]
    let to = ordered[(here + 1) % ordered.count]
    let width = min(panel.width, max(to.width, minimumSize.width))
    let height = min(panel.height, max(to.height, minimumSize.height))
    let x = panel.midX <= from.midX ? to.minX + panel.minX - from.minX : to.maxX - (from.maxX - panel.maxX) - width
    let y = panel.midY <= from.midY ? to.minY + panel.minY - from.minY : to.maxY - (from.maxY - panel.maxY) - height
    return CGRect(
      x: max(to.minX, min(x, to.maxX - width)),
      y: min(to.maxY - height, max(y, to.minY)),
      width: width, height: height)
  }

  /// Ranks a display by how much of the panel it holds, then by how near its center is to the panel's.
  private static func rank(_ screen: CGRect, _ panel: CGRect) -> (CGFloat, CGFloat) {
    let overlap = screen.intersection(panel)
    return (overlap.width * overlap.height, -hypot(screen.midX - panel.midX, screen.midY - panel.midY))
  }
}
