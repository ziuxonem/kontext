import KontextCore
import SwiftUI

/// Duplicate finder for the current library. Clicking a file shows it in the main window,
/// so copies can be compared before deciding which to keep.
struct DuplicatesView: View {
    @Environment(AppModel.self) private var model
    @State private var groups: [DuplicateGroup] = []
    @State private var scanning = false
    @State private var scannedAt: Date?
    @State private var selected: Int64?
    @State private var pendingKeep: (keep: DuplicateFile, trash: [DuplicateFile])?
    @State private var showIdentical = true
    @State private var showSameText = true

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List(selection: $selected) {
                ForEach(visibleGroups) { group in
                    Section {
                        ForEach(group.files) { file in
                            DuplicateRow(file: file, group: group) { keep in
                                pendingKeep = (keep, group.files.filter { $0.id != keep.id })
                            } onTrash: { trash([$0]) }
                            .tag(file.document.id)
                        }
                    } header: {
                        GroupHeader(group: group)
                    }
                }
            }
            .onChange(of: selected) { _, id in
                if let id, let file = groups.lazy.flatMap(\.files).first(where: { $0.document.id == id }) {
                    model.selection = Selection(document: file.document, pageNumber: 0)
                }
            }
            // Double-click or Return: open in default app. ⌫ or ⌦: move to Trash.
            .contextMenu(forSelectionType: Int64.self) { ids in
                if let f = ids.first.flatMap(file(id:)),
                   let group = visibleGroups.first(where: { $0.files.contains(f) }) {
                    Button("Keep Only This One…") { pendingKeep = (f, group.files.filter { $0.id != f.id }) }
                    Divider()
                    Button("Open in Default App") { model.open(f.document) }
                    Button("Show in Finder") { model.revealInFinder(f.document.url) }
                    Divider()
                    Button("Move to Trash", role: .destructive) { trash([f]) }
                }
            } primaryAction: { ids in
                ids.compactMap(file(id:)).forEach { model.open($0.document) }
            }
            .onKeyPress(.return) {
                guard let f = selected.flatMap(file(id:)) else { return .ignored }
                model.open(f.document)
                return .handled
            }
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                guard let f = selected.flatMap(file(id:)) else { return .ignored }
                trash([f])
                return .handled
            }
            // Files put back with Undo: look again.
            .onChange(of: model.documents.count) { old, new in
                if new > old { Task { await scan() } }
            }
            .overlay {
                if scanning {
                    ProgressView("Looking for duplicates…")
                } else if scannedAt != nil && visibleGroups.isEmpty {
                    ContentUnavailableView("No duplicates", systemImage: "checkmark.circle",
                                           description: Text("Nothing in “\(model.current.info.name)” is duplicated."))
                }
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .navigationTitle("Duplicates in \(model.current.info.name)")
        .task(id: model.current.info.id) { await scan() }
        .confirmationDialog(confirmTitle, isPresented: Binding(
            get: { pendingKeep != nil }, set: { if !$0 { pendingKeep = nil } }), titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                if let p = pendingKeep { trash(p.trash) }
                pendingKeep = nil
            }
            Button("Cancel", role: .cancel) { pendingKeep = nil }
        } message: {
            if let p = pendingKeep {
                Text((p.trash.map { "• " + abbreviated($0.document.path) } + ["", "Keeping " + abbreviated(p.keep.document.path)])
                    .joined(separator: "\n"))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summary).font(.headline)
                Text("Identical = same bytes. Same text = different files with the same words, e.g. a re-saved PDF.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("Identical", isOn: $showIdentical).toggleStyle(.checkbox)
            Toggle("Same text", isOn: $showSameText).toggleStyle(.checkbox)
            Button { Task { await scan() } } label: { Label("Rescan", systemImage: "arrow.clockwise") }
                .disabled(scanning)
        }
        .padding(12)
    }

    private var visibleGroups: [DuplicateGroup] {
        groups.filter { $0.kind == .identical ? showIdentical : showSameText }
    }

    private var summary: String {
        guard scannedAt != nil else { return "Scanning…" }
        let g = visibleGroups
        let copies = g.reduce(0) { $0 + $1.files.count - 1 }
        let bytes = ByteCountFormatter.string(fromByteCount: g.reduce(0) { $0 + $1.reclaimable }, countStyle: .file)
        return "\(g.count) groups · \(copies) extra copies · \(bytes) reclaimable"
    }

    private var confirmTitle: String {
        let n = pendingKeep?.trash.count ?? 0
        return "Move \(n) other cop\(n == 1 ? "y" : "ies") to the Trash?"
    }

    private func scan() async {
        scanning = true
        let db = model.database
        let result = await Task.detached(priority: .userInitiated) { (try? db.findDuplicates()) ?? [] }.value
        groups = result
        scannedAt = Date()
        scanning = false
    }

    private func file(id: Int64) -> DuplicateFile? {
        visibleGroups.lazy.flatMap(\.files).first { $0.document.id == id }
    }

    /// Moves files to the Trash (recoverable in Finder, or Undo in the main window) and drops
    /// them from the library and the list, then highlights the next file.
    private func trash(_ files: [DuplicateFile]) {
        let order = visibleGroups.flatMap(\.files).map(\.document.id)
        let index = selected.flatMap { order.firstIndex(of: $0) } ?? 0
        model.trash(files.map(\.document))
        let gone = Set(files.map(\.document.id)).filter { id in
            !model.documents.contains { $0.id == id }   // only those actually removed
        }
        groups = groups.compactMap { $0.removing(gone) }
        let after = visibleGroups.flatMap(\.files).map(\.document.id)
        if let id = selected, gone.contains(id) {
            selected = after.isEmpty ? nil : after[min(index, after.count - 1)]
        }
    }

    private func abbreviated(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }
}

private struct GroupHeader: View {
    let group: DuplicateGroup

    var body: some View {
        HStack {
            Label(group.kind == .identical ? "Identical files" : "Same text",
                  systemImage: group.kind == .identical ? "doc.on.doc.fill" : "text.badge.checkmark")
            Text("· \(group.files.count) files").foregroundStyle(.secondary)
            Spacer()
            if group.reclaimable > 0 {
                Text(ByteCountFormatter.string(fromByteCount: group.reclaimable, countStyle: .file) + " reclaimable")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct DuplicateRow: View {
    @Environment(AppModel.self) private var model
    let file: DuplicateFile
    let group: DuplicateGroup
    let onKeep: (DuplicateFile) -> Void
    let onTrash: (DuplicateFile) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: file.document.kind.symbol).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(file.document.url.lastPathComponent).lineLimit(1)
                Text((file.document.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)).monospacedDigit()
                if let m = file.modified {
                    Text(m.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Menu {
                Button("Keep Only This One…") { onKeep(file) }
                Divider()
                Button("Open in Default App") { model.open(file.document) }
                Button("Show in Finder") { model.revealInFinder(file.document.url) }
                Divider()
                Button("Move to Trash", role: .destructive) { onTrash(file) }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.vertical, 2)
    }
}
