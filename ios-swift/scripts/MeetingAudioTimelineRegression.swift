import Foundation

@main
struct MeetingAudioTimelineRegression {
    static func main() {
        func expect(_ expected: MeetingAudioTimeline.Write, start: Double = 100,
                    timestamp: Double, frames: Int64 = 24_000, rate: Double = 24_000,
                    sameFormat: Bool = true, _ name: String) {
            let actual = MeetingAudioTimeline.plan(clockStart: start, timestamp: timestamp,
                                                  sampleRate: rate, writtenFrames: frames, sameFormat: sameFormat)
            guard actual == expected else {
                fatalError("\(name): wanted \(expected); got \(actual)")
            }
        }

        expect(.append, timestamp: 101.01, "Ordinary buffer jitter must not split audio")
        expect(.pad(96_000), timestamp: 105, "Four seconds of silence stay in the same segment")
        expect(.pad(216_000), timestamp: 110, "Speech after a long pause keeps its position")
        expect(.newSegment, timestamp: 126, "A very long pause should not allocate a large silence buffer")
        expect(.newSegment, timestamp: 100.5, "A backward clock reset starts a new internal segment")
        expect(.newSegment, timestamp: 101, sameFormat: false, "Switching audio devices keeps the prior segment")
        expect(.newSegment, timestamp: .infinity, "Nonfinite timestamps cannot overflow frame math")
        expect(.append, timestamp: 2_861, frames: 66_264_000, "A later buffer is not silently dropped past 46 minutes")
        print("8 meeting audio timeline regression cases passed")
    }
}
