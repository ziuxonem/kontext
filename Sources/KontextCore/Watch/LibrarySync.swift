import Foundation

/// Keeps the library in step with folders on disk: used for watched folders
/// (on each FSEvents batch, and once at launch to catch up on changes made while closed).
extension IngestPipeline {
    public struct SyncResult: Sendable {
        public var outcomes: [Outcome] = []
        public var removed = 0
        public var changed: Bool {
            removed > 0 || outcomes.contains { if case .unchanged = $0 { false } else { true } }
        }
    }

    /// Full pass over a folder: index new/changed files, drop documents whose files are gone.
    public func reconcile(folder: String, options: IngestOptions) async -> SyncResult {
        var result = SyncResult()
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        let fm = FileManager.default
        for doc in (try? database.allDocuments()) ?? [] where doc.path.hasPrefix(prefix) {
            if !fm.fileExists(atPath: doc.path) {
                try? database.removeDocument(id: doc.id)
                result.removed += 1
            }
        }
        let files = Self.scan([URL(fileURLWithPath: folder)]).filter(options.allows)
        result.outcomes = await ingest(files: files)
        return result
    }

    /// Applies a batch of changed paths reported by the watcher.
    public func sync(_ events: [FolderWatcher.Event], options: IngestOptions) async -> SyncResult {
        var result = SyncResult()
        let fm = FileManager.default
        var toIngest: [ScannedFile] = []
        var seen = Set<String>()

        for event in events {
            let path = Self.canonicalPath(event.path)
            guard seen.insert(path).inserted, !Self.isHidden(path) else { continue }

            var isDir: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDir) {
                if isDir.boolValue {
                    // New or renamed folder (or dropped events): look at everything inside.
                    let sub = await reconcile(folder: path, options: options)
                    result.outcomes += sub.outcomes
                    result.removed += sub.removed
                } else {
                    toIngest += Self.scan([URL(fileURLWithPath: path)]).filter(options.allows)
                }
            } else {
                // Deleted or renamed away: drop the file, or everything under a vanished folder.
                if let stored = try? database.storedFile(forPath: path) {
                    try? database.removeDocument(id: stored.id)
                    result.removed += 1
                }
                result.removed += (try? database.removeDocuments(inFolder: path)) ?? 0
            }
        }
        result.outcomes += await ingest(files: toIngest)
        return result
    }

    /// Canonical form used for stored paths, also for paths that no longer exist.
    /// (`resolvingSymlinksInPath` only strips "/private" from paths that exist, so a deleted
    /// file is resolved through its nearest existing ancestor.)
    public static func canonicalPath(_ path: String) -> String {
        var url = URL(fileURLWithPath: path).standardizedFileURL
        var missing: [String] = []
        while !FileManager.default.fileExists(atPath: url.path), url.pathComponents.count > 1 {
            missing.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        var resolved = url.resolvingSymlinksInPath()
        for c in missing { resolved.appendPathComponent(c) }
        return resolved.standardizedFileURL.path
    }

    /// Hidden files and folders (".DS_Store", ".git/…", editor temp files) are ignored.
    static func isHidden(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0.hasPrefix(".") || $0.hasPrefix("~$") }
    }
}
