import KontextCore
import SwiftUI

/// Library picker at the top of the sidebar, with new / rename / delete.
struct LibrarySwitcher: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryDialogs.self) private var dialogs

    var body: some View {
        Menu {
            LibraryMenuItems()
        } label: {
            Text(model.current.info.name)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .help("Switch library. Search only covers the current library.")
    }
}

/// Shared between the sidebar switcher and the Library menu in the menu bar.
struct LibraryMenuItems: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryDialogs.self) private var dialogs

    var body: some View {
        ForEach(Array(model.libraries.enumerated()), id: \.element.id) { index, lib in
            let button = Button {
                model.switchTo(lib.id)
            } label: {
                if lib.id == model.current.info.id {
                    Label(lib.name, systemImage: "checkmark")
                } else {
                    Text(lib.name)
                }
            }
            if index < 9 {
                button.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            } else {
                button
            }
        }
        Divider()
        Button("New Library…") { dialogs.newName = ""; dialogs.showNew = true }
        Button("Rename “\(model.current.info.name)”…") {
            dialogs.renameText = model.current.info.name
            dialogs.showRename = true
        }
        Button("Delete “\(model.current.info.name)”…") { dialogs.showDelete = true }
            .disabled(model.libraries.count < 2)
        Divider()
        Button("Network Sharing…") { dialogs.showSharing = true }
    }
}

/// State for the library dialogs, shared by the sidebar and the menu bar commands.
@MainActor
@Observable
final class LibraryDialogs {
    var showNew = false
    var newName = ""
    var showRename = false
    var renameText = ""
    var showDelete = false
    var showSharing = false
}

/// Attaches the new / rename / delete dialogs to the window.
struct LibraryDialogsModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(LibraryDialogs.self) private var dialogs

    func body(content: Content) -> some View {
        @Bindable var dialogs = dialogs
        content
            .sheet(isPresented: $dialogs.showSharing) { NetworkSharingView() }
            .alert("New Library", isPresented: $dialogs.showNew) {
                TextField("Name, e.g. Research Papers", text: $dialogs.newName)
                Button("Create") { model.createLibrary(named: dialogs.newName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Each library has its own index, watched folders and settings. Search covers one library at a time.")
            }
            .alert("Rename Library", isPresented: $dialogs.showRename) {
                TextField("Name", text: $dialogs.renameText)
                Button("Rename") { model.renameLibrary(model.current.info.id, to: dialogs.renameText) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete the library “\(model.current.info.name)”?",
                                isPresented: $dialogs.showDelete, titleVisibility: .visible) {
                Button("Delete Library", role: .destructive) { model.deleteLibrary(model.current.info.id) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Its index and settings are deleted and can't be restored. Your files are not touched, but they would need to be indexed again.")
            }
    }
}
