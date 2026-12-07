import Foundation

/// A folder or file in the library sidebar, mirroring where documents live on disk.
public struct LibraryNode: Identifiable, Hashable, Sendable {
    public let id: String            // absolute path
    public let name: String          // may be "A/B" when single-folder chains are collapsed
    public let document: Document?   // nil for folders
    public let children: [LibraryNode]
    public let fileCount: Int

    public var isFolder: Bool { document == nil }
    public var url: URL { URL(fileURLWithPath: id) }
}

public enum LibraryTree {
    /// Builds a folder tree rooted at the deepest folder that contains every document.
    /// Folder chains with a single subfolder and no files are shown as one row ("2024/Q1").
    public static func build(_ documents: [Document]) -> [LibraryNode] {
        guard !documents.isEmpty else { return [] }
        let root = Trie()
        for doc in documents {
            var node = root
            for component in URL(fileURLWithPath: doc.path).pathComponents.dropFirst() {
                if let next = node.children[component] { node = next }
                else { let next = Trie(); node.children[component] = next; node = next }
            }
            node.document = doc
        }

        // Descend to the deepest common ancestor folder.
        var node = root
        var path = ""
        while node.document == nil, node.children.count == 1,
              let (name, child) = node.children.first, child.document == nil {
            node = child
            path += "/" + name
        }
        if path.isEmpty {   // documents on different top-level paths, e.g. /Users and /Volumes
            return sortedChildren(of: node, parentPath: "")
        }
        let children = sortedChildren(of: node, parentPath: path)
        return [LibraryNode(id: path, name: displayName((path as NSString).lastPathComponent), document: nil,
                            children: children, fileCount: children.reduce(0) { $0 + $1.fileCount })]
    }

    private final class Trie {
        var children: [String: Trie] = [:]
        var document: Document?
    }

    private static func sortedChildren(of trie: Trie, parentPath: String) -> [LibraryNode] {
        // Mail stores (MailMate, Apple Mail) keep messages in "<Box>.mailbox/Messages/";
        // show them directly under the mailbox.
        var entries: [(String, Trie, String)] = []
        for (name, child) in trie.children {
            if isMessagesFolder(name, child, parentPath: parentPath) {
                for (n, c) in child.children { entries.append((n, c, parentPath + "/" + name + "/" + n)) }
            } else {
                entries.append((name, child, parentPath + "/" + name))
            }
        }
        return entries.map { convert($1, name: $0, path: $2) }
            .sorted { a, b in
                if a.isFolder != b.isFolder { return a.isFolder }   // folders first
                if let da = a.document?.date, let db = b.document?.date, da != db { return da > db }  // newest mail first
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    private static func isMessagesFolder(_ name: String, _ trie: Trie, parentPath: String) -> Bool {
        name == "Messages" && trie.document == nil && parentPath.hasSuffix(".mailbox")
    }

    /// Readable folder names: "me%40gmail.com@imap.gmail.com" → "me@gmail.com@imap.gmail.com",
    /// "INBOX.mailbox" → "INBOX".
    static func displayName(_ component: String) -> String {
        var s = component.removingPercentEncoding ?? component
        if s.hasSuffix(".mailbox") { s = String(s.dropLast(".mailbox".count)) }
        return s
    }

    private static func convert(_ trie: Trie, name: String, path: String) -> LibraryNode {
        if let doc = trie.document {
            // Emails are shown by subject, not by their numeric file name.
            return LibraryNode(id: path, name: doc.kind == .email ? doc.title : name, document: doc,
                               children: [], fileCount: 1)
        }
        var trie = trie, path = path
        var parts = [displayName(name)]
        while trie.children.count == 1, let (childName, child) = trie.children.first, child.document == nil,
              !isMessagesFolder(childName, child, parentPath: path) {
            trie = child
            parts.append(displayName(childName))
            path += "/" + childName
        }
        let children = sortedChildren(of: trie, parentPath: path)
        return LibraryNode(id: path, name: parts.joined(separator: "/"), document: nil, children: children,
                           fileCount: children.reduce(0) { $0 + $1.fileCount })
    }
}
