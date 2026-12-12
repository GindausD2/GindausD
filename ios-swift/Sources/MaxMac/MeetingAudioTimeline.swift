import Foundation

/// Maps audio timestamps into bounded spans without ending the meeting.
enum MeetingAudioTimeline {
    enum Write: Equatable {
        case append
        case pad(Int64)
        case newSegment
    }

    static func plan(clockStart: Double, timestamp: Double, sampleRate: Double,
                     writtenFrames: Int64, sameFormat: Bool) -> Write {
        guard sameFormat, sampleRate.isFinite, sampleRate > 0,
              sampleRate <= 384_000, writtenFrames >= 0 else { return .newSegment }
        let gap = (timestamp - clockStart) * sampleRate - Double(writtenFrames)
        guard gap.isFinite, gap >= -0.25 * sampleRate, gap <= 10 * sampleRate else {
            // Long gaps retain their timestamp in a new segment instead of producing a huge silent file.
            return .newSegment
        }
        if gap > 0.03 * sampleRate { return .pad(Int64(gap.rounded())) }
        return .append
    }
}
