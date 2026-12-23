@preconcurrency import AVFoundation
import Speech

/// Turns what's said on the timeline into words, on the device.
public enum SpeechTranscription {
    public enum Failure: LocalizedError {
        /// The device, or the system, has no speech model for the language.
        case unsupported
        case noSound
        case nothingSaid

        public var errorDescription: String? {
            switch self {
            case .unsupported: String(localized: "Speech.Error.Unsupported", bundle: #bundle)
            case .noSound: String(localized: "Speech.Error.NoSound", bundle: #bundle)
            case .nothingSaid: String(localized: "Speech.Error.NothingSaid", bundle: #bundle)
            }
        }
    }

    public enum Progress: Equatable, Sendable {
        /// The language's model is on its way to the device.
        case preparing(Double)
        case listening(Double)
    }

    /// The languages speech can be read in; none where the device can't.
    public static func languages() async -> [Locale] {
        guard SpeechTranscriber.isAvailable else { return [] }
        return await SpeechTranscriber.supportedLocales
    }

    /// The language to start with: the first of the user's own there is.
    public static func preferredLanguage() async -> Locale? {
        for identifier in Locale.preferredLanguages {
            if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: identifier)) { return locale }
        }
        return await languages().first
    }

    /// What's said in the sound of a source, as it's mixed for export.
    public static func words(
        in source: RenderSource, language: Locale, progress: @escaping @Sendable (Progress) -> Void
    ) async throws -> [SpokenWord] {
        guard SpeechTranscriber.isAvailable, let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language) else {
            throw Failure.unsupported
        }
        let transcriber = SpeechTranscriber(
            locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange]
        )
        try await install(transcriber, progress: progress)
        try Task.checkCancellation()
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { throw Failure.unsupported }
        let sound = try await SoundReader(source, format: format) { progress(.listening($0)) }

        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let reading = Task {
            var words: [SpokenWord] = []
            for try await result in transcriber.results { words += Self.words(in: result.text, over: result.range) }
            return words
        }
        return try await withTaskCancellationHandler {
            do {
                if let last = try await analyzer.analyzeSequence(sound) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                try Task.checkCancellation()
                if let error = sound.failure { throw error }
                let words = try await reading.value
                guard !words.isEmpty else { throw Failure.nothingSaid }
                return words
            } catch {
                reading.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            reading.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    /// Brings the language's model to the device if it isn't there.
    private static func install(_ transcriber: SpeechTranscriber, progress: @escaping @Sendable (Progress) -> Void) async throws {
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else { return }
        progress(.preparing(0))
        let watching = request.progress.observe(\.fractionCompleted) { amount, _ in progress(.preparing(amount.fractionCompleted)) }
        defer { watching.invalidate() }
        try await request.downloadAndInstall()
    }

    /// Each timed piece of a result, with anything untimed after it.
    static func words(in text: AttributedString, over range: CMTimeRange) -> [SpokenWord] {
        var words: [SpokenWord] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if let time = run.audioTimeRange {
                words.append(SpokenWord(text: piece, timeRange: time))
            } else if words.isEmpty {
                words.append(SpokenWord(text: piece, timeRange: CMTimeRange(start: range.start, duration: .zero)))
            } else {
                words[words.count - 1].text += piece
            }
        }
        return words
    }
}

/// The sound of a source, mixed, in the format speech is read in, a buffer at
/// a time as they're asked for.
private final class SoundReader: AsyncSequence, AsyncIteratorProtocol, @unchecked Sendable {
    // Only the analyzer reads, one buffer after another.
    typealias Element = AnalyzerInput

    private let reader: AVAssetReader
    private let output: AVAssetReaderAudioMixOutput
    private let format: AVAudioFormat
    private let range: CMTimeRange
    private let progress: @Sendable (Double) -> Void

    init(_ source: RenderSource, format: AVAudioFormat, progress: @escaping @Sendable (Double) -> Void) async throws {
        let tracks = try await source.asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw SpeechTranscription.Failure.noSound }
        reader = try AVAssetReader(asset: source.asset)
        output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: format.settings)
        output.audioMix = source.audioMix
        output.alwaysCopiesSampleData = false
        reader.add(output)
        range = CMTimeRange(start: .zero, duration: try await source.asset.load(.duration))
        self.format = format
        self.progress = progress
        guard reader.startReading() else { throw reader.error ?? SpeechTranscription.Failure.noSound }
    }

    var failure: Error? { reader.status == .failed ? reader.error : nil }

    func makeAsyncIterator() -> SoundReader { self }

    func next() async -> AnalyzerInput? {
        while !Task.isCancelled, let sample = output.copyNextSampleBuffer() {
            let count = AVAudioFrameCount(sample.numSamples)
            guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { continue }
            buffer.frameLength = count
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
                sample, at: 0, frameCount: Int32(count), into: buffer.mutableAudioBufferList
            ) == noErr else { continue }
            let time = sample.presentationTimeStamp
            if range.duration > .zero { progress(Swift.min(time.seconds / range.duration.seconds, 1)) }
            return AnalyzerInput(buffer: buffer, bufferStartTime: time)
        }
        reader.cancelReading()
        return nil
    }
}
