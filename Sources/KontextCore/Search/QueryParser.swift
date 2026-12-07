import Foundation

/// User query syntax → FTS5 MATCH expression, plus the terms to highlight.
///
///   invoice 2024          both words (AND)
///   "net income"          exact phrase
///   invoic*               prefix
///   tax OR vat            either
///   -draft / NOT draft    exclude
///   bank NEAR/5 loan      within 5 words (NEAR alone = 10)
public struct ParsedQuery: Equatable, Sendable {
    public enum Term: Equatable, Sendable {
        case word(String, prefix: Bool)
        case phrase([String])

        var fts: String {
            switch self {
            case .word(let w, let prefix): return "\"\(w)\"" + (prefix ? "*" : "")
            case .phrase(let ws): return "\"\(ws.joined(separator: " "))\""
            }
        }
    }

    /// FTS5 expression, or nil when nothing searchable remains (e.g. only exclusions).
    public let ftsExpression: String?
    /// Positive terms, used to highlight matches in the viewer.
    public let highlightTerms: [Term]
}

public enum QueryParser {
    public static func parse(_ input: String) -> ParsedQuery {
        var parts: [String] = []          // positive expression pieces, may include "OR"
        var negatives: [String] = []
        var highlights: [ParsedQuery.Term] = []
        var negateNext = false
        var pendingNear: (lhs: String, distance: Int)?

        func addPositive(_ term: ParsedQuery.Term) {
            highlights.append(term)
            if let near = pendingNear {
                parts.append("NEAR(\(near.lhs) \(term.fts), \(near.distance))")
                pendingNear = nil
            } else {
                parts.append(term.fts)
            }
        }

        for raw in lex(input) {
            if !raw.quoted {
                let upper = raw.text.uppercased()
                if upper == "OR" {
                    if let last = parts.last, last != "OR" { parts.append("OR") }
                    continue
                }
                if upper == "AND" { continue }
                if upper == "NOT" { negateNext = true; continue }
                if upper == "NEAR" || upper.hasPrefix("NEAR/") {
                    let n = Int(upper.dropFirst(5)) ?? 10
                    if let last = parts.last, last != "OR" { pendingNear = (parts.removeLast(), n) }
                    continue
                }
            }

            var text = raw.text
            var negative = negateNext
            negateNext = false
            if !raw.quoted, text.hasPrefix("-"), text.count > 1 { negative = true; text.removeFirst() }
            let prefix = !raw.quoted && text.hasSuffix("*")
            let tokens = Tokenizer.tokens(in: text).map(\.normalized)
            guard !tokens.isEmpty else { continue }

            let term: ParsedQuery.Term = tokens.count == 1
                ? .word(tokens[0], prefix: prefix)
                : .phrase(tokens)
            if negative { negatives.append(term.fts) } else { addPositive(term) }
        }

        if let near = pendingNear { parts.append(near.lhs) }  // dangling NEAR: keep left side
        while parts.last == "OR" { parts.removeLast() }

        guard !parts.isEmpty else { return ParsedQuery(ftsExpression: nil, highlightTerms: []) }
        var expr = parts.joined(separator: " ")
        if !negatives.isEmpty {
            expr = "(\(expr))" + negatives.map { " NOT \($0)" }.joined()
        }
        return ParsedQuery(ftsExpression: expr, highlightTerms: highlights)
    }

    private struct Lexeme { let text: String; let quoted: Bool }

    /// Splits on whitespace, keeping "quoted phrases" together.
    private static func lex(_ s: String) -> [Lexeme] {
        var out: [Lexeme] = []
        var current = ""
        var inQuote = false
        func flush(quoted: Bool) {
            if !current.isEmpty || quoted { out.append(Lexeme(text: current, quoted: quoted)) }
            current = ""
        }
        for ch in s {
            if ch == "\"" {
                if inQuote { flush(quoted: true) } else { flush(quoted: false) }
                inQuote.toggle()
            } else if ch.isWhitespace && !inQuote {
                flush(quoted: false)
            } else {
                current.append(ch)
            }
        }
        flush(quoted: inQuote)
        return out.filter { !$0.text.isEmpty }
    }
}
