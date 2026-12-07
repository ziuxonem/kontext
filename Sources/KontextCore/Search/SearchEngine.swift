import Foundation

extension Database {
    /// Full-text search over pages. Touches only the index and stored text, never the files.
    public func search(_ query: ParsedQuery, limit: Int = 200) throws -> [SearchHit] {
        guard let expr = query.ftsExpression else { return [] }
        return try sync { c in
            try c.query("""
                SELECT \(Self.documentColumns), p.number,
                       snippet(page_fts, 0, ?, ?, '…', 16),
                       bm25(page_fts)
                FROM page_fts
                JOIN page p ON p.id = page_fts.rowid
                JOIN document d ON d.id = p.documentId
                WHERE page_fts MATCH ?
                ORDER BY bm25(page_fts)
                LIMIT ?
                """, [SearchHit.matchStart, SearchHit.matchEnd, expr, limit]) { s in
                let n = Self.documentColumnCount
                return SearchHit(document: Self.document(s), pageNumber: Int(s.int(n)),
                                 snippet: s.text(n + 1), score: s.double(n + 2))
            }
        }
    }

    public func search(_ text: String, limit: Int = 200) throws -> [SearchHit] {
        try search(QueryParser.parse(text), limit: limit)
    }

    /// Page numbers in one document that match, for next/previous-hit navigation.
    public func matchingPages(documentId: Int64, query: ParsedQuery) throws -> [Int] {
        guard let expr = query.ftsExpression else { return [] }
        return try sync { c in
            try c.query("""
                SELECT p.number FROM page_fts JOIN page p ON p.id = page_fts.rowid
                WHERE page_fts MATCH ? AND p.documentId = ?
                ORDER BY p.number
                """, [expr, documentId]) { Int($0.int(0)) }
        }
    }
}
