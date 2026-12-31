import AppKit
import SwiftUI

/// The find field: arrows, Return and Esc go to the pads below it.
struct FindField: NSViewRepresentable {
    @Binding var text: String
    /// Puts the cursor here each time it goes up.
    let focus: Int
    let prompt: String
    /// Whether there are results for the arrow keys.
    let choosing: () -> Bool
    let move: (Int) -> Void
    let insert: () -> Void
    let escape: () -> Void

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 15)
        field.textColor = NSColor(Look.text)
        field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [
            .foregroundColor: NSColor(Look.dim), .font: NSFont.systemFont(ofSize: 15)])
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setAccessibilityLabel("Find plug-in")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.focus != focus {
            context.coordinator.focus = focus
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
                field.currentEditor()?.selectAll(nil)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FindField
        var focus: Int

        init(_ parent: FindField) { self.parent = parent; focus = parent.focus }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)): parent.insert()
            case #selector(NSResponder.cancelOperation(_:)): parent.escape()
            case #selector(NSResponder.moveDown(_:)) where parent.choosing(): parent.move(AppConfig.columns)
            case #selector(NSResponder.moveUp(_:)) where parent.choosing(): parent.move(-AppConfig.columns)
            case #selector(NSResponder.moveRight(_:)) where parent.choosing(): parent.move(1)
            case #selector(NSResponder.moveLeft(_:)) where parent.choosing(): parent.move(-1)
            default: return false
            }
            return true
        }
    }
}
