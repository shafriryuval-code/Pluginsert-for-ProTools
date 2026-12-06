import AppKit
import ApplicationServices

/// Transport keys sent to Pro Tools as its standard keyboard shortcuts.
enum TransportKey: String, CaseIterable {
    case play, record, rtz, end, rew, ff, loop, undo, save, zoomIn, zoomOut, nextMarker, prevMarker, click
}

/// Transport and scrolling for the iPad's Transport tab and the Sidecar panel.
enum TransportController {
    // MARK: Keys

    static func send(_ key: TransportKey) {
        guard bringProToolsForward() else { return }
        // Markers (memory locations): keypad "." then "+" (next) or "−" (previous).
        if key == .nextMarker || key == .prevMarker {
            SyntheticInput.key(65, flags: [.maskNumericPad])
            SyntheticInput.key(key == .nextMarker ? 69 : 78, flags: [.maskNumericPad])
            return
        }
        let (code, flags): (CGKeyCode, CGEventFlags) = {
            switch key {
            case .play: return (49, [])                                   // Space: play / stop
            case .record: return (111, [.maskSecondaryFn])                // F12: record
            case .rtz: return (36, [])                                    // Return: go to start
            case .end: return (36, [.maskAlternate])                      // Option-Return: go to end
            case .rew: return (83, [.maskNumericPad])                     // Keypad 1: rewind
            case .ff: return (84, [.maskNumericPad])                      // Keypad 2: fast forward
            case .loop: return (37, [.maskCommand, .maskShift])           // ⇧⌘L: loop playback
            case .undo: return (6, [.maskCommand])                        // ⌘Z
            case .save: return (1, [.maskCommand])                        // ⌘S
            case .zoomIn: return (30, [.maskCommand])                     // ⌘]
            case .zoomOut: return (33, [.maskCommand])                    // ⌘[
            case .nextMarker, .prevMarker: return (0, [])                 // handled above
            case .click: return (89, [.maskNumericPad])                   // keypad 7: click on/off
            }
        }()
        let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        usleep(12_000)
        up?.post(tap: .cghidEventTap)
    }

    /// Jumps to marker (memory location) `number`: keypad "." number ".".
    static func recallMarker(_ number: Int) {
        guard number > 0, bringProToolsForward() else { return }
        let keypad: [Character: CGKeyCode] = ["0": 82, "1": 83, "2": 84, "3": 85, "4": 86,
                                              "5": 87, "6": 88, "7": 89, "8": 91, "9": 92]
        SyntheticInput.key(65, flags: [.maskNumericPad])
        for digit in String(number) {
            if let code = keypad[digit] { SyntheticInput.key(code, flags: [.maskNumericPad]) }
        }
        SyntheticInput.key(65, flags: [.maskNumericPad])
    }

    // MARK: Scrolling

    /// Scrolls the Edit window as if by trackpad: dx > 0 moves the view to earlier
    /// in the session (like dragging the picture to the right).
    static func scrollEditWindow(dx: Int, dy: Int) {
        guard bringProToolsForward(), let frame = editWindowFrame() else { return }
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                  wheel1: Int32(clamping: dy), wheel2: Int32(clamping: dx), wheel3: 0) else { return }
        event.location = CGPoint(x: frame.midX, y: frame.midY)
        event.post(tap: .cghidEventTap)
    }

    // MARK: Helpers

    @discardableResult
    private static func bringProToolsForward() -> Bool {
        guard let app = ProToolsController.runningApp else { return false }
        if !app.isActive {
            app.activate(options: [.activateIgnoringOtherApps])
            usleep(150_000)
        }
        return true
    }

    private static func editWindowFrame() -> CGRect? {
        guard let app = ProToolsController.runningApp else { return nil }
        let element = AXElement(ref: AXUIElementCreateApplication(app.processIdentifier))
        return element.windows.first { $0.title.hasPrefix("Edit:") }?.frame
    }
}
