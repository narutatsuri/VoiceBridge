import Foundation

/// Repairs spoken model identifiers using names the user actually put in their
/// vocabulary. Ambiguous aliases are scoped to model references, technical
/// sentences, or an utterance consisting entirely of those names.
enum ModelNames {
    private struct Reference {
        let name: String
        let family: String
        let version: String
        let size: String
        let unit: String

        init?(_ name: String) {
            guard let regex = try? NSRegularExpression(pattern: #"^([A-Za-z]+)([0-9]+(?:\.[0-9]+)*)-([0-9]+(?:\.[0-9]+)?)([BM])$"#),
                  let match = regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) else { return nil }
            let ns = name as NSString
            self.name = name
            family = ns.substring(with: match.range(at: 1))
            version = ns.substring(with: match.range(at: 2))
            size = ns.substring(with: match.range(at: 3))
            unit = ns.substring(with: match.range(at: 4))
        }
    }

    static func normalize(_ text: String, vocabulary: [VocabularyEntry]) -> String {
        let references = vocabulary.compactMap { Reference($0.text) }
            .sorted { $0.name.count > $1.name.count }
        var families = vocabulary.filter { !$0.scopedAliases.isEmpty }.map(\.text)
        families.append(contentsOf: references.map(\.family))
        var seen = Set<String>()
        families = families.filter { seen.insert($0.lowercased()).inserted }
        var output = text
        for family in families {
            let entry = vocabulary.first { $0.text.caseInsensitiveCompare(family) == .orderedSame }
            let variants = ([family] + (entry?.aliases ?? []) + (entry?.scopedAliases ?? []))
                .filter { !$0.isEmpty }.sorted { $0.count > $1.count }
            let names = variants.map(NSRegularExpression.escapedPattern).joined(separator: "|")
            let familyReferences = references.filter { $0.family.caseInsensitiveCompare(family) == .orderedSame }
            for reference in familyReferences {
                let unit = reference.unit == "B" ? #"(?:billion|b)"# : #"(?:million|m)"#
                // The user's observed “3.5i billion” was “3.5 nine billion”.
                // The I/eye alias is considered only inside a complete known identifier.
                let size = reference.size == "9"
                    ? "(?:\(numberPattern(reference.size))|i|eye)" : numberPattern(reference.size)
                let pattern = #"(?<!\w)(?:"# + names + #")[\s_-]*"# + numberPattern(reference.version)
                    + #"[\s,;:_-]*"# + size + #"\s*"# + unit + #"(?!\w)"#
                output = replace(pattern, in: output, with: reference.name)
            }
            // An alias followed by a version is a model reference only when the
            // version looks like one: "Juan 2 days ago" is not Qwen2.
            output = rewrite(#"(?<!\w)(?:"# + names + #")([\s_-]*)([0-9]+(?:\s*\.\s*[0-9]+)*)(?!\w)"#,
                             in: output) { match, original in
                let version = original.substring(with: match.range(at: 2))
                    .replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
                guard looksLikeModelVersion(match, in: original, decimal: version.contains(".")) else {
                    return original.substring(with: match.range)
                }
                return family + version
            }
            for reference in familyReferences {
                output = rewrite(#"(?<!\w)(?:"# + names + #")([\s_-]*)"# + numberPattern(reference.version)
                                 + #"(?!\w)"#, in: output) { match, original in
                    looksLikeModelVersion(match, in: original, decimal: reference.version.contains("."))
                        ? family + reference.version : original.substring(with: match.range)
                }
            }
            let identifier = NSRegularExpression.escapedPattern(for: family)
                + #"[0-9]+(?:\.[0-9]+)*(?:-[0-9]+(?:\.[0-9]+)?[BM])?"#
            let nameOrIdentifier = "(?:" + names + "|" + identifier + ")"
            let nameOnly = #"^\s*"# + nameOrIdentifier + #"(?:[\s.,;!?]+"# + nameOrIdentifier + #")*[\s.,;!?]*$"#
            if output.range(of: nameOnly, options: [.regularExpression, .caseInsensitive]) != nil {
                output = replace(#"(?<!\w)(?:"# + names + #")(?!\w)"#, in: output, with: family)
                continue
            }
            // Keep the bias within a sentence; a later sentence about an LLM
            // must not change a person called Juan in an earlier sentence.
            output = rewrite(#"[^.!?\n]+(?:[.!?]+|$)"#, in: output) { match, original in
                let sentence = original.substring(with: match.range)
                var result = replace(#"(?<!\w)(?:"# + names
                    + #")(?=\s+(?:tokenizers?|checkpoints?|GGUF|safetensors|instruct|coder)\b)"#,
                    in: sentence, with: family)
                let specificVerbs = #"load|download|deploy|benchmark|quantize|fine[\s-]?tune"#
                let verbs = sentence.range(of: technical, options: [.regularExpression, .caseInsensitive]) == nil
                    ? specificVerbs : specificVerbs + "|use|try|run|compare|train"
                result = rewrite(#"\b((?:"# + verbs + #")\s+(?:the\s+)?)(?:"# + names + #")(?!\w|['’]s\b)"#,
                                 in: result) { match, original in
                    original.substring(with: match.range(at: 1)) + family
                }
                return result
            }
        }
        return output
    }

    private static let technical = #"\b(?:LLMs?|tokenizers?|checkpoints?|inference|PyTorch|CUDA|HuggingFace|DeepSeek|Llama|Olmo|Mistral)\b"#

    /// Whether "alias + number" (group 1 is the separator between them) names a
    /// model. A decimal version (2.5), digits attached to the alias (Coin3), a
    /// following size or variant (7B, -instruct, weights), or an integer closing
    /// a clause in a technical sentence count. A bare integer followed by an
    /// ordinary word — "I met Juan 2 days ago" — never does.
    private static func looksLikeModelVersion(_ match: NSTextCheckingResult, in original: NSString,
                                              decimal: Bool) -> Bool {
        if decimal || match.range(at: 1).length == 0 { return true }
        let tail = original.substring(from: NSMaxRange(match.range))
        let sizeOrVariant = #"^[\s_-]*(?:(?:[0-9]+(?:\.[0-9]+)?|[a-z]+)\s*(?:billion|million)\b|[0-9]+(?:\.[0-9]+)?\s*[BM]\b|(?:instruct|coder|chat|base|vl|math|moe|models?|weights|checkpoints?|tokenizers?|gguf|safetensors)\b)"#
        if tail.range(of: sizeOrVariant, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        // Otherwise the clause must end here, inside a sentence about models.
        let endsClause = #"^\s*(?:$|[.,;:!?)]|(?:and|or|vs|versus|with|than|against|on|in)\b)"#
        guard tail.range(of: endsClause, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        let head = original.substring(to: match.range.location)
        let sentenceStart = head.range(of: #"[.!?\n]\s"#, options: [.regularExpression, .backwards])?.upperBound
            ?? head.startIndex
        let sentenceEnd = tail.range(of: #"[.!?\n](?:\s|$)"#, options: .regularExpression)?.lowerBound
            ?? tail.endIndex
        let sentence = String(head[sentenceStart...]) + String(tail[..<sentenceEnd])
        return sentence.range(of: technical + #"|\bmodels?\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func numberPattern(_ number: String) -> String {
        let parts = number.split(separator: ".").map(String.init)
        let numeric = parts.map(NSRegularExpression.escapedPattern).joined(separator: #"\s*\.\s*"#)
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .spellOut
        let digitWords = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine"]
        var spoken: [String] = []
        for (index, part) in parts.enumerated() {
            let words: String
            if index == 0, let value = Int(part), let spelling = formatter.string(from: NSNumber(value: value)) {
                words = spelling
            } else {
                words = part.compactMap { $0.wholeNumberValue }.map { digitWords[$0] }.joined(separator: " ")
            }
            spoken.append(words.split(whereSeparator: { $0.isWhitespace || $0 == "-" })
                .map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[\s-]+"#))
        }
        return "(?:" + numeric + "|" + spoken.joined(separator: #"\s+(?:point|dot)\s+"#) + ")"
    }

    private static func replace(_ pattern: String, in text: String, with value: String) -> String {
        rewrite(pattern, in: text) { _, _ in value }
    }

    private static func rewrite(_ pattern: String, in text: String,
                                transform: (NSTextCheckingResult, NSString) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        let original = text as NSString
        let output = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: original.length)).reversed() {
            output.replaceCharacters(in: match.range, with: transform(match, original))
        }
        return output as String
    }
}
