import FluidAudio
import Foundation

/// One resident native engine, shared by all utterances. Keeping the models loaded
/// avoids starting a process and loading weights again after every double-tap.
actor SpeechEngine {
    static let shared = SpeechEngine()

    private struct Models: Sendable {
        let asr: AsrManager
        let vad: VadManager
        let ctc: CtcModels
    }

    private var loaded: Models?
    private var loading: Task<Models, Error>?
    private var vocabulary: [VocabularyEntry]?
    private var boosting: VocabularyBoostingSession?

    func prepare() async throws {
        let models = try await models()
        try await refreshVocabulary(models.ctc)
    }

    private func models() async throws -> Models {
        if let loaded { return loaded }
        let task: Task<Models, Error>
        if let loading {
            task = loading
        } else {
            task = Task {
                async let asrModels = AsrModels.downloadAndLoad(to: Config.asrDirectory, version: .ultra)
                async let ctc = CtcModels.downloadAndLoad(to: Config.ctcDirectory)
                async let vad = VadManager(config: VadConfig(defaultThreshold: 0.5),
                                          modelDirectory: Config.support)
                return try await Models(asr: AsrManager(models: asrModels), vad: vad, ctc: ctc)
            }
            loading = task
        }
        do {
            let models = try await task.value
            loaded = models
            loading = nil
            return models
        } catch {
            loading = nil
            throw error
        }
    }

    private func refreshVocabulary(_ ctc: CtcModels) async throws {
        let entries = Config.vocabularyEntries()
        guard entries != vocabulary else { return }
        if entries.isEmpty {
            boosting = nil
        } else {
            let context = CustomVocabularyContext(terms: entries.map {
                CustomVocabularyTerm(text: $0.text, aliases: $0.aliases.isEmpty ? nil : $0.aliases)
            })
            // Dictation needs conservative rescoring: choose a term on acoustic
            // evidence, rather than injecting jargon into ordinary sentences.
            boosting = try await VocabularyBoostingSession(
                vocabulary: context, ctcModels: ctc,
                thresholds: .init(cbw: 0, minSimilarity: 0.7))
        }
        vocabulary = entries
    }

    func transcribe(_ wav: URL, boostVocabulary: Bool = true) async throws -> String {
        let samples = try AudioConverter().resampleAudioFile(wav)
        guard samples.contains(where: { $0.isFinite && abs($0) > 0.00001 }) else { return "" }
        let models = try await models()
        let segments = try await models.vad.segmentSpeech(samples, config: VadSegmentationConfig(
            minSpeechDuration: 0.1, minSilenceDuration: 0.3, speechPadding: 0.15))
        guard let first = segments.first, let last = segments.last else { return "" }
        let start = max(0, first.startSample(sampleRate: 16_000))
        let end = min(samples.count, last.endSample(sampleRate: 16_000))
        guard end > start else { return "" }
        // Keep the gaps inside an utterance: sentence context and token timestamps
        // must share the same audio clock during acoustic vocabulary rescoring.
        let speech = Array(samples[start..<end])
        var state = TdtDecoderState.make(decoderLayers: await models.asr.decoderLayerCount)
        let result = try await models.asr.transcribe(speech, decoderState: &state, language: .english)
        guard boostVocabulary else { return result.text }
        try await refreshVocabulary(models.ctc)
        guard let boosting else { return result.text }
        let corrected = await boosting.rescore(text: result.text,
                                               tokenTimings: result.tokenTimings ?? [], audioSamples: speech)
        return corrected?.text ?? result.text
    }
}
