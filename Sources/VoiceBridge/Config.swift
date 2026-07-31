import Foundation

struct VBError: Error { let text: String
    static func message(_ s: String) -> VBError { VBError(text: s) }
}

/// Everything tunable lives in plain files under ~/.config/voicebridge so the
/// vocabulary and fix-ups can be edited without rebuilding the app.
enum Config {
    static let dir = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/voicebridge")
    static var vocabularyURL: URL { dir.appendingPathComponent("vocabulary.txt") }
    static var replacementsURL: URL { dir.appendingPathComponent("replacements.txt") }

    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VoiceBridge")
    static var modelURL: URL { support.appendingPathComponent("ggml-small.en.bin") }

    static var whisperCLI: URL? {
        ["/opt/homebrew/bin/whisper-cli", "/usr/local/bin/whisper-cli"]
            .map(URL.init(fileURLWithPath:))
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    // MARK: - Defaults written on first launch

    private static let defaultVocabulary = """
    # Words fed to whisper as context before it transcribes. Proper nouns and
    # jargon it would otherwise guess at belong here, comma separated.
    # This is what turns "dellaplee" into "della-pli".
    tmux, della-pli, della, SLURM, sbatch, srun, squeue, scancel, ssh, scp, rsync,
    conda, venv, uv, PyTorch, CUDA, GPU, checkpoint, repo, commit, rebase, stdout,
    stderr, JSONL, YAML, Claude Code, Codex, embeddings, tokenizer, inference
    """

    private static let defaultReplacements = """
    # Literal fix-ups applied after transcription, one per line: wrong => right
    # Case-insensitive, whole-word. For whatever the vocabulary prompt still misses.
    spatch => sbatch
    s batch => sbatch
    es batch => sbatch
    squeue up => squeue
    tea mux => tmux
    t mux => tmux
    TX => tmux
    della plea => della-pli
    della ply => della-pli
    della p l i => della-pli
    """

    static func bootstrap() {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: vocabularyURL.path) {
            try? defaultVocabulary.write(to: vocabularyURL, atomically: true, encoding: .utf8)
        }
        if !fm.fileExists(atPath: replacementsURL.path) {
            try? defaultReplacements.write(to: replacementsURL, atomically: true, encoding: .utf8)
        }
    }

    /// Comment lines are stripped; the rest is collapsed into one priming string.
    static func vocabularyPrompt() -> String {
        let raw = (try? String(contentsOf: vocabularyURL, encoding: .utf8)) ?? defaultVocabulary
        let body = raw.split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .joined(separator: " ")
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func replacements() -> [(String, String)] {
        let raw = (try? String(contentsOf: replacementsURL, encoding: .utf8)) ?? defaultReplacements
        return raw.split(separator: "\n").compactMap { line in
            let s = line.trimmingCharacters(in: .whitespaces)
            guard !s.isEmpty, !s.hasPrefix("#"), s.contains("=>") else { return nil }
            let parts = s.components(separatedBy: "=>")
            guard parts.count == 2 else { return nil }
            let from = parts[0].trimmingCharacters(in: .whitespaces)
            let to = parts[1].trimmingCharacters(in: .whitespaces)
            return from.isEmpty ? nil : (from, to)
        }
    }
}

enum Prefs {
    private static let d = UserDefaults.standard
    /// Off by default: you see the text in the prompt and press Return yourself.
    static var autoSubmit: Bool {
        get { d.bool(forKey: "autoSubmit") }
        set { d.set(newValue, forKey: "autoSubmit") }
    }

    /// Where the transcript goes. Defaults to wherever the cursor is.
    static var target: DeliveryTarget {
        get { DeliveryTarget(rawValue: d.string(forKey: "target") ?? "") ?? .focused }
        set { d.set(newValue.rawValue, forKey: "target") }
    }
}
