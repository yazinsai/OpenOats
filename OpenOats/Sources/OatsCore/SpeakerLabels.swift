import Foundation

/// A stretch of one speaker's voice found by a diarizer, in seconds from the start of the track.
public struct SpeakerSpan: Sendable, Equatable {
    public var start: TimeInterval
    public var end: TimeInterval
    /// The diarizer's own id for the speaker; only equality matters.
    public var id: String

    public init(start: TimeInterval, end: TimeInterval, id: String) {
        self.start = start
        self.end = end
        self.id = id
    }
}

/// Names the speaker of a stretch of time from a diarizer's spans: `Speaker 1…N` in order of first appearance.
public struct SpeakerLabels: Sendable {
    private let spans: [SpeakerSpan]
    private var names: [String: String] = [:]

    public init(_ spans: [SpeakerSpan]) {
        self.spans = spans.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        for span in self.spans where names[span.id] == nil { names[span.id] = "Speaker \(names.count + 1)" }
    }

    /// The speaker with the most overlap with `start..<end`; with no overlap, the nearest span's speaker; nil without spans.
    public func speaker(from start: TimeInterval, to end: TimeInterval) -> String? {
        var overlap: [String: TimeInterval] = [:]
        for span in spans {
            let shared = min(span.end, end) - max(span.start, start)
            if shared > 0 { overlap[span.id, default: 0] += shared }
        }
        let id = overlap.max { $0.value < $1.value || $0.value == $1.value && names[$0.key]! > names[$1.key]! }?.key
            ?? spans.min { gap($0, start, end) < gap($1, start, end) }?.id
        return id.flatMap { names[$0] }
    }

    /// `segments` with each one's speaker set (unchanged when there are no spans).
    public static func assign(_ spans: [SpeakerSpan], to segments: [TimedSegment]) -> [TimedSegment] {
        let labels = SpeakerLabels(spans)
        return segments.map { segment in
            var labelled = segment
            labelled.speaker = labels.speaker(from: segment.start, to: segment.end) ?? segment.speaker
            return labelled
        }
    }

    private func gap(_ span: SpeakerSpan, _ start: TimeInterval, _ end: TimeInterval) -> TimeInterval {
        max(span.start - end, start - span.end, 0)
    }
}
