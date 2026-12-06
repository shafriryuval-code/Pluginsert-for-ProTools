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
                .frame(minWidth: 820, minHeight: 640)
        }
        .commands {
            CommandMenu("Transport") {
                Button("Show Transport Panel") { SidecarPanelController.shared.show(state: state) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Arrange on iPad (Sidecar)") {
                    state.log(.info, SidecarPanelController.shared.arrangeOnIPad(state: state))
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            }
            CommandMenu("Tools") {
                Button("Refresh Tracks") { state.refreshTracks() }
                    .keyboardShortcut("r", modifiers: [.command])
                Button("New Stereo Aux from Selected Tracks") { state.askForAuxName() }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("Make Sends Page from Aux Tracks") { state.createSendsPage() }
                Button("Add Selected Aux Tracks to SENDS Page") { state.addSelectedAuxToSends() }
                Button("Save SENDS Page to Session Folder…") { state.saveSendsPage() }
                Button("Load SENDS Page…") { state.loadSendsPage() }
                Divider()
                Button("Edit All Pads…") { state.editingAllPads = true }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Button("Clear All Send Pads…") { state.clearAllSendPads() }
                Button("Clear This Page…") { state.clearPage(state.page) }
                Toggle("Close Plug-in Window After Insert", isOn: $state.config.closePluginWindow)
                Toggle("Prefer UAD Native (UADx) Plug-ins", isOn: $state.config.preferUADNative)
                Divider()
                Button("Restart Pluginsert") { state.restart() }
                Button("Reveal Settings File") { state.revealConfig() }
                Button("Save Diagnostics for Support") { state.saveFullDiagnostics() }
                Button("Show Diagnostics Folder") { state.revealDiagnostics() }
                Button("Dump Pro Tools UI Tree") { state.dumpAXTree() }
                Button("Probe Insert Menu") { state.probeInsertMenu() }
                Button("Probe Send Menu") { state.probeSendMenu() }
            }
        }
    }
}
