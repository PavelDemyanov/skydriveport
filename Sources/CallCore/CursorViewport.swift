import Foundation

/// All positions here are in viewport points. The caller bounds the resulting
/// translation against the image, so letterbox insets stay fixed on a fit axis.
public enum CursorViewport {
    public static func translation(to p: CGPoint, from previous: CGPoint?, bounds: CGRect) -> CGPoint {
        guard !bounds.isEmpty, !bounds.isInfinite, p.x.isFinite, p.y.isFinite else { return .zero }
        func follow(_ x: CGFloat, _ old: CGFloat?, _ length: CGFloat) -> CGFloat {
            let band = length * 0.245
            let margin = min(19, length * 0.1)
            // While the pointer turns back into the image the viewport stays put.
            // A large jump must still reveal the cursor immediately.
            if x < band && (x < margin || x < (old ?? .infinity)) {
                return max(margin - x, (band - x) * 0.56)
            }
            if x > length - band && (x > length - margin || x > (old ?? -.infinity)) {
                return min(length - margin - x, (length - band - x) * 0.56)
            }
            return 0
        }
        let prior = previous.map { CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY) }
        return CGPoint(x: follow(p.x - bounds.minX, prior?.x, bounds.width),
                       y: follow(p.y - bounds.minY, prior?.y, bounds.height))
    }
}

/// A manual relocation wins until the pointer leaves the panel's vicinity.
/// After a jump, distinct enter/exit distances keep it from oscillating.
public struct FloatingDock: Equatable, Sendable {
    public private(set) var atTop = false
    private var waitingForExit = false
    public init() {}

    public mutating func moveManually() {
        atTop.toggle()
        waitingForExit = true
    }

    @discardableResult
    public mutating func avoid(_ point: CGPoint, area: CGRect, panel: CGSize) -> Bool {
        guard panel.width > 0, panel.height > 0, !area.isEmpty, !area.isInfinite,
              point.x.isFinite, point.y.isFinite else { return false }
        // The Metal surface can extend behind the home indicator and camera.
        // Count a rapid jump into those margins as approaching the nearest edge.
        let target = CGPoint(x:min(point.x, area.maxX), y:min(area.maxY, max(point.y, area.minY)))
        let near = min(48, max(24, area.height * 0.072))
        func frame(atTop: Bool) -> CGRect {
            CGRect(x: area.maxX - panel.width, y: atTop ? area.minY : area.maxY - panel.height,
                   width: panel.width, height: panel.height)
        }
        let here = frame(atTop: atTop)
        let far = near + 14
        if waitingForExit {
            guard !here.insetBy(dx: -far, dy: -far).contains(target) else { return false }
            waitingForExit = false
        }
        guard here.insetBy(dx: -near, dy: -near).contains(target),
              !frame(atTop: !atTop).insetBy(dx: -far, dy: -far).contains(target) else { return false }
        atTop.toggle()
        // The destination is already known to be clear. A rapid traversal
        // all the way to the opposite end should be handled on the next sample.
        return true
    }
}
