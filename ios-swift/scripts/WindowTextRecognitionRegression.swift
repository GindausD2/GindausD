import AppKit

@main
struct WindowTextRecognitionRegression {
    @MainActor
    static func main() throws {
        let expected = "Max Window Test"
        let recognized = try WindowTextRecognition.read(image(containing: expected))
        guard recognized.localizedCaseInsensitiveContains(expected) else { throw CheckFailed.missingText }
        let blank = try WindowTextRecognition.read(image(containing: ""))
        guard blank.isEmpty else { throw CheckFailed.unexpectedText }
        print("Window text recognition passed for labeled and blank images.")
    }

    @MainActor
    private static func image(containing text: String) throws -> CGImage {
        let size = NSSize(width: 1000, height: 240)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(rect: rect).fill()
            (text as NSString).draw(at: NSPoint(x: 30, y: 80), withAttributes: [
                .font: NSFont.systemFont(ofSize: 72, weight: .medium),
                .foregroundColor: NSColor.black,
            ])
            return true
        }
        var bounds = NSRect(origin: .zero, size: size)
        guard let pixels = image.cgImage(forProposedRect: &bounds, context: nil, hints: nil) else {
            throw CheckFailed.imageUnavailable
        }
        return pixels
    }

    private enum CheckFailed: Error {
        case imageUnavailable, missingText, unexpectedText
    }
}
