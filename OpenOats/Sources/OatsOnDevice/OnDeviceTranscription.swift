import FluidAudio
import Foundation
import OatsCore
import WhisperKit

/// The On-device Transcription backend: Cohere Transcribe 2.0 Nano for the languages it does better, Parakeet v3 for its
/// other European languages, Whisper large-v3-turbo for the rest, picked per Meeting from its language. The model loads on the first track and stays until Processing calls `unload()`.
/// @unchecked Sendable: Processing transcribes one track at a time, so the loaded models are never shared.
public final class OnDeviceTranscription: TranscriptionBackend, @unchecked Sendable {
    public enum Model: String, Sendable {
        case nano = "cohere-transcribe-2.0-nano", parakeet = "parakeet-tdt-v3", whisper = "whisper-large-v3-turbo"
    }

    /// Languages moved from Parakeet v3 or Whisper to Nano after it measured better there (docs/adr/0003).
    static let nanoLanguages: Set<String> = ["ar", "en", "es", "fr"]

    /// Languages Parakeet v3 handles (NVIDIA parakeet-tdt-0.6b-v3 model card).
    static let parakeetLanguages: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it",
        "lv", "lt", "mt", "pl", "pt", "ro", "ru", "sk", "sl", "es", "sv", "uk",
    ]
    static let whisperVariant = "large-v3-v20240930"
    static let whisperRepo = "argmaxinc/whisperkit-coreml"
    public static var defaultModelsRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenOats/Models/Transcription", isDirectory: true)
    }

    /// The model for the language of the last (or next) Meeting.
    public private(set) var model: Model
    public var name: String { model.rawValue }
    let language: String
    let modelsRoot: URL
    let progress: (@Sendable (Double) -> Void)?
    private var parakeet: AsrManager?
    private var whisper: WhisperKit?
    private var nano: CoherePipeline.LoadedModels?

    /// `language` (BCP 47; nil = system language) is used when a Meeting has none. `progress` reports model download (0…1).
    public init(language: String? = nil, modelsRoot: URL = defaultModelsRoot, progress: (@Sendable (Double) -> Void)? = nil) {
        self.language = Self.languageCode(language)
        model = Self.model(for: self.language)
        self.modelsRoot = modelsRoot
        self.progress = progress
    }

    public static func model(for language: String?) -> Model {
        let code = languageCode(language)
        return nanoLanguages.contains(code) ? .nano : parakeetLanguages.contains(code) ? .parakeet : .whisper
    }

    static func languageCode(_ language: String?) -> String {
        let locale = language.map(Locale.init(identifier:)) ?? .current
        return locale.language.languageCode?.identifier ?? "en"
    }

    /// 1.x layout: FluidAudio downloads into the parent of this (never created) `current` folder.
    var parakeetDirectory: URL { modelsRoot.appendingPathComponent("parakeet/parakeet-v3/current") }
    var nanoRoot: URL { modelsRoot.appendingPathComponent("cohere") }
    var nanoDirectory: URL { nanoRoot.appendingPathComponent(Repo.cohereTranscribe2NanoCoreml.folderName) }
    var whisperDirectory: URL {
        modelsRoot.appendingPathComponent("whisper/models/\(Self.whisperRepo)/openai_whisper-\(Self.whisperVariant)")
    }

    public var isDownloaded: Bool {
        switch model {
        case .nano: // every file, and no `.partial` left by an interrupted download
            ModelNames.CohereTranscribe.requiredModelsNanoWithWordTimestamps.allSatisfy {
                FileManager.default.fileExists(atPath: nanoDirectory.appendingPathComponent($0).path)
            } && FileManager.default.enumerator(atPath: nanoDirectory.path)?.contains { "\($0)".hasSuffix(".partial") } == false
        case .parakeet: AsrModels.modelsExist(at: parakeetDirectory, version: .v3)
        case .whisper: FileManager.default.fileExists(atPath: whisperDirectory.appendingPathComponent("config.json").path)
        }
    }

    /// Downloads the model if missing, without loading it (onboarding does this in the background).
    public func download() async throws {
        guard !isDownloaded else { return }
        let progress = progress
        switch model {
        case .nano:
            try await ModelHub.download(.cohereTranscribe2NanoCoreml, to: nanoRoot) { progress?($0.fractionCompleted) }
        case .parakeet:
            try await AsrModels.download(to: parakeetDirectory, version: .v3) { progress?($0.fractionCompleted) }
        case .whisper:
            _ = try await WhisperKit.download(variant: Self.whisperVariant, downloadBase: modelsRoot.appendingPathComponent("whisper"),
                                              from: Self.whisperRepo) { progress?($0.fractionCompleted) }
        }
    }

    public func transcribe(_ audio: URL, language: String?) async throws -> [TimedSegment] {
        let language = Self.languageCode(language ?? self.language)
        model = Self.model(for: language)
        let samples = try TrackAudio.samples(of: audio)
        guard samples.count >= 16_000 else { return [] } // both models reject < 1 s
        try await download()
        switch model {
        case .nano:
            if nano == nil { // a folder left by a download stopped between files fails to load; this downloads it again
                let dir = nanoDirectory, progress = progress
                nano = try await ModelHub.loadWithRecovery(
                    .cohereTranscribe2NanoCoreml, directory: nanoRoot,
                    requiredFiles: ModelNames.CohereTranscribe.requiredModelsNanoWithWordTimestamps,
                    progressHandler: { progress?($0.fractionCompleted) }
                ) { try await CoherePipeline.loadModels(encoderDir: dir, decoderDir: dir, vocabDir: dir, model: .transcribe2Nano) }
            }
            // Our quiet-point pieces beat FluidAudio's overlapping windows here, and stay under the 251-token cap.
            var tokens: [TokenTiming] = []
            for piece in Self.pieces(samples[...], window: 480_000) {
                tokens += try await nanoTokens(samples, piece, CohereAsrConfig.Language(rawValue: language))
            }
            return Self.segments(tokens)
        case .parakeet:
            if parakeet == nil {
                let asr = AsrManager(config: .default)
                try await asr.loadModels(try await AsrModels.load(from: parakeetDirectory, version: .v3))
                parakeet = asr
            }
            // FluidAudio's own long-audio chunking drops stretches of speech, so feed it single-pass pieces.
            var tokens: [TokenTiming] = []
            for piece in Self.pieces(samples[...]) {
                let audio = Array(samples[piece]) + [Float](repeating: 0, count: max(0, 16_000 - piece.count))
                var state = TdtDecoderState.make() // fresh per piece, as each call was before 0.15
                tokens += Self.shifted(try await parakeet!.transcribe(audio, decoderState: &state).tokenTimings, piece)
            }
            return Self.segments(tokens)
        case .whisper:
            if whisper == nil {
                whisper = try await WhisperKit(WhisperKitConfig(model: Self.whisperVariant, modelRepo: Self.whisperRepo,
                                                                modelFolder: whisperDirectory.path, verbose: false,
                                                                prewarm: true, download: false))
            }
            // Always pass the language: auto-detect transliterates non-Latin scripts.
            // Word timings give real start times (segment starts snap to the chunk start after silence).
            let options = DecodingOptions(language: language,
                                          skipSpecialTokens: true, wordTimestamps: true, chunkingStrategy: .vad)
            let results = try await whisper!.transcribe(audioArray: samples, decodeOptions: options)
            return results.flatMap(\.segments).map {
                TimedSegment(start: Double($0.words?.first?.start ?? $0.start), end: Double($0.words?.last?.end ?? $0.end),
                             text: $0.text.trimmingCharacters(in: .whitespaces))
            }.filter { !$0.text.isEmpty && Self.isAudible($0, in: samples) }
        }
    }

    /// Nano's greedy decoding now and then loops, runs out of tokens or stops before the speech; decode such a piece
    /// again in shorter pieces.
    private func nanoTokens(_ samples: [Float], _ piece: Range<Int>, _ language: CohereAsrConfig.Language?) async throws
        -> [TokenTiming] {
        let result = try await CoherePipeline().transcribe(audio: Array(samples[piece]), models: nano!, language: language)
        let span = TimedSegment(start: Double(piece.lowerBound) / 16_000, end: Double(piece.upperBound) / 16_000, text: "")
        let failed = result.cappedWindows > 0 || Self.loops(result.text)
            || (result.text.trimmingCharacters(in: .whitespaces).isEmpty && Self.isAudible(span, in: samples))
        guard failed, piece.count > 160_000 else { return Self.shifted(result.tokenTimings, piece) }
        var tokens: [TokenTiming] = []
        for shorter in Self.pieces(samples[piece], window: piece.count * 3 / 5) {
            tokens += try await nanoTokens(samples, shorter, language)
        }
        return tokens
    }

    /// Token times of one piece moved onto the track's clock.
    static func shifted(_ tokens: [TokenTiming]?, _ piece: Range<Int>) -> [TokenTiming] {
        let offset = Double(piece.lowerBound) / TrackAudio.sampleRate
        return (tokens ?? []).map {
            TokenTiming(token: $0.token, tokenId: $0.tokenId, startTime: $0.startTime + offset, endTime: $0.endTime + offset,
                        confidence: $0.confidence)
        }
    }

    /// True when the decoder looped: 3–8 words said 4 times in a row ("yeah, yeah, yeah, yeah" is fine).
    static func loops(_ text: String) -> Bool {
        let words = text.lowercased().split(separator: " ").map { $0.trimmingCharacters(in: .punctuationCharacters) }
        return (3...8).contains { n in
            words.count >= n * 4 && (0...(words.count - n * 4)).contains { i in
                (1..<4).allSatisfy { words[i + $0 * n..<i + $0 * n + n] == words[i..<i + n] }
            }
        }
    }

    public func unload() async {
        nano = nil
        await parakeet?.cleanup()
        parakeet = nil
        await whisper?.unloadModels()
        whisper = nil
    }

    /// Splits samples into pieces of at most `window` (15 s: Parakeet's single pass), cut in the quietest 0.5 s after 5 s.
    static func pieces(_ samples: ArraySlice<Float>, window: Int = 240_000) -> [Range<Int>] {
        let minimum = 80_000, quiet = 8_000
        var out: [Range<Int>] = [], start = samples.startIndex
        while samples.endIndex - start > window {
            var cut = start + window, quietest = Float.infinity
            for f in stride(from: start + minimum, through: start + window - quiet, by: 800) {
                let energy = samples[f..<f + quiet].reduce(0) { $0 + $1 * $1 }
                if energy < quietest { (quietest, cut) = (energy, f + quiet / 2) }
            }
            out.append(start..<cut)
            start = cut
        }
        return out + [start..<samples.endIndex]
    }

    /// False for near-silent spans, where Whisper hallucinates ("Thanks for watching").
    static func isAudible(_ segment: TimedSegment, in samples: [Float]) -> Bool {
        let end = min(samples.count, Int(segment.end * 16_000) + 1)
        let range = min(end, max(0, Int(segment.start * 16_000)))..<end // Whisper can time a segment past its end
        return range.count > 0 && stride(from: range.lowerBound, to: range.upperBound, by: 1_600).contains { f in
            let frame = samples[f..<min(f + 1_600, range.upperBound)]
            return (frame.reduce(0) { $0 + $1 * $1 } / Float(frame.count)).squareRoot() > 0.01
        }
    }

    /// Pause after which a new segment starts even mid-sentence.
    static let segmentGap: TimeInterval = 1.0

    /// Groups Parakeet's tokens (a leading space or `▁` starts a word) into segments, cut after sentence punctuation or a pause.
    static func segments(_ tokens: [TokenTiming]) -> [TimedSegment] {
        var out: [TimedSegment] = []
        var current: TimedSegment?
        for token in tokens {
            let piece = token.token.replacingOccurrences(of: "▁", with: " ")
            if var segment = current {
                let newWord = piece.hasPrefix(" ")
                let sentenceEnd = segment.text.last.map { ".?!؟".contains($0) } ?? false
                if newWord && (sentenceEnd || token.startTime - segment.end > segmentGap) {
                    out.append(segment)
                    current = TimedSegment(start: token.startTime, end: token.endTime, text: piece)
                    continue
                }
                segment.text += piece
                segment.end = token.endTime
                current = segment
            } else {
                current = TimedSegment(start: token.startTime, end: token.endTime, text: piece)
            }
        }
        if let current { out.append(current) }
        return out.map { TimedSegment(start: $0.start, end: $0.end, text: $0.text.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.text.isEmpty }
    }
}

extension BackendMakers {
    /// `builtIn` plus the On-device backend, which lives outside OatsCore because of its model packages.
    public static func withOnDevice(progress: (@Sendable (Double) -> Void)? = nil) -> BackendMakers {
        var makers = builtIn
        makers.transcription[.onDevice] = { _ in OnDeviceTranscription(progress: progress) }
        return makers
    }
}
