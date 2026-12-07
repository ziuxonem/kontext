import CryptoKit
import Foundation

public struct DuplicateFile: Identifiable, Hashable, Sendable {
    public var id: Int64 { document.id }
    public let document: Document
    public let size: Int64
    public let modified: Date?
}

public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        /// Byte-for-byte the same file (same SHA-256).
        case identical
        /// Different files with the same extracted text, e.g. a re-saved or re-exported PDF,
        /// or a scan and its OCR'd copy.
        case sameText
    }

    public let id: String
    public let kind: Kind
    /// Oldest first, so the first file is a reasonable one to keep.
    public let files: [DuplicateFile]

    /// Space freed by keeping only the largest copy.
    public var reclaimable: Int64 { files.map(\.size).reduce(0, +) - (files.map(\.size).max() ?? 0) }

    public func removing(_ documentIDs: Set<Int64>) -> DuplicateGroup? {
        let rest = files.filter { !documentIDs.contains($0.document.id) }
        return rest.count > 1 ? DuplicateGroup(id: id, kind: kind, files: rest) : nil
    }
}

extension Database {
    /// Duplicate groups within this library. Files that no longer exist on disk are skipped.
    /// Uses stored hashes and stored text, so no file is read except for its size and date.
    public func findDuplicates(minimumWords: Int = 20) throws -> [DuplicateGroup] {
        let rows = try sync { c in
            try c.query("SELECT \(Self.documentColumns), d.contentHash FROM document d") {
                (Self.document($0), $0.text(Self.documentColumnCount))
            }
        }
        let fm = FileManager.default
        var docs: [Int64: (doc: Document, hash: String, file: DuplicateFile)] = [:]
        for (doc, hash) in rows where fm.fileExists(atPath: doc.path) {
            let v = try? doc.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            docs[doc.id] = (doc, hash, DuplicateFile(document: doc, size: Int64(v?.fileSize ?? 0),
                                                     modified: v?.contentModificationDate))
        }

        func ordered(_ ids: [Int64]) -> [DuplicateFile] {
            ids.compactMap { docs[$0]?.file }.sorted {
                ($0.modified ?? .distantFuture, $0.document.path) < ($1.modified ?? .distantFuture, $1.document.path)
            }
        }

        // 1. Identical files.
        var groups: [DuplicateGroup] = []
        for (hash, entries) in Dictionary(grouping: docs.values, by: \.hash) where entries.count > 1 {
            groups.append(DuplicateGroup(id: "file:\(hash)", kind: .identical, files: ordered(entries.map(\.doc.id))))
        }

        // 2. Same text but different bytes: hash each document's normalized words.
        var textHashes: [Int64: String] = [:]
        try sync { c in
            let s = try c.prepare("SELECT documentId, text FROM page ORDER BY documentId, number")
            var currentID: Int64 = -1
            var hasher = SHA256()
            var words = 0
            func finish() {
                if currentID >= 0, words >= minimumWords {
                    textHashes[currentID] = hasher.finalize().map { String(format: "%02x", $0) }.joined()
                }
            }
            while try s.step() {
                let id = s.int(0)
                if id != currentID {
                    finish()
                    currentID = id
                    hasher = SHA256()
                    words = 0
                }
                for token in Tokenizer.tokens(in: s.text(1)) {
                    hasher.update(data: Data(token.normalized.utf8))
                    hasher.update(data: Data([0x20]))
                    words += 1
                }
            }
            finish()
        }
        let byText = Dictionary(grouping: textHashes.filter { docs[$0.key] != nil }, by: \.value)
        for (hash, entries) in byText where entries.count > 1 {
            let ids = entries.map(\.key)
            // Skip when every file is byte-identical; that group is already listed above.
            guard Set(ids.compactMap { docs[$0]?.hash }).count > 1 else { continue }
            groups.append(DuplicateGroup(id: "text:\(hash)", kind: .sameText, files: ordered(ids)))
        }

        return groups.sorted {
            $0.reclaimable != $1.reclaimable ? $0.reclaimable > $1.reclaimable : $0.id < $1.id
        }
    }
}
