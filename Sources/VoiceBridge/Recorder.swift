import AVFoundation

/// What Recorder needs from the thing writing the WAV. AVAudioRecorder in the
/// app; a fake in --selftest, which must never open the microphone.
@MainActor
protocol AudioCapture: AnyObject {
    /// False once capture has stopped — including on its own, e.g. when the
    /// microphone is disconnected mid-utterance.
    var isRecording: Bool { get }
    var currentTime: TimeInterval { get }
    /// 0...1
    var level: Double { get }
    func stop()
}

@MainActor
final class Recorder {
    private var capture: AudioCapture?
    private var url: URL?
    /// The last duration seen while capture was live. AVAudioRecorder reports 0
    /// once it has stopped, so this is what tells a dropped session's length.
    private var lastElapsed: TimeInterval = 0

    private let directory: URL
    private let makeCapture: @MainActor (URL) throws -> AudioCapture

    init(directory: URL = FileManager.default.temporaryDirectory,
         makeCapture: @escaping @MainActor (URL) throws -> AudioCapture = Recorder.microphone) {
        self.directory = directory
        self.makeCapture = makeCapture
    }

    static func requestPermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// Recordings left behind by a crash or a kill. Each run's WAVs are deleted
    /// as they are used, so anything matching at launch is stale.
    static func removeStaleRecordings(in directory: URL = FileManager.default.temporaryDirectory) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        where name.hasPrefix("voicebridge-") && name.hasSuffix(".wav") {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }

    func start() throws {
        // A session whose capture stopped on its own is still open; close it, and
        // delete its file, rather than overwriting the reference and leaking it.
        cancel()
        let out = directory.appendingPathComponent("voicebridge-\(UUID().uuidString).wav")
        do {
            capture = try makeCapture(out)
            url = out
            lastElapsed = 0
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
    }

    /// Returns the finished file, or nil if it was too short to be speech.
    func stop() -> URL? {
        guard let c = capture, let out = url else { return nil }
        let duration = max(c.currentTime, lastElapsed)
        c.stop()
        capture = nil
        url = nil
        guard duration > 0.3 else {
            try? FileManager.default.removeItem(at: out)
            return nil
        }
        return out
    }

    /// Ends the session and deletes its file.
    func cancel() {
        capture?.stop()
        if let url { try? FileManager.default.removeItem(at: url) }
        capture = nil
        url = nil
    }

    /// A session is open from start() until stop() or cancel() — even after the
    /// capture stops on its own, so the next double-tap finishes it instead of
    /// starting over.
    var isRecording: Bool { capture != nil }
    /// The capture stopped without being asked to (microphone disconnected).
    var stoppedOnItsOwn: Bool { capture.map { !$0.isRecording } ?? false }

    var elapsed: TimeInterval {
        if let c = capture, c.isRecording { lastElapsed = max(lastElapsed, c.currentTime) }
        return lastElapsed
    }

    var level: Double { capture?.level ?? 0 }

    // MARK: - Microphone

    static func microphone(_ out: URL) throws -> AudioCapture {
        guard let input = AVCaptureDevice.default(for: .audio),
              input.isConnected, !input.isSuspended else {
            throw VBError.message("No microphone available — open the laptop lid or connect a microphone.")
        }
        // 16 kHz mono signed 16-bit is what the recognizer consumes; letting
        // AVAudioRecorder convert here avoids a resampling step later.
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        let r = try AVAudioRecorder(url: out, settings: settings)
        r.isMeteringEnabled = true
        guard r.record() else {
            throw VBError.message("Microphone unavailable — check System Settings › Privacy & Security › Microphone.")
        }
        return MicrophoneCapture(r)
    }
}

@MainActor
private final class MicrophoneCapture: AudioCapture {
    private let recorder: AVAudioRecorder
    init(_ recorder: AVAudioRecorder) { self.recorder = recorder }

    var isRecording: Bool { recorder.isRecording }
    var currentTime: TimeInterval { recorder.currentTime }
    func stop() { recorder.stop() }

    /// Mapped from dBFS so quiet speech still moves the bars.
    var level: Double {
        recorder.updateMeters()
        let db = Double(recorder.averagePower(forChannel: 0))
        guard db.isFinite else { return 0 }
        return min(1, max(0, (db + 50) / 50))
    }
}
