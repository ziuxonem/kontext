import AppKit
import KontextCore
import PDFKit
import SwiftUI

struct DocumentViewer: View {
    @Environment(AppModel.self) private var model
    let selection: Selection
    let query: ParsedQuery

    @State private var currentPage = 0
    @State private var matchPages: [Int] = []

    var body: some View {
        Group {
            switch selection.document.kind {
            case .pdf, .image:
                PDFViewer(document: selection.document, database: model.database, query: query,
                          targetPage: selection.pageNumber, currentPage: $currentPage)
            case .text:
                TextViewer(document: selection.document, database: model.database, query: query)
            case .email:
                EmailViewer(document: selection.document, database: model.database, query: query,
                            page: selection.pageNumber)
                    .id(selection.pageNumber)
            }
        }
        .overlay(alignment: .bottomTrailing) { controls.padding(10) }
        .onAppear { currentPage = selection.pageNumber }
        .onChange(of: selection.pageNumber) { _, p in if selection.document.kind == .email { currentPage = p } }
        .task(id: query) {
            matchPages = (try? model.database.matchingPages(documentId: selection.document.id, query: query)) ?? []
        }
    }

    /// Small floating bar instead of a toolbar: page, match navigation, file actions.
    private var controls: some View {
        HStack(spacing: 2) {
            switch selection.document.kind {
            case .pdf, .image:
                Text("\(currentPage + 1) / \(selection.document.pageCount)")
                    .monospacedDigit()
                    .padding(.horizontal, 6)
            case .email where selection.document.pageCount > 1:
                // Page 0 is the message, the rest are attachments with text.
                Button { go(currentPage - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(currentPage == 0)
                Text(currentPage == 0 ? "Message" : "Attachment \(currentPage)/\(selection.document.pageCount - 1)")
                    .monospacedDigit()
                Button { go(currentPage + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(currentPage >= selection.document.pageCount - 1)
            default:
                EmptyView()
            }
            if !matchPages.isEmpty {
                Divider().frame(height: 14)
                Button { jump(-1) } label: { Image(systemName: "chevron.up") }
                    .help("Previous page with a match")
                Text("\(matchPages.count) match\(matchPages.count == 1 ? "" : "es")")
                    .help("Pages in this document that match the search")
                Button { jump(1) } label: { Image(systemName: "chevron.down") }
                    .help("Next page with a match")
            }
            Divider().frame(height: 14)
            Button { model.revealInFinder(selection.document.url) } label: { Image(systemName: "folder") }
                .help("Show in Finder")
            Menu {
                FileActionMenu(document: selection.document)
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Open, move or trash this file")
        }
        .buttonStyle(SidebarIconButtonStyle())
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
        .frame(height: 26)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .help(selection.document.path)
    }

    private func go(_ page: Int) {
        model.selection = Selection(document: selection.document, pageNumber: page)
    }

    private func jump(_ direction: Int) {
        let target = direction > 0
            ? matchPages.first { $0 > currentPage } ?? matchPages.first
            : matchPages.last { $0 < currentPage } ?? matchPages.last
        if let target { model.selection = Selection(document: selection.document, pageNumber: target) }
    }
}

// MARK: - PDF / image

/// PDFKit viewer. Images are wrapped in a one-page PDF so both share one highlight path:
/// normalized word boxes from the database → rects in page space → highlight annotations.
struct PDFViewer: NSViewRepresentable {
    let document: KontextCore.Document
    let database: Database
    let query: ParsedQuery
    let targetPage: Int
    @Binding var currentPage: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.document = Self.load(document)
        context.coordinator.attach(view)
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.shownTarget != targetPage, let page = view.document?.page(at: targetPage) {
            c.shownTarget = targetPage
            view.go(to: page)
        }
        if c.appliedQuery != query {
            c.appliedQuery = query
            c.clearHighlights()
            c.highlightVisiblePages()
        }
    }

    static func load(_ doc: KontextCore.Document) -> PDFDocument? {
        switch doc.kind {
        case .image:
            guard let image = NSImage(contentsOf: doc.url), let page = PDFPage(image: image) else { return nil }
            let pdf = PDFDocument()
            pdf.insert(page, at: 0)
            return pdf
        default:
            return PDFDocument(url: doc.url)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: PDFViewer
        weak var view: PDFView?
        var shownTarget: Int?
        var appliedQuery: ParsedQuery?
        /// Pages already highlighted for the current query, with their annotations.
        private var highlighted: [Int: [PDFAnnotation]] = [:]
        private static let marker = "kontext-highlight"

        init(_ parent: PDFViewer) { self.parent = parent }

        func attach(_ view: PDFView) {
            self.view = view
            for name in [Notification.Name.PDFViewPageChanged, .PDFViewVisiblePagesChanged] {
                NotificationCenter.default.addObserver(self, selector: #selector(pagesChanged),
                                                       name: name, object: view)
            }
        }

        @objc private func pagesChanged() {
            if let view, let page = view.currentPage, let index = view.document?.index(for: page) {
                parent.currentPage = index
            }
            highlightVisiblePages()
        }

        func clearHighlights() {
            guard let doc = view?.document else { return }
            for (index, annotations) in highlighted {
                guard let page = doc.page(at: index) else { continue }
                annotations.forEach(page.removeAnnotation)
            }
            highlighted = [:]
        }

        /// Lazy: only pages on screen get their word boxes loaded and drawn.
        func highlightVisiblePages() {
            guard let view, let doc = view.document, let query = appliedQuery,
                  !query.highlightTerms.isEmpty else { return }
            for page in view.visiblePages {
                let index = doc.index(for: page)
                guard highlighted[index] == nil else { continue }
                let rects = (try? parent.database.highlightRects(
                    documentId: parent.document.id, pageNumber: index, query: query)) ?? []
                let box = page.bounds(for: .mediaBox)
                highlighted[index] = rects.map { r in
                    let a = Self.annotation(r.denormalized(in: box))
                    page.addAnnotation(a)
                    return a
                }
            }
        }

        private static func annotation(_ rect: CGRect) -> PDFAnnotation {
            let bounds = rect.insetBy(dx: -1, dy: -1)
            let a = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
            a.color = NSColor.systemYellow.withAlphaComponent(0.5)
            a.userName = marker
            // Highlight annotations draw from quad points, relative to the annotation's origin.
            let w = bounds.width, h = bounds.height
            a.quadrilateralPoints = [CGPoint(x: 0, y: h), CGPoint(x: w, y: h),
                                     CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0)].map { NSValue(point: $0) }
            return a
        }
    }
}

// MARK: - Plain text

struct TextViewer: NSViewRepresentable {
    let document: KontextCore.Document
    let database: Database
    let query: ParsedQuery

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let tv = scroll.documentView as! NSTextView
        tv.isEditable = false
        tv.textContainerInset = NSSize(width: 16, height: 16)
        tv.font = .systemFont(ofSize: 14)
        tv.string = (try? database.pageText(documentId: document.id, pageNumber: 0)) ?? ""
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView, let storage = tv.textStorage else { return }
        let full = NSRange(location: 0, length: storage.length)
        storage.removeAttribute(.backgroundColor, range: full)
        let ranges = TextHighlighter.ranges(in: tv.string, query: query)
        for r in ranges { storage.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.5), range: r) }
        if let first = ranges.first { tv.scrollRangeToVisible(first) }
    }
}
