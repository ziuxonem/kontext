import AppKit
import CoreText
import Foundation
import Testing
@testable import KontextCore

// MARK: - Fixtures

/// Writes a PDF with a real text layer, one string per page, each drawn at (72, 700).
func makePDF(_ pages: [String], at url: URL) {
    var box = CGRect(x: 0, y: 0, width: 612, height: 792)
    let ctx = CGContext(url as CFURL, mediaBox: &box, nil)!
    for text in pages {
        ctx.beginPDFPage(nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(
            string: text, attributes: [.font: NSFont.systemFont(ofSize: 18)]))
        ctx.textPosition = CGPoint(x: 72, y: 700)
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
    }
    ctx.closePDF()
}

/// Writes a PNG with large black text on white, for OCR.
func makePNG(_ text: String, at url: URL) throws {
    let w = 1400, h = 300
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let line = CTLineCreateWithAttributedString(NSAttributedString(
        string: text, attributes: [.font: NSFont.systemFont(ofSize: 64),
                                   .foregroundColor: NSColor.black]))
    ctx.textPosition = CGPoint(x: 60, y: 120)
    CTLineDraw(line, ctx)
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kontext-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

// MARK: - Query parser

@Suite struct QueryParserTests {
    @Test func plainWordsAreANDed() {
        #expect(QueryParser.parse("Invoice 2024").ftsExpression == "\"invoice\" \"2024\"")
    }

    @Test func phrasePrefixOrNot() {
        let q = QueryParser.parse("\"Net Income\" tax* OR vat -draft")
        #expect(q.ftsExpression == "(\"net income\" \"tax\"* OR \"vat\") NOT \"draft\"")
        #expect(q.highlightTerms == [.phrase(["net", "income"]), .word("tax", prefix: true), .word("vat", prefix: false)])
    }

    @Test func near() {
        #expect(QueryParser.parse("bank NEAR/5 loan").ftsExpression == "NEAR(\"bank\" \"loan\", 5)")
    }

    @Test func diacriticsFolded() {
        #expect(QueryParser.parse("Café").ftsExpression == "\"cafe\"")
    }

    @Test func onlyNegativesIsEmpty() {
        #expect(QueryParser.parse("-draft").ftsExpression == nil)
        #expect(QueryParser.parse("   ").ftsExpression == nil)
    }
}

// MARK: - End to end

@Suite struct EndToEndTests {
    @Test func pdfTextLayerSearchAndHighlight() async throws {
        let dir = try tempDir()
        let pdf = dir.appendingPathComponent("report.pdf")
        makePDF(["Quarterly report overview", "The net income rose sharply in the third quarter"], at: pdf)

        let db = try Database(path: ":memory:")
        let outcomes = await IngestPipeline(database: db).ingest([dir])
        #expect(outcomes.count == 1)

        let hits = try db.search("\"net income\"")
        #expect(hits.count == 1)
        #expect(hits.first?.pageNumber == 1)
        #expect(hits.first?.snippet.contains("\u{2}net income\u{3}") == true)  // FTS5 marks the whole phrase

        let rects = try db.highlightRects(documentId: hits[0].document.id, pageNumber: 1,
                                          query: QueryParser.parse("\"net income\""))
        #expect(rects.count == 2)
        // Text was drawn at y = 700 on a 792-pt page, starting at x = 72.
        for r in rects {
            #expect(abs(r.midY - 700.0 / 792.0) < 0.03)
            #expect(r.minX > 72.0 / 612.0 - 0.01)
        }
        #expect(rects[0].minX < rects[1].minX)

        // Re-ingesting an unchanged file is skipped.
        let again = await IngestPipeline(database: db).ingest([pdf])
        if case .unchanged = again.first {} else { Issue.record("expected unchanged, got \(again)") }
    }

    @Test func prefixAndExclusion() async throws {
        let dir = try tempDir()
        makePDF(["invoice for march"], at: dir.appendingPathComponent("a.pdf"))
        makePDF(["invoices draft"], at: dir.appendingPathComponent("b.pdf"))
        let db = try Database(path: ":memory:")
        await IngestPipeline(database: db).ingest([dir])

        #expect(try db.search("invoice*").count == 2)
        #expect(try db.search("invoice* -draft").map(\.document.title) == ["a"])
    }

    @Test func imageOCRSearchAndHighlight() async throws {
        let dir = try tempDir()
        let png = dir.appendingPathComponent("receipt.png")
        try makePNG("Total amount due 4200 EUR", at: png)

        let db = try Database(path: ":memory:")
        let outcomes = await IngestPipeline(database: db).ingest([png])
        if case .failed(_, let why) = outcomes.first { Issue.record("OCR failed: \(why)") }

        let hits = try db.search("amount")
        #expect(hits.count == 1)
        let rects = try db.highlightRects(documentId: hits[0].document.id, pageNumber: 0,
                                          query: QueryParser.parse("amount"))
        #expect(rects.count == 1)
        // Text baseline at y = 120 of 300 px; the word box should sit around there.
        if let r = rects.first { #expect(r.minY < 0.6 && r.maxY > 0.35) }
    }

    @Test func plainTextHighlightRanges() async throws {
        let dir = try tempDir()
        let txt = dir.appendingPathComponent("notes.md")
        try "Meeting notes: the Résumé is due Friday.".write(to: txt, atomically: true, encoding: .utf8)
        let db = try Database(path: ":memory:")
        await IngestPipeline(database: db).ingest([txt])

        let hits = try db.search("resume")
        #expect(hits.count == 1)
        let text = try #require(try db.pageText(documentId: hits[0].document.id, pageNumber: 0))
        let ranges = TextHighlighter.ranges(in: text, query: QueryParser.parse("resume"))
        #expect(ranges.map { (text as NSString).substring(with: $0) } == ["Résumé"])
    }
}

// MARK: - Options, encodings, tree, file moves

@Suite struct LibraryManagementTests {
    @Test func nonUTF8CSVIsIndexed() async throws {
        let dir = try tempDir()
        let csv = dir.appendingPathComponent("export.csv")
        try "city,amount\nZürich,12\n".data(using: .isoLatin1)!.write(to: csv)
        let db = try Database(path: ":memory:")
        let outcomes = await IngestPipeline(database: db).ingest([csv])
        if case .failed(_, let why) = outcomes.first { Issue.record("failed: \(why)") }
        #expect(try db.search("zurich").count == 1)
    }

    @Test func excludeExtensionsAndSizeLimit() async throws {
        let dir = try tempDir()
        try "small note".write(to: dir.appendingPathComponent("a.md"), atomically: true, encoding: .utf8)
        try "x,y".write(to: dir.appendingPathComponent("b.csv"), atomically: true, encoding: .utf8)
        try String(repeating: "big ", count: 5000).write(to: dir.appendingPathComponent("c.txt"),
                                                         atomically: true, encoding: .utf8)
        let scanned = IngestPipeline.scan([dir])
        #expect(scanned.count == 3)
        let summary = ExtensionSummary.summarize(scanned)
        #expect(Set(summary.map(\.fileExtension)) == ["md", "csv", "txt"])

        let options = IngestOptions(excludedExtensions: ["csv"], maxFileSize: 1000)
        #expect(scanned.filter(options.allows).map(\.url.lastPathComponent) == ["a.md"])

        let db = try Database(path: ":memory:")
        await IngestPipeline(database: db).ingest([dir], options: options)
        #expect(try db.allDocuments().map(\.title) == ["a"])
    }

    @Test func folderTreeCollapsesCommonAncestorAndChains() {
        func doc(_ id: Int64, _ path: String) -> Document {
            Document(id: id, path: path, kind: .pdf, title: "", pageCount: 1)
        }
        let tree = LibraryTree.build([
            doc(1, "/Users/k/Papers/b.pdf"),
            doc(2, "/Users/k/Papers/2024/Q1/x.pdf"),
            doc(3, "/Users/k/Papers/2024/Q1/y.pdf"),
            doc(4, "/Users/k/Papers/A.pdf"),
        ])
        #expect(tree.count == 1)
        let root = tree[0]
        #expect(root.id == "/Users/k/Papers" && root.name == "Papers" && root.fileCount == 4)
        // Folders first, single-folder chain collapsed, files sorted.
        #expect(root.children.map(\.name) == ["2024/Q1", "A.pdf", "b.pdf"])
        #expect(root.children[0].id == "/Users/k/Papers/2024/Q1")
        #expect(root.children[0].children.map(\.name) == ["x.pdf", "y.pdf"])
    }

    @Test func movePathAndRemoveFolder() async throws {
        let dir = try tempDir()
        let sub = dir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try "alpha".write(to: sub.appendingPathComponent("one.txt"), atomically: true, encoding: .utf8)
        try "beta".write(to: dir.appendingPathComponent("two.txt"), atomically: true, encoding: .utf8)
        let db = try Database(path: ":memory:")
        await IngestPipeline(database: db).ingest([dir])

        let one = try #require(try db.allDocuments().first { $0.title == "one" })
        let newPath = (one.path as NSString).deletingLastPathComponent + "/renamed.txt"
        try db.updatePath(documentId: one.id, to: newPath)
        let moved = try #require(try db.document(id: one.id))
        #expect(moved.path == newPath && moved.title == "renamed")
        #expect(try db.search("alpha").first?.document.title == "renamed")   // index kept

        let subPath = (one.path as NSString).deletingLastPathComponent
        #expect(try db.removeDocuments(inFolder: subPath) == 1)
        #expect(try db.allDocuments().map(\.title) == ["two"])
        #expect(try db.search("alpha").isEmpty)
    }
}

// MARK: - Folder watching

@Suite struct WatchingTests {
    /// Collects watcher events from FSEvents' queue.
    final class EventBox: @unchecked Sendable {
        private var events: [FolderWatcher.Event] = []
        private let lock = NSLock()
        func add(_ e: [FolderWatcher.Event]) { lock.lock(); events += e; lock.unlock() }
        func drain() -> [FolderWatcher.Event] { lock.lock(); defer { events = []; lock.unlock() }; return events }
    }

    /// Polls for up to `seconds`, syncing whatever events arrived, until `done` is true.
    func waitUntil(_ seconds: Double, box: EventBox, pipeline: IngestPipeline,
                   _ done: () throws -> Bool) async throws -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let events = box.drain()
            if !events.isEmpty { await pipeline.sync(events, options: IngestOptions()) }
            if try done() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    @Test func watcherPicksUpNewAndDeletedFiles() async throws {
        let dir = try tempDir().resolvingSymlinksInPath()
        let db = try Database(path: ":memory:")
        let pipeline = IngestPipeline(database: db)
        let box = EventBox()
        let watcher = FolderWatcher(paths: [dir.path], latency: 0.2) { box.add($0) }
        defer { watcher.stop() }

        try await Task.sleep(for: .milliseconds(300))   // let the stream start
        let file = dir.appendingPathComponent("new note.md")
        try "watched content arrives".write(to: file, atomically: true, encoding: .utf8)
        #expect(try await waitUntil(5, box: box, pipeline: pipeline) { try !db.search("watched").isEmpty })

        try FileManager.default.removeItem(at: file)
        #expect(try await waitUntil(5, box: box, pipeline: pipeline) { try db.allDocuments().isEmpty })
    }

    @Test func reconcileCatchesUpAndSkipsUnchanged() async throws {
        let dir = try tempDir().resolvingSymlinksInPath()
        let a = dir.appendingPathComponent("a.txt"), b = dir.appendingPathComponent("b.txt")
        try "first".write(to: a, atomically: true, encoding: .utf8)
        try "second".write(to: b, atomically: true, encoding: .utf8)
        let db = try Database(path: ":memory:")
        let pipeline = IngestPipeline(database: db)
        await pipeline.reconcile(folder: dir.path, options: IngestOptions())
        #expect(try db.allDocuments().count == 2)

        // Unchanged → skipped via size+date stamp; deleted → removed; new → added.
        try FileManager.default.removeItem(at: b)
        try "third".write(to: dir.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
        let r = await pipeline.reconcile(folder: dir.path, options: IngestOptions())
        #expect(r.removed == 1)
        #expect(Set(try db.allDocuments().map(\.title)) == ["a", "c"])
        let unchanged = r.outcomes.filter { if case .unchanged = $0 { true } else { false } }.count
        #expect(unchanged == 1)
    }
}

// MARK: - Libraries

@Suite struct LibraryStoreTests {
    @Test func librariesAreSeparateIndexes() async throws {
        let root = try tempDir()
        let store = try LibraryStore(root: root)
        #expect(store.libraries.map(\.name) == ["Library"])

        let research = try store.create(name: "  Research Papers ")
        #expect(research.name == "Research Papers")
        #expect(store.library(named: "research papers")?.id == research.id)

        let docs = try tempDir()
        try "quantum entanglement".write(to: docs.appendingPathComponent("paper.txt"), atomically: true, encoding: .utf8)
        try "grocery list".write(to: docs.appendingPathComponent("shopping.txt"), atomically: true, encoding: .utf8)

        let personalDB = try store.open(store.libraries[0])
        let researchDB = try store.open(research)
        await IngestPipeline(database: researchDB).ingest([docs.appendingPathComponent("paper.txt")])
        await IngestPipeline(database: personalDB).ingest([docs.appendingPathComponent("shopping.txt")])

        // Each search sees only its own library.
        #expect(try researchDB.search("quantum").count == 1)
        #expect(try researchDB.search("grocery").isEmpty)
        #expect(try personalDB.search("grocery").count == 1)
        #expect(try personalDB.search("quantum").isEmpty)

        // The list survives reopening; rename and delete work; the last one can't be deleted.
        try store.rename(id: research.id, to: "Papers")
        let reopened = try LibraryStore(root: root)
        #expect(reopened.libraries.map(\.name) == ["Library", "Papers"])
        try reopened.delete(id: research.id)
        #expect(!FileManager.default.fileExists(atPath: reopened.databaseURL(for: research).path))
        #expect(throws: LibraryStore.Failure.self) { try reopened.delete(id: reopened.libraries[0].id) }
    }
}

// MARK: - Duplicates

@Suite struct DuplicateTests {
    @Test func findsIdenticalAndSameTextGroups() async throws {
        let dir = try tempDir()
        let text = "The quick brown fox jumps over the lazy dog near the river bank today"
        try text.write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("copy"), withIntermediateDirectories: true)
        try text.write(to: dir.appendingPathComponent("copy/a.txt"), atomically: true, encoding: .utf8)
        // Same words, different bytes (case, punctuation, line breaks).
        try "THE QUICK, brown fox —\njumps over the lazy dog; near the river bank today!"
            .write(to: dir.appendingPathComponent("b.md"), atomically: true, encoding: .utf8)
        try "Something else entirely with enough words to count as a real document here"
            .write(to: dir.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)

        let db = try Database(path: ":memory:")
        await IngestPipeline(database: db).ingest([dir])
        let groups = try db.findDuplicates(minimumWords: 5)

        let identical = groups.filter { $0.kind == .identical }
        #expect(identical.count == 1)
        #expect(identical.first?.files.count == 2)
        #expect(identical.first?.reclaimable == Int64(text.utf8.count))

        let sameText = groups.filter { $0.kind == .sameText }
        #expect(sameText.count == 1)
        #expect(Set(sameText.first?.files.map { $0.document.url.lastPathComponent } ?? []) == ["a.txt", "b.md"])

        // Removing one copy dissolves the identical group.
        let id = try #require(identical.first?.files.first?.document.id)
        #expect(identical.first?.removing([id]) == nil)
    }
}

// MARK: - Compact storage

@Suite struct CompactStorageTests {
    @Test func boxCodecRoundTripsWithinQuantization() {
        var rects: [CGRect] = []
        for line in 0..<40 {
            for word in 0..<12 {
                rects.append(CGRect(x: 0.1 + Double(word) * 0.06, y: 0.9 - Double(line) * 0.02,
                                    width: 0.05, height: 0.012))
            }
        }
        rects[5] = .zero
        let data = BoxCodec.encode(rects)
        let back = BoxCodec.decode(data, count: rects.count)
        #expect(back.count == rects.count)
        for (a, b) in zip(rects, back) {
            #expect(abs(a.minX - b.minX) < 1e-4 && abs(a.minY - b.minY) < 1e-4)
            #expect(abs(a.width - b.width) < 1e-4 && abs(a.height - b.height) < 1e-4)
        }
        #expect(back[5] == .zero)
        #expect(data.count < rects.count * 4)   // well under 4 bytes per word for regular layouts
    }

    @Test func alignSkipsMissingAndExtraBoxes() {
        let tokens = Tokenizer.tokens(in: "alpha beta gamma delta")
        let r = { (x: Double) in CGRect(x: x, y: 0, width: 0.1, height: 0.1) }
        // "beta" has no box; an unexpected extra box precedes "delta".
        let words = [WordBox(token: "alpha", rect: r(0.1)), WordBox(token: "gamma", rect: r(0.3)),
                     WordBox(token: "stray", rect: r(0.9)), WordBox(token: "delta", rect: r(0.4))]
        let aligned = BoxCodec.align(words, to: tokens)
        #expect(aligned.map(\.minX) == [0.1, 0, 0.3, 0.4])
    }

    @Test func upgradesOldPerWordRowsToCompactBoxes() throws {
        let file = try tempDir().appendingPathComponent("old.sqlite").path
        do {   // a v2 library with the old word table
            let old = try Database(path: file, upTo: 2)
            try old.sync { c in
                try c.run("INSERT INTO document (path, kind, title, contentHash, pageCount, addedAt) VALUES ('/x.pdf','pdf','x','h',1,0)")
                try c.run("INSERT INTO page (documentId, number, text, source) VALUES (1, 0, 'Net income rose', 'textLayer')")
                for (i, t) in ["net", "income", "rose"].enumerated() {
                    try c.run("INSERT INTO word VALUES (1, ?, ?, ?, 0.5, 0.1, 0.02)", [i, t, 0.1 + Double(i) * 0.2])
                }
            }
        }
        let db = try Database(path: file)   // upgrades to v3
        let rects = try db.highlightRects(documentId: 1, pageNumber: 0, query: QueryParser.parse("\"net income\""))
        #expect(rects.count == 2)
        #expect(abs((rects.first?.minX ?? 0) - 0.1) < 1e-4)
        #expect(try db.stats().words == 3)
        let hasWordTable = try db.sync { c in
            try c.query("SELECT count(*) FROM sqlite_master WHERE name = 'word'") { $0.int(0) }.first ?? 0
        }
        #expect(hasWordTable == 0)
        #expect(try db.search("income").count == 1)
    }
}

// MARK: - LAN server

@Suite struct LANServerTests {
    func get(_ url: String, key: String? = nil) async throws -> (Int, Data, HTTPURLResponse) {
        var req = URLRequest(url: URL(string: url)!)
        if let key { req.setValue(key, forHTTPHeaderField: "X-Kontext-Key") }
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        let (data, resp) = try await session.data(for: req)
        let http = resp as! HTTPURLResponse
        return (http.statusCode, data, http)
    }

    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    @Test func searchPagesAndFilesOverHTTP() async throws {
        let dir = try tempDir()
        let pdf = dir.appendingPathComponent("report.pdf")
        makePDF(["Quarterly overview", "The net income rose sharply"], at: pdf)
        let db = try Database(path: ":memory:")
        await IngestPipeline(database: db).ingest([pdf])
        let shared = [SharedLibrary(id: "lib1", name: "Test", database: db)]
        let server = LANServer(port: 0, accessKey: "SECRETKEY2") { shared }
        let port = try await server.start()
        defer { server.stop() }
        let base = "http://127.0.0.1:\(port)"

        // Without the code: login page, and the API refuses.
        let (s0, page0, _) = try await get(base + "/")
        #expect(s0 == 200 && String(decoding: page0, as: UTF8.self).contains("access code"))
        #expect(try await get(base + "/api/search?lib=lib1&q=income").0 == 401)
        #expect(try await get(base + "/api/search?lib=lib1&q=income", key: "WRONGKEY99").0 == 401)

        // Login sets a cookie and redirects.
        let (s1, _, r1) = try await get(base + "/login?key=secretkey2")
        #expect(s1 == 302)
        #expect((r1.value(forHTTPHeaderField: "Set-Cookie") ?? "").contains("kontext_key=SECRETKEY2"))

        // Search.
        let (s2, body, _) = try await get(base + "/api/search?lib=lib1&q=%22net%20income%22", key: "SECRETKEY2")
        #expect(s2 == 200)
        let json = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        let hits = json["hits"] as! [[String: Any]]
        #expect(hits.count == 1 && hits[0]["page"] as? Int == 1)
        let doc = hits[0]["doc"] as! Int

        // Page image with highlights, and the original file.
        let (s3, jpeg, r3) = try await get(base + "/api/page?lib=lib1&doc=\(doc)&page=1&q=income&w=600", key: "SECRETKEY2")
        #expect(s3 == 200 && r3.value(forHTTPHeaderField: "Content-Type") == "image/jpeg")
        #expect(jpeg.starts(with: [0xFF, 0xD8]))
        let (s4, file, r4) = try await get(base + "/api/file?lib=lib1&doc=\(doc)", key: "SECRETKEY2")
        let original = try Data(contentsOf: pdf)
        #expect(s4 == 200 && file == original)
        #expect(r4.value(forHTTPHeaderField: "Content-Type") == "application/pdf")

        // Only indexed documents of shared libraries are reachable.
        #expect(try await get(base + "/api/file?lib=lib1&doc=999", key: "SECRETKEY2").0 == 404)
        #expect(try await get(base + "/api/file?lib=other&doc=\(doc)", key: "SECRETKEY2").0 == 404)
        #expect(try await get(base + "/etc/passwd", key: "SECRETKEY2").0 == 404)
    }

    @Test func accessKeysAreUnambiguous() {
        let k = LANServer.makeAccessKey()
        #expect(k.count == 10)
        #expect(k.allSatisfy { !"01OIL".contains($0) })
        #expect(LANServer.constantTimeEqual("ABC", "ABC") && !LANServer.constantTimeEqual("ABC", "ABD"))
        #expect(!LANServer.constantTimeEqual("", ""))
    }
}

// MARK: - Email

@Suite struct EmailTests {
    func pdfData(_ text: String) throws -> Data {
        let url = try tempDir().appendingPathComponent("a.pdf")
        makePDF([text], at: url)
        return try Data(contentsOf: url)
    }

    @Test func parsesMultipartWithEncodingsAndAttachment() async throws {
        let pdf = try pdfData("Quarterly budget forecast spreadsheet").base64EncodedString(options: .lineLength76Characters)
        let eml = """
        From: =?UTF-8?B?SsO8cmdlbiBNw7xsbGVy?= <jm@example.org>\r
        To: Kinh <k@example.org>\r
        Subject: =?iso-8859-1?Q?Gr=FC=DFe_aus?= Heidelberg\r
        Date: Tue, 3 Dec 2024 14:05:00 +0100 (CET)\r
        MIME-Version: 1.0\r
        Content-Type: multipart/mixed; boundary="outer"\r
        \r
        --outer\r
        Content-Type: multipart/alternative; boundary="inner"\r
        \r
        --inner\r
        Content-Type: text/plain; charset=utf-8\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        Hallo, die Stra=C3=9Fe ist gesperrt. Ein sehr langer Satz der umgebroch=\r
        en wird.\r
        --inner\r
        Content-Type: text/html; charset=utf-8\r
        \r
        <p>HTML version</p>\r
        --inner--\r
        --outer\r
        Content-Type: application/pdf; name="report.pdf"\r
        Content-Disposition: attachment; filename*=UTF-8''Bericht%20%C3%BCber.pdf\r
        Content-Transfer-Encoding: base64\r
        \r
        \(pdf)\r
        --outer--\r
        """
        let mail = EmailParser.parse(Data(eml.utf8))
        #expect(mail.subject == "Grüße aus Heidelberg")
        #expect(mail.fromName == "Jürgen Müller")
        #expect(mail.body == "Hallo, die Straße ist gesperrt. Ein sehr langer Satz der umgebrochen wird.")
        #expect(mail.attachments.map(\.filename) == ["Bericht über.pdf"])
        #expect(mail.date != nil)

        // Indexed: message on page 0, attachment text on page 1; title and sender stored.
        let dir = try tempDir()
        let file = dir.appendingPathComponent("143842.eml")
        try Data(eml.utf8).write(to: file)
        let db = try Database(path: ":memory:")
        await IngestPipeline(database: db).ingest([file])
        let doc = try #require(try db.allDocuments().first)
        #expect(doc.kind == .email && doc.title == "Grüße aus Heidelberg" && doc.pageCount == 2)
        #expect(doc.subtitle?.hasPrefix("Jürgen Müller · ") == true)
        #expect(try db.search("Straße").first?.pageNumber == 0)     // ß kept, as in the index
        #expect(try db.search("budget forecast").first?.pageNumber == 1)
        #expect(try db.search("muller").count == 1)   // sender is searchable
    }

    @Test func htmlOnlyAndEmlx() throws {
        let html = "Subject: News\nContent-Type: text/html; charset=windows-1252\n\n<html><head><style>p{color:red}</style></head><body><p>Caf&eacute; &amp; more</p><script>x()</script><div>Line&nbsp;two</div></body></html>"
        let mail = EmailParser.parse(Data(html.utf8))
        #expect(mail.body == "Café & more\nLine two")

        let inner = "Subject: Apple Mail\n\nBody text here"
        let emlx = "\(inner.utf8.count)\n\(inner)<?xml version=\"1.0\"?><plist></plist>"
        let url = try tempDir().appendingPathComponent("1.emlx")
        try Data(emlx.utf8).write(to: url)
        let parsed = try EmailParser.parse(url: url)
        #expect(parsed.subject == "Apple Mail" && parsed.body == "Body text here")
    }

    @Test func mailboxFoldersShowCleanly() {
        func mail(_ id: Int64, _ path: String, _ title: String, _ t: Double) -> Document {
            Document(id: id, path: path, kind: .email, title: title, pageCount: 1, date: Date(timeIntervalSince1970: t))
        }
        let base = "/m/IMAP/me%40gmail.com@imap.gmail.com"
        let tree = LibraryTree.build([
            mail(1, base + "/INBOX.mailbox/Messages/1.eml", "Old", 100),
            mail(2, base + "/INBOX.mailbox/Messages/2.eml", "New", 200),
            mail(3, base + "/[Gmail].mailbox/Bin.mailbox/Messages/3.eml", "Binned", 50),
            mail(4, base + "/[Gmail].mailbox/Messages/4.eml", "All", 60),
        ])
        let root = try! #require(tree.first)
        #expect(root.name == "me@gmail.com@imap.gmail.com")
        let inbox = try! #require(root.children.first { $0.name == "INBOX" })
        #expect(inbox.children.map(\.name) == ["New", "Old"])          // subjects, newest first
        let gmail = try! #require(root.children.first { $0.name == "[Gmail]" })
        #expect(gmail.children.map(\.name) == ["Bin", "All"])          // folder first, Messages level hidden
    }
}
