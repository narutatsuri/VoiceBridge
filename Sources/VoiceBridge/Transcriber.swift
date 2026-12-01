import Foundation
import AVFoundation

enum Transcriber {
    /// Returns a warning when dictation is ready but vocabulary boosting is not.
    @discardableResult
    static func prepare() async throws -> String? {
        try await SpeechEngine.shared.prepare()
    }

    static func transcribe(_ wav: URL, raw: Bool = false) async throws -> SpeechEngine.Recognition {
        // A disconnected / hardware-muted microphone can still yield a valid WAV.
        // Skip transcription entirely for digital silence.
        guard try hasSignal(wav) else { return .init(text: "") }
        let result = try await SpeechEngine.shared.transcribe(wav, boostVocabulary: !raw)
        return raw ? result : .init(text: polish(result.text), warning: result.warning)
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

    /// Vocabulary terms that are plain English words or names (CLIP, BERT, Llama,
    /// Falcon) are not recased wherever they occur: "Clip the audio and ask Bert"
    /// is ordinary speech. The acoustic booster still writes the canonical
    /// spelling when it picks the term from the audio. Uses the system word lists.
    static func isOrdinaryWord(_ term: String) -> Bool {
        term.allSatisfy(\.isLetter) && ordinaryWords.contains(term.lowercased())
    }

    private static let ordinaryWords: Set<String> = {
        var words = Set<String>()
        for path in ["/usr/share/dict/words", "/usr/share/dict/propernames"] {
            guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { continue }
            for line in text.split(whereSeparator: \.isNewline) { words.insert(line.lowercased()) }
        }
        return words
    }()

    private static func rewrite(_ pattern: String, in text: String, transform: (String) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        let original = text as NSString
        let output = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: original.length)).reversed() {
            output.replaceCharacters(in: match.range, with: transform(original.substring(with: match.range)))
        }
        return output as String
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
        for entry in entries.sorted(by: { $0.text.count > $1.text.count }) where !isOrdinaryWord(entry.text) {
            // Lookarounds instead of \b, so terms that begin or end with a symbol
            // (C++, .NET) still match; digits may follow, as in qwen3.
            let pattern = #"(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: entry.text)
                + #"(?![\p{L}_])"#
            let canonical = entry.text
            let lowercaseTerm = canonical == canonical.lowercased()
            s = rewrite(pattern, in: s) { spoken in
                // "Tmux is…" is sentence capitalisation, not a misspelling.
                if lowercaseTerm, spoken.dropFirst() == spoken.lowercased().dropFirst() { return spoken }
                return canonical
            }
        }
        return s.replacingOccurrences(of: #"\s+([,.;:!?])(?![\p{L}\p{N}])"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

