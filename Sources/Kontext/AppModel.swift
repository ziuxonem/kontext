import AppKit
import KontextCore
import Observation

/// What the detail pane shows: a document, opened at a page.
struct Selection: Hashable {
    let document: Document
    let pageNumber: Int
}

/// Files found in what the user added, waiting for them to choose types and a size limit.
struct PendingAdd: Identifiable {
    let id = UUID()
    let files: [ScannedFile]
    let summaries: [ExtensionSummary]
}

@MainActor
@Observable
final class AppModel {
    // MARK: Libraries
    let store: LibraryStore
    /// The library shown in the window; search is limited to it.
    private(set) var current: LibrarySession
    /// Open libraries: the current one, plus any that watch folders in the background.
    @ObservationIgnored private var sessions: [String: LibrarySession] = [:]
    private(set) var libraries: [LibraryInfo] = []

    var database: Database { current.database }
    private var pipeline: IngestPipeline { current.pipeline }

    var documents: [Document] = []
    private(set) var tree: [LibraryNode] = []
    private var nodesByID: [String: LibraryNode] = [:]
    var expandedFolders: Set<String> = [] { didSet { saveExpanded() } }

    /// Highlighted row in the library sidebar (a file or folder path).
    /// Clicking a file opens it in the viewer; clicking a folder only highlights it.
    var sidebarSelection: String? {
        didSet {
            if let id = sidebarSelection, let doc = nodesByID[id]?.document,
               selection?.document.id != doc.id {
                selection = Selection(document: doc, pageNumber: 0)
            }
        }
    }

    /// Watched folder paths of the current library.
    var watchedFolders: Set<String> { current.watchedFolders }
    var hits: [SearchHit] = []
    var query = "" { didSet { parsedQuery = QueryParser.parse(query) } }
    private(set) var parsedQuery = QueryParser.parse("")
    var selection: Selection?
    var status = ""
    var searchTime: Duration?
    var isIngesting = false
    var isScanning = false
    var errorMessage: String?
    var pendingAdd: PendingAdd?

    /// Last choice in the add sheet, per library.
    var ingestOptions: IngestOptions {
        get { current.ingestOptions }
        set { current.ingestOptions = newValue }
    }

    init() {
        do {
            store = try LibraryStore()
            let lastID = UserDefaults.standard.string(forKey: "currentLibrary")
            let info = lastID.flatMap(store.library(id:)) ?? store.libraries[0]
            current = LibrarySession(info: info, database: try store.open(info))
        } catch {
            fatalError("Cannot open library: \(error)")
        }
        libraries = store.libraries
        sessions[current.info.id] = current
        current.onSynced = { [weak self] in self?.handleSync($0, $1) }
        current.start()
        // Other libraries that watch folders keep doing so in the background.
        for info in store.libraries where info.id != current.info.id {
            let probe = UserDefaults.standard.stringArray(forKey: "watchedFolders.\(info.id)") ?? []
            if !probe.isEmpty { _ = try? openSession(info) }
        }
        expandedFolders = Set(current.stringArray("expandedFolders"))
        reloadDocuments()
        applySharing()
    }

    // MARK: - Libraries

    private func openSession(_ info: LibraryInfo) throws -> LibrarySession {
        if let s = sessions[info.id] { return s }
        let s = LibrarySession(info: info, database: try store.open(info))
        s.onSynced = { [weak self] in self?.handleSync($0, $1) }
        sessions[info.id] = s
        s.start()
        return s
    }

    func switchTo(_ id: String) {
        guard id != current.info.id, let info = store.library(id: id) else { return }
        do {
            let next = try openSession(info)
            let previous = current
            current = next
            UserDefaults.standard.set(id, forKey: "currentLibrary")
            // Close the previous library unless it is watching folders.
            if previous.watchedFolders.isEmpty && !sharing.libraryIDs.contains(previous.info.id) {
                previous.stop()
                sessions[previous.info.id] = nil
            }
            selection = nil
            sidebarSelection = nil
            hits = []
            searchTime = nil
            errorMessage = nil
            expandedFolders = Set(current.stringArray("expandedFolders"))
            reloadDocuments()
            Task { await runSearch() }
        } catch {
            errorMessage = "Cannot open library “\(info.name)”: \(error.localizedDescription)"
        }
    }

    func createLibrary(named name: String) {
        do {
            let info = try store.create(name: name)
            libraries = store.libraries
            switchTo(info.id)
        } catch {
            errorMessage = "Cannot create library: \(error.localizedDescription)"
        }
    }

    func renameLibrary(_ id: String, to name: String) {
        do {
            try store.rename(id: id, to: name)
            libraries = store.libraries
            applySharing()
        } catch {
            errorMessage = "Cannot rename library: \(error.localizedDescription)"
        }
    }

    /// Deletes the library's index and settings. The documents themselves are not touched.
    func deleteLibrary(_ id: String) {
        guard libraries.count > 1 else { return }
        if id == current.info.id, let other = libraries.first(where: { $0.id != id }) { switchTo(other.id) }
        if let s = sessions.removeValue(forKey: id) {
            s.stop()
            s.forgetSettings()
        }
        do {
            try store.delete(id: id)
            libraries = store.libraries
        } catch {
            errorMessage = "Cannot delete library: \(error.localizedDescription)"
        }
        if sharing.libraryIDs.contains(id) { sharing.libraryIDs.remove(id) }
    }

    // MARK: - Network sharing

    /// Saved sharing choices. Off by default; the access code is created on first use.
    struct SharingSettings: Codable, Equatable {
        var enabled = false
        var port: UInt16 = 8765
        var libraryIDs: Set<String> = []
        var accessKey = LANServer.makeAccessKey()
    }

    enum ServerState: Equatable {
        case off, starting, running(port: UInt16), failed(String)
    }

    var sharing: SharingSettings = AppModel.loadSharing() {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(sharing), forKey: "sharing")
            applySharing()
        }
    }
    private(set) var serverState: ServerState = .off
    @ObservationIgnored private var server: LANServer?
    @ObservationIgnored private let sharedRegistry = SharedRegistry()

    private static func loadSharing() -> SharingSettings {
        UserDefaults.standard.data(forKey: "sharing")
            .flatMap { try? JSONDecoder().decode(SharingSettings.self, from: $0) } ?? SharingSettings()
    }

    /// Brings the server in line with the settings: opens shared libraries, (re)starts or stops it.
    func applySharing() {
        let shared = libraries.filter { sharing.libraryIDs.contains($0.id) }
        sharedRegistry.set(shared.compactMap { info in
            (try? openSession(info)).map { SharedLibrary(id: info.id, name: info.name, database: $0.database) }
        })
        guard sharing.enabled else {
            server?.stop()
            server = nil
            serverState = .off
            return
        }
        // Restart only when the port or code changed (or it isn't running).
        if let server, server.accessKey == sharing.accessKey, case .running(let p) = serverState, p == sharing.port {
            return
        }
        server?.stop()
        let registry = sharedRegistry
        let s = LANServer(port: sharing.port, accessKey: sharing.accessKey) { registry.get() }
        server = s
        serverState = .starting
        Task {
            do {
                let port = try await s.start()
                if server === s { serverState = .running(port: port) }
            } catch {
                if server === s {
                    serverState = .failed("Port \(sharing.port) is unavailable (\(error.localizedDescription))")
                    server = nil
                }
            }
        }
    }

    /// Addresses other devices can open, e.g. "http://192.168.1.20:8765".
    var sharingURLs: [String] {
        guard case .running(let port) = serverState else { return [] }
        return LANServer.localAddresses().map { "http://\($0):\(port)" }
    }

    /// A watched folder changed something in some library.
    private func handleSync(_ session: LibrarySession, _ result: IngestPipeline.SyncResult) {
        let indexed = result.outcomes.filter { if case .indexed = $0 { true } else { false } }.count
        var parts: [String] = []
        if indexed > 0 { parts.append("\(indexed) indexed") }
        if result.removed > 0 { parts.append("\(result.removed) removed") }
        if session === current {
            reloadDocuments()
            Task { await runSearch() }
            status = "Watched folders updated: " + parts.joined(separator: ", ")
        } else {
            status = "\(session.info.name): " + parts.joined(separator: ", ")
        }
    }

    func reloadDocuments() {
        documents = (try? database.allDocuments()) ?? []
        tree = LibraryTree.build(documents)
        nodesByID = [:]
        func index(_ nodes: [LibraryNode]) {
            for n in nodes { nodesByID[n.id] = n; index(n.children) }
        }
        index(tree)
        // Open new top-level folders by default.
        let known = current.stringArray("seenRoots")
        let newRoots = tree.filter(\.isFolder).map(\.id).filter { !known.contains($0) }
        if !newRoots.isEmpty {
            expandedFolders.formUnion(newRoots)
            current.setStringArray(known + newRoots, "seenRoots")
        }
        if let s = try? database.stats() {
            status = "\(s.documents) documents · \(s.pages) pages · \(s.words) words"
        }
        // Keep the open document in sync if its path changed or it was removed.
        if let sel = selection {
            if let doc = documents.first(where: { $0.id == sel.document.id }) {
                if doc != sel.document { selection = Selection(document: doc, pageNumber: sel.pageNumber) }
            } else {
                selection = nil
            }
        }
    }

    // MARK: - Sidebar

    func node(_ id: String) -> LibraryNode? { nodesByID[id] }

    /// Rows currently visible in the sidebar: depth-first, skipping collapsed folders.
    var visibleRows: [(node: LibraryNode, depth: Int)] {
        var rows: [(LibraryNode, Int)] = []
        func walk(_ nodes: [LibraryNode], _ depth: Int) {
            for n in nodes {
                rows.append((n, depth))
                if n.isFolder, expandedFolders.contains(n.id) { walk(n.children, depth + 1) }
            }
        }
        walk(tree, 0)
        return rows
    }

    func toggleExpanded(_ id: String) {
        if expandedFolders.contains(id) { expandedFolders.remove(id) } else { expandedFolders.insert(id) }
    }

    /// Double-click / Return: folders expand or collapse, files open in their default app.
    func activate(_ id: String) {
        guard let node = nodesByID[id] else { return }
        if let doc = node.document { open(doc) } else { toggleExpanded(id) }
    }

    // MARK: - Folder watching (current library)

    func isWatched(_ path: String) -> Bool { current.isWatched(path) }
    func watchingAncestor(of path: String) -> String? { current.watchingAncestor(of: path) }
    func setWatched(_ path: String, _ on: Bool) { current.setWatched(path, on) }

    // MARK: - Search

    /// Runs off the main actor; the caller cancels the previous call (see `.task(id:)`).
    func runSearch() async {
        let q = parsedQuery
        guard q.ftsExpression != nil else { hits = []; searchTime = nil; return }
        let db = database
        let clock = ContinuousClock()
        let start = clock.now
        let result = await Task.detached(priority: .userInitiated) { () -> Result<[SearchHit], Error> in
            Result { try db.search(q) }
        }.value
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let h):
            hits = h
            searchTime = clock.now - start
            errorMessage = nil
        case .failure(let e):
            hits = []
            errorMessage = "Query error: \(e)"
        }
    }

    // MARK: - Adding files

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.prompt = "Add"
        if panel.runModal() == .OK { prepareAdd(panel.urls) }
    }

    /// Scans what was added, then asks which file types to include (see AddFilesSheet).
    func prepareAdd(_ urls: [URL]) {
        guard !urls.isEmpty, !isScanning else { return }
        isScanning = true
        status = "Scanning…"
        Task {
            let files = await Task.detached(priority: .userInitiated) { IngestPipeline.scan(urls) }.value
            isScanning = false
            if files.isEmpty {
                status = "No supported files found"
                return
            }
            pendingAdd = PendingAdd(files: files, summaries: ExtensionSummary.summarize(files))
        }
    }

    func confirmAdd(_ pending: PendingAdd, options: IngestOptions) {
        ingestOptions = options
        pendingAdd = nil
        let files = pending.files.filter(options.allows)
        guard !files.isEmpty else { status = "Nothing to add"; return }
        isIngesting = true
        status = "Indexing \(files.count) files…"
        let pipeline = pipeline
        let total = files.count
        Task {
            let counter = Counter()
            let outcomes = await Task.detached(priority: .utility) {
                await pipeline.ingest(files: files) { outcome in
                    let done = counter.increment()
                    let name: String = switch outcome {
                    case .indexed(let u, _), .unchanged(let u), .failed(let u, _): u.lastPathComponent
                    }
                    Task { @MainActor in self.status = "Indexing \(done)/\(total) · \(name)" }
                }
            }.value
            let failures = outcomes.compactMap { o -> String? in
                if case .failed(let url, let why) = o { return "\(url.lastPathComponent): \(why)" }
                return nil
            }
            isIngesting = false
            errorMessage = failures.isEmpty ? nil
                : "\(failures.count) failed: " + failures.prefix(3).joined(separator: "; ")
                  + (failures.count > 3 ? " …" : "")
            reloadDocuments()
            await runSearch()
        }
    }

    // MARK: - File actions

    func open(_ document: Document) {
        NSWorkspace.shared.open(document.url)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func move(_ document: Document) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = document.url.deletingLastPathComponent()
        panel.prompt = "Move Here"
        panel.message = "Move “\(document.url.lastPathComponent)” to:"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let target = folder.appendingPathComponent(document.url.lastPathComponent)
        guard target.standardizedFileURL != document.url.standardizedFileURL else { return }
        do {
            if FileManager.default.fileExists(atPath: target.path) {
                errorMessage = "“\(target.lastPathComponent)” already exists in \(folder.lastPathComponent)"
                return
            }
            try FileManager.default.moveItem(at: document.url, to: target)
            let canonical = target.resolvingSymlinksInPath().standardizedFileURL
            try database.updatePath(documentId: document.id, to: canonical.path)
            errorMessage = nil
            reloadDocuments()
            Task { await runSearch() }
        } catch {
            errorMessage = "Move failed: \(error.localizedDescription)"
        }
    }

    /// Files moved to the Trash by the last trash action, for Undo.
    struct TrashedBatch {
        let libraryID: String
        let items: [(original: URL, inTrash: URL)]
        let label: String
    }
    private(set) var lastTrashed: TrashedBatch?
    @ObservationIgnored private var undoExpiry: Task<Void, Never>?

    /// Moves the file to the Trash (recoverable from Finder) and drops it from the library.
    func trash(_ document: Document) { trash([document]) }

    func trash(_ documents: [Document]) {
        guard !documents.isEmpty else { return }
        var moved: [(URL, URL)] = []
        var failures: [String] = []
        for doc in documents {
            do {
                if FileManager.default.fileExists(atPath: doc.path) {
                    var result: NSURL?
                    try FileManager.default.trashItem(at: doc.url, resultingItemURL: &result)
                    if let result { moved.append((doc.url, result as URL)) }
                }
                try database.removeDocument(id: doc.id)
            } catch {
                failures.append("\(doc.url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        errorMessage = failures.isEmpty ? nil : "Move to Trash failed: " + failures.joined(separator: "; ")
        if !moved.isEmpty {
            let label = moved.count == 1 ? "Moved “\(moved[0].0.lastPathComponent)” to Trash"
                                         : "Moved \(moved.count) files to Trash"
            lastTrashed = TrashedBatch(libraryID: current.info.id, items: moved, label: label)
            undoExpiry?.cancel()
            undoExpiry = Task {
                try? await Task.sleep(for: .seconds(15))
                if !Task.isCancelled { lastTrashed = nil }
            }
        }
        reloadDocuments()
        Task { await runSearch() }
    }

    /// Puts the last trashed files back where they were and indexes them again.
    func undoTrash() {
        guard let batch = lastTrashed else { return }
        lastTrashed = nil
        undoExpiry?.cancel()
        var restored: [URL] = []
        for (original, inTrash) in batch.items where !FileManager.default.fileExists(atPath: original.path) {
            do {
                try FileManager.default.moveItem(at: inTrash, to: original)
                restored.append(original)
            } catch {
                errorMessage = "Couldn't put back \(original.lastPathComponent): \(error.localizedDescription)"
            }
        }
        guard !restored.isEmpty, let info = store.library(id: batch.libraryID),
              let session = try? openSession(info) else { return }
        let pipeline = session.pipeline
        status = "Putting back \(restored.count) file\(restored.count == 1 ? "" : "s")…"
        Task {
            await Task.detached(priority: .userInitiated) { _ = await pipeline.ingest(restored) }.value
            reloadDocuments()
            await runSearch()
            status = "Put back \(restored.count) file\(restored.count == 1 ? "" : "s")"
        }
    }

    func remove(_ document: Document) {
        try? database.removeDocument(id: document.id)
        reloadDocuments()
        Task { await runSearch() }
    }

    func removeFolder(_ node: LibraryNode) {
        // Stop watching it too, or new changes would bring files back.
        current.unwatch(under: node.id)
        _ = try? database.removeDocuments(inFolder: node.id)
        reloadDocuments()
        Task { await runSearch() }
    }

    // MARK: - Persistence helpers

    private func saveExpanded() {
        current.setStringArray(Array(expandedFolders), "expandedFolders")
    }
}

/// The libraries the server may read, swapped atomically from the main actor.
final class SharedRegistry: @unchecked Sendable {
    private var libraries: [SharedLibrary] = []
    private let lock = NSLock()
    func set(_ l: [SharedLibrary]) { lock.lock(); libraries = l; lock.unlock() }
    func get() -> [SharedLibrary] { lock.lock(); defer { lock.unlock() }; return libraries }
}

/// Thread-safe progress counter for ingest callbacks.
final class Counter: @unchecked Sendable {
    private var value = 0
    private let lock = NSLock()
    func increment() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}
