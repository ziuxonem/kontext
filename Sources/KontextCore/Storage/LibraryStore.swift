import Foundation

/// A separate library (its own index file), e.g. "Research" vs "Personal".
public struct LibraryInfo: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public var name: String
    /// File name of the SQLite index inside the store's folder.
    public let file: String
    public let createdAt: Double
}

/// The list of libraries, kept in `libraries.json` next to their index files
/// (~/Library/Application Support/Kontext/). Not thread-safe; use from one actor.
public final class LibraryStore {
    public let root: URL
    public private(set) var libraries: [LibraryInfo] = []

    public enum Failure: Error, LocalizedError {
        case lastLibrary, notFound
        public var errorDescription: String? {
            switch self {
            case .lastLibrary: "The last library can't be deleted."
            case .notFound: "Library not found."
            }
        }
    }

    public static var defaultRoot: URL { Database.defaultURL.deletingLastPathComponent() }

    public init(root: URL = LibraryStore.defaultRoot) throws {
        self.root = root
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let list = try? JSONDecoder().decode([LibraryInfo].self, from: data), !list.isEmpty {
            libraries = list
        } else {
            // First run, or upgrading from a single library: the existing kontext.sqlite
            // (if any) becomes the first library, left where it is.
            libraries = [LibraryInfo(id: "default", name: "Library", file: "kontext.sqlite",
                                     createdAt: Date().timeIntervalSince1970)]
            try save()
        }
    }

    private var indexURL: URL { root.appendingPathComponent("libraries.json") }

    private func save() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(libraries).write(to: indexURL, options: .atomic)
    }

    public func library(id: String) -> LibraryInfo? { libraries.first { $0.id == id } }

    /// Case-insensitive lookup by name (for the CLI).
    public func library(named name: String) -> LibraryInfo? {
        libraries.first { $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    }

    public func databaseURL(for library: LibraryInfo) -> URL { root.appendingPathComponent(library.file) }

    public func open(_ library: LibraryInfo) throws -> Database {
        try Database(path: databaseURL(for: library).path)
    }

    @discardableResult
    public func create(name: String) throws -> LibraryInfo {
        let id = UUID().uuidString.lowercased()
        let info = LibraryInfo(id: id, name: Self.clean(name), file: "library-\(id).sqlite",
                               createdAt: Date().timeIntervalSince1970)
        libraries.append(info)
        try save()
        return info
    }

    public func rename(id: String, to name: String) throws {
        guard let i = libraries.firstIndex(where: { $0.id == id }) else { throw Failure.notFound }
        libraries[i].name = Self.clean(name)
        try save()
    }

    /// Deletes the library's index (not the documents it points to). Close its Database first.
    public func delete(id: String) throws {
        guard libraries.count > 1 else { throw Failure.lastLibrary }
        guard let info = library(id: id) else { throw Failure.notFound }
        libraries.removeAll { $0.id == id }
        try save()
        let base = databaseURL(for: info).path
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: base + suffix) }
    }

    private static func clean(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Untitled" : t
    }
}
