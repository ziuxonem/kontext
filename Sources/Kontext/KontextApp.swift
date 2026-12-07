import AppKit
import SwiftUI

@main
struct KontextApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()
    @State private var dialogs = LibraryDialogs()
    @AppStorage("showSidebar") private var showSidebar = true

    var body: some Scene {
        Window("Kontext", id: "main") {
            ContentView()
                .environment(model)
                .environment(dialogs)
                .frame(minWidth: 900, minHeight: 600)
                .navigationTitle(model.current.info.name)
        }
        .windowStyle(.hiddenTitleBar)
        Window("Duplicates", id: "duplicates") {
            DuplicatesView()
                .environment(model)
        }
        .defaultSize(width: 720, height: 560)
        .commands {
            CommandGroup(replacing: .sidebar) {
                Button(showSidebar ? "Hide Sidebar" : "Show Sidebar") { showSidebar.toggle() }
                    .keyboardShortcut("s", modifiers: [.control, .command])
            }
            CommandGroup(after: .newItem) {
                Button("Add Files…") { model.presentOpenPanel() }
                    .keyboardShortcut("o")
            }
            CommandMenu("Library") {
                LibraryMenuItems()
                    .environment(model)
                    .environment(dialogs)
                Divider()
                FindDuplicatesButton()
            }
        }
    }
}

/// Needed when launched via `swift run`: an executable without a bundle starts as a background app.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// Opens the duplicate finder for the current library.
struct FindDuplicatesButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Find Duplicates…") { openWindow(id: "duplicates") }
            .keyboardShortcut("d", modifiers: [.command, .shift])
    }
}
