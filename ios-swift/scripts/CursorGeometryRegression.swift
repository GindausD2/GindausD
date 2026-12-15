import CoreGraphics

@main
struct CursorGeometryRegression {
    static func main() {
        let displaysTop: CGFloat = 900
        let mainControl = CGRect(x: 100, y: 130, width: 240, height: 70)
        let leftControl = CGRect(x: -1400, y: 300, width: 80, height: 40)
        let aboveControl = CGRect(x: 90, y: -300, width: 80, height: 40)
        precondition(CursorGeometry.appKitRect(accessibility: mainControl, primaryDisplayTop: displaysTop)
                     == CGRect(x: 100, y: 700, width: 240, height: 70))
        precondition(CursorGeometry.appKitRect(accessibility: leftControl, primaryDisplayTop: displaysTop)
                     == CGRect(x: -1400, y: 560, width: 80, height: 40))
        precondition(CursorGeometry.appKitRect(accessibility: aboveControl, primaryDisplayTop: displaysTop)
                     == CGRect(x: 90, y: 1160, width: 80, height: 40))

        let target = CGPoint(x: -250, y: 1400)
        let marker = CursorGeometry.cursorFrame(aimingAt: target)
        precondition(CGPoint(x: marker.midX, y: marker.midY) == target)
        print("Cursor geometry passed for the primary, left and upper displays.")
    }
}
