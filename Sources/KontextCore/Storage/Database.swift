import CoreGraphics
import Foundation

/// The library database: documents, per-page text, per-word geometry and the FTS5 index.
/// All access is serialized through a lock, so it can be shared across tasks.
public final class Database: @unchecked Sendable {
    private let conn: SQLiteConnection
    private let lock = NSLock()

    public static var defaultURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kontext", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("kontext.sqlite")
    }

    /// Pass ":memory:" for an in-memory database. Opening an older library upgrades it;
    /// going from per-word rows to compact boxes (v3) takes a while on large libraries.
    public convenience init(path: String = Database.defaultURL.path) throws {
        try self.init(path: path, upTo: Self.currentVersion)
    }

    static let currentVersion: Int64 = 4

    /// `upTo` lets tests create an old-format database.
    init(path: String, upTo target: Int64) throws {
        conn = try SQLiteConnection(path: path)
        try conn.execute("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA foreign_keys = ON;
            """)
        try migrate(upTo: target)
    }

    func sync<T>(_ body: (SQLiteConnection) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(conn)
    }

    // MARK: - Schema

    private func migrate(upTo target: Int64) throws {
        let version = try conn.query("PRAGMA user_version") { $0.int(0) }.first ?? 0
        if version < 1 && target >= 1 {
            try conn.execute("""
                BEGIN;
                CREATE TABLE document (
                  id INTEGER PRIMARY KEY,
                  path TEXT NOT NULL UNIQUE,
                  kind TEXT NOT NULL,
                  title TEXT NOT NULL,
                  contentHash TEXT NOT NULL,
                  pageCount INTEGER NOT NULL,
                  addedAt REAL NOT NULL
                );
                CREATE TABLE page (
                  id INTEGER PRIMARY KEY,
                  documentId INTEGER NOT NULL REFERENCES document(id) ON DELETE CASCADE,
                  number INTEGER NOT NULL,
                  text TEXT NOT NULL,
                  source TEXT NOT NULL,
                  UNIQUE (documentId, number)
                );
                CREATE TABLE word (
                  pageId INTEGER NOT NULL REFERENCES page(id) ON DELETE CASCADE,
                  idx INTEGER NOT NULL,
                  token TEXT NOT NULL,
                  x REAL NOT NULL, y REAL NOT NULL, w REAL NOT NULL, h REAL NOT NULL,
                  PRIMARY KEY (pageId, idx)
                ) WITHOUT ROWID;

                -- Inverted index over page text. External content: text is stored once, in `page`.
                CREATE VIRTUAL TABLE page_fts USING fts5(
                  text, content='page', content_rowid='id',
                  tokenize='unicode61 remove_diacritics 2'
                );
                CREATE TRIGGER page_ai AFTER INSERT ON page BEGIN
                  INSERT INTO page_fts(rowid, text) VALUES (new.id, new.text);
                END;
                CREATE TRIGGER page_ad AFTER DELETE ON page BEGIN
                  INSERT INTO page_fts(page_fts, rowid, text) VALUES ('delete', old.id, old.text);
                END;
                CREATE TRIGGER page_au AFTER UPDATE ON page BEGIN
                  INSERT INTO page_fts(page_fts, rowid, text) VALUES ('delete', old.id, old.text);
                  INSERT INTO page_fts(rowid, text) VALUES (new.id, new.text);
                END;

                PRAGMA user_version = 1;
                COMMIT;
                """)
        }
        if version < 2 && target >= 2 {
            // Size + modification date, so unchanged files are recognized without hashing.
            try conn.execute("""
                BEGIN;
                ALTER TABLE document ADD COLUMN fileSize INTEGER NOT NULL DEFAULT 0;
                ALTER TABLE document ADD COLUMN fileModified REAL NOT NULL DEFAULT 0;
                PRAGMA user_version = 2;
                COMMIT;
                """)
        }
        if version < 3 && target >= 3 {
            try migrateToCompactBoxes()
        }
        if version < 4 && target >= 4 {
            // Email metadata: sender line and sent date.
            try conn.execute("""
                BEGIN;
                ALTER TABLE document ADD COLUMN subtitle TEXT;
                ALTER TABLE document ADD COLUMN docDate REAL;
                PRAGMA user_version = 4;
                COMMIT;
                """)
        }
    }

    /// v3: per-word rows (≈56 bytes/word) → one compressed blob of boxes per page (≈4 bytes/word),
    /// then rebuild the file so the freed space is returned to disk, with incremental
    /// auto-vacuum so later deletions shrink the file too.
    private func migrateToCompactBoxes() throws {
        try conn.execute("BEGIN IMMEDIATE")
        do {
            try conn.execute("""
                CREATE TABLE pagebox (
                  pageId INTEGER PRIMARY KEY REFERENCES page(id) ON DELETE CASCADE,
                  count INTEGER NOT NULL,
                  data BLOB NOT NULL
                );
                """)
            // Merge-join pages with their word rows (both ordered by page id).
            let pages = try conn.prepare("SELECT id, text FROM page ORDER BY id")
            let words = try conn.prepare("SELECT pageId, token, x, y, w, h FROM word ORDER BY pageId, idx")
            let insert = try conn.prepare("INSERT INTO pagebox (pageId, count, data) VALUES (?, ?, ?)")
            var pendingWord = try words.step()
            while try pages.step() {
                let pageId = pages.int(0)
                var boxes: [WordBox] = []
                while pendingWord, words.int(0) <= pageId {
                    if words.int(0) == pageId {
                        boxes.append(WordBox(token: words.text(1), rect: CGRect(
                            x: words.double(2), y: words.double(3), width: words.double(4), height: words.double(5))))
                    }
                    pendingWord = try words.step()
                }
                guard !boxes.isEmpty else { continue }
                let rects = BoxCodec.align(boxes, to: Tokenizer.tokens(in: pages.text(1)))
                try insert.execute([pageId, rects.count, BoxCodec.encode(rects)])
            }
            try conn.execute("""
                DROP TABLE word;
                PRAGMA user_version = 3;
                COMMIT;
                """)
        } catch {
            try? conn.execute("ROLLBACK")
            throw error
        }
        try compact(conn)
    }

    /// Merges the search index's segments and rewrites the file without free space.
    private func compact(_ c: SQLiteConnection) throws {
        try c.execute("""
            INSERT INTO page_fts(page_fts) VALUES ('optimize');
            PRAGMA auto_vacuum = INCREMENTAL;
            VACUUM;
            PRAGMA wal_checkpoint(TRUNCATE);
            """)
    }

    /// Full compaction (also done once by the v3 upgrade). Takes a few seconds on large libraries.
    public func compact() throws {
        try sync { c in try compact(c) }
    }

    /// Returns free pages to the file system after deletions (needs incremental auto-vacuum).
    private func reclaimSpace(_ c: SQLiteConnection) {
        try? c.execute("PRAGMA incremental_vacuum")
    }

    // MARK: - File stamps

    public struct StoredFile: Sendable {
        public let id: Int64
        public let contentHash: String
        public let stamp: FileStamp
    }

    public func storedFile(forPath path: String) throws -> StoredFile? {
        try sync { c in
            try c.query("SELECT id, contentHash, fileSize, fileModified FROM document WHERE path = ?", [path]) {
                StoredFile(id: $0.int(0), contentHash: $0.text(1),
                           stamp: FileStamp(size: $0.int(2), modified: $0.double(3)))
            }.first
        }
    }

    public func updateStamp(documentId: Int64, _ stamp: FileStamp) throws {
        try sync { c in
            try c.run("UPDATE document SET fileSize = ?, fileModified = ? WHERE id = ?",
                      [stamp.size, stamp.modified, documentId])
        }
    }

    // MARK: - Writes

    /// Returns the stored hash for a path, to skip unchanged files.
    public func contentHash(forPath path: String) throws -> String? {
        try sync { c in
            try c.query("SELECT contentHash FROM document WHERE path = ?", [path]) { $0.text(0) }.first
        }
    }

    /// Replaces any existing record for the path, in one transaction.
    @discardableResult
    public func store(path: String, kind: DocumentKind, title: String, contentHash: String,
                      stamp: FileStamp = FileStamp(size: 0, modified: 0),
                      subtitle: String? = nil, date: Date? = nil,
                      pages: [ExtractedPage]) throws -> Int64 {
        try sync { c in
            try c.execute("BEGIN IMMEDIATE")
            do {
                try c.run("DELETE FROM document WHERE path = ?", [path])
                try c.run("""
                    INSERT INTO document (path, kind, title, contentHash, pageCount, addedAt, fileSize, fileModified,
                                          subtitle, docDate)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, [path, kind.rawValue, title, contentHash, pages.count,
                          Date().timeIntervalSince1970, stamp.size, stamp.modified,
                          subtitle, date?.timeIntervalSince1970])
                let docId = c.lastInsertRowID

                let pageStmt = try c.prepare(
                    "INSERT INTO page (documentId, number, text, source) VALUES (?, ?, ?, ?)")
                let boxStmt = try c.prepare("INSERT INTO pagebox (pageId, count, data) VALUES (?, ?, ?)")
                for page in pages {
                    try pageStmt.execute([docId, page.number, page.text, page.source.rawValue])
                    let pageId = c.lastInsertRowID
                    guard !page.words.isEmpty else { continue }
                    let rects = BoxCodec.align(page.words, to: Tokenizer.tokens(in: page.text))
                    try boxStmt.execute([pageId, rects.count, BoxCodec.encode(rects)])
                }
                try c.execute("COMMIT")
                return docId
            } catch {
                try? c.execute("ROLLBACK")
                throw error
            }
        }
    }

    public func removeDocument(id: Int64) throws {
        try sync { c in
            try c.run("DELETE FROM document WHERE id = ?", [id])
            reclaimSpace(c)
        }
    }

    /// Removes every document inside a folder (recursively). Returns how many were removed.
    @discardableResult
    public func removeDocuments(inFolder folder: String) throws -> Int {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        let ids = try allDocuments().filter { $0.path.hasPrefix(prefix) }.map(\.id)
        try sync { c in
            try c.execute("BEGIN IMMEDIATE")
            do {
                for id in ids { try c.run("DELETE FROM document WHERE id = ?", [id]) }
                try c.execute("COMMIT")
                reclaimSpace(c)
            } catch {
                try? c.execute("ROLLBACK")
                throw error
            }
        }
        return ids.count
    }

    /// Records that a file was moved or renamed; the index itself is unchanged.
    public func updatePath(documentId: Int64, to newPath: String) throws {
        let title = ((newPath as NSString).lastPathComponent as NSString).deletingPathExtension
        try sync { c in
            try c.run("UPDATE document SET path = ?, title = ? WHERE id = ?", [newPath, title, documentId])
        }
    }

    public func document(id: Int64) throws -> Document? {
        try sync { c in
            try c.query("SELECT \(Self.documentColumns) FROM document d WHERE d.id = ?", [id]) {
                Self.document($0)
            }.first
        }
    }

    // MARK: - Reads

    static let documentColumns = "d.id, d.path, d.kind, d.title, d.pageCount, d.subtitle, d.docDate"
    /// Number of columns in `documentColumns`; result columns after it start here.
    static let documentColumnCount: Int32 = 7

    static func document(_ s: Statement, offset: Int32 = 0) -> Document {
        Document(id: s.int(offset), path: s.text(offset + 1),
                 kind: DocumentKind(rawValue: s.text(offset + 2)) ?? .text,
                 title: s.text(offset + 3), pageCount: Int(s.int(offset + 4)),
                 subtitle: s.optionalText(offset + 5),
                 date: s.isNull(offset + 6) ? nil : Date(timeIntervalSince1970: s.double(offset + 6)))
    }

    public func allDocuments() throws -> [Document] {
        try sync { c in
            try c.query("SELECT \(Self.documentColumns) FROM document d ORDER BY d.title COLLATE NOCASE") {
                Self.document($0)
            }
        }
    }

    public func pageText(documentId: Int64, pageNumber: Int) throws -> String? {
        try sync { c in
            try c.query("SELECT text FROM page WHERE documentId = ? AND number = ?",
                        [documentId, pageNumber]) { $0.text(0) }.first
        }
    }

    /// Words of one page with their boxes: tokens come from the page text, boxes from the blob.
    public func words(documentId: Int64, pageNumber: Int) throws -> [WordBox] {
        let row = try sync { c in
            try c.query("""
                SELECT p.text, b.count, b.data FROM page p
                JOIN pagebox b ON b.pageId = p.id
                WHERE p.documentId = ? AND p.number = ?
                """, [documentId, pageNumber]) { ($0.text(0), Int($0.int(1)), $0.blob(2)) }.first
        }
        guard let (text, count, data) = row else { return [] }
        let tokens = Tokenizer.tokens(in: text)
        let rects = BoxCodec.decode(data, count: count)
        return zip(tokens, rects).compactMap { t, r in
            r == .zero ? nil : WordBox(token: t.normalized, rect: r)
        }
    }

    public struct Stats: Sendable { public let documents: Int; public let pages: Int; public let words: Int }

    public func stats() throws -> Stats {
        try sync { c in
            let n = try c.query("""
                SELECT (SELECT count(*) FROM document), (SELECT count(*) FROM page), (SELECT coalesce(sum(count), 0) FROM pagebox)
                """) { (Int($0.int(0)), Int($0.int(1)), Int($0.int(2))) }.first ?? (0, 0, 0)
            return Stats(documents: n.0, pages: n.1, words: n.2)
        }
    }
}
