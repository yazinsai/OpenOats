import FluidAudio
import Foundation
import OatsCore
import Testing
@testable import OatsOnDevice

/// Parakeet tokens cut into segments by speaker (no models needed).
@Suite struct SpeakerSegmentsTests {
    func tokens(_ words: [(String, Double)]) -> [TokenTiming] {
        words.enumerated().map { TokenTiming(token: "▁\($1.0)", tokenId: $0, startTime: $1.1, endTime: $1.1 + 0.4, confidence: 1) }
    }

    @Test func aSpeakerChangeCutsASegmentEvenWithoutPunctuationOrPause() {
        let words = tokens([("hello", 0), ("there", 0.5), ("good", 1), ("morning", 1.5), ("thanks", 2)])
        let spans = [SpeakerSpan(start: 0, end: 1, id: "a"), SpeakerSpan(start: 1, end: 2.5, id: "b")]
        let out = OnDeviceTranscription.segments(words, spans: spans)
        #expect(out.map(\.text) == ["hello there", "good morning thanks"])
        #expect(out.map(\.speaker) == ["Speaker 1", "Speaker 2"])
    }

    @Test func withoutSpansSegmentsAreUnchangedAndUnlabelled() {
        let out = OnDeviceTranscription.segments(tokens([("hello", 0), ("there", 0.5)]))
        #expect(out.map(\.text) == ["hello there"] && out.allSatisfy { $0.speaker == nil })
    }
}
