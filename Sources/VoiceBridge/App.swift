import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated { VoiceStore.shared.bootstrap() }
    }
}

@main
enum Main {
    /// Held strongly: NSApplication.delegate is a weak reference.
    private static var delegate: AppDelegate?

    static func main() {
        // With no menu bar item there's no place to click, so the few things that
        // would have been menu commands are flags instead.
        let args = CommandLine.arguments
        if args.contains("--enable-login-item") {
            do { try SMAppService.mainApp.register(); print("Login item enabled.") }
            catch { print("Failed: \(error.localizedDescription)"); exit(1) }
            exit(0)
        }
        if args.contains("--disable-login-item") {
            do { try SMAppService.mainApp.unregister(); print("Login item disabled.") }
            catch { print("Failed: \(error.localizedDescription)"); exit(1) }
            exit(0)
        }
        if args.contains("--selftest") { selfTest() }
        if args.contains("--prepare-models") {
            Config.bootstrap()
            runAsync {
                if let warning = try await Transcriber.prepare() { throw VBError.message(warning) }
                print("Parakeet Ultra, speech detection, and technical vocabulary are ready.")
            }
        }
        // Multiple files share the resident models. --timing reports each warm
        // transcription as JSON; --raw is for comparing unboosted recognition.
        if let i = args.firstIndex(of: "--transcribe"), i + 1 < args.count {
            Config.bootstrap()
            let paths = Array(args.dropFirst(i + 1).prefix { !$0.hasPrefix("--") })
            let raw = args.contains("--raw"), timing = args.contains("--timing")
            runAsync {
                if timing { try await Transcriber.prepare() }
                for path in paths {
                    let start = Date()
                    let result = try await Transcriber.transcribe(URL(fileURLWithPath: path), raw: raw)
                    if let warning = result.warning {
                        FileHandle.standardError.write(Data("warning: \(warning)\n".utf8))
                    }
                    let text = result.text
                    if timing {
                        let data = try JSONSerialization.data(withJSONObject: [
                            "file": path, "text": text, "seconds": Date().timeIntervalSince(start)
                        ], options: .sortedKeys)
                        print(String(decoding: data, as: UTF8.self))
                    } else { print(text) }
                }
            }
        }
        if let i = args.firstIndex(of: "--target"), i + 1 < args.count {
            guard let t = DeliveryTarget(rawValue: args[i + 1]) else {
                print("unknown target '\(args[i + 1])' — expected: \(DeliveryTarget.allCases.map(\.rawValue).joined(separator: ", "))")
                exit(1)
            }
            Prefs.target = t
            print("delivery target set to '\(t.rawValue)'")
            exit(0)
        }
        if args.contains("--status") {
            Config.bootstrap()
            print("delivery target:       \(Prefs.target.rawValue)")
            print("press return for me:   \(Prefs.autoSubmit)")
            print("vocabulary:            \(Config.vocabularyEntries().count) technical terms (acoustic boosting)")
            print("replacement rules:     \(Config.replacements().count)")
            // Read what the GUI app reported. Checking AXIsProcessTrusted() here
            // measures the terminal, not VoiceBridge, and always said false.
            if let r = Runtime.lastReport() {
                let fresh = r.age < 900
                print("accessibility trusted: \(r.trusted)"
                      + (fresh ? "" : "   (last reported \(Int(r.age / 60))m ago — relaunch to refresh)"))
                print("hotkey monitor:        \(r.monitor ? "running" : "NOT running")")
            } else {
                print("accessibility trusted: unknown — launch the app once so it can report")
            }
            print("login item status:     \(SMAppService.mainApp.status.rawValue)")
            print("model:                 Parakeet Ultra (Core ML / Apple Neural Engine)")
            print("model directory:       \(Config.modelsDirectory.path)")
            print("speech detector:       Silero VAD (Core ML)")
            exit(0)
        }

        let app = NSApplication.shared
        let d = AppDelegate()
        delegate = d
        app.delegate = d
        // .accessory: no Dock tile, no app switcher entry, no menu bar item.
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private static func runAsync(_ work: @escaping @Sendable () async throws -> Void) -> Never {
        Task {
            do { try await work(); exit(0) }
            catch let e as VBError { print("error: \(e.text)"); exit(1) }
            catch { print("error: \(error.localizedDescription)"); exit(1) }
        }
        dispatchMain()
    }

    /// Runs async test code to completion from the synchronous self-test.
    private static func waitFor<T>(_ work: @escaping () async -> T) -> T {
        var result: T?
        let done = DispatchSemaphore(value: 0)
        Task.detached { result = await work(); done.signal() }
        done.wait()
        return result!
    }

    /// Checks hotkey detection and transcript cleanup without microphone access
    /// or sending keystrokes to the user's applications.
    private static func selfTest() -> Never {
        var fails = 0
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            print("\(ok ? "PASS" : "FAIL")  \(label)\(detail.isEmpty ? "" : " — \(detail)")")
            if !ok { fails += 1 }
        }
        let t = Date(timeIntervalSince1970: 1_000_000)
        let ctrl = NSEvent.ModifierFlags.control
        let none = NSEvent.ModifierFlags()
        func at(_ s: Double) -> Date { t.addingTimeInterval(s) }

        // Event sequences: a modifier state at a time, or another key/mouse press.
        enum Ev { case flags(NSEvent.ModifierFlags, Double), input }
        func fired(_ events: [Ev]) -> [Double] {
            let m = DoubleTapMonitor(flag: .control)
            var when: [Double] = []
            for e in events {
                switch e {
                case let .flags(f, s): if m.process(flags: f, at: at(s)) { when.append(s) }
                case .input: m.noteKeyPress()
                }
            }
            return when
        }
        check("quick double tap fires on the second release",
              fired([.flags(ctrl, 0), .flags(none, 0.05), .flags(ctrl, 0.20), .flags(none, 0.25)]) == [0.25])
        check("slow double tap ignored",
              fired([.flags(ctrl, 0), .flags(none, 0.05), .flags(ctrl, 1.0), .flags(none, 1.05)]).isEmpty)
        // Typing ⌃C must never be mistaken for a tap.
        check("chord then tap ignored",
              fired([.flags(ctrl, 0), .input, .flags(none, 0.05), .flags(ctrl, 0.20), .flags(none, 0.25)]).isEmpty)
        // A bare tap followed quickly by ⌃C / ⌃B (or ⌃-click) is a chord, not a double tap.
        check("tap then Ctrl-C does not fire",
              fired([.flags(ctrl, 0), .flags(none, 0.05), .flags(ctrl, 0.20), .input, .flags(none, 0.30)]).isEmpty)
        check("tap then Ctrl-click does not fire",
              fired([.flags(ctrl, 0), .flags(none, 0.05), .flags(ctrl, 0.15), .input, .input, .flags(none, 0.40)]).isEmpty)
        check("a key typed between the taps cancels",
              fired([.flags(ctrl, 0), .flags(none, 0.05), .input, .flags(ctrl, 0.20), .flags(none, 0.25)]).isEmpty)
        check("control+command ignored",
              fired([.flags([ctrl, .command], 0), .flags(.command, 0.05),
                     .flags([ctrl, .command], 0.20), .flags(.command, 0.25)]).isEmpty)
        check("triple tap fires once",
              fired((0..<3).flatMap { i in [Ev.flags(ctrl, Double(i) * 0.15), .flags(none, Double(i) * 0.15 + 0.05)] })
                .count == 1)
        // Held down without release is not two taps, nor is a long hold a tap.
        check("held modifier does not repeat", fired([.flags(ctrl, 0), .flags(ctrl, 0.2)]).isEmpty)
        check("long hold is not a tap",
              fired([.flags(ctrl, 0), .flags(none, 1.0), .flags(ctrl, 1.1), .flags(none, 1.15)]).isEmpty)

        check("lowercase typing caption discarded", Transcriber.polish("[typing]").isEmpty)
        check("mixed-case sound captions discarded",
              Transcriber.polish("[Keyboard clicking] [BLANK_AUDIO] [ sub by sk cn2 ]").isEmpty)
        check("nested captions discarded", Transcriber.polish("[[typing]]").isEmpty)
        check("parenthetical sound captions discarded",
              Transcriber.polish("(Typing) (keyboard clicking) (background noise)").isEmpty)
        check("speech around captions survives",
              Transcriber.polish("Please [typing] run this [keyboard clicking] command.")
                == "Please run this command.")
        check("captions do not leave spaces before punctuation",
              Transcriber.polish("Hello [typing], world.") == "Hello, world.")
        check("ordinary parentheses survive", Transcriber.polish("Use uv (the Python tool).")
                == "Use uv (the Python tool).")
        check("Whisper special tokens discarded",
              Transcriber.polish("<|nospeech|> ♪ [Music]").isEmpty)

        let entries = Config.parseVocabulary("# comment\nModels: Qwen, Olmo.\nTools: tmux, QWEN, std::vector",
                                             replacements: [("Quinn", "Qwen"), ("kwen", "Qwen")])
        check("vocabulary categories and punctuation parsed",
              entries.map(\.text) == ["Qwen", "Olmo", "tmux", "std::vector"])
        check("Qwen pronunciation aliases retained", entries.first?.aliases == ["Quinn", "kwen"])
        check("empty vocabulary supported", Config.parseVocabulary("# only comments\n", replacements: []).isEmpty)
        check("unrelated replacement is not a pronunciation alias",
              Config.parseVocabulary("Qwen", replacements: [("spatch", "sbatch")]).first?.aliases.isEmpty == true)
        let canonical = [VocabularyEntry(text: "Qwen", aliases: []), VocabularyEntry(text: "tmux", aliases: [])]
        check("technical spellings and model versions normalized",
              Transcriber.polish("Use TMUX with qwen3 and qwen 2.5.", vocabulary: canonical)
                == "Use tmux with Qwen3 and Qwen 2.5.")
        check("technical normalization preserves longer words and ordinary words",
              Transcriber.polish("The queen can queue tmuxinator.", vocabulary: canonical)
                == "The queen can queue tmuxinator.")
        // Terms that are ordinary words or names are not recased wherever they occur.
        let acronyms = [VocabularyEntry(text: "CLIP", aliases: []), VocabularyEntry(text: "BERT", aliases: []),
                        VocabularyEntry(text: "CUDA", aliases: []), VocabularyEntry(text: "tmux", aliases: [])]
        check("ordinary words in the vocabulary are not recased",
              Transcriber.polish("Clip the audio and ask Bert.", vocabulary: acronyms, replacements: [])
                == "Clip the audio and ask Bert.")
        check("non-word terms are still recased",
              Transcriber.polish("Run cuda in TMUX.", vocabulary: acronyms, replacements: [])
                == "Run CUDA in tmux.")
        check("a lowercase term keeps its sentence-initial capital",
              Transcriber.polish("Tmux is open.", vocabulary: acronyms, replacements: [])
                == "Tmux is open.")
        let symbols = [VocabularyEntry(text: "C++", aliases: []), VocabularyEntry(text: ".NET", aliases: [])]
        check("terms with symbols at their edges are matched",
              Transcriber.polish("Write c++ and .net code, not abc++.", vocabulary: symbols, replacements: [])
                == "Write C++ and .NET code, not abc++.")
        check("technical spellings are literal replacement text",
              Transcriber.polish("model$1", vocabulary: [VocabularyEntry(text: "Model$1", aliases: [])]) == "Model$1")

        let modelVocabulary = Config.parseVocabulary(
            "Models: Qwen, Qwen3.5-9B, Qwen3-6B\nQwen <- Juan, Cuban, Bueno, Coin, Juan",
            replacements: [("Quinn", "Qwen")])
        check("contextual aliases merge with canonical vocabulary",
              modelVocabulary.count == 3 && modelVocabulary[0].scopedAliases == ["Juan", "Cuban", "Bueno", "Coin"])
        check("contextual aliases remain separate from unconditional replacements",
              modelVocabulary[0].aliases == ["Quinn"])
        let modelCases = [
            ("Juan", "Qwen"), ("Juan Juan.Juan.", "Qwen Qwen.Qwen."),
            ("Cuban.", "Qwen."), ("Bueno.", "Qwen."),
            ("Coin 3.5i billion", "Qwen3.5-9B"),
            ("Coin three, six billion.", "Qwen3-6B."),
            ("Qwen three point five nine billion", "Qwen3.5-9B"),
            ("Juan 3.5 9B", "Qwen3.5-9B"),
            ("Cuban three six billion", "Qwen3-6B"),
            ("Quinn3.5-9B", "Qwen3.5-9B"),
            ("Juan. Coin 3.5i billion. Coin three, six billion.", "Qwen. Qwen3.5-9B. Qwen3-6B."),
            ("Use Coin3.5.", "Use Qwen3.5."),
            ("Compare Juan with Llama.", "Compare Qwen with Llama."),
            ("Load Juan.", "Load Qwen."),
            ("The Coin tokenizer.", "The Qwen tokenizer."),
            ("I met Juan yesterday.", "I met Juan yesterday."),
            ("Juan works on CUDA.", "Juan works on CUDA."),
            ("I met Juan. Download Llama.", "I met Juan. Download Llama."),
            ("Download Juan's paper.", "Download Juan's paper."),
            ("Cuban food is good.", "Cuban food is good."),
            ("The Cuban model won an award.", "The Cuban model won an award."),
            ("I found a coin on the floor.", "I found a coin on the floor."),
            ("Bueno, let's start.", "Bueno, let's start."),
            ("When can the queen queue the job?", "When can the queen queue the job?"),
            ("Coin 3.5 8 billion", "Qwen3.5 8 billion"),
            ("Qwen3.5-0.9B", "Qwen3.5-0.9B"),
            // An alias followed by a bare small integer and an ordinary word is
            // not a model: only a version/size shape or model context makes it one.
            ("I met Juan 2 days ago.", "I met Juan 2 days ago."),
            ("I found a coin 5 minutes ago.", "I found a coin 5 minutes ago."),
            ("I met Juan 3 days ago.", "I met Juan 3 days ago."),
            ("Juan three days later.", "Juan three days later."),
            ("Coin 2.5 is out.", "Qwen2.5 is out."),
            ("Juan 2 7B", "Qwen2 7B"),
            ("Juan 2 instruct", "Qwen2 instruct"),
            ("Juan 2-instruct", "Qwen2-instruct"),
            ("Juan2 is fast.", "Qwen2 is fast."),
            ("Load Juan 2 weights.", "Load Qwen2 weights."),
            ("Compare Juan 2 with Llama 3.", "Compare Qwen2 with Llama 3."),
            ("Juan three, six billion", "Qwen3-6B")
        ]
        for (input, expected) in modelCases {
            let actual = ModelNames.normalize(input, vocabulary: modelVocabulary)
            check("model reference: \(input)", actual == expected, actual)
        }
        check("technical alias attached to a version is corrected without changing longer words",
              Transcriber.polish("mistrial7B and mistrialism", vocabulary: [VocabularyEntry(text: "Mistral", aliases: [])],
                                 replacements: [("mistrial", "Mistral")]) == "Mistral7B and mistrialism")

        // A microphone that stops on its own leaves an open session: the next
        // double-tap must finish it, and no temp WAV may be left behind.
        MainActor.assumeIsolated {
            final class FakeCapture: AudioCapture {
                var isRecording = true
                var currentTime: TimeInterval = 2
                var level: Double { 0 }
                init(_ url: URL) { FileManager.default.createFile(atPath: url.path, contents: Data([0])) }
                func stop() { isRecording = false; currentTime = 0 }
            }
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("voicebridge-selftest-\(UUID().uuidString)")
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: dir) }
            var captures: [FakeCapture] = []
            let recorder = Recorder(directory: dir) { url in
                let c = FakeCapture(url); captures.append(c); return c
            }
            func files() -> Int { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).count }
            try? recorder.start()
            _ = recorder.elapsed                 // the meter polls while live
            captures.last?.stop()                // microphone disconnected
            check("dropped microphone leaves the session open for the next double-tap",
                  recorder.isRecording && recorder.stoppedOnItsOwn)
            try? recorder.start()                // what the next double-tap used to do
            check("starting over a dropped session deletes its temp WAV", files() == 1, "\(files()) file(s)")
            captures.last?.isRecording = true
            _ = recorder.elapsed
            captures.last?.stop()
            let wav = recorder.stop()
            check("a dropped session still yields what was recorded", wav.map { fm.fileExists(atPath: $0.path) } == true)
            if let wav { try? fm.removeItem(at: wav) }
            try? recorder.start()
            recorder.cancel()
            check("cancel deletes the temp WAV", files() == 0, "\(files()) file(s)")
        }

        // iTerm2 delivery shells out to osascript, which can block for as long as
        // an Automation prompt is open. The main thread must keep running.
        var mainTicks = 0, scriptDone = false
        let ticker = Timer(timeInterval: 0.01, repeats: true) { _ in mainTicks += 1 }
        RunLoop.main.add(ticker, forMode: .common)
        // A stub stands in for osascript: it takes 0.5 s and touches no app.
        let stub = FileManager.default.temporaryDirectory
            .appendingPathComponent("voicebridge-selftest-osascript-\(UUID().uuidString)")
        try? "#!/bin/sh\nsleep 0.5\n".write(to: stub, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
        Task { @MainActor in
            // Called from the main actor, exactly as VoiceStore.deliver does.
            try? await Delivery.sendToITerm("selftest", submit: false, osascript: stub.path)
            scriptDone = true
        }
        let scriptDeadline = Date().addingTimeInterval(5)
        while !scriptDone, Date() < scriptDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        ticker.invalidate()
        try? FileManager.default.removeItem(at: stub)   // selfTest exits; defer would not run
        check("iTerm2 delivery does not block the main thread", scriptDone && mainTicks >= 20,
              "\(mainTicks) main-thread ticks during a 0.5 s script")

        // A booster that fails after recognition must not lose the transcript,
        // must report once, and must be retried rather than cached as failed.
        struct BoosterDown: Error {}
        let boosterResults: [SpeechEngine.Recognition?] = waitFor {
            let cache = BoosterCache<String>()
            var builds = 0
            let entries = [VocabularyEntry(text: "Qwen", aliases: [])]
            var out: [SpeechEngine.Recognition?] = []
            for healthy in [false, false, true] {
                out.append(try? await SpeechEngine.boost("raw text", entries: entries, cache: cache,
                    build: { _ in builds += 1; if healthy { return "session" }; throw BoosterDown() },
                    rescore: { _ in "boosted text" }))
            }
            return out + [builds == 3 ? .init(text: "") : nil]
        }
        check("booster failure still delivers the transcript",
              boosterResults[0]?.text == "raw text" && boosterResults[0]?.warning != nil,
              "\(String(describing: boosterResults[0]))")
        check("booster failure is reported once",
              boosterResults[1]?.text == "raw text" && boosterResults[1]?.warning == nil)
        check("booster failure is retried, not cached",
              boosterResults[2]?.text == "boosted text" && boosterResults[3] != nil)

        print(fails == 0 ? "\nALL PASS" : "\n\(fails) FAILURE(S)")
        exit(fails == 0 ? 0 : 1)
    }
}
