import Foundation
import PDFKit

/// The PDF behind a notebook. Its pages draw layered content (optional content) the way other
/// viewers do; see `ContentStreamRewriter`. Saving is unaffected: the file keeps its original
/// content and layers, so every other app still sees the document as it was.
nonisolated final class NotebookPDF: PDFDocument, @unchecked Sendable {
    private(set) var optionalContent = OptionalContentState(document: nil)

    override init() {
        super.init()
    }

    override init?(data: Data) {
        super.init(data: data)
        optionalContent = OptionalContentState(document: documentRef)
    }

    override init?(url: URL) {
        super.init(url: url)
        optionalContent = OptionalContentState(document: documentRef)
    }

    override var pageClass: AnyClass { NotebookPDFPage.self }

    /// One "set layer state" step of a link's action.
    struct LayerChange {
        let state: CGPDFArrayRef
        let preserveRadioGroups: Bool
    }

    /// The "set layer state" steps of a link's action, including any chained after other steps
    /// with `/Next`. Empty if the link doesn't change layers.
    func layerChanges(for link: PDFAnnotation, on page: PDFPage) -> [LayerChange] {
        guard optionalContent.hasLayers, let annots = page.pageRef?.dictionary?.array("Annots") else { return [] }
        let target = link.bounds
        for annotation in annots.dictionaries() where annotation.name("Subtype") == "Link" {
            let r = annotation.numbers("Rect")
            guard r.count == 4 else { continue }
            let rect = CGRect(x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1]))
            guard abs(rect.minX - target.minX) < 0.5, abs(rect.minY - target.minY) < 0.5,
                  abs(rect.width - target.width) < 0.5, abs(rect.height - target.height) < 0.5,
                  let action = annotation.dictionary("A") else { continue }
            var changes: [LayerChange] = []
            collect(action, into: &changes, depth: 0)
            if !changes.isEmpty { return changes }
        }
        return []
    }

    private func collect(_ action: CGPDFDictionaryRef, into changes: inout [LayerChange], depth: Int) {
        guard depth < 16 else { return }
        if action.name("S") == "SetOCGState", let state = action.array("State") {
            var preserve = true
            var flag = false
            if CGPDFDictionaryGetBoolean(action, "PreserveRB", &flag) { preserve = flag }
            changes.append(LayerChange(state: state, preserveRadioGroups: preserve))
        }
        if let next = action.dictionary("Next") {
            collect(next, into: &changes, depth: depth + 1)
        } else if let list = action.array("Next") {
            for next in list.dictionaries() { collect(next, into: &changes, depth: depth + 1) }
        }
    }
}

/// A page that, when its content uses layers or clip-mode text, draws a rewritten copy of itself.
///
/// PDFKit creates pages through its own initialiser, so Swift stored properties on this class
/// would never be initialised; per-page state lives in `PageRenderCache` instead.
nonisolated final class NotebookPDFPage: PDFPage, @unchecked Sendable {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        guard let replacement = PageRenderCache.shared.replacement(for: self) else {
            super.draw(with: box, to: context)
            return
        }
        context.saveGState()
        transform(context, for: box)
        context.clip(to: bounds(for: box))
        context.drawPDFPage(replacement.page)
        if displaysAnnotations {
            for annotation in annotations where annotation.shouldDisplay {
                annotation.draw(with: box, in: context)
            }
        }
        context.restoreGState()
    }

    /// Whether any XObject the page uses belongs to a layer.
    private static func hasLayeredXObject(_ resources: CGPDFDictionaryRef?) -> Bool {
        guard let xobjects = resources?.dictionary("XObject") else { return false }
        var found = false
        CGPDFDictionaryApplyBlock(xobjects, { _, object, _ in
            var stream: CGPDFStreamRef?
            if CGPDFObjectGetValue(object, .stream, &stream), let stream,
               let dict = CGPDFStreamGetDictionary(stream), dict.object("OC") != nil {
                found = true
                return false
            }
            return true
        }, nil)
        return found
    }

    fileprivate func makeReplacement(state: OptionalContentState) -> RenderedPage? {
        guard let source = pageRef else { return nil }
        let content = source.contentBytes()
        let resources = source.inheritedDictionary("Resources")
        // Layers can also be attached to a whole embedded graphic (an XObject with /OC), with no
        // marker in the page's own content.
        let xobjectLayers = state.hasLayers && Self.hasLayeredXObject(resources)
        guard xobjectLayers || ContentStreamRewriter.mightNeedRewrite(content) else { return nil }
        let hooks = ContentStreamRewriter.Hooks(
            isPropertyHidden: { name in
                guard let dict = resources?.dictionary("Properties")?.dictionary(name) else { return false }
                return state.isHidden(optionalContent: dict)
            },
            isXObjectHidden: { name in
                guard let stream = resources?.dictionary("XObject")?.stream(name),
                      let dict = CGPDFStreamGetDictionary(stream),
                      let oc = dict.dictionary("OC") else { return false }
                return state.isHidden(optionalContent: oc)
            }
        )
        // Apple's renderer applies a layer's starting state but never a change to it, so once a
        // layered page has been rewritten it always draws through here, even when nothing is hidden.
        let layered = state.hasLayers && (xobjectLayers || ContentStreamRewriter.usesOptionalContent(content))
        guard let rewritten = ContentStreamRewriter.rewrite(content, hooks: hooks) ?? (layered ? content : nil),
              let data = PageExtractor.makePDF(from: source, content: rewritten),
              let provider = CGDataProvider(data: data as CFData),
              let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { return nil }
        return RenderedPage(document: document, page: page)
    }
}

/// A rewritten page, holding its document so the page stays valid.
nonisolated final class RenderedPage: @unchecked Sendable {
    let document: CGPDFDocument
    let page: CGPDFPage
    init(document: CGPDFDocument, page: CGPDFPage) {
        self.document = document
        self.page = page
    }
}

/// Rewritten pages, rebuilt when the layer state changes. Only the most recently drawn pages are
/// kept: each holds its own copy of the page's fonts and images, so keeping every slide of a long
/// deck would use hundreds of megabytes. Pages are held weakly.
nonisolated final class PageRenderCache: @unchecked Sendable {
    static let shared = PageRenderCache()

    /// Enough for the pages on screen, their neighbours and a screenful of sidebar thumbnails.
    static let capacity = 12

    private final class Entry {
        weak var page: NotebookPDFPage?
        let version: Int
        let rendered: RenderedPage?
        init(page: NotebookPDFPage, version: Int, rendered: RenderedPage?) {
            self.page = page
            self.version = version
            self.rendered = rendered
        }
    }

    private let lock = NSLock()
    private var entries: [ObjectIdentifier: Entry] = [:]
    /// Least recently used first.
    private var order: [ObjectIdentifier] = []

    /// How many rewritten pages are held right now (for tests).
    var count: Int { lock.withLock { entries.count } }

    fileprivate func replacement(for page: NotebookPDFPage) -> RenderedPage? {
        guard let state = (page.document as? NotebookPDF)?.optionalContent else { return nil }
        let version = state.version
        let key = ObjectIdentifier(page)
        let hit: RenderedPage?? = lock.withLock {
            guard let entry = entries[key], entry.page === page, entry.version == version else { return nil }
            touch(key)
            return .some(entry.rendered)
        }
        if let hit { return hit }
        // Built outside the lock: pages render in parallel.
        let rendered = page.makeReplacement(state: state)
        lock.withLock {
            entries[key] = Entry(page: page, version: version, rendered: rendered)
            touch(key)
            while order.count > Self.capacity {
                entries[order.removeFirst()] = nil
            }
        }
        return rendered
    }

    /// Marks `key` most recently used. Call with the lock held.
    private func touch(_ key: ObjectIdentifier) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    func removeAll() {
        lock.withLock {
            entries.removeAll()
            order.removeAll()
        }
    }
}
