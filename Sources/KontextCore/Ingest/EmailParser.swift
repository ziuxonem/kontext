import Foundation

/// A parsed email (RFC 5322 / MIME), as saved by MailMate and most mail apps (.eml),
/// or Apple Mail (.emlx).
public struct EmailMessage: Sendable {
    public struct Attachment: Sendable, Hashable {
        public let filename: String
        public let mimeType: String
        public let data: Data
    }

    public let subject: String
    public let from: String
    public let to: String
    public let cc: String
    public let date: Date?
    public let body: String
    public let attachments: [Attachment]

    /// "Name" from "Name <a@b.c>", or the address.
    public var fromName: String { EmailParser.displayName(from) }
}

public enum EmailParser {
    public static func parse(url: URL) throws -> EmailMessage {
        var data = try Data(contentsOf: url, options: .mappedIfSafe)
        if url.pathExtension.lowercased() == "emlx" { data = emlxPayload(data) }
        return parse(data)
    }

    public static func parse(_ data: Data) -> EmailMessage {
        let root = MIMEPart(data)
        var plain: String?
        var html: String?
        var attachments: [EmailMessage.Attachment] = []
        collect(root, plain: &plain, html: &html, attachments: &attachments)
        // Some senders put HTML in the "plain text" part; clean it the same way.
        if let p = plain, p.range(of: "(?i)</?(div|td|tr|table|span|p|br)\\b|&nbsp;", options: .regularExpression) != nil {
            plain = htmlToText(p)
        }
        let body = plain ?? html.map(htmlToText) ?? ""
        return EmailMessage(
            subject: decodeWords(root.header("subject") ?? ""),
            from: decodeWords(root.header("from") ?? ""),
            to: decodeWords(root.header("to") ?? ""),
            cc: decodeWords(root.header("cc") ?? ""),
            date: root.header("date").flatMap(parseDate),
            body: body.trimmingCharacters(in: .whitespacesAndNewlines),
            attachments: attachments)
    }

    /// Walks the MIME tree: first text/plain and text/html bodies, everything named is an attachment.
    private static func collect(_ part: MIMEPart, plain: inout String?, html: inout String?,
                                attachments: inout [EmailMessage.Attachment]) {
        let type = part.contentType
        if type.hasPrefix("multipart/") {
            for child in part.children { collect(child, plain: &plain, html: &html, attachments: &attachments) }
            return
        }
        let disposition = (part.header("content-disposition") ?? "").lowercased()
        let filename = part.filename
        let isAttachment = disposition.hasPrefix("attachment") || (filename != nil && !type.hasPrefix("text/"))
        if !isAttachment, type == "text/plain", plain == nil {
            plain = part.decodedText
        } else if !isAttachment, type == "text/html", html == nil {
            html = part.decodedText
        } else if let name = filename ?? (type == "message/rfc822" ? "message.eml" : nil) {
            attachments.append(.init(filename: name, mimeType: type, data: part.decodedBody))
        }
    }

    /// .emlx: first line is the byte length of the message that follows (then an Apple plist).
    static func emlxPayload(_ data: Data) -> Data {
        guard let nl = data.firstIndex(of: 0x0A),
              let n = Int(String(decoding: data[..<nl], as: UTF8.self).trimmingCharacters(in: .whitespaces)) else {
            return data
        }
        let start = data.index(after: nl)
        return data[start..<min(data.endIndex, start + n)]
    }

    // MARK: - Header helpers

    /// RFC 2047 encoded words, e.g. "=?UTF-8?B?w4RydHo=?=" or "=?iso-8859-1?Q?M=FCller?=".
    public static func decodeWords(_ s: String) -> String {
        guard s.contains("=?") else { return s.trimmingCharacters(in: .whitespaces) }
        let regex = try! NSRegularExpression(pattern: "=\\?([^?]+)\\?([BbQq])\\?([^?]*)\\?=(\\s+(?==\\?))?")
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let charset = ns.substring(with: m.range(at: 1))
            let mode = ns.substring(with: m.range(at: 2)).uppercased()
            let text = ns.substring(with: m.range(at: 3))
            let bytes: Data? = mode == "B"
                ? Data(base64Encoded: text, options: .ignoreUnknownCharacters) ?? Data(base64Encoded: text + "==")
                : quotedPrintable(Data(text.replacingOccurrences(of: "_", with: " ").utf8))
            out += bytes.map { decode($0, charset: charset) } ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out.trimmingCharacters(in: .whitespaces)
    }

    static func displayName(_ address: String) -> String {
        let s = address.split(separator: ",").first.map(String.init) ?? address
        if let lt = s.firstIndex(of: "<") {
            let name = s[..<lt].trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            if !name.isEmpty { return name }
            return s[s.index(after: lt)...].trimmingCharacters(in: CharacterSet(charactersIn: " >"))
        }
        return s.trimmingCharacters(in: .whitespaces)
    }

    static func parseDate(_ raw: String) -> Date? {
        var s = raw.replacingOccurrences(of: "\\s*\\([^)]*\\)", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let comma = s.firstIndex(of: ","), s.distance(from: s.startIndex, to: comma) <= 4 {
            s = String(s[s.index(after: comma)...]).trimmingCharacters(in: .whitespaces)
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm Z", "d MMM yy HH:mm:ss Z", "d MMM yyyy HH:mm:ss zzz"] {
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    // MARK: - Body decoding

    static func quotedPrintable(_ data: Data) -> Data {
        var out = Data(capacity: data.count)
        let b = [UInt8](data)
        var i = 0
        func hex(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: return c - 48
            case 65...70: return c - 55
            case 97...102: return c - 87
            default: return nil
            }
        }
        while i < b.count {
            if b[i] == 61 {   // "="
                if i + 1 < b.count, b[i + 1] == 10 { i += 2; continue }                       // soft break \n
                if i + 2 < b.count, b[i + 1] == 13, b[i + 2] == 10 { i += 3; continue }      // soft break \r\n
                if i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) {
                    out.append(h << 4 | l)
                    i += 3
                    continue
                }
            }
            out.append(b[i])
            i += 1
        }
        return out
    }

    static func decode(_ data: Data, charset: String?) -> String {
        if let cs = charset?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")).lowercased(), !cs.isEmpty {
            let cf = CFStringConvertIANACharSetNameToEncoding(cs as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: data, encoding: enc) { return s }
            }
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1252)
            ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// Fast HTML → readable text (thousands of emails, so no WebKit).
    static func htmlToText(_ html: String) -> String {
        var s = html
        for pattern in ["(?is)<!--.*?-->", "(?is)<head\\b.*?</head>", "(?is)<style\\b.*?</style>", "(?is)<script\\b.*?</script>"] {
            s = s.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "(?i)<br\\s*/?>|</(p|div|tr|li|h[1-6]|table|blockquote)>", with: "\n",
                                   options: .regularExpression)
        s = s.replacingOccurrences(of: "(?i)</t[dh]>", with: "\t", options: .regularExpression)
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: "[ \\t\\u00A0]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: " *\\n *", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let named: [String: String] = [
            "nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "shy": "",
            "ndash": "–", "mdash": "—", "hellip": "…", "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“",
            "euro": "€", "copy": "©", "reg": "®", "auml": "ä", "ouml": "ö", "uuml": "ü", "Auml": "Ä",
            "Ouml": "Ö", "Uuml": "Ü", "szlig": "ß", "eacute": "é", "egrave": "è", "agrave": "à", "bull": "•",
        ]
        let regex = try! NSRegularExpression(pattern: "&(#x[0-9a-fA-F]+|#[0-9]+|[a-zA-Z]+);")
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let name = ns.substring(with: m.range(at: 1))
            var replacement: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                replacement = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                replacement = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String(Character($0)) }
            } else {
                replacement = named[name]
            }
            out += replacement ?? ns.substring(with: m.range)
            last = m.range.location + m.range.length
        }
        return out + ns.substring(from: last)
    }
}

/// One MIME entity: headers plus (for multiparts) child parts.
struct MIMEPart {
    let headers: [(name: String, value: String)]
    let body: Data

    init(_ data: Data) {
        let (head, body) = Self.split(data)
        self.body = body
        // Unfold continuation lines, then split "Name: value".
        let text = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) ?? ""
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let l = line.hasSuffix("\r") ? String(line.dropLast()) : line
            if let first = l.first, first == " " || first == "\t", !lines.isEmpty {
                lines[lines.count - 1] += " " + l.trimmingCharacters(in: .whitespaces)
            } else {
                lines.append(l)
            }
        }
        headers = lines.compactMap { l in
            guard let colon = l.firstIndex(of: ":") else { return nil }
            return (l[..<colon].trimmingCharacters(in: .whitespaces).lowercased(),
                    l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
    }

    /// Headers end at the first empty line (CRLF or LF).
    private static func split(_ data: Data) -> (Data, Data) {
        let crlf = data.range(of: Data("\r\n\r\n".utf8))
        let lf = data.range(of: Data("\n\n".utf8))
        let r = [crlf, lf].compactMap { $0 }.min { $0.lowerBound < $1.lowerBound }
        guard let r else { return (data, Data()) }
        return (data[data.startIndex..<r.lowerBound], data[r.upperBound...])
    }

    func header(_ name: String) -> String? { headers.first { $0.name == name }?.value }

    var contentType: String {
        (header("content-type") ?? "text/plain").split(separator: ";").first
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? "text/plain"
    }

    func parameter(_ name: String, in headerName: String) -> String? {
        guard let value = header(headerName) else { return nil }
        var continued: [(Int, String)] = []
        var encoded = false
        for part in value.split(separator: ";").dropFirst() {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2 else { continue }
            let key = kv[0].lowercased()
            let val = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if key == name { return EmailParser.decodeWords(val) }
            // RFC 2231: name*=utf-8''..., name*0*=..., name*1*=...
            if key.hasPrefix(name + "*") {
                let rest = key.dropFirst(name.count + 1)
                let index = Int(rest.trimmingCharacters(in: CharacterSet(charactersIn: "*"))) ?? 0
                if key.hasSuffix("*") { encoded = true }
                continued.append((index, val))
            }
        }
        guard !continued.isEmpty else { return nil }
        var joined = continued.sorted { $0.0 < $1.0 }.map(\.1).joined()
        if encoded {
            var charset = "utf-8"
            let pieces = joined.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
            if pieces.count == 3 { charset = String(pieces[0]); joined = String(pieces[2]) }
            return EmailParser.decode(percentDecodedBytes(joined), charset: charset)
        }
        return joined
    }

    private func percentDecodedBytes(_ s: String) -> Data {
        var out = Data()
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == "%", let j = s.index(i, offsetBy: 3, limitedBy: s.endIndex),
               let byte = UInt8(s[s.index(after: i)..<j], radix: 16) {
                out.append(byte)
                i = j
            } else {
                out.append(contentsOf: Array(String(s[i]).utf8))
                i = s.index(after: i)
            }
        }
        return out
    }

    var filename: String? {
        let n = parameter("filename", in: "content-disposition") ?? parameter("name", in: "content-type")
        return n.flatMap { $0.isEmpty ? nil : ($0 as NSString).lastPathComponent }
    }

    var decodedBody: Data {
        switch (header("content-transfer-encoding") ?? "").lowercased() {
        case "base64": return Data(base64Encoded: body, options: .ignoreUnknownCharacters) ?? Data()
        case "quoted-printable": return EmailParser.quotedPrintable(body)
        default: return body
        }
    }

    var decodedText: String {
        EmailParser.decode(decodedBody, charset: parameter("charset", in: "content-type"))
    }

    var children: [MIMEPart] {
        guard let boundary = parameter("boundary", in: "content-type"), !boundary.isEmpty else { return [] }
        let delimiter = Data(("--" + boundary).utf8)
        var parts: [MIMEPart] = []
        var searchFrom = body.startIndex
        var partStart: Data.Index?
        while let r = body.range(of: delimiter, in: searchFrom..<body.endIndex) {
            // Only delimiters at the start of a line count.
            let atLineStart = r.lowerBound == body.startIndex || body[body.index(before: r.lowerBound)] == 0x0A
            if atLineStart {
                if let start = partStart {
                    var end = r.lowerBound
                    if end > start, body[body.index(before: end)] == 0x0A { end = body.index(before: end) }
                    if end > start, body[body.index(before: end)] == 0x0D { end = body.index(before: end) }
                    parts.append(MIMEPart(body[start..<end]))
                }
                let after = r.upperBound
                if body[after...].starts(with: Data("--".utf8)) { break }   // closing delimiter
                // Skip to the next line.
                guard let nl = body[after...].firstIndex(of: 0x0A) else { break }
                partStart = body.index(after: nl)
            }
            searchFrom = r.upperBound
        }
        return parts
    }
}
