import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare binary (`swift run`) rather than the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct PluginsertApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("Pluginsert") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 880, minHeight: 540)
        }
        .defaultSize(width: 1120, height: 760)
        .commands {
            // One window is enough: no File › New Pluginsert Window.
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Find Plug-in") { state.bringForward() }
                    .keyboardShortcut("f", modifiers: .command)
            }
            CommandGroup(before: .windowArrangement) {
                Toggle("Keep on Top", isOn: $state.keepOnTop)
            }
            CommandMenu("Transport") {
                Button("Show Transport Panel") { SidecarPanelController.shared.show(state: state) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Arrange on iPad (Sidecar)") {
                    state.log(.info, SidecarPanelController.shared.arrangeOnIPad(state: state))
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            CommandMenu("Tools") {
                Button("New Stereo Aux from Selected Tracks") { state.askForAuxName() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Divider()
                Button("Save This Page…") { state.savePage(state.page) }.disabled(state.shown != .page)
                Button("Load Page…") { state.loadPage(into: state.page) }.disabled(state.shown != .page)
                Button("Clear This Page…") { state.clearPage(state.page) }.disabled(state.shown != .page)
                Button("Clear All Pages…") { state.clearAllPages() }
                Button("Edit All Pads…") { state.editingAllPads = true }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Scan Plug-ins…") { state.scanPlugins() }
                Divider()
                Button("Scan Sends…") { state.createSendsPage(showProblems: true) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Sends Colour…") { state.choosingSendColour = true }.disabled(state.config.sendsPage == nil)
                Button("Add Selected Aux Tracks to SENDS Page") { state.addSelectedAuxToSends() }
                Button("Save SENDS Page to Session Folder…") { state.saveSendsPage() }
                Button("Load SENDS Page…") { state.loadSendsPage() }
                Button("Clear All Send Pads…") { state.clearAllSendPads() }
                Divider()
                Picker("Colours", selection: $state.config.purpleLook) {
                    Text("Turquoise").tag(false)
                    Text("Pro Tools Purple").tag(true)
                }
                Toggle("Close Plug-in Window After Insert", isOn: $state.config.closePluginWindow)
                Toggle("Prefer UAD Native (UADx) Plug-ins", isOn: $state.config.preferUADNative)
                Divider()
                Button("Restart Pluginsert") { state.restart() }
                Button("Save Diagnostics for Support") { state.saveFullDiagnostics() }
            }
        }
    }
}
