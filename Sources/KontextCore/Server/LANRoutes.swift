import Foundation
import UniformTypeIdentifiers

/// The JSON API and page/file endpoints behind the access code.
///
///   GET /                                     web app
///   GET /api/libraries                        shared libraries
///   GET /api/search?lib=&q=                   hits with snippets
///   GET /api/doc?lib=&doc=&q=                 document info + pages that match
///   GET /api/page?lib=&doc=&page=&q=&w=       page image (JPEG) with highlights drawn in
///   GET /api/text?lib=&doc=&q=                text document + highlight ranges
///   GET /api/file?lib=&doc=[&download=1]      the original file
struct LANRoutes {
    let libraries: [SharedLibrary]

    func respond(_ r: HTTPRequest) -> HTTPResponse {
        do {
            switch r.path {
            case "/": return .html(WebApp.app)
            case "/manifest.webmanifest": return manifest()
            case "/api/libraries": return try librariesList()
            case "/api/search": return try search(r)
            case "/api/doc": return try docInfo(r)
            case "/api/page": return try pageImage(r)
            case "/api/text": return try text(r)
            case "/api/file": return try file(r)
            default: return .text("Not found", status: 404)
            }
        } catch let e as RouteError {
            return .json(["error": e.message], status: e.status)
        } catch {
            return .json(["error": "\(error.localizedDescription)"], status: 500)
        }
    }

    struct RouteError: Error { let status: Int; let message: String }

    private func library(_ r: HTTPRequest) throws -> SharedLibrary {
        let lib = r.query["lib"].map { id in libraries.first { $0.id == id } } ?? libraries.first
        guard let lib else { throw RouteError(status: 404, message: "library not shared") }
        return lib
    }

    private func document(_ r: HTTPRequest) throws -> (SharedLibrary, Document) {
        let lib = try library(r)
        guard let id = r.query["doc"].flatMap(Int64.init), let doc = try lib.database.document(id: id)
        else { throw RouteError(status: 404, message: "document not found") }
        return (lib, doc)
    }

    // MARK: - Endpoints

    private struct LibraryJSON: Encodable { let id: String; let name: String; let documents: Int; let pages: Int }

    private func librariesList() throws -> HTTPResponse {
        .json(try libraries.map { lib in
            let s = try lib.database.stats()
            return LibraryJSON(id: lib.id, name: lib.name, documents: s.documents, pages: s.pages)
        })
    }

    private struct HitJSON: Encodable {
        let doc: Int64, title: String, file: String, folder: String, kind: String, subtitle: String?
        let page: Int, pageCount: Int, snippet: String
    }
    private struct SearchJSON: Encodable { let hits: [HitJSON]; let ms: Double }

    private func search(_ r: HTTPRequest) throws -> HTTPResponse {
        let lib = try library(r)
        let q = QueryParser.parse(r.query["q"] ?? "")
        let start = Date()
        let hits = try lib.database.search(q, limit: min(max(r.int("limit") ?? 100, 1), 500))
        return .json(SearchJSON(hits: hits.map { h in
            HitJSON(doc: h.document.id, title: h.document.title, file: h.document.url.lastPathComponent,
                    folder: h.document.url.deletingLastPathComponent().lastPathComponent,
                    kind: h.document.kind.rawValue, subtitle: h.document.subtitle, page: h.pageNumber, pageCount: h.document.pageCount,
                    snippet: h.snippet)
        }, ms: Date().timeIntervalSince(start) * 1000))
    }

    private struct DocJSON: Encodable {
        let doc: Int64, title: String, file: String, kind: String, pageCount: Int, matchPages: [Int], size: Int64
    }

    private func docInfo(_ r: HTTPRequest) throws -> HTTPResponse {
        let (lib, doc) = try document(r)
        let q = QueryParser.parse(r.query["q"] ?? "")
        let size = (try? doc.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
        return .json(DocJSON(doc: doc.id, title: doc.title, file: doc.url.lastPathComponent, kind: doc.kind.rawValue,
                             pageCount: doc.pageCount,
                             matchPages: (try? lib.database.matchingPages(documentId: doc.id, query: q)) ?? [],
                             size: Int64(size)))
    }

    private func pageImage(_ r: HTTPRequest) throws -> HTTPResponse {
        let (lib, doc) = try document(r)
        guard doc.kind == .pdf || doc.kind == .image else {
            throw RouteError(status: 400, message: "text documents have no page images")
        }
        let page = min(max(r.int("page") ?? 0, 0), max(doc.pageCount - 1, 0))
        let q = QueryParser.parse(r.query["q"] ?? "")
        let rects = (try? lib.database.highlightRects(documentId: doc.id, pageNumber: page, query: q)) ?? []
        let width = min(max(r.int("w") ?? 1200, 300), 2400)
        guard let jpeg = PageRenderer.jpeg(doc, page: page, highlights: rects, width: width) else {
            throw RouteError(status: 404, message: "cannot render page (file missing?)")
        }
        return HTTPResponse(status: 200, headers: [("Content-Type", "image/jpeg"),
                                                  ("Cache-Control", "private, max-age=300")], body: jpeg)
    }

    private struct TextJSON: Encodable { let text: String; let ranges: [[Int]]; let truncated: Bool }

    private func text(_ r: HTTPRequest) throws -> HTTPResponse {
        let (lib, doc) = try document(r)
        let page = min(max(r.int("page") ?? 0, 0), max(doc.pageCount - 1, 0))   // emails: 0 = message, 1… = attachments
        var text = try lib.database.pageText(documentId: doc.id, pageNumber: page) ?? ""
        let limit = 2_000_000
        let truncated = (text as NSString).length > limit
        if truncated { text = (text as NSString).substring(to: limit) }
        let ranges = TextHighlighter.ranges(in: text, query: QueryParser.parse(r.query["q"] ?? ""))
        return .json(TextJSON(text: text, ranges: ranges.map { [$0.location, $0.length] }, truncated: truncated))
    }

    private func file(_ r: HTTPRequest) throws -> HTTPResponse {
        let (_, doc) = try document(r)
        guard let data = try? Data(contentsOf: doc.url, options: .mappedIfSafe) else {
            throw RouteError(status: 404, message: "file no longer exists on the Mac")
        }
        let type = UTType(filenameExtension: doc.url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        let name = doc.url.lastPathComponent
        let encoded = name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "file"
        let ascii = String(name.unicodeScalars.map { $0.isASCII && $0 != "\"" ? Character($0) : "_" })
        let disposition = r.query["download"] == "1" ? "attachment" : "inline"
        // Text-like files are sent as plain text, so HTML documents are never rendered by the browser.
        let safeType = (type.hasPrefix("text/") || type.contains("html") || type.contains("xml") || type.contains("javascript"))
            ? "text/plain; charset=utf-8" : type
        return HTTPResponse(status: 200, headers: [
            ("Content-Type", safeType),
            ("Content-Disposition", "\(disposition); filename=\"\(ascii)\"; filename*=UTF-8''\(encoded)"),
            ("Cache-Control", "private, max-age=60"),
            ("Content-Security-Policy", "sandbox"),
        ], body: data)
    }

    private func manifest() -> HTTPResponse {
        let json = ##"{"name":"Kontext","short_name":"Kontext","start_url":"/","display":"standalone","background_color":"#ffffff","theme_color":"#4b4fd6"}"##
        return HTTPResponse(status: 200, headers: [("Content-Type", "application/manifest+json")], body: Data(json.utf8))
    }
}
