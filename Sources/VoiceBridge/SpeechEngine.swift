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
    private let booster = BoosterCache<VocabularyBoostingSession>()

    /// Prepares the models. Returns a warning, rather than failing, when only the
    /// vocabulary booster could not be built: dictation works without it.
    func prepare() async throws -> String? {
        let models = try await models()
        return await booster.session(for: Config.vocabularyEntries()) { try await Self.makeBooster($0, models.ctc) }
            .warning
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

    private static func makeBooster(_ entries: [VocabularyEntry],
                                    _ ctc: CtcModels) async throws -> VocabularyBoostingSession? {
        guard !entries.isEmpty else { return nil }
        let context = CustomVocabularyContext(terms: entries.map {
            CustomVocabularyTerm(text: $0.text, aliases: $0.aliases.isEmpty ? nil : $0.aliases)
        })
        // Dictation needs conservative rescoring: choose a term on acoustic
        // evidence, rather than injecting jargon into ordinary sentences.
        return try await VocabularyBoostingSession(
            vocabulary: context, ctcModels: ctc,
            thresholds: .init(cbw: 0, minSimilarity: 0.7))
    }

    struct Recognition: Sendable {
        let text: String
        /// Set when vocabulary boosting was skipped; reported once per failure.
        var warning: String? = nil
    }

    /// Applies vocabulary boosting to an existing transcript. Recognition has
    /// already succeeded at this point, so a booster failure must not lose it:
    /// the un-boosted text is returned, with the error as a one-time warning.
    static func boost<Session>(_ text: String, entries: [VocabularyEntry], cache: BoosterCache<Session>,
                               build: ([VocabularyEntry]) async throws -> Session?,
                               rescore: (Session) async -> String?) async -> Recognition {
        let (session, warning) = await cache.session(for: entries, build: build)
        guard let session else { return Recognition(text: text, warning: warning) }
        return Recognition(text: await rescore(session) ?? text, warning: warning)
    }

    func transcribe(_ wav: URL, boostVocabulary: Bool = true) async throws -> Recognition {
        let samples = try AudioConverter().resampleAudioFile(wav)
        guard samples.contains(where: { $0.isFinite && abs($0) > 0.00001 }) else { return Recognition(text: "") }
        let models = try await models()
        let segments = try await models.vad.segmentSpeech(samples, config: VadSegmentationConfig(
            minSpeechDuration: 0.1, minSilenceDuration: 0.3, speechPadding: 0.15))
        guard let first = segments.first, let last = segments.last else { return Recognition(text: "") }
        let start = max(0, first.startSample(sampleRate: 16_000))
        let end = min(samples.count, last.endSample(sampleRate: 16_000))
        guard end > start else { return Recognition(text: "") }
        // Keep the gaps inside an utterance: sentence context and token timestamps
        // must share the same audio clock during acoustic vocabulary rescoring.
        let speech = Array(samples[start..<end])
        var state = TdtDecoderState.make(decoderLayers: await models.asr.decoderLayerCount)
        let result = try await models.asr.transcribe(speech, decoderState: &state, language: .english)
        guard boostVocabulary else { return Recognition(text: result.text) }
        return await Self.boost(result.text, entries: Config.vocabularyEntries(), cache: booster,
                                build: { try await Self.makeBooster($0, models.ctc) },
                                rescore: { session in
            await session.rescore(text: result.text, tokenTimings: result.tokenTimings ?? [],
                                  audioSamples: speech)?.text
        })
    }
}

/// The vocabulary booster for the current vocabulary.txt. A failed build is
/// never cached: it is retried on the next utterance, and its error is reported
/// once rather than on every utterance.
final class BoosterCache<Session> {
    private var vocabulary: [VocabularyEntry]?
    private var session: Session?
    private var reportedFailure: String?

    func session(for entries: [VocabularyEntry],
                 build: ([VocabularyEntry]) async throws -> Session?) async -> (session: Session?, warning: String?) {
        if let vocabulary, vocabulary == entries { return (session, nil) }
        do {
            session = try await build(entries)
            vocabulary = entries
            reportedFailure = nil
            return (session, nil)
        } catch {
            session = nil
            vocabulary = nil
            let message = "Vocabulary boosting unavailable: \(error.localizedDescription)"
            guard message != reportedFailure else { return (nil, nil) }
            reportedFailure = message
            return (nil, message)
        }
    }
}
