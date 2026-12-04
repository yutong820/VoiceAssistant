import AppKit

/// Watches a single modifier key system-wide (needs Accessibility permission).
/// Reports press and release; if another key is typed while it is held, the press is
/// treated as a normal shortcut (e.g. Option+E) and reported as cancelled.
final class HotkeyMonitor {
    enum Key: String {
        case rightOption, rightCommand, fn

        var keyCode: UInt16 {
            switch self {
            case .rightOption: return 61
            case .rightCommand: return 54
            case .fn: return 63
            }
        }

        /// Device-dependent flag bit, so the left-hand key does not trigger.
        func isDown(_ flags: NSEvent.ModifierFlags) -> Bool {
            switch self {
            case .rightOption: return flags.rawValue & 0x40 != 0
            case .rightCommand: return flags.rawValue & 0x10 != 0
            case .fn: return flags.contains(.function)
            }
        }
    }

    var onPress: (() -> Void)?
    var onRelease: (() -> Void)?
    /// System uptime of the last press, and how long after the event the app got to handle it.
    private(set) var lastPressTimestamp: TimeInterval = 0
    var onCancel: (() -> Void)?

    private var key: Key = .rightOption
    private var isDown = false
    private var monitors: [Any] = []

    func start(key: Key) {
        stop()
        self.key = key
        let flags: (NSEvent) -> Void = { [weak self] event in self?.handleFlags(event) }
        let keyDown: (NSEvent) -> Void = { [weak self] _ in self?.handleKeyDown() }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: flags) { monitors.append(m) }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: .keyDown, handler: keyDown) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { flags($0); return $0 }) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: { keyDown($0); return $0 }) { monitors.append(m) }
    }

    func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors.removeAll()
        isDown = false
    }

    private func handleFlags(_ event: NSEvent) {
        guard event.keyCode == key.keyCode else { return }
        let down = key.isDown(event.modifierFlags)
        let lag = (ProcessInfo.processInfo.systemUptime - event.timestamp) * 1000
        if down && !isDown {
            isDown = true
            lastPressTimestamp = event.timestamp
            Log.write(String(format: "Hotkey down (handled %.0f ms after the event)", lag))
            onPress?()
        } else if !down && isDown {
            isDown = false
            Log.write(String(format: "Hotkey up after %.2fs held (handled %.0f ms after the event)",
                             event.timestamp - lastPressTimestamp, lag))
            onRelease?()
        }
    }

    private func handleKeyDown() {
        guard isDown else { return }
        isDown = false
        onCancel?()
    }
}
