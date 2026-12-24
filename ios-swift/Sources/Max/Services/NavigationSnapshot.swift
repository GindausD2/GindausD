import MapKit
import UIKit

@MainActor
enum NavigationSnapshot {
    // Render at the Island's aspect ratio. MapKit draws the actual streets
    // and projects every point in the same coordinate space as the snapshot.
    static let size = CGSize(width: 118, height: 70)

    static func viewport(destination: CLLocationCoordinate2D, route: MKMapRect?) -> MKMapRect {
        let point = MKMapPoint(destination)
        let pin = MKMapRect(x: point.x, y: point.y, width: 1, height: 1)
        let bounds = route.map { pin.union($0) } ?? pin
        // Leave room for the leading fade, arrow, pin, and bottom system marks.
        let visible = CGRect(x: 31, y: 12, width: 73, height: 29)
        let minimumWidth = MKMapPointsPerMeterAtLatitude(destination.latitude) * (route == nil ? 850 : 180)
        let scale = max(minimumWidth / size.width, bounds.width / visible.width, bounds.height / visible.height)
        return MKMapRect(x: bounds.midX - visible.midX * scale, y: bounds.midY - visible.midY * scale,
                         width: size.width * scale, height: size.height * scale)
    }

    static func image(destination: CLLocationCoordinate2D, route: MKPolyline?) async -> Data? {
        guard CLLocationCoordinate2DIsValid(destination), abs(destination.latitude) < 85 else { return nil }
        let options = MKMapSnapshotter.Options()
        let map = MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        map.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = map
        options.traitCollection = UITraitCollection { traits in
            traits.userInterfaceStyle = .dark
            traits.displayScale = 3
        }
        options.size = size
        // Never draw a line across the entire globe if the route wraps the date line.
        let line = route.flatMap { $0.pointCount > 1 && $0.boundingMapRect.width < MKMapRect.world.width / 2 ? $0 : nil }
        options.mapRect = viewport(destination: destination, route: line?.boundingMapRect)
        let snapshotter = MKMapSnapshotter(options: options)
        let result: MKMapSnapshotter.Snapshot? = await NavigationRequest.run(seconds: 6, start: { done in
            snapshotter.start { snapshot, _ in done(snapshot) }
        }, cancel: snapshotter.cancel)
        guard let snapshot = result, !Task.isCancelled else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let pin = snapshot.point(for: destination)
        let glacier = UIColor(red: 188.0 / 255, green: 239.0 / 255, blue: 1, alpha: 1)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            snapshot.image.draw(in: CGRect(origin: .zero, size: size))
            if let line {
                drawRoute(line, in: snapshot, pin: pin, color: glacier, context: renderer.cgContext)
            }
            let dot = UIBezierPath(ovalIn: CGRect(x: pin.x - 3.7, y: pin.y - 3.7, width: 7.4, height: 7.4))
            glacier.setFill()
            dot.fill()
            UIColor.white.setStroke()
            dot.lineWidth = 2
            dot.stroke()
        }
        return image.jpegData(compressionQuality: 0.9)
    }

    private static func drawRoute(_ route: MKPolyline, in snapshot: MKMapSnapshotter.Snapshot,
                                  pin: CGPoint, color: UIColor, context: CGContext) {
        let points = route.points()
        let start = snapshot.point(for: points[0].coordinate)
        let path = UIBezierPath()
        path.move(to: start)
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        var heading: CGFloat?
        // Skip subpixel neighbors in map coordinates before projecting long routes.
        let threshold = max(route.boundingMapRect.width, route.boundingMapRect.height) / (size.width * 4)
        var last = points[0]
        for index in 1..<route.pointCount {
            let next = points[index]
            if index < route.pointCount - 1 && abs(next.x - last.x) < threshold && abs(next.y - last.y) < threshold { continue }
            let point = snapshot.point(for: next.coordinate)
            path.addLine(to: point)
            last = next
            let dx = point.x - start.x, dy = point.y - start.y
            if heading == nil, hypot(dx, dy) >= 5 { heading = atan2(dy, dx) }
        }
        UIColor.black.withAlphaComponent(0.6).setStroke()
        path.lineWidth = 4.6
        path.stroke()
        color.setStroke()
        path.lineWidth = 2.8
        path.stroke()
        // A direction arrow describes the real line's first visible segment.
        // Omit it if the destination would overlap it or the geometry is unclear.
        guard let heading, hypot(pin.x - start.x, pin.y - start.y) > 14 else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: start.x, y: start.y)
        context.rotate(by: heading)
        context.setShadow(offset: .zero, blur: 3, color: UIColor.black.cgColor)
        let arrow = UIBezierPath()
        arrow.move(to: CGPoint(x: 8, y: 0))
        arrow.addLine(to: CGPoint(x: -6, y: -6))
        arrow.addLine(to: CGPoint(x: -3, y: 0))
        arrow.addLine(to: CGPoint(x: -6, y: 6))
        arrow.close()
        arrow.lineJoinStyle = .round
        arrow.lineWidth = 1
        UIColor.white.setFill()
        UIColor.white.setStroke()
        arrow.fill()
        arrow.stroke()
    }

    /// Only the image UUID crosses ActivityKit. The owning card removes its
    /// protected file on replacement, cancellation, expiration and sign-out.
    static func store(_ jpeg: Data) -> UUID? {
        guard let directory = ToolCard.navigationDirectory, !jpeg.isEmpty else { return nil }
        let id = UUID()
        let url = directory.appendingPathComponent(id.uuidString + ".jpg")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try jpeg.write(to: url, options: [.atomic, .completeFileProtection])
            return id
        } catch {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }
}
