import AppKit
import KontextCore
import SwiftUI

/// Shows an email: subject, sender, recipients, date, the body with search highlights,
/// and its attachments (click to open). Page 1… shows an attachment's indexed text.
struct EmailViewer: NSViewRepresentable {
    let document: KontextCore.Document
    let database: Database
    let query: ParsedQuery
    let page: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.isSelectable = true
        tv.textContainerInset = NSSize(width: 28, height: 24)
        tv.delegate = context.coordinator
        tv.linkTextAttributes = [.foregroundColor: NSColor.linkColor, .cursor: NSCursor.pointingHand]
        load(into: tv, coordinator: context.coordinator)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView, context.coordinator.shownQuery != query else { return }
        load(into: tv, coordinator: context.coordinator)
    }

    private func load(into tv: NSTextView, coordinator: Coordinator) {
        coordinator.shownQuery = query
        let text = NSMutableAttributedString()
        var bodyRange = NSRange(location: 0, length: 0)

        if page == 0, let mail = try? EmailParser.parse(url: document.url) {
            coordinator.attachments = mail.attachments
            text.append(line(mail.subject.isEmpty ? "(no subject)" : mail.subject,
                             font: .systemFont(ofSize: 18, weight: .semibold), color: .labelColor))
            text.append(line("", font: .systemFont(ofSize: 4), color: .labelColor))
            for (label, value) in [("From", mail.from), ("To", mail.to), ("Cc", mail.cc)] where !value.isEmpty {
                text.append(field(label, value))
            }
            if let d = mail.date { text.append(field("Date", d.formatted(date: .complete, time: .shortened))) }
            if !mail.attachments.isEmpty {
                let a = NSMutableAttributedString(attributedString: field("Attached", ""))
                a.deleteCharacters(in: NSRange(location: a.length - 1, length: 1))   // drop newline
                for (i, att) in mail.attachments.enumerated() {
                    a.append(NSAttributedString(string: i == 0 ? "" : ",  ", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
                    a.append(NSAttributedString(string: "📎 \(att.filename)", attributes: [
                        .font: NSFont.systemFont(ofSize: 12),
                        .link: URL(string: "kontext-attachment:\(i)")!,
                        .toolTip: "\(att.filename) (\(ByteCountFormatter.string(fromByteCount: Int64(att.data.count), countStyle: .file))). Click to open",
                    ]))
                }
                a.append(NSAttributedString(string: "\n"))
                text.append(a)
            }
            text.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 8)]))
            bodyRange = NSRange(location: text.length, length: (mail.body as NSString).length)
            text.append(NSAttributedString(string: mail.body, attributes: bodyAttributes))
        } else {
            // An attachment's indexed text (or the stored text if the file can't be read).
            let stored = (try? database.pageText(documentId: document.id, pageNumber: page)) ?? ""
            bodyRange = NSRange(location: 0, length: (stored as NSString).length)
            text.append(NSAttributedString(string: stored, attributes: bodyAttributes))
        }

        // Highlights over the body.
        let body = (text.string as NSString).substring(with: bodyRange)
        let ranges = TextHighlighter.ranges(in: body, query: query)
        for r in ranges {
            text.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.5),
                              range: NSRange(location: bodyRange.location + r.location, length: r.length))
        }
        tv.textStorage?.setAttributedString(text)
        if let first = ranges.first {
            tv.scrollRangeToVisible(NSRange(location: bodyRange.location + first.location, length: first.length))
        } else {
            tv.scrollToBeginningOfDocument(nil)
        }
    }

    private var bodyAttributes: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        return [.font: NSFont.systemFont(ofSize: 13.5), .foregroundColor: NSColor.labelColor, .paragraphStyle: p]
    }

    private func line(_ s: String, font: NSFont, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: s + "\n", attributes: [.font: font, .foregroundColor: color])
    }

    private func field(_ label: String, _ value: String) -> NSAttributedString {
        let s = NSMutableAttributedString(string: label + "  ", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor])
        s.append(NSAttributedString(string: value + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor]))
        return s
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var attachments: [EmailMessage.Attachment] = []
        var shownQuery: ParsedQuery?

        /// Attachments open in their default app from a private temporary copy.
        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            guard let url = link as? URL, url.scheme == "kontext-attachment",
                  let i = Int(url.absoluteString.dropFirst("kontext-attachment:".count)), attachments.indices.contains(i)
            else { return false }
            let att = attachments[i]
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("Kontext Attachments/\(UUID().uuidString.prefix(8))", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = dir.appendingPathComponent(att.filename.replacingOccurrences(of: "/", with: "-"))
                try att.data.write(to: file)
                NSWorkspace.shared.open(file)
            } catch {
                NSSound.beep()
            }
            return true
        }
    }
}
