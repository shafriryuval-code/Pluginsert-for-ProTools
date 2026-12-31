import ApplicationServices
import Foundation

final class AtomicFlag {
    private let lock = NSLock()
    private var value = false
    func set(_ v: Bool) { lock.lock(); value = v; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}
import CoreGraphics
import Foundation

/// Thin wrapper over the macOS Accessibility API.
struct AXElement {
    let ref: AXUIElement

    func value(_ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, attribute as CFString, &result) == .success else { return nil }
        return result
    }

    func string(_ attribute: String) -> String? { value(attribute) as? String }

    func element(_ attribute: String) -> AXElement? {
        guard let v = value(attribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return AXElement(ref: v as! AXUIElement)
    }

    var role: String { string(kAXRoleAttribute) ?? "" }
    var subrole: String { string(kAXSubroleAttribute) ?? "" }
    var title: String { string(kAXTitleAttribute) ?? "" }
    var axDescription: String { string(kAXDescriptionAttribute) ?? "" }
    var isEnabled: Bool { (value(kAXEnabledAttribute) as? Bool) ?? true }

    /// Role and title in one round trip to Pro Tools instead of two.
    var roleAndTitle: (role: String, title: String) {
        var values: CFArray?
        let names = [kAXRoleAttribute, kAXTitleAttribute] as CFArray
        guard AXUIElementCopyMultipleAttributeValues(ref, names, AXCopyMultipleAttributeOptions(rawValue: 0), &values) == .success,
              let list = values as? [Any], list.count == 2 else { return (role, title) }
        return (list[0] as? String ?? "", list[1] as? String ?? "")
    }

    var valueString: String {
        switch value(kAXValueAttribute) {
        case let s as String: return s
        case let n as NSNumber: return n.stringValue
        default: return ""
        }
    }

    var children: [AXElement] {
        (value(kAXChildrenAttribute) as? [AXUIElement])?.map(AXElement.init) ?? []
    }

    var windows: [AXElement] {
        (value(kAXWindowsAttribute) as? [AXUIElement])?.map(AXElement.init) ?? []
    }

    var frame: CGRect? {
        guard let p = value(kAXPositionAttribute), let s = value(kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(ref, attribute as CFString, value) == .success
    }

    func setTimeout(_ seconds: Float) {
        AXUIElementSetMessagingTimeout(ref, seconds)
    }

    @discardableResult
    func press() -> Bool {
        pressResult() == .success
    }

    func pressResult() -> AXError {
        perform(kAXPressAction)
    }

    @discardableResult
    func perform(_ action: String) -> AXError {
        AXUIElementPerformAction(ref, action as CFString)
    }

    var actionNames: [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(ref, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    var attributeNames: [String] {
        var names: CFArray?
        guard AXUIElementCopyAttributeNames(ref, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }

    func describe(_ attribute: String) -> String {
        switch value(attribute) {
        case let s as String: return "\"\(s)\""
        case let n as NSNumber: return n.stringValue
        case nil: return "nil"
        case let v?: return "<\(CFCopyTypeIDDescription(CFGetTypeID(v)) as String)>"
        }
    }

    var summary: String {
        var s = role
        if !subrole.isEmpty { s += " (\(subrole))" }
        if !title.isEmpty { s += " \"\(title)\"" }
        if !axDescription.isEmpty && axDescription != title { s += " desc=\"\(axDescription)\"" }
        let v = valueString
        if !v.isEmpty { s += " value=\"\(v)\"" }
        return s
    }

    func isSame(as other: AXElement) -> Bool { CFEqual(ref, other.ref) }

    /// Set while a plug-in job is waiting, so background reads give up and let it run.
    static let jobWaiting = AtomicFlag()

    /// Depth-first, document order. When `descendIntoMatches` is false, matched
    /// elements' subtrees are skipped (cheaper when looking for containers).
    func findAll(maxDepth: Int, descendIntoMatches: Bool = true, stop: (() -> Bool)? = nil, where matches: (AXElement) -> Bool) -> [AXElement] {
        var found: [AXElement] = []
        func walk(_ element: AXElement, depth: Int) {
            for child in element.children {
                if let stop, stop() { return }
                let hit = matches(child)
                if hit { found.append(child) }
                if depth < maxDepth && (descendIntoMatches || !hit) {
                    walk(child, depth: depth + 1)
                }
            }
        }
        walk(self, depth: 1)
        return found
    }

    func dump(maxDepth: Int, maxLines: Int = 5000) -> String {
        var lines: [String] = []
        func walk(_ e: AXElement, depth: Int) {
            guard lines.count < maxLines else { return }
            var line = String(repeating: "  ", count: depth) + e.role
            if !e.subrole.isEmpty { line += " (\(e.subrole))" }
            if !e.title.isEmpty { line += "  title=\"\(e.title)\"" }
            if !e.axDescription.isEmpty { line += "  desc=\"\(e.axDescription)\"" }
            let v = e.valueString
            if !v.isEmpty { line += "  value=\"\(v)\"" }
            lines.append(line)
            if depth < maxDepth { e.children.forEach { walk($0, depth: depth + 1) } }
        }
        walk(self, depth: 0)
        if lines.count >= maxLines { lines.append("… truncated") }
        return lines.joined(separator: "\n")
    }
}

/// Polls `condition` until it returns a value or the timeout elapses.
func poll<T>(timeout: TimeInterval, interval: TimeInterval = 0.03, until condition: () -> T?) -> T? {
    let deadline = Date().addingTimeInterval(timeout)
    repeat {
        if let value = condition() { return value }
        Thread.sleep(forTimeInterval: interval)
    } while Date() < deadline
    return nil
}

enum SyntheticInput {
    /// Called before the mouse is used, so a Pluginsert window kept on top doesn't catch the click.
    static var makeWay: ((_ hide: Bool) -> Void)?

    static func click(at point: CGPoint) {
        makeWay?(false)
        let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
        let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        down?.post(tap: .cghidEventTap)
        usleep(40_000)
        up?.post(tap: .cghidEventTap)
    }

    /// Moves the pointer (Pro Tools' pop-up menus only take a click on an item the pointer hovers).
    static func move(to point: CGPoint) {
        makeWay?(false)
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }

    static func doubleClick(at point: CGPoint) {
        makeWay?(false)
        for clickCount in [1, 2] {
            let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left)
            let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
            down?.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
            up?.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
            down?.post(tap: .cghidEventTap)
            usleep(30_000)
            up?.post(tap: .cghidEventTap)
            usleep(60_000)
        }
    }

    static func key(_ code: CGKeyCode, flags: CGEventFlags = []) {
        let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        down?.flags = flags
        up?.flags = flags
        down?.post(tap: .cghidEventTap)
        usleep(12_000)
        up?.post(tap: .cghidEventTap)
        usleep(12_000)
    }

    /// Types digits, "." , "/" and "-" as real key presses (Pro Tools' number boxes ignore
    /// typed characters that don't come from actual keys); anything else as text.
    static func typeKeys(_ text: String) {
        let codes: [Character: CGKeyCode] = ["0": 29, "1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22,
                                             "7": 26, "8": 28, "9": 25, ".": 47, "/": 44, "-": 27]
        for ch in text {
            if let code = codes[ch] { key(code) } else { type(String(ch)) }
        }
    }

    /// Types text into whatever has keyboard focus.
    static func type(_ text: String) {
        for scalar in text.utf16 {
            var unit = scalar
            let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true)
            let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false)
            down?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            up?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            // Without this a ⌘ used just before (⌘A) sticks to the typed letters and they're ignored.
            down?.flags = []
            up?.flags = []
            down?.post(tap: .cghidEventTap)
            up?.post(tap: .cghidEventTap)
            usleep(8_000)
        }
    }

    static func escape() {
        CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)?.post(tap: .cghidEventTap)
        CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false)?.post(tap: .cghidEventTap)
    }
}
