import Foundation
import OatsCore
@testable import OatsOnDevice
import Testing

/// Model choice and download checks; no models needed.
struct OnDeviceModelTests {
    @Test func languagePicksTheModel() {
        for language in ["ar", "ar-SA", "en", "en-GB", "es", "es-419", "fr"] {
            #expect(OnDeviceTranscription.model(for: language) == .nano, "\(language)")
        }
        for language in ["de", "el", "it", "nl", "pl", "pt", "pt-BR", "sv", "uk"] {
            #expect(OnDeviceTranscription.model(for: language) == .parakeet, "\(language)")
        }
        for language in ["ja", "zh-Hans", "ko", "vi"] {
            #expect(OnDeviceTranscription.model(for: language) == .whisper, "\(language)")
        }
        #expect(OnDeviceTranscription(language: "en").name == "cohere-transcribe-2.0-nano")
    }

    /// Nano counts as downloaded only with all six files and no `.partial` left by an interrupted download.
    @Test func nanoIsDownloadedOnlyWhenComplete() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oats-models-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = OnDeviceTranscription(language: "en", modelsRoot: root)
        let folder = root.appendingPathComponent("cohere/cohere-transcribe-2.0-nano/q8")
        #expect(!backend.isDownloaded)
        let files = ["cohere_encoder_v3.mlmodelc", "cohere_decoder_cache_external_v5_int8.mlmodelc", "cohere_cross_kv.mlmodelc",
                     "cohere_alignment_head.mlmodelc", "alignment_tokenizer.json", "vocab.json"]
        for file in files.dropLast() { try FileManager.default.createDirectory(at: folder.appendingPathComponent(file),
                                                                                withIntermediateDirectories: true) }
        #expect(!backend.isDownloaded)
        try Data().write(to: folder.appendingPathComponent("vocab.json"))
        #expect(backend.isDownloaded)
        try Data().write(to: folder.appendingPathComponent("cohere_encoder_v3.mlmodelc/weight.bin.partial"))
        #expect(!backend.isDownloaded)
    }

    @Test func loopsAreRunsOfThreeOrMoreWordsSaidFourTimes() {
        #expect(OnDeviceTranscription.loops(String(repeating: "the peace and good people, ", count: 4)))
        #expect(OnDeviceTranscription.loops("So " + String(repeating: "I think that ", count: 5) + "works."))
        #expect(!OnDeviceTranscription.loops("Yeah, yeah, yeah, yeah, yeah, yeah."))
        #expect(!OnDeviceTranscription.loops("I mean, I mean, I mean, I mean it."))
        #expect(!OnDeviceTranscription.loops(String(repeating: "the peace and good people, ", count: 3)))
        #expect(!OnDeviceTranscription.loops(""))
    }

    /// Pieces of a slice keep the track's indices, cover it without gaps and stay within the window.
    @Test func piecesOfASliceKeepTrackIndices() {
        let samples = (0..<1_000_000).map { Float(sin(Double($0) / 40)) * ($0 % 200_000 < 20_000 ? 0.01 : 0.5) }
        let pieces = OnDeviceTranscription.pieces(samples[100_000..<900_000], window: 480_000 * 3 / 5)
        #expect(pieces.first?.lowerBound == 100_000 && pieces.last?.upperBound == 900_000)
        #expect(zip(pieces, pieces.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
        #expect(pieces.allSatisfy { $0.count <= 288_000 })
    }

    /// Whisper sometimes times a segment past its end or past the audio; that used to crash Processing.
    @Test func backwardsOrLateSegmentsAreNotAudible() {
        let loud = [Float](repeating: 0.5, count: 160_000)
        #expect(OnDeviceTranscription.isAudible(TimedSegment(start: 1, end: 2, text: "a"), in: loud))
        #expect(!OnDeviceTranscription.isAudible(TimedSegment(start: 12, end: 13, text: "a"), in: loud))
        #expect(!OnDeviceTranscription.isAudible(TimedSegment(start: 5, end: 4, text: "a"), in: loud))
    }
}
