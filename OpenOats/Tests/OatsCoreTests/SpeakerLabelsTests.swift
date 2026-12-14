import Foundation
import OatsCore
import Testing

@Suite struct SpeakerLabelsTests {
    @Test func labelsFollowFirstAppearanceAndSegmentsTakeTheirMainSpeaker() {
        let spans = [SpeakerSpan(start: 0, end: 4, id: "B"), SpeakerSpan(start: 5, end: 9, id: "A"), SpeakerSpan(start: 9, end: 12, id: "B")]
        let out = SpeakerLabels.assign(spans, to: [seg(0.2, 3.8, "One."), seg(5.1, 8.9, "Two."), seg(9.5, 11, "Three.")])
        #expect(out.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"])
    }

    @Test func aSegmentAcrossATurnTakesTheSpeakerWithMostOverlap() {
        let spans = [SpeakerSpan(start: 0, end: 3, id: "A"), SpeakerSpan(start: 3, end: 8, id: "B")]
        #expect(SpeakerLabels.assign(spans, to: [seg(2, 6, "Mostly B.")]).first?.speaker == "Speaker 2")
    }

    @Test func aSegmentInAGapTakesTheNearestSpeaker() {
        let spans = [SpeakerSpan(start: 0, end: 2, id: "A"), SpeakerSpan(start: 10, end: 12, id: "B")]
        let out = SpeakerLabels.assign(spans, to: [seg(2.5, 3.5, "Soon after A."), seg(8.5, 9.5, "Just before B.")])
        #expect(out.map(\.speaker) == ["Speaker 1", "Speaker 2"])
    }

    @Test func withoutSpansSegmentsStayUnlabelled() {
        #expect(SpeakerLabels.assign([], to: [seg(0, 1, "Hi.")]).first?.speaker == nil)
    }

}
