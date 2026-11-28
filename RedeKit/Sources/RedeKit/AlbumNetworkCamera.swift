import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// World coordinates used by the interactive graph and its Metal layer.
public struct AlbumNetworkCamera: Equatable, Sendable {
    public let center: CGPoint
    public let scale: CGFloat

    public static func fit(content: CGSize, viewport: CGSize) -> Self {
        Self(center: CGPoint(x: content.width / 2, y: content.height / 2),
             scale: min(1, viewport.width / max(1, content.width), viewport.height / max(1, content.height)))
    }

    public func moved(magnification: CGFloat = 1, anchor: CGPoint = .zero, translation: CGSize = .zero,
                      content: CGSize, viewport: CGSize) -> Self {
        let minimum = Self.fit(content: content, viewport: viewport).scale
        let zoom = min(3, max(minimum, scale * magnification))
        guard zoom > 0, scale > 0 else { return self }
        let change = 1 / scale - 1 / zoom
        let target = CGPoint(x: center.x + anchor.x * change - translation.width / zoom,
                             y: center.y + anchor.y * change - translation.height / zoom)
        return Self.framing(target, at: zoom, content: content, viewport: viewport)
    }

    public static func locate(_ point: CGPoint, content: CGSize, viewport: CGSize) -> Self {
        framing(point, at: 1.35, content: content, viewport: viewport)
    }

    public func screenPosition(of point: CGPoint, in viewport: CGSize) -> CGPoint {
        CGPoint(x: (point.x - center.x) * scale + viewport.width / 2,
                y: (point.y - center.y) * scale + viewport.height / 2)
    }

    private static func framing(_ point: CGPoint, at scale: CGFloat, content: CGSize, viewport: CGSize) -> Self {
        func clamp(_ value: CGFloat, length: CGFloat, visible: CGFloat) -> CGFloat {
            let inset = min(length, visible) / 2
            return min(length - inset, max(inset, value))
        }
        return Self(center: CGPoint(
            x: clamp(point.x, length: content.width, visible: viewport.width / scale),
            y: clamp(point.y, length: content.height, visible: viewport.height / scale)
        ), scale: scale)
    }
}
