import Foundation

/// The OpenAI-style `/audio/transcriptions` Transcription backend (OpenAI, Groq, Cohere, self-hosted Whisper servers).
/// Uploads the track, for Whisper only its speech, as m4a chunks under the 25 MB cap and shifts each chunk's segments by its offset.
public struct OpenAIStyleTranscription: TranscriptionBackend {
    public static let defaultAddress = "https://api.openai.com/v1"
    public var address: String
    public var model: String
    public var apiKey: String?
    public var client: CloudClient
    /// Chunk length. `gpt-4o*` models return text without timings and stop at 25 min, so they get short chunks.
    /// Whisper sees its own earlier text within a request, so one invented line can repeat for minutes: without
    /// `findSpeech` it gets 1 min.
    public var chunkSeconds: TimeInterval
    /// Finds the stretches of speech in a track, so Whisper isn't sent silence, where it invents text ("Thank you.").
    public var findSpeech: (@Sendable (URL) async throws -> [ClosedRange<TimeInterval>])?

    public var name: String { "openai-style:\(model)" }
    var timed: Bool { !model.hasPrefix("gpt-") }
    /// Cohere's endpoint takes no m4a, needs `language` (`auto` to detect) and returns word timings only.
    var cohere: Bool { model.hasPrefix("cohere-") }

    public init(address: String? = nil, model: String? = nil, apiKey: String?, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.address = address ?? Self.defaultAddress
        self.model = model ?? "whisper-1"
        self.apiKey = apiKey?.isEmpty == false ? apiKey : nil
        client = CloudClient(backend: URL(string: self.address)?.host ?? "Transcription backend", session: session)
        chunkSeconds = self.model.hasPrefix("gpt-") ? 30 : self.model.hasPrefix("cohere-") ? 10 * 60 : 60
    }

    public init(_ setup: BackendSetup<TranscriptionBackendType>) {
        self.init(address: setup.address, model: setup.model, apiKey: setup.apiKey)
    }

    public func transcribe(_ audio: URL, language: String?) async throws -> [TimedSegment] {
        guard let url = URL(string: address), url.scheme?.hasPrefix("http") == true else { throw CloudError.badAddress(address) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("oats-upload-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        var segments: [TimedSegment] = []
        for chunk in try await chunks(of: audio, in: directory) {
            let duration = TrackAudio.duration(of: chunk.url)
            for s in try await transcribe(chunk, to: url, language: language) {
                segments.append(TimedSegment(start: chunk.offset + (s.start ?? 0), end: chunk.offset + (s.end ?? duration), text: s.text))
            }
        }
        return segments
    }

    /// For Whisper, speech only, in pieces of one 30 s Whisper window ("VAD cut and merge", from WhisperX). Without a
    /// speech detector, or if it fails (its model can't be downloaded offline), the whole track.
    private func chunks(of audio: URL, in directory: URL) async throws -> [AudioChunk] {
        if timed, !cohere, let speech = try? await findSpeech?(audio) {
            return try TrackAudio.compressedChunks(of: audio, speech: speech, maxSeconds: 30, in: directory)
        }
        return try TrackAudio.compressedChunks(of: audio, maxSeconds: chunkSeconds, in: directory, flac: cohere)
    }

    private struct Response: Decodable {
        struct Segment: Decodable { var start: Double?, end: Double?, text: String }
        struct Word: Decodable { var word: String, start: Double, end: Double }
        var text: String
        var segments: [Segment]?
        var words: [Word]?

        /// Segments, else words grouped at sentence ends and pauses (Cohere returns words only), else the whole text.
        var timed: [Segment] {
            if let segments, !segments.isEmpty { return segments }
            guard let words, !words.isEmpty else { return [Segment(start: nil, end: nil, text: text)] }
            var groups: [[Word]] = [[]]
            for w in words {
                if let last = groups[groups.count - 1].last, last.word.last.map(".?!".contains) == true || w.start - last.end >= 1 {
                    groups.append([])
                }
                groups[groups.count - 1].append(w)
            }
            return groups.map { Segment(start: $0[0].start, end: $0[$0.count - 1].end, text: $0.map(\.word).joined(separator: " ")) }
        }
    }

    private func transcribe(_ chunk: AudioChunk, to address: URL, language: String?) async throws -> [Response.Segment] {
        var form = Multipart()
        form.add("model", model)
        if let language = language?.split(separator: "-").first ?? (cohere ? "auto" : nil) { form.add("language", String(language)) }
        form.add("response_format", timed ? "verbose_json" : "json")
        if timed { form.add("timestamp_granularities[]", cohere ? "word" : "segment") }
        form.add("file", file: try Data(contentsOf: chunk.url), filename: cohere ? "audio.flac" : "audio.m4a", type: cohere ? "audio/flac" : "audio/mp4")

        var request = URLRequest(url: address.appendingPathComponent("audio/transcriptions"), timeoutInterval: 600)
        request.httpMethod = "POST"
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        if let apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        request.httpBody = form.finished()

        let data = try await client.send(request)
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else { throw CloudError.badResponse(backend: client.backend) }
        return response.timed.compactMap {
            let text = $0.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Response.Segment(start: $0.start, end: $0.end, text: text)
        }
    }
}
