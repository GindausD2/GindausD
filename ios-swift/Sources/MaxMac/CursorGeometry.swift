import CoreGraphics

enum CursorGeometry {
    static let size = CGSize(width: 42, height: 34)

    /// Core Graphics and Accessibility use a top-left origin on the primary display.
    static func appKitRect(accessibility rect: CGRect, primaryDisplayTop: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryDisplayTop - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The painted pointer starts at the logo's center.
    static func cursorFrame(aimingAt target: CGPoint) -> CGRect {
        CGRect(x: target.x - size.width / 2, y: target.y - size.height / 2,
               width: size.width, height: size.height)
    }
}
