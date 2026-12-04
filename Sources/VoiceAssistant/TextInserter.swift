import AppKit
import Carbon.HIToolbox

/// Puts text into whatever field has focus: copy to clipboard, send ⌘V, then restore the old clipboard.
enum TextInserter {
    enum Outcome {
        case pasted
        /// A password field (Secure Input) is active, so the text was left on the clipboard instead.
        case leftOnClipboard
    }

    @MainActor
    static func insert(_ text: String, restoreClipboard: Bool) -> Outcome {
        let pasteboard = NSPasteboard.general
        let saved = restoreClipboard ? snapshot(pasteboard) : []

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        let ourChange = pasteboard.changeCount

        if IsSecureEventInputEnabled() {
            return .leftOnClipboard
        }

        sendPaste()

        if restoreClipboard {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                // Only restore if nothing else touched the clipboard in the meantime.
                guard pasteboard.changeCount == ourChange else { return }
                pasteboard.clearContents()
                if !saved.isEmpty { pasteboard.writeObjects(saved) }
            }
        }
        return .pasted
    }

    private static func snapshot(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    private static func sendPaste() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKey = CGKeyCode(kVK_ANSI_V)
        let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}
