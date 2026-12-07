import Foundation
import PDFKit

/// Indexes an email: page 0 is the message (subject, sender, recipients, date, body,
/// attachment names); each PDF or text attachment becomes a further page, so its
/// content is searchable too. No word boxes, so emails are highlighted as text.
public enum EmailExtractor {
    static let maxAttachmentText = 2_000_000

    public static func extract(_ url: URL) throws -> ExtractedDocument {
        let mail = try EmailParser.parse(url: url)
        var header = [mail.subject.isEmpty ? "(no subject)" : mail.subject]
        if !mail.from.isEmpty { header.append("From: \(mail.from)") }
        if !mail.to.isEmpty { header.append("To: \(mail.to)") }
        if !mail.cc.isEmpty { header.append("Cc: \(mail.cc)") }
        if let d = mail.date { header.append("Date: \(d.formatted(date: .long, time: .shortened))") }
        var first = header.joined(separator: "\n") + "\n\n" + mail.body
        if !mail.attachments.isEmpty {
            first += "\n\nAttachments: " + mail.attachments.map(\.filename).joined(separator: ", ")
        }

        var pages = [ExtractedPage(number: 0, text: first, words: [], source: .plain)]
        for att in mail.attachments {
            guard let text = attachmentText(att), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            pages.append(ExtractedPage(number: pages.count, text: "Attachment: \(att.filename)\n\n" + text,
                                       words: [], source: .plain))
        }

        var subtitle = mail.fromName
        if let d = mail.date {
            subtitle += (subtitle.isEmpty ? "" : " · ") + d.formatted(date: .abbreviated, time: .omitted)
        }
        return ExtractedDocument(pages: pages, title: mail.subject.isEmpty ? "(no subject)" : mail.subject,
                                 subtitle: subtitle.isEmpty ? nil : subtitle, date: mail.date)
    }

    /// Text of PDF and plain-text attachments; other types are only listed by name.
    static func attachmentText(_ att: EmailMessage.Attachment) -> String? {
        let ext = (att.filename as NSString).pathExtension.lowercased()
        if att.mimeType == "application/pdf" || ext == "pdf" {
            guard let pdf = PDFDocument(data: att.data) else { return nil }
            var parts: [String] = []
            var total = 0
            for i in 0..<pdf.pageCount {
                guard let s = pdf.page(at: i)?.string else { continue }
                parts.append(s)
                total += s.utf16.count
                if total > maxAttachmentText { break }
            }
            return parts.joined(separator: "\n\n")
        }
        if att.mimeType.hasPrefix("text/") || ["txt", "md", "csv", "tsv", "json", "xml", "ics", "vcf"].contains(ext) {
            let text = TextExtractor.decode(att.data)
            return att.mimeType == "text/html" || ext == "html" || ext == "htm" ? EmailParser.htmlToText(text) : text
        }
        if att.mimeType == "message/rfc822" || ext == "eml" {
            let inner = EmailParser.parse(att.data)
            return [inner.subject, inner.from, inner.body].joined(separator: "\n")
        }
        return nil
    }
}
