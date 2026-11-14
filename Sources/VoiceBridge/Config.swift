import Foundation
import FluidAudio

struct VBError: Error { let text: String
    static func message(_ s: String) -> VBError { VBError(text: s) }
}

struct VocabularyEntry: Equatable, Sendable {
    let text: String
    let aliases: [String]
    let scopedAliases: [String]

    init(text: String, aliases: [String], scopedAliases: [String] = []) {
        self.text = text
        self.aliases = aliases
        self.scopedAliases = scopedAliases
    }
}

/// Everything tunable lives in plain files under ~/.config/voicebridge so the
/// vocabulary and fix-ups can be edited without rebuilding the app.
enum Config {
    static let dir: URL = {
        if let path = ProcessInfo.processInfo.environment["VOICEBRIDGE_CONFIG_DIR"], !path.isEmpty {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/voicebridge")
    }()
    static var vocabularyURL: URL { dir.appendingPathComponent("vocabulary.txt") }
    static var replacementsURL: URL { dir.appendingPathComponent("replacements.txt") }

    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/VoiceBridge")
    static var modelsDirectory: URL { support.appendingPathComponent("Models", isDirectory: true) }
    static var asrDirectory: URL { modelsDirectory.appendingPathComponent(Repo.parakeetUltra.folderName) }
    static var ctcDirectory: URL { modelsDirectory.appendingPathComponent(Repo.parakeetCtc110m.folderName) }

    // MARK: - Defaults written on first launch

    private static let defaultVocabulary = """
    # Technical terms and proper names for Parakeet's acoustic vocabulary boosting.
    # Comma-separated terms; optional category labels such as "Models:" are ignored.
    # Add words the recognizer gets wrong. A focused list avoids false corrections.
    # "Qwen <- Juan, Coin" adds contextual aliases, without globally replacing those words.
    # replacements.txt supplies unconditional aliases and final literal fix-ups.
    # Re-read on every transcription — no rebuild, no restart, no prompt token limit.

    Cluster: della-pli, della, SLURM, sbatch, srun, squeue, scancel, sacct, salloc,
    A100, H100.

    Tools: tmux, conda, venv, uv, rsync, scp, JSONL, YAML, TOML, stdout, stderr,
    Codex.

    Models: Olmo, Qwen, Qwen3.5-9B, Qwen3-6B, Llama, Mistral, Mixtral, Gemma, DeepSeek, Phi, Falcon,
    Pythia, BERT, RoBERTa, DeBERTa, T5, CLIP.

    Qwen <- Juan, Cuban, Bueno, Coin

    ML: PyTorch, CUDA, HuggingFace, safetensors, vLLM, LoRA, QLoRA, RLHF, DPO, PPO,
    tokenizer, embeddings, perplexity, logits, softmax, ablation, pretraining,
    hyperparameter, anisotropy.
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

    # Model names — errors actually observed from whisper, kept as a safety net
    # for when the audio is noisy or the vocabulary prompt gets crowded out.
    Quinn => Qwen
    quen => Qwen
    kwen => Qwen
    Gwen => Qwen
    allmo => Olmo
    all mo => Olmo
    Elmo => Olmo
    mistrial => Mistral
    lama => Llama
    hugging face => HuggingFace
    pie torch => PyTorch
    pi torch => PyTorch

    # Additional pronunciations observed with Parakeet Ultra.
    quin => Qwen
    quint => Qwen
    kuda => CUDA
    dela plea => della-pli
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

    static func vocabularyEntries() -> [VocabularyEntry] {
        let raw = (try? String(contentsOf: vocabularyURL, encoding: .utf8)) ?? defaultVocabulary
        return parseVocabulary(raw, replacements: replacements())
    }

    /// Preserve the existing category/comma format while giving the acoustic
    /// rescorer individual terms, canonical spellings, and pronunciation aliases.
    static func parseVocabulary(_ raw: String, replacements: [(String, String)]) -> [VocabularyEntry] {
        var order: [String] = []
        var names: [String: String] = [:]
        var scoped: [String: [String]] = [:]
        func add(_ name: String, scopedAliases: [String] = []) {
            var term = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if term.hasSuffix(".") { term.removeLast() }
            guard !term.isEmpty else { return }
            let key = term.lowercased()
            if names[key] == nil { names[key] = term; order.append(key) }
            scoped[key, default: []].append(contentsOf: scopedAliases)
        }
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            let aliasParts = trimmed.components(separatedBy: "<-")
            if aliasParts.count == 2 {
                let aliases = aliasParts[1].split(separator: ",").map {
                    $0.trimmingCharacters(in: .whitespaces)
                }.filter { !$0.isEmpty }
                add(aliasParts[0], scopedAliases: aliases)
                continue
            }
            let body = trimmed.replacingOccurrences(of: #"^[A-Za-z ]+:\s+"#, with: "",
                                                      options: .regularExpression)
            for part in body.split(separator: ",") { add(String(part)) }
        }
        return order.compactMap { key in
            guard let term = names[key] else { return nil }
            var seen = Set<String>()
            let aliases = replacements.compactMap { from, to -> String? in
                guard to.caseInsensitiveCompare(term) == .orderedSame,
                      from.caseInsensitiveCompare(term) != .orderedSame,
                      seen.insert(from.lowercased()).inserted else { return nil }
                return from
            }
            var scopedSeen = Set<String>()
            let contextual = (scoped[key] ?? []).filter {
                $0.caseInsensitiveCompare(term) != .orderedSame && scopedSeen.insert($0.lowercased()).inserted
            }
            return VocabularyEntry(text: term, aliases: aliases, scopedAliases: contextual)
        }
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
