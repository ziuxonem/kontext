import Foundation

/// A supported file found while scanning what the user added, before anything is indexed.
public struct ScannedFile: Hashable, Sendable {
    public let url: URL
    public let size: Int64
    /// Lowercased extension without the dot.
    public var fileExtension: String { url.pathExtension.lowercased() }
}

/// Size and modification time; when both match the stored values the file is
/// treated as unchanged without reading it.
public struct FileStamp: Equatable, Sendable {
    public let size: Int64
    public let modified: Double   // seconds since 1970

    public init(size: Int64, modified: Double) {
        self.size = size
        self.modified = modified
    }

    public init?(url: URL) {
        guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = v.fileSize, let date = v.contentModificationDate else { return nil }
        self.init(size: Int64(size), modified: date.timeIntervalSince1970)
    }

    public func matches(_ other: FileStamp) -> Bool {
        size == other.size && abs(modified - other.modified) < 0.001
    }
}

/// Which scanned files to index.
public struct IngestOptions: Codable, Equatable, Sendable {
    /// Lowercased extensions without the dot, e.g. ["csv", "json"].
    public var excludedExtensions: Set<String>
    /// Files larger than this are skipped; nil means no limit.
    public var maxFileSize: Int64?

    public init(excludedExtensions: Set<String> = [], maxFileSize: Int64? = nil) {
        self.excludedExtensions = excludedExtensions
        self.maxFileSize = maxFileSize
    }

    public func allows(_ file: ScannedFile) -> Bool {
        if excludedExtensions.contains(file.fileExtension) { return false }
        if let max = maxFileSize, file.size > max { return false }
        return true
    }
}

/// Per-extension totals, for the "what to add" choice.
public struct ExtensionSummary: Identifiable, Hashable, Sendable {
    public var id: String { fileExtension }
    public let fileExtension: String
    public let count: Int
    public let totalSize: Int64
    public let largest: Int64

    public static func summarize(_ files: [ScannedFile]) -> [ExtensionSummary] {
        Dictionary(grouping: files, by: \.fileExtension).map { ext, fs in
            ExtensionSummary(fileExtension: ext, count: fs.count,
                             totalSize: fs.reduce(0) { $0 + $1.size },
                             largest: fs.map(\.size).max() ?? 0)
        }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.fileExtension < $1.fileExtension }
    }
}
