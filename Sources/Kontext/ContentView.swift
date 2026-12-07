import KontextCore
import SwiftUI
import UniformTypeIdentifiers

/// Compact layout: no title bar or toolbar. A flat, edge-to-edge sidebar holds the
/// library switcher, buttons and search; the window's traffic lights sit in its top row.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    /// Sidebar width changes only when the user drags the divider; remembered between launches.
    @AppStorage("sidebarWidth") private var sidebarWidth: Double = 290
    /// Hidden with ⌃⌘S or the sidebar button; the viewer then reaches the left edge.
    @AppStorage("showSidebar") private var showSidebar = true

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            if showSidebar {
                Sidebar()
                    .frame(width: sidebarWidth)
                SidebarDivider(width: $sidebarWidth)
            }
            Group {
                if let selection = model.selection {
                    DocumentViewer(selection: selection, query: model.parsedQuery)
                        .id("\(selection.document.id)|\(selection.document.path)")
                } else {
                    ContentUnavailableView("No document selected", systemImage: "doc.text.magnifyingglass",
                                           description: Text("Add files with ⌘O or drop them here, then search with ⌘F."))
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(alignment: .topLeading) {
                if !showSidebar {
                    // Next to the traffic lights, where the sidebar header was.
                    Button { showSidebar = true } label: { Image(systemName: "sidebar.left") }
                        .buttonStyle(SidebarIconButtonStyle())
                        .focusable(false)
                        .help("Show Sidebar (⌃⌘S)")
                        .padding(.leading, 74)
                        .padding(.top, 4)
                }
            }
        }
        .ignoresSafeArea()
        .background(WindowConfigurator())
        .modifier(LibraryDialogsModifier())
        .task(id: model.query) {
            try? await Task.sleep(for: .milliseconds(120))   // debounce; cancelled on next keystroke
            guard !Task.isCancelled else { return }
            await model.runSearch()
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.prepareAdd(urls)
            return true
        }
        .sheet(item: $model.pendingAdd) { pending in
            AddFilesSheet(pending: pending)
        }
    }
}

// MARK: - Window chrome

/// Removes the title bar area entirely: transparent title bar, no title, no toolbar,
/// content drawn under the traffic lights.
private struct WindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ConfigView() }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? ConfigView)?.configure() }

    final class ConfigView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configure()
        }

        func configure() {
            guard let w = window else { return }
            w.titleVisibility = .hidden
            w.titlebarAppearsTransparent = true
            w.styleMask.insert(.fullSizeContentView)
            w.titlebarSeparatorStyle = .none
            if w.toolbar != nil { w.toolbar = nil }
            w.animationBehavior = .none
        }
    }
}

/// 1-pt divider with a wider invisible grab area; dragging is the only way the sidebar resizes.
private struct SidebarDivider: View {
    @Binding var width: Double
    @State private var startWidth: Double?

    var body: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let start = startWidth ?? width
                            if startWidth == nil { startWidth = width }
                            width = min(max(start + value.translation.width, 200), 520)
                        }
                        .onEnded { _ in startWidth = nil })
                    .onTapGesture(count: 2) { width = 290 }   // double-click: reset
            }
            .zIndex(1)
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            SidebarHeader()
            SearchField()
                .padding(.horizontal, 8)
                .padding(.bottom, 6)
            Divider()
            Group {
                if model.query.trimmingCharacters(in: .whitespaces).isEmpty {
                    LibraryTreeView()
                } else {
                    ResultsList()
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .environment(\.sidebarRowSize, .small)
            Divider()
            StatusBar()
        }
        .background(SidebarMaterial().ignoresSafeArea())
    }
}

/// Top row, level with the window's close/minimize/zoom buttons.
private struct SidebarHeader: View {
    @Environment(AppModel.self) private var model
    @AppStorage("showSidebar") private var showSidebar = true

    var body: some View {
        HStack(spacing: 2) {
            Color.clear.frame(width: 70)          // room for the traffic lights
            LibrarySwitcher()
            Spacer(minLength: 4)
            Group {
                SharingButton()
                DuplicatesToolbarButton()
                Button { model.presentOpenPanel() } label: {
                    Image(systemName: "plus")
                }
                .disabled(model.isIngesting || model.isScanning)
                .help("Add files or folders (⌘O)")
                Button { showSidebar = false } label: { Image(systemName: "sidebar.left") }
                    .help("Hide Sidebar (⌃⌘S)")
            }
            .focusable(false)   // the list keeps the keyboard
        }
        .buttonStyle(SidebarIconButtonStyle())
        .frame(height: 30)
        .padding(.trailing, 6)
        .background(WindowDragArea())   // drag the window from empty header space
    }
}

/// Lets the user drag the window from an otherwise empty area; double-click zooms.
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Small borderless icon button with a hover highlight.
struct SidebarIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyledIcon(configuration: configuration)
    }

    private struct StyledIcon: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(enabled ? Color.secondary : Color.secondary.opacity(0.4))
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.15 : hovering ? 0.08 : 0)))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// Compact search field. ⌘F focuses it, Esc clears it.
private struct SearchField: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11))
            TextField("Search \(model.current.info.name)", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($focused)
                .onExitCommand { model.query = "" }
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).font(.system(size: 11))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 6)
            .strokeBorder(focused ? Color.accentColor.opacity(0.6) : Color.clear, lineWidth: 1))
        .help("Search: \"phrase\", pre*, OR, -exclude, NEAR/5")
        .background {
            Button("") { focused = true }
                .keyboardShortcut("f")
                .opacity(0)
                .allowsHitTesting(false)
        }
    }
}

/// The standard flat sidebar background (behind-window vibrancy).
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .followsWindowActiveState
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - Library tree

/// Flat, indented outline. Single click selects (files open in the viewer, folders just
/// highlight); double-click or Return activates (folders expand/collapse, files open in
/// their default app); ← / → collapse and expand the selected folder.
private struct LibraryTreeView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.sidebarSelection) {
            ForEach(model.visibleRows, id: \.node.id) { row in
                NodeRow(node: row.node, depth: row.depth).tag(row.node.id)
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let node = model.node(id) {
                if let doc = node.document { FileActionMenu(document: doc) } else { FolderActionMenu(node: node) }
            }
        } primaryAction: { ids in
            ids.forEach(model.activate)
        }
        .onKeyPress(.rightArrow) { setExpanded(true) }
        .onKeyPress(.leftArrow) { setExpanded(false) }
        // Return: open file in default app / toggle folder. ⌫ or ⌦: move file to Trash.
        .onKeyPress(.return) {
            guard let id = model.sidebarSelection else { return .ignored }
            model.activate(id)
            return .handled
        }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in trashSelected() }
        .overlay {
            if model.tree.isEmpty {
                ContentUnavailableView("Library is empty", systemImage: "tray",
                                       description: Text("Add files or folders with ⌘O, or drop them here."))
            }
        }
    }

    /// Trashes the highlighted file and highlights the row that takes its place.
    private func trashSelected() -> KeyPress.Result {
        guard let id = model.sidebarSelection, let doc = model.node(id)?.document else { return .ignored }
        let rows = model.visibleRows
        let index = rows.firstIndex { $0.node.id == id } ?? 0
        model.trash(doc)
        let after = model.visibleRows
        model.sidebarSelection = after.isEmpty ? nil : after[min(index, after.count - 1)].node.id
        return .handled
    }

    private func setExpanded(_ on: Bool) -> KeyPress.Result {
        guard let id = model.sidebarSelection, let node = model.node(id), node.isFolder,
              model.expandedFolders.contains(id) != on else { return .ignored }
        model.toggleExpanded(id)
        return .handled
    }
}

private struct NodeRow: View {
    @Environment(AppModel.self) private var model
    let node: LibraryNode
    let depth: Int
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            if node.isFolder {
                Button { model.toggleExpanded(node.id) } label: {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Color.clear.frame(width: 14, height: 14)
            }
            Label(node.name, systemImage: icon)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if let date = node.document?.date {
                Text(date.formatted(.dateTime.day().month(.abbreviated).year(.twoDigits)))
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            }
            if node.isFolder {
                watchIndicator
                Text("\(node.fileCount)")
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, CGFloat(depth) * 14)
        .help([node.document?.subtitle, node.id].compactMap { $0 }.joined(separator: "\n"))
        .onHover { hovering = $0 }
    }

    private var isExpanded: Bool { model.expandedFolders.contains(node.id) }

    private var icon: String {
        if let doc = node.document { return doc.kind.symbol }
        return isExpanded ? "folder" : "folder.fill"
    }

    /// Filled eye: this folder is watched (click to stop). Faint eye on hover: click to watch.
    /// Small eye: covered by a watched parent folder.
    @ViewBuilder private var watchIndicator: some View {
        let watched = model.isWatched(node.id)
        let inherited = !watched && model.watchingAncestor(of: node.id) != nil
        if watched || hovering {
            Button { model.setWatched(node.id, !watched) } label: {
                Image(systemName: watched ? "eye.fill" : "eye")
                    .foregroundStyle(watched ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)
            .help(watched ? "Watching for changes. Click to stop." : "Watch this folder for changes")
        } else if inherited {
            Image(systemName: "eye")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .help("Watched through a parent folder")
        }
    }
}

// MARK: - Actions

struct FileActionMenu: View {
    @Environment(AppModel.self) private var model
    let document: Document

    var body: some View {
        Button("Open in Default App") { model.open(document) }
        Button("Show in Finder") { model.revealInFinder(document.url) }
        Divider()
        Button("Move To…") { model.move(document) }
        Button("Move to Trash", role: .destructive) { model.trash(document) }
        Divider()
        Button("Remove from Library") { model.remove(document) }
    }
}

private struct FolderActionMenu: View {
    @Environment(AppModel.self) private var model
    let node: LibraryNode

    var body: some View {
        Button(model.expandedFolders.contains(node.id) ? "Collapse" : "Expand") { model.toggleExpanded(node.id) }
        Button("Show in Finder") { model.revealInFinder(node.url) }
        Divider()
        Toggle("Watch Folder for Changes", isOn: Binding(
            get: { model.isWatched(node.id) },
            set: { model.setWatched(node.id, $0) }))
        Button("Rescan Folder…") { model.prepareAdd([node.url]) }
        Divider()
        Button("Remove \(node.fileCount) Files from Library") { model.removeFolder(node) }
    }
}

// MARK: - Search results

private struct ResultsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            ForEach(grouped, id: \.0.id) { doc, hits in
                Section {
                    ForEach(hits) { hit in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hitLabel(hit)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            Text(SnippetFormatter.attributed(hit.snippet)).font(.callout).lineLimit(3)
                        }
                        .tag(Selection(document: hit.document, pageNumber: hit.pageNumber))
                    }
                } header: {
                    Label(doc.title, systemImage: doc.kind.symbol)
                        .help(doc.path)
                }
            }
        }
        .contextMenu(forSelectionType: Selection.self) { items in
            if let doc = items.first?.document { FileActionMenu(document: doc) }
        } primaryAction: { items in
            // Double-click a hit: open the file in its default app.
            Set(items.map(\.document)).forEach(model.open)
        }
        .onKeyPress(.return) {
            guard let doc = model.selection?.document else { return .ignored }
            model.open(doc)
            return .handled
        }
        .onKeyPress(keys: [.delete, .deleteForward]) { _ in
            guard let doc = model.selection?.document else { return .ignored }
            model.trash(doc)
            return .handled
        }
        .overlay {
            if model.hits.isEmpty { ContentUnavailableView.search(text: model.query) }
        }
    }

    private func hitLabel(_ hit: SearchHit) -> String {
        guard hit.document.kind == .email else { return "Page \(hit.pageNumber + 1)" }
        let part = hit.pageNumber == 0 ? "Message" : "Attachment \(hit.pageNumber)"
        return [part, hit.document.subtitle].compactMap { $0 }.joined(separator: " · ")
    }

    /// Hits grouped by document, documents in order of their best hit.
    private var grouped: [(Document, [SearchHit])] {
        var order: [Document] = []
        var byDoc: [Int64: [SearchHit]] = [:]
        for hit in model.hits {
            if byDoc[hit.document.id] == nil { order.append(hit.document) }
            byDoc[hit.document.id, default: []].append(hit)
        }
        return order.map { ($0, byDoc[$0.id]!.sorted { $0.pageNumber < $1.pageNumber }) }
    }
}

private struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red).lineLimit(3).textSelection(.enabled)
            }
            if let batch = model.lastTrashed {
                HStack(spacing: 6) {
                    Image(systemName: "trash")
                    Text(batch.label).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("Undo") { model.undoTrash() }
                        .buttonStyle(.link)
                        .keyboardShortcut("z", modifiers: .command)
                        .help("Put back (⌘Z)")
                }
            }
            HStack {
                if model.isIngesting || model.isScanning { ProgressView().controlSize(.small) }
                Text(model.status).lineLimit(1)
                Spacer()
                if !model.watchedFolders.isEmpty {
                    // Lists every watched folder, including ones with no files in the library yet.
                    Menu {
                        ForEach(model.watchedFolders.sorted(), id: \.self) { path in
                            Menu((path as NSString).abbreviatingWithTildeInPath) {
                                Button("Show in Finder") { model.revealInFinder(URL(fileURLWithPath: path)) }
                                Button("Stop Watching") { model.setWatched(path, false) }
                            }
                        }
                    } label: {
                        Label("\(model.watchedFolders.count)", systemImage: "eye.fill")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Watched folders")
                }
                if let t = model.searchTime, !model.query.isEmpty {
                    Text("\(model.hits.count) hits · \(t.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 1))))")
                }
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
    }
}

enum SnippetFormatter {
    /// Turns FTS5 snippet markers into bold, tinted runs.
    static func attributed(_ snippet: String) -> AttributedString {
        var out = AttributedString()
        var inMatch = false
        for part in snippet.split(omittingEmptySubsequences: false,
                                  whereSeparator: { $0 == "\u{2}" || $0 == "\u{3}" }) {
            var run = AttributedString(part.replacingOccurrences(of: "\n", with: " "))
            if inMatch {
                run.font = .callout.bold()
                run.backgroundColor = .yellow.opacity(0.35)
            }
            out += run
            inMatch.toggle()
        }
        return out
    }
}

extension DocumentKind {
    var symbol: String {
        switch self {
        case .pdf: "doc.richtext"
        case .image: "photo"
        case .text: "doc.plaintext"
        case .email: "envelope"
        }
    }
}

private struct DuplicatesToolbarButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button { openWindow(id: "duplicates") } label: {
            Image(systemName: "doc.on.doc")
        }
        .help("Find duplicate files in this library (⇧⌘D)")
    }
}
