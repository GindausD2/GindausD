import Foundation

// A stable transcript alone cannot distinguish a soft pause from recognition lag.
// Shorten the old two-second window only after a measured transition to quiet.
enum SpeechQuietWindow {
    static let speech: CGFloat = 0.20
    static let early = Duration.milliseconds(1250)

    static func ready(stable: Duration, sinceSound: Duration?, level: CGFloat?) -> Bool {
        // Recognition can stall while the microphone still detects speech.
        // Let continuous noise reach a bounded fallback, never the early path.
        if stable >= .seconds(5) { return true }
        if let sinceSound, sinceSound < early { return false }
        if stable >= .seconds(2) { return true }
        guard stable >= early, let sinceSound, sinceSound >= early,
              let level, level.isFinite, (0...0.12).contains(level) else { return false }
        return true
    }
}

/// Bound a single question; do not start a microphone again when a timeout fires.
struct IslandQuestionEndpoint {
    private var lastText = ""
    private var lastChange = Duration.zero
    private var lastSound: Duration?

    mutating func finished(text: String, elapsed: Duration, initialSilence: Duration = .seconds(9),
                           inputLevel: CGFloat? = nil) -> Bool {
        if let inputLevel, inputLevel.isFinite, inputLevel >= SpeechQuietWindow.speech { lastSound = elapsed }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean != lastText { lastText = clean; lastChange = elapsed }
        if elapsed >= .seconds(25) { return true }
        if clean.isEmpty { return elapsed >= initialSilence }
        return SpeechQuietWindow.ready(stable: elapsed - lastChange,
                                       sinceSound: lastSound.map { elapsed - $0 }, level: inputLevel)
    }
}
