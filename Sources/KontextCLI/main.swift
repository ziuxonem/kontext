import Foundation
import KontextCore

// kontext-cli — index and search from the terminal, using the same database as the app.
//   kontext-cli index <file-or-folder>...
//   kontext-cli search <query>
//   kontext-cli highlight <documentId> <page> <query>
//   kontext-cli duplicates
//   kontext-cli serve [--port N]      (KONTEXT_KEY sets the access code)
//   kontext-cli stats
//   kontext-cli libraries
//   kontext-cli delete-library <name> [--force]
//   kontext-cli new-library <name>   (quit the app first: it keeps its own copy of the list)
// Set KONTEXT_LIBRARY=<name> to pick a library (default: the first one),
// or KONTEXT_DB=<file> to use a database file directly.

let args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment

func usage() -> Never {
    print("usage: kontext-cli index [--exclude csv,json] [--max-mb N] <paths…> | search <query> | highlight <docId> <page> <query> | duplicates | serve [--port N] | stats | libraries | new-library <name> | delete-library <name> [--force]")
    exit(2)
}

guard let command = args.first else { usage() }

do {
    let dbPath: String
    if let path = env["KONTEXT_DB"] {
        dbPath = path
    } else {
        let store = try LibraryStore()
        if command == "new-library" {
            let name = args.dropFirst().joined(separator: " ")
            guard !name.isEmpty else { usage() }
            if let existing = store.library(named: name) { print("exists\t\(existing.id)"); exit(0) }
            let lib = try store.create(name: name)
            print("created\t\(lib.id)")
            exit(0)
        }
        if command == "delete-library" {
            // Deletes a library's index and settings (never the documents). Refuses a
            // library that still has documents unless --force is given.
            let force = args.contains("--force")
            let name = args.dropFirst().filter { $0 != "--force" }.joined(separator: " ")
            guard let lib = store.library(named: name) else {
                FileHandle.standardError.write("no library named \(name)\n".data(using: .utf8)!)
                exit(1)
            }
            let count = try store.open(lib).stats().documents
            guard count == 0 || force else {
                FileHandle.standardError.write("\(lib.name) has \(count) documents; add --force to delete it\n".data(using: .utf8)!)
                exit(1)
            }
            try store.delete(id: lib.id)
            for key in ["ingestOptions", "watchedFolders", "expandedFolders", "seenRoots"] {
                UserDefaults(suiteName: "local.kontext")?.removeObject(forKey: "\(key).\(lib.id)")
            }
            print("deleted\t\(lib.name)")
            exit(0)
        }
        if command == "libraries" {
            for lib in store.libraries {
                let s = try store.open(lib).stats()
                print("\(lib.name)\t\(s.documents) documents, \(s.pages) pages\t\(store.databaseURL(for: lib).path)")
            }
            exit(0)
        }
        let name = env["KONTEXT_LIBRARY"]
        guard let lib = name.map({ store.library(named: $0) }) ?? store.libraries.first else {
            FileHandle.standardError.write("no library named \(name ?? "")\n".data(using: .utf8)!)
            exit(1)
        }
        dbPath = store.databaseURL(for: lib).path
    }
    let db = try Database(path: dbPath)
    let clock = ContinuousClock()
    switch command {
    case "index":
        // Options: --exclude csv,json   --max-mb 50
        var options = IngestOptions()
        var paths: [String] = []
        var rest = args.dropFirst().makeIterator()
        while let a = rest.next() {
            switch a {
            case "--exclude":
                options.excludedExtensions = Set((rest.next() ?? "").lowercased()
                    .split(separator: ",").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ". ")) })
            case "--max-mb":
                options.maxFileSize = Int64(rest.next() ?? "").map { $0 * 1_048_576 }
            default:
                paths.append(a)
            }
        }
        let urls = paths.map { URL(fileURLWithPath: $0).standardizedFileURL }
        guard !urls.isEmpty else { usage() }
        let start = clock.now
        let outcomes = await IngestPipeline(database: db).ingest(urls, options: options) { outcome in
            switch outcome {
            case .indexed(let url, let pages): print("indexed   \(url.lastPathComponent) (\(pages) pages)")
            case .unchanged(let url): print("unchanged \(url.lastPathComponent)")
            case .failed(let url, let why): print("FAILED    \(url.lastPathComponent): \(why)")
            }
        }
        print("\(outcomes.count) files in \(clock.now - start)")

    case "search":
        let q = args.dropFirst().joined(separator: " ")
        let parsed = QueryParser.parse(q)
        print("fts5: \(parsed.ftsExpression ?? "(none)")")
        let start = clock.now
        let hits = try db.search(parsed)
        let elapsed = clock.now - start
        for h in hits {
            let snippet = h.snippet
                .replacingOccurrences(of: SearchHit.matchStart, with: "[")
                .replacingOccurrences(of: SearchHit.matchEnd, with: "]")
                .replacingOccurrences(of: "\n", with: " ")
            print("#\(h.document.id) \(h.document.title) p.\(h.pageNumber + 1)  \(snippet)")
        }
        print("\(hits.count) hits in \(elapsed)")

    case "highlight":
        guard args.count >= 4, let docId = Int64(args[1]), let page = Int(args[2]) else { usage() }
        let parsed = QueryParser.parse(args.dropFirst(3).joined(separator: " "))
        let start = clock.now
        let rects = try db.highlightRects(documentId: docId, pageNumber: page - 1, query: parsed)
        let elapsed = clock.now - start
        for r in rects {
            print(String(format: "x=%.4f y=%.4f w=%.4f h=%.4f", r.minX, r.minY, r.width, r.height))
        }
        print("\(rects.count) rects in \(elapsed)")

    case "duplicates":
        let start = clock.now
        let groups = try db.findDuplicates()
        let elapsed = clock.now - start
        for g in groups {
            let size = ByteCountFormatter.string(fromByteCount: g.reclaimable, countStyle: .file)
            print("\(g.kind == .identical ? "IDENTICAL" : "SAME TEXT") · \(g.files.count) files · \(size) reclaimable")
            for f in g.files { print("   \((f.document.path as NSString).abbreviatingWithTildeInPath)") }
        }
        print("\(groups.count) groups in \(elapsed)")

    case "serve":
        // Serve this library to browsers on the local network until stopped (Ctrl-C).
        var port: UInt16 = 8765
        if let i = args.firstIndex(of: "--port"), i + 1 < args.count, let p = UInt16(args[i + 1]) { port = p }
        let key = env["KONTEXT_KEY"] ?? LANServer.makeAccessKey()
        let name = env["KONTEXT_LIBRARY"] ?? "Library"
        let shared = [SharedLibrary(id: "cli", name: name, database: db)]
        let server = LANServer(port: port, accessKey: key) { shared }
        let actual = try await server.start()
        for addr in ["127.0.0.1"] + LANServer.localAddresses() { print("http://\(addr):\(actual)") }
        print("access code: \(key)")
        while true { try await Task.sleep(for: .seconds(3600)) }

    case "stats":
        let s = try db.stats()
        print("\(s.documents) documents, \(s.pages) pages, \(s.words) words  (\(dbPath))")

    default:
        usage()
    }
} catch {
    FileHandle.standardError.write("error: \(error)\n".data(using: .utf8)!)
    exit(1)
}
