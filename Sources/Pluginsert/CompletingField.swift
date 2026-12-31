import AppKit
import SwiftUI

/// A text field that completes what is typed; the added letters are selected, so typing on replaces them.
struct CompletingField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String
    /// Called with what the user typed. Returns the letters to add, if any. `adding` is false after deleting.
    let typed: (_ text: String, _ adding: Bool) -> String?
    /// Arrow keys: 1 is down, -1 up. Returns the whole new text.
    let move: (Int) -> String?

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.bezelStyle = .roundedBezel
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Name")
        DispatchQueue.main.async { field.window?.makeFirstResponder(field) }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = prompt
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: CompletingField
        private var before = ""

        init(_ parent: CompletingField) { self.parent = parent; before = parent.text }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField, let editor = field.currentEditor() as? NSTextView else { return }
            let text = field.stringValue
            // Letters of an unfinished character (Hebrew, accents…) are left alone.
            guard !editor.hasMarkedText() else { return }
            let atEnd = editor.selectedRange().location == (text as NSString).length
            let adding = atEnd && text.count > commonStart(before, text)
            before = text
            if let rest = parent.typed(text, adding), adding, !rest.isEmpty {
                editor.string = text + rest
                editor.setSelectedRange(NSRange(location: (text as NSString).length, length: (rest as NSString).length))
                parent.text = text + rest
            } else {
                parent.text = text
            }
        }

        private func commonStart(_ a: String, _ b: String) -> Int { zip(a, b).prefix { $0 == $1 }.count }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            let step = command == #selector(NSResponder.moveDown(_:)) ? 1 : command == #selector(NSResponder.moveUp(_:)) ? -1 : 0
            guard step != 0, let text = parent.move(step) else { return false }
            textView.string = text
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
            before = text
            parent.text = text
            return true
        }
    }
}
