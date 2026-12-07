import CryptoKit
import Foundation

/// Turns files into indexed pages. All the expensive work (text extraction, OCR,
/// word geometry) happens here, once, so search never has to open a file.
public struct IngestPipeline: Sendable {
    public enum Outcome: Sendable {
        case indexed(URL, pages: Int)
        case unchanged(URL)
        case failed(URL, String)
    }

    public let database: Database
    public let maxConcurrency: Int

    public init(database: Database, maxConcurrency: Int = 4) {
        self.database = database
        self.maxConcurrency = maxConcurrency
    }

    /// Finds supported files in the given files and folders (recursively, skipping hidden
    /// files and package contents). Paths are canonical, so /var/… and /private/var/… or
    /// symlinked folders resolve to one document.
    public static func scan(_ urls: [URL]) -> [ScannedFile] {
        var out: [ScannedFile] = []
        var seen = Set<String>()
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .isPackageKey]

        func add(_ url: URL) {
            guard DocumentKind(url: url) != nil else { return }
            let canonical = URL(fileURLWithPath: Self.canonicalPath(url.path))
            guard seen.insert(canonical.path).inserted else { return }
            let size = (try? canonical.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
            out.append(ScannedFile(url: canonical, size: Int64(size)))
        }

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
            if isDir.boolValue && !isPackage {
                let e = fm.enumerator(at: url, includingPropertiesForKeys: keys,
                                      options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let f = e?.nextObject() as? URL { add(f) }
            } else {
                add(url)
            }
        }
        return out
    }

    /// Scans, filters with `options`, and indexes. `progress` is called once per file.
    @discardableResult
    public func ingest(_ urls: [URL], options: IngestOptions = IngestOptions(),
                       progress: (@Sendable (Outcome) -> Void)? = nil) async -> [Outcome] {
        await ingest(files: Self.scan(urls).filter(options.allows), progress: progress)
    }

    /// Indexes already-scanned files, up to `maxConcurrency` at a time.
    @discardableResult
    public func ingest(files: [ScannedFile], progress: (@Sendable (Outcome) -> Void)? = nil) async -> [Outcome] {
        var outcomes: [Outcome] = []
        await withTaskGroup(of: Outcome.self) { group in
            var iterator = files.makeIterator()
            func addNext() -> Bool {
                guard let file = iterator.next() else { return false }
                group.addTask { self.ingestFile(file.url) }
                return true
            }
            for _ in 0..<maxConcurrency where !addNext() { break }
            for await outcome in group {
                progress?(outcome)
                outcomes.append(outcome)
                _ = addNext()
            }
        }
        return outcomes
    }

    public func ingestFile(_ url: URL) -> Outcome {
        guard let kind = DocumentKind(url: url) else { return .failed(url, "unsupported type") }
        do {
            let stamp = FileStamp(url: url)
            let stored = try database.storedFile(forPath: url.path)
            // Fast path: same size and modification date → not even read.
            if let stored, let stamp, stored.stamp.matches(stamp) { return .unchanged(url) }
            let hash = try Self.sha256(of: url)
            if let stored, stored.contentHash == hash {
                if let stamp { try database.updateStamp(documentId: stored.id, stamp) }
                return .unchanged(url)
            }
            let extracted: ExtractedDocument = switch kind {
            case .pdf: ExtractedDocument(pages: try PDFExtractor.extract(url))
            case .image: ExtractedDocument(pages: try OCRExtractor.extract(url))
            case .text: ExtractedDocument(pages: try TextExtractor.extract(url))
            case .email: try EmailExtractor.extract(url)
            }
            try database.store(path: url.path, kind: kind,
                               title: extracted.title ?? url.deletingPathExtension().lastPathComponent,
                               contentHash: hash, stamp: stamp ?? FileStamp(size: 0, modified: 0),
                               subtitle: extracted.subtitle, date: extracted.date, pages: extracted.pages)
            return .indexed(url, pages: extracted.pages.count)
        } catch {
            return .failed(url, (error as NSError).localizedDescription)
        }
    }

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
