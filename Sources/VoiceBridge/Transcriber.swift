import Foundation

enum Transcriber {
    static func transcribe(_ wav: URL) throws -> String {
        guard let cli = Config.whisperCLI else {
            throw VBError.message("whisper-cli not found — run: brew install whisper-cpp")
        }
        guard FileManager.default.fileExists(atPath: Config.modelURL.path) else {
            throw VBError.message("Model missing at \(Config.modelURL.path)")
        }

        let p = Process()
        p.executableURL = cli
        p.arguments = [
            "-m", Config.modelURL.path,
            "-f", wav.path,
            "-nt",                                   // no timestamps
            "-np",                                   // no progress output
            "--prompt", Config.vocabularyPrompt()    // the fix for proper nouns
        ]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err

        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        guard p.terminationStatus == 0 else {
            let msg = (String(data: errData, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw VBError.message(msg.isEmpty ? "whisper failed (\(p.terminationStatus))"
                                             : String(msg.suffix(180)))
        }
        return polish(String(data: data, encoding: .utf8) ?? "")
    }

    /// Two cleanups: drop whisper's non-speech markers, then apply the user's
    /// replacement rules for terms the vocabulary prompt still gets wrong.
    static func polish(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\n", with: " ")
        s = s.replacingOccurrences(of: #"\[[A-Z_ ]+\]"#, with: "",
                                   options: .regularExpression)
        for (from, to) in Config.replacements() {
            let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: from) + #"\b"#
            s = s.replacingOccurrences(of: pattern, with: to,
                                       options: [.regularExpression, .caseInsensitive])
        }
        return s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum Delivery {
    /// iTerm2's own scripting command is documented as "send text as though it was
    /// typed", so the characters cross the existing SSH connection into the remote
    /// tmux pane. No Accessibility permission, and it does not need iTerm2 frontmost.
    static func send(_ text: String, submit: Bool) throws {
        let script = """
        on run argv
          tell application "iTerm2"
            tell current window
              tell current session
                write text (item 1 of argv) newline \(submit ? "yes" : "no")
              end tell
            end tell
          end tell
        end run
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicebridge-send.applescript")
        try script.write(to: url, atomically: true, encoding: .utf8)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // The transcript travels via argv, so quotes and backslashes inside it
        // need no escaping.
        p.arguments = [url.path, text]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = Pipe()

        try p.run()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()

        guard p.terminationStatus == 0 else {
            var msg = (String(data: errData, encoding: .utf8) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if msg.contains("-1743") || msg.lowercased().contains("not allowed") {
                msg = "Allow VoiceBridge to control iTerm2 in System Settings › Privacy & Security › Automation."
            } else if msg.contains("-1728") {
                msg = "No iTerm2 window is open."
            }
            throw VBError.message(msg.isEmpty ? "osascript failed (\(p.terminationStatus))" : msg)
        }
    }
}
