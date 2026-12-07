import CoreServices
import Foundation

/// Watches folders (recursively) with FSEvents and reports changed paths in batches.
/// FSEvents coalesces bursts using `latency`, so a large copy arrives as a few batches.
public final class FolderWatcher: @unchecked Sendable {
    public struct Event: Sendable {
        public let path: String
        /// The kernel dropped events below this path; rescan it fully.
        public let mustRescan: Bool
    }

    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "kontext.folder-watcher")
    private let handler: @Sendable ([Event]) -> Void
    public let paths: [String]

    public init(paths: [String], latency: TimeInterval = 1.0,
                handler: @escaping @Sendable ([Event]) -> Void) {
        self.paths = paths
        self.handler = handler
        guard !paths.isEmpty else { return }

        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(rawPaths, to: NSArray.self) as? [String] ?? []
            let rescanFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
            let events = (0..<min(count, paths.count)).map {
                Event(path: paths[$0], mustRescan: flags[$0] & rescanFlags != 0)
            }
            watcher.handler(events)
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents
            | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        stream = FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    public func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    deinit { stop() }
}
