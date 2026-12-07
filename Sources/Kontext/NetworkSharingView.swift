import AppKit
import KontextCore
import SwiftUI

/// Settings for searching libraries from other devices (iPhone, iPad, other computers)
/// on the same network, through a web browser.
struct NetworkSharingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var portText = ""
    @State private var copied: String?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Network Sharing").font(.title3.bold())
                Spacer()
                Toggle("", isOn: $model.sharing.enabled).toggleStyle(.switch).labelsHidden()
            }
            Text("Search the selected libraries and open their files from Safari on your iPhone or iPad, or any browser on the same Wi-Fi. Read-only: nothing can be changed or deleted from there.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            GroupBox("Shared libraries") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.libraries) { lib in
                        Toggle(lib.name, isOn: Binding(
                            get: { model.sharing.libraryIDs.contains(lib.id) },
                            set: { on in
                                if on { model.sharing.libraryIDs.insert(lib.id) } else { model.sharing.libraryIDs.remove(lib.id) }
                            }))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            GroupBox("Access") {
                VStack(alignment: .leading, spacing: 8) {
                    status
                    ForEach(model.sharingURLs, id: \.self) { url in
                        HStack {
                            Text(url).font(.body.monospaced()).textSelection(.enabled)
                            Spacer()
                            Button(copied == url ? "Copied" : "Copy Link with Code") {
                                copy("\(url)/?key=\(model.sharing.accessKey)", tag: url)
                            }
                            .controlSize(.small)
                            .help("A link that signs in directly, e.g. to send to your own phone")
                        }
                    }
                    HStack {
                        Text("Access code")
                        Text(model.sharing.accessKey)
                            .font(.title3.monospaced().weight(.semibold))
                            .textSelection(.enabled)
                        Spacer()
                        Button("New Code") { model.sharing.accessKey = LANServer.makeAccessKey() }
                            .controlSize(.small)
                            .help("Devices that signed in with the old code have to enter the new one")
                    }
                    HStack {
                        Text("Port")
                        TextField("8765", text: $portText)
                            .frame(width: 70)
                            .onSubmit(applyPort)
                        Button("Apply", action: applyPort).controlSize(.small)
                            .disabled(UInt16(portText) == nil || UInt16(portText) == model.sharing.port)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            Text("On the iPhone: open the address in Safari, enter the code once, then Share → Add to Home Screen. Anyone on this network who has the code can read the shared libraries, and the connection is not encrypted, so use it on trusted networks.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            portText = String(model.sharing.port)
            // First time: offer the current library.
            if model.sharing.libraryIDs.isEmpty { model.sharing.libraryIDs = [model.current.info.id] }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.serverState {
        case .off:
            Label("Off", systemImage: "circle").foregroundStyle(.secondary)
        case .starting:
            Label("Starting…", systemImage: "circle.dotted").foregroundStyle(.secondary)
        case .running:
            if model.sharing.libraryIDs.isEmpty {
                Label("Running, but no library is selected", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            } else if model.sharingURLs.isEmpty {
                Label("Running, but this Mac has no network address", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            } else {
                Label("Running. Open on another device:", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            }
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon.fill").foregroundStyle(.red)
        }
    }

    private func applyPort() {
        guard let p = UInt16(portText), p >= 1024 else { portText = String(model.sharing.port); return }
        model.sharing.port = p
    }

    private func copy(_ text: String, tag: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = tag
    }
}

/// Sidebar header button; tinted while sharing is on.
struct SharingButton: View {
    @Environment(AppModel.self) private var model
    @Environment(LibraryDialogs.self) private var dialogs

    var body: some View {
        Button { dialogs.showSharing = true } label: {
            Image(systemName: "dot.radiowaves.left.and.right")
                .foregroundStyle(isRunning ? Color.accentColor : Color.secondary)
        }
        .help(isRunning ? "Shared on the local network" : "Network Sharing…")
    }

    private var isRunning: Bool {
        if case .running = model.serverState { return true }
        return false
    }
}
