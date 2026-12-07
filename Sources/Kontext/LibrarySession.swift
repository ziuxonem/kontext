import Foundation
import KontextCore
import Observation

/// One open library: its index, its watched folders and its own settings.
/// Libraries with watched folders stay open in the background while another is shown.
@MainActor
@Observable
final class LibrarySession {
    let info: LibraryInfo
    let database: Database
    let pipeline: IngestPipeline

    private(set) var watchedFolders: Set<String> = []
    /// Last choice in the add sheet for this library.
    var ingestOptions: IngestOptions { didSet { save(ingestOptions, "ingestOptions") } }

    /// Called on the main actor after a watched-folder sync changed something.
    var onSynced: ((LibrarySession, IngestPipeline.SyncResult) -> Void)?

    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var syncChain: Task<Void, Never>?

    init(info: LibraryInfo, database: Database) {
        self.info = info
        self.database = database
        pipeline = IngestPipeline(database: database)
        ingestOptions = IngestOptions(maxFileSize: 100 * 1_048_576)
        if let saved: IngestOptions = load("ingestOptions") { ingestOptions = saved }
        watchedFolders = Set(stringArray("watchedFolders"))
    }

    /// Starts watching and catches up on changes made while the app was closed.
    func start() {
        restartWatcher()
        for folder in watchedFolders { reconcile(folder) }
    }

    func stop() {
        watcher?.stop()
        watcher = nil
        syncChain?.cancel()
    }

    // MARK: - Watching

    func isWatched(_ path: String) -> Bool { watchedFolders.contains(path) }

    func watchingAncestor(of path: String) -> String? {
        watchedFolders.first { path == $0 || path.hasPrefix($0 + "/") }
    }

    func setWatched(_ path: String, _ on: Bool) {
        if on { watchedFolders.insert(path) } else { watchedFolders.remove(path) }
        setStringArray(Array(watchedFolders), "watchedFolders")
        restartWatcher()
        if on { reconcile(path) }
    }

    /// Stops watching a folder and everything below it.
    func unwatch(under path: String) {
        let keep = watchedFolders.filter { !($0 == path || $0.hasPrefix(path + "/")) }
        guard keep != watchedFolders else { return }
        watchedFolders = keep
        setStringArray(Array(watchedFolders), "watchedFolders")
        restartWatcher()
    }

    private func restartWatcher() {
        watcher?.stop()
        watcher = nil
        let paths = watchedFolders.filter { FileManager.default.fileExists(atPath: $0) }.sorted()
        guard !paths.isEmpty else { return }
        watcher = FolderWatcher(paths: paths) { [weak self] events in
            Task { @MainActor in
                self?.enqueueSync { pipeline, options in await pipeline.sync(events, options: options) }
            }
        }
    }

    private func reconcile(_ folder: String) {
        enqueueSync { pipeline, options in await pipeline.reconcile(folder: folder, options: options) }
    }

    /// Sync jobs run one after another, off the main actor.
    private func enqueueSync(_ job: @escaping @Sendable (IngestPipeline, IngestOptions) async -> IngestPipeline.SyncResult) {
        let previous = syncChain
        let pipeline = pipeline
        let options = ingestOptions
        syncChain = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .utility) { await job(pipeline, options) }.value
            if result.changed { onSynced?(self, result) }
        }
    }

    // MARK: - Per-library settings (UserDefaults keys suffixed with the library id)

    func key(_ name: String) -> String { "\(name).\(info.id)" }

    func stringArray(_ name: String) -> [String] {
        let d = UserDefaults.standard
        if let v = d.stringArray(forKey: key(name)) { return v }
        // The first library inherits settings saved before libraries existed.
        return info.id == "default" ? d.stringArray(forKey: name) ?? [] : []
    }

    func setStringArray(_ value: [String], _ name: String) {
        UserDefaults.standard.set(value, forKey: key(name))
    }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key(name))
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        let d = UserDefaults.standard
        let data = d.data(forKey: key(name)) ?? (info.id == "default" ? d.data(forKey: name) : nil)
        return data.flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    /// Removes this library's settings (when the library is deleted).
    func forgetSettings() {
        for name in ["ingestOptions", "watchedFolders", "expandedFolders", "seenRoots"] {
            UserDefaults.standard.removeObject(forKey: key(name))
        }
    }
}
