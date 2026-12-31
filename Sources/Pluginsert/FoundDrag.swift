import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Dragging a search result: the pads come back while it's dragged, so it can be dropped on one.
extension AppState {
    struct FoundDrag {
        let pad: PluginSlot
        let start: NSPoint
        let showing: Showing
        let page: Int
    }

    func startFoundDrag(_ pad: PluginSlot) {
        let drag = FoundDrag(pad: pad, start: NSEvent.mouseLocation, showing: showing, page: page)
        DispatchQueue.main.async {
            self.foundDrag = drag
            // SwiftUI doesn't say when a drag ends, so the mouse button tells.
            let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
                guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
                timer.invalidate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.cancelFoundDrag() }   // the drop comes first
            }
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    /// Not dropped on a pad: back to the search results.
    private func cancelFoundDrag() {
        guard let drag = foundDrag else { return }
        foundDrag = nil
        if page != drag.page, config.pages.indices.contains(drag.page) { page = drag.page }
        showing = drag.showing
    }

    /// `index` nil: the end of the type, or the page's first empty spot.
    func dropFound(on target: Showing, page: Int, at index: Int?) -> Bool {
        guard let drag = foundDrag else { return false }
        // A click with a small slip of the mouse isn't a drag.
        let end = NSEvent.mouseLocation
        guard hypot(end.x - drag.start.x, end.y - drag.start.y) > 12 else { return false }
        DispatchQueue.main.async {
            self.foundDrag = nil
            guard self.place(drag.pad, on: target, page: page, at: index) else { return }
            self.findText = ""
            if case .type(let type) = target { self.showing = .type(self.dropType(type, drag.pad)) } else { self.showPage(page) }
        }
        return true
    }

    /// Before the first pad there is no type to drop on: the plug-in's own.
    private func dropType(_ type: String, _ pad: PluginSlot) -> String {
        type.isEmpty ? QuickFind.type(of: pad, known: QuickFind.byKey(knownPlugins)) : type
    }

    /// Also the iPad's drop.
    @discardableResult
    func place(_ pad: PluginSlot, on target: Showing, page: Int, at index: Int?) -> Bool {
        let known = QuickFind.byKey(knownPlugins)
        var updated = config   // changed in one go, so it's saved once
        let result: AppConfig.DropResult, name: String
        if case .type(let shown) = target {
            let type = dropType(shown, pad)
            name = type
            result = updated.dropPad(pad, inType: type, at: index, known: known)
        } else {
            guard config.pages.indices.contains(page) else { return false }
            name = pageName(page)
            result = updated.dropPad(pad, onPage: page, at: index, known: known)
        }
        switch result {
        case .placed:
            if updated.pages != config.pages { config = updated }
            log(.success, "Put \(pad.name) on \(name)")
            return true
        case .full: log(.warning, "\(name) is full (\(AppConfig.padsPerPage) pads)")
        case .sendInType: log(.warning, "\(pad.name) is a send, so it can't go with the \(name) plug-ins")
        case .onOwnPage(let own): log(.info, "\(pad.name) is on your page \(pageName(own)) — move it there")
        }
        return false
    }
}

/// A type button or page tab while a search result is dragged: waiting on it opens it, letting go adds the plug-in.
struct FoundDropTarget: ViewModifier {
    @EnvironmentObject var state: AppState
    let open: () -> Void
    let drop: () -> Bool
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .onDrop(of: [UTType.plainText], isTargeted: $over) { _ in drop() }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(slotAccent, lineWidth: 2)
                .opacity(over && state.foundDrag != nil ? 1 : 0).allowsHitTesting(false))
            .onChange(of: over) { now in
                guard now else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { if over, state.foundDrag != nil { open() } }
            }
    }
}
