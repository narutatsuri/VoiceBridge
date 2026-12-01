import AppKit

/// Detects a double-tap of a bare modifier key, the way Dictation's own shortcut
/// works. Carbon's RegisterEventHotKey can't express this — it needs a real key —
/// so this watches the global event stream instead, which costs an Accessibility
/// grant. That is the unavoidable price of a modifier-only trigger.
final class DoubleTapMonitor {
    private var flagsMonitor: Any?
    private var keyMonitor: Any?

    /// When the last clean tap was released.
    private var lastTapAt: Date?
    private var isDown = false
    private var pressedAt: Date?
    /// Set when a real key, a mouse button or another modifier is pressed while
    /// the modifier is held, which means a chord like ⌃C or ⌃-click, not a tap.
    private var wasChord = false

    /// Two tap releases must land inside this window, and a tap must be released
    /// within it too.
    private let window: TimeInterval = 0.45
    private let flag: NSEvent.ModifierFlags

    var onTrigger: (() -> Void)?

    init(flag: NSEvent.ModifierFlags = .control) {
        self.flag = flag
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    @discardableResult
    static func requestTrust() -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func start() {
        stop()
        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handle(event)
        }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            self?.noteKeyPress()
        }
    }

    /// Any key or mouse press. While the modifier is held it makes this a chord;
    /// between the two taps it means they were not a double tap.
    func noteKeyPress() {
        if isDown { wasChord = true }
        lastTapAt = nil
    }

    func stop() {
        [flagsMonitor, keyMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
        flagsMonitor = nil
        keyMonitor = nil
    }

    private func handle(_ event: NSEvent) {
        if process(flags: event.modifierFlags, at: Date()) { onTrigger?() }
    }

    /// The state transition, kept free of NSEvent so it can be driven directly.
    /// Returns true when this transition completes a double tap. That is decided
    /// on the second *release*, not the second press, so a ⌃C or ⌃-click typed
    /// right after a tap is seen as a chord before anything fires.
    @discardableResult
    func process(flags rawFlags: NSEvent.ModifierFlags, at now: Date) -> Bool {
        let flags = rawFlags.intersection(.deviceIndependentFlagsMask)
        let down = flags.contains(flag)
        let othersHeld = !flags.subtracting(flag)
            .intersection([.command, .option, .shift, .control]).isEmpty

        if down, !isDown {
            isDown = true
            pressedAt = now
            // A tap combined with another modifier isn't a tap.
            wasChord = othersHeld
            return false
        }
        if down {
            if othersHeld { wasChord = true }
            return false
        }
        if isDown {
            isDown = false
            let held = pressedAt.map { now.timeIntervalSince($0) } ?? .infinity
            guard !wasChord, !othersHeld, held <= window else { lastTapAt = nil; return false }
            if let last = lastTapAt, now.timeIntervalSince(last) <= window {
                lastTapAt = nil
                return true
            }
            lastTapAt = now
            return false
        }
        // Another modifier pressed between the taps.
        if othersHeld { lastTapAt = nil }
        return false
    }

    deinit {
        [flagsMonitor, keyMonitor].compactMap { $0 }.forEach(NSEvent.removeMonitor)
    }
}
