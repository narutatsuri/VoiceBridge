import Foundation
import AVFoundation

enum Transcriber {
    static func prepare() async throws {
        try await SpeechEngine.shared.prepare()
    }

    static func transcribe(_ wav: URL, raw: Bool = false) async throws -> String {
        // A disconnected / hardware-muted microphone can still yield a valid WAV.
        // Skip transcription entirely for digital silence.
        guard try hasSignal(wav) else { return "" }
        let text = try await SpeechEngine.shared.transcribe(wav, boostVocabulary: !raw)
        return raw ? text : polish(text)
    }

    /// Reject only an effectively flat input. Speech detection belongs to Silero,
    /// rather than an aggressive volume threshold that would discard quiet voices.
    private static func hasSignal(_ wav: URL) throws -> Bool {
        let file = try AVAudioFile(forReading: wav, commonFormat: .pcmFormatFloat32,
                                  interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                            frameCapacity: 4096) else {
            throw VBError.message("Could not read microphone audio.")
        }
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for channel in 0..<Int(buffer.format.channelCount) {
                for frame in 0..<Int(buffer.frameLength) {
                    let sample = channels[channel][frame]
                    if sample.isFinite && abs(sample) > 0.00001 { return true }
                }
            }
        }
        return false
    }

    /// Square-bracket sound captions are not dictation, regardless of their
    /// case or wording. Preserve ordinary parenthetical speech and user fix-ups.
    static func polish(_ raw: String, vocabulary: [VocabularyEntry]? = nil,
                       replacements: [(String, String)]? = nil) -> String {
        let entries = vocabulary ?? Config.vocabularyEntries()
        var s = raw.replacingOccurrences(of: "\n", with: " ")
        var previous: String
        repeat {
            previous = s
            s = s.replacingOccurrences(of: #"\[[^\[\]]*\]"#, with: " ",
                                       options: .regularExpression)
        } while s != previous
        s = s.replacingOccurrences(
            of: #"\(\s*(?:typing|keyboard(?:\s+(?:typing|clicking|tapping|sounds))?|mouse\s+clicks?|silence|blank[_ ]audio|no\s+speech|inaudible|unintelligible|(?:background\s+)?(?:music|noise)|music\s+playing|laugh(?:ter|ing|s)|applause|cough(?:ing|s)?|sigh(?:ing|s)?|breathing)\s*\)"#,
            with: " ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"<\|[^|]*\|>|[♪♫♬♩]"#, with: " ",
                                   options: .regularExpression)
        s = ModelNames.normalize(s, vocabulary: entries)
        for (from, to) in replacements ?? Config.replacements() {
            let isTechnical = entries.contains { $0.text.caseInsensitiveCompare(to) == .orderedSame }
            let ending = isTechnical ? #"(?=\b|[0-9])"# : #"\b"#
            let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: from) + ending
            s = s.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: to),
                                       options: [.regularExpression, .caseInsensitive])
        }
        for entry in entries.sorted(by: { $0.text.count > $1.text.count }) {
            let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: entry.text) + #"(?=\b|[0-9])"#
            s = s.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: entry.text),
                                       options: [.regularExpression, .caseInsensitive])
        }
        return s.replacingOccurrences(of: #"\s+([,.;:!?])"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

