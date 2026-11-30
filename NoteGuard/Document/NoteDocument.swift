import UIKit
import PDFKit
import PencilKit
import os

/// A plain PDF file opened in place. There is no private format:
///
/// - Handwriting is saved *inside the PDF* as one annotation per page, with a vector appearance
///   stream, so Files, Preview, Acrobat and friends all show it. The same annotation carries the
///   raw PencilKit stroke data, so the ink comes back fully editable here.
/// - Text boxes are standard FreeText annotations; images are stamps that carry their picture.
/// - Bookmarks are the PDF's outline, so other readers list them too.
///
/// Every structural change (pages, bookmarks, text boxes, images) is undoable through
/// `undoManager`, which also tells UIDocument the file has unsaved changes.
final class NoteDocument: UIDocument {
    enum DocumentError: LocalizedError {
        case unreadable, unwritable
        var errorDescription: String? {
            switch self {
            case .unreadable: "This file isn't a readable PDF."
            case .unwritable: "The PDF couldn't be written."
            }
        }
    }

    private(set) var pdf: PDFDocument = NotebookPDF()

    /// Ink per page, in page space: origin at the top-left of the page's crop box, y pointing
    /// down, 1 unit = 1 PDF point. Keyed by page object so inserting pages can't shuffle ink.
    var drawings: [ObjectIdentifier: PKDrawing] = [:]

    /// The file as it was opened, for saving by incremental update (see `IncrementalSaver`). nil
    /// when the file can't be updated that way, in which case PDFKit rewrites it.
    private var baseline: IncrementalSaver.Baseline?
    /// Pages whose ink changed since opening; only these get their ink written again on save.
    private(set) var editedInk = Set<ObjectIdentifier>()
    /// Bumped on every ink change, so saves know which pages' cached ink is out of date.
    private var inkRevisions: [ObjectIdentifier: Int] = [:]
    private let inkSaveCache = InkSaveCache()
    /// Bookmarks were added or removed since opening, so the outline must be written out.
    private(set) var outlineChanged = false
    /// Duplicated page (by identity) → the page it was copied from, so a save can share the
    /// original's content and keep its links. Holds the pages so identities stay unique.
    private(set) var duplicateSources: [ObjectIdentifier: (copy: PDFPage, source: PDFPage)] = [:]

    /// After pages are inserted, removed or moved (including by undo and redo).
    var onPagesChanged: (() -> Void)?
    /// After bookmarks change.
    var onBookmarksChanged: (() -> Void)?
    /// After a text box or image on `page` is added, removed or edited.
    var onAnnotationsChanged: ((PDFPage) -> Void)?
    /// After the file was read again because it changed elsewhere (iCloud brought a newer version,
    /// another app edited it). `pdf` and `drawings` are new objects by then, so anything holding
    /// on to the old pages must let go of them.
    var onReloaded: (() -> Void)?
    private var hasLoaded = false

    // MARK: Loading and saving

    override func load(fromContents contents: Any, ofType typeName: String?) throws {
        // NotebookPDF draws layered content (and its click-to-reveal pop-ups) like other viewers.
        guard let data = contents as? Data, let document = NotebookPDF(data: data) else {
            throw DocumentError.unreadable
        }

        var drawings: [ObjectIdentifier: PKDrawing] = [:]
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            var ink = PKDrawing()
            var foundInk = false
            for annotation in page.annotations {
                if let drawing = InkAnnotation.drawing(from: annotation) {
                    ink.append(drawing)
                    foundInk = true
                    // The live canvas shows this ink now; drop the static copy so it isn't drawn twice.
                    page.removeAnnotation(annotation)
                } else if let image = ImageAnnotation.restore(from: annotation) {
                    // Swap the static stamp for an editable image.
                    page.removeAnnotation(annotation)
                    page.addAnnotation(image)
                }
            }
            if foundInk { drawings[ObjectIdentifier(page)] = ink }
        }

        pdf = document
        self.drawings = drawings
        baseline = IncrementalSaver.Baseline(bytes: [UInt8](data), pdf: document)
        if baseline == nil {
            Logger(subsystem: "NoteGuard", category: "Save").notice("\(self.fileURL.lastPathComponent, privacy: .public) can't be updated in place (encrypted or unreadable structure); saves will rewrite it")
        }
        editedInk = []
        inkRevisions = [:]
        inkSaveCache.removeAll()
        outlineChanged = false
        duplicateSources = [:]
        if hasLoaded {
            // UIDocument loads on the main thread; the check is for the rule, not expected to fail.
            dispatchPrecondition(condition: .onQueue(.main))
            nonisolated(unsafe) let document = self
            MainActor.assumeIsolated {
                // Undo steps refer to the old pages; they can't apply to the new ones.
                document.undoManager.removeAllActions()
                document.onReloaded?()
            }
        }
        hasLoaded = true
    }

    override func contents(forType typeName: String) throws -> Any {
        // Preferred: append NoteGuard's changes to the original bytes, which PDFKit's rewrite would
        // otherwise damage (it drops layers and bakes in its own rendering on iOS).
        if let baseline {
            var saver = IncrementalSaver(baseline: baseline, pdf: pdf, drawings: drawings,
                                         editedInk: editedInk, outlineChanged: outlineChanged,
                                         inkRevisions: inkRevisions, inkCache: inkSaveCache,
                                         duplicateSources: duplicateSources.mapValues(\.source))
            do {
                return try saver.data()
            } catch {
                Logger(subsystem: "NoteGuard", category: "Save").error("Incremental save failed, rewriting: \(String(describing: error), privacy: .public)")
            }
        }
        return try rewrittenContents()
    }

    /// The whole PDF regenerated by PDFKit: used for files that can't be updated incrementally.
    private func rewrittenContents() throws -> Any {
        // Ink annotations are attached to the live pages only for the length of this call, so the
        // PDF is serialised once, with no intermediate copy. PDFView may still paint the pages while
        // they're attached; `whileWriting` keeps the ink out of those on-screen paints.
        var attached: [(PDFPage, PDFAnnotation)] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index),
                  let drawing = drawings[ObjectIdentifier(page)], !drawing.strokes.isEmpty else { continue }
            let annotation = InkAnnotation(drawing: drawing, pageBounds: page.bounds(for: .cropBox))
            page.addAnnotation(annotation)
            attached.append((page, annotation))
        }
        defer { for (page, annotation) in attached { page.removeAnnotation(annotation) } }

        guard let data = InkAnnotation.whileWriting({ pdf.dataRepresentation() }) else {
            throw DocumentError.unwritable
        }
        return data
    }

    func setDrawing(_ drawing: PKDrawing, for page: PDFPage) {
        drawings[ObjectIdentifier(page)] = drawing
        editedInk.insert(ObjectIdentifier(page))
        inkRevisions[ObjectIdentifier(page), default: 0] += 1
        updateChangeCount(.done)
    }
}

/// Structural edits. Main-thread only (UIDocument itself isn't, but its undo manager and every
/// caller here are).
@MainActor
extension NoteDocument {
    // MARK: Pages

    func index(of page: PDFPage) -> Int? {
        let index = pdf.index(for: page)
        return index == NSNotFound ? nil : index
    }

    func insert(_ page: PDFPage, at index: Int, drawing: PKDrawing? = nil, actionName: String = "Add Page") {
        let index = max(0, min(index, pdf.pageCount))
        // Store the ink first: PDFView asks for the new page's canvas during `insert`.
        if let drawing { drawings[ObjectIdentifier(page)] = drawing }
        pdf.insert(page, at: index)
        undoManager.registerUndo(withTarget: self) { document in
            document.remove(page, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        onPagesChanged?()
    }

    func remove(_ page: PDFPage, actionName: String = "Delete Page") {
        guard let index = index(of: page), pdf.pageCount > 1 else { return }
        let drawing = drawings.removeValue(forKey: ObjectIdentifier(page))
        pdf.removePage(at: index)
        undoManager.registerUndo(withTarget: self) { document in
            document.insert(page, at: index, drawing: drawing, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        onPagesChanged?()
    }

    func movePage(from source: Int, to destination: Int) {
        guard source != destination, (0..<pdf.pageCount).contains(source),
              (0..<pdf.pageCount).contains(destination), let page = pdf.page(at: source) else { return }
        pdf.removePage(at: source)
        pdf.insert(page, at: destination)
        undoManager.registerUndo(withTarget: self) { document in
            document.movePage(from: destination, to: source)
        }
        undoManager.setActionName("Move Page")
        onPagesChanged?()
    }

    /// Inserts a copy of `page` (content, text boxes, images and ink) right after it.
    @discardableResult
    func duplicate(_ page: PDFPage) -> PDFPage? {
        guard let index = index(of: page), let copy = page.copy() as? PDFPage else { return nil }
        // Give the copy its own annotation objects so editing one page never moves the other's.
        for annotation in copy.annotations { copy.removeAnnotation(annotation) }
        for annotation in page.annotations {
            if let image = annotation as? ImageAnnotation {
                copy.addAnnotation(image.duplicate(offsetBy: .zero))
            } else if let clone = annotation.copy() as? PDFAnnotation {
                copy.addAnnotation(clone)
            }
        }
        duplicateSources[ObjectIdentifier(copy)] = (copy, page)
        insert(copy, at: index + 1, drawing: drawings[ObjectIdentifier(page)], actionName: "Duplicate Page")
        return copy
    }

    // MARK: Bookmarks

    struct Bookmark {
        let label: String
        let page: PDFPage
        let depth: Int
        let outline: PDFOutline
    }

    /// Every outline entry that points at a page in this document, in outline order.
    var bookmarks: [Bookmark] {
        guard let root = pdf.outlineRoot else { return [] }
        var result: [Bookmark] = []
        func walk(_ node: PDFOutline, depth: Int) {
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at: i) else { continue }
                if let page = child.destination?.page, index(of: page) != nil {
                    result.append(Bookmark(label: child.label ?? "Untitled", page: page, depth: depth, outline: child))
                }
                walk(child, depth: depth + 1)
            }
        }
        walk(root, depth: 0)
        return result
    }

    func bookmark(for page: PDFPage) -> PDFOutline? {
        bookmarks.first { $0.page === page }?.outline
    }

    func addBookmark(for page: PDFPage, label: String) {
        let root = pdf.outlineRoot ?? {
            let root = PDFOutline()
            pdf.outlineRoot = root
            return root
        }()
        let item = PDFOutline()
        item.label = label
        item.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: page.bounds(for: .cropBox).maxY))
        // Keep top-level bookmarks in page order.
        let pageIndex = index(of: page) ?? 0
        var position = root.numberOfChildren
        for i in 0..<root.numberOfChildren {
            if let other = root.child(at: i)?.destination?.page, let otherIndex = index(of: other), otherIndex > pageIndex {
                position = i
                break
            }
        }
        root.insertChild(item, at: position)
        outlineChanged = true
        undoManager.registerUndo(withTarget: self) { document in document.removeBookmark(item) }
        undoManager.setActionName("Add Bookmark")
        onBookmarksChanged?()
    }

    func removeBookmark(_ item: PDFOutline) {
        guard let parent = item.parent else { return }
        let position = item.index
        let page = item.destination?.page
        let label = item.label ?? "Untitled"
        item.removeFromParent()
        outlineChanged = true
        undoManager.registerUndo(withTarget: self) { document in
            if let page { document.restoreBookmark(item, label: label, page: page, in: parent, at: position) }
        }
        undoManager.setActionName("Remove Bookmark")
        onBookmarksChanged?()
    }

    private func restoreBookmark(_ item: PDFOutline, label: String, page: PDFPage, in parent: PDFOutline, at position: Int) {
        parent.insertChild(item, at: min(position, parent.numberOfChildren))
        outlineChanged = true
        undoManager.registerUndo(withTarget: self) { document in document.removeBookmark(item) }
        undoManager.setActionName("Add Bookmark")
        onBookmarksChanged?()
    }

    // MARK: Text boxes and images

    func addAnnotation(_ annotation: PDFAnnotation, to page: PDFPage, actionName: String) {
        page.addAnnotation(annotation)
        undoManager.registerUndo(withTarget: self) { document in
            document.removeAnnotation(annotation, from: page, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        onAnnotationsChanged?(page)
    }

    func removeAnnotation(_ annotation: PDFAnnotation, from page: PDFPage, actionName: String) {
        page.removeAnnotation(annotation)
        undoManager.registerUndo(withTarget: self) { document in
            document.addAnnotation(annotation, to: page, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        onAnnotationsChanged?(page)
    }

    func setBounds(_ bounds: CGRect, of annotation: PDFAnnotation, on page: PDFPage, actionName: String) {
        let old = annotation.bounds
        guard old != bounds else { return }
        annotation.bounds = bounds
        undoManager.registerUndo(withTarget: self) { document in
            document.setBounds(old, of: annotation, on: page, actionName: actionName)
        }
        undoManager.setActionName(actionName)
        onAnnotationsChanged?(page)
    }

    func setText(_ text: String, bounds: CGRect, of annotation: PDFAnnotation, on page: PDFPage) {
        let oldText = annotation.contents ?? ""
        let oldBounds = annotation.bounds
        guard oldText != text || oldBounds != bounds else { return }
        annotation.contents = text
        annotation.bounds = bounds
        undoManager.registerUndo(withTarget: self) { document in
            document.setText(oldText, bounds: oldBounds, of: annotation, on: page)
        }
        undoManager.setActionName("Edit Text")
        onAnnotationsChanged?(page)
    }

    func setFontSize(_ size: CGFloat, of annotation: PDFAnnotation, on page: PDFPage) {
        let oldFont = annotation.font ?? TextBox.font(size: TextBox.defaultFontSize)
        guard oldFont.pointSize != size else { return }
        annotation.font = oldFont.withSize(size)
        undoManager.registerUndo(withTarget: self) { document in
            document.setFontSize(oldFont.pointSize, of: annotation, on: page)
        }
        undoManager.setActionName("Text Size")
        onAnnotationsChanged?(page)
    }

    func setFontColor(_ color: UIColor, of annotation: PDFAnnotation, on page: PDFPage) {
        let old = annotation.fontColor ?? .black
        guard !old.matches(color) else { return }
        annotation.fontColor = color
        undoManager.registerUndo(withTarget: self) { document in
            document.setFontColor(old, of: annotation, on: page)
        }
        undoManager.setActionName("Text Colour")
        onAnnotationsChanged?(page)
    }

    // MARK: Templates

    /// A single-page PDF of `page` with its handwriting flattened in: what "Save as Template" stores.
    func flattenedTemplateData(for page: PDFPage) -> Data {
        let crop = page.bounds(for: .cropBox)
        let drawing = drawings[ObjectIdentifier(page)]
        return UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: crop.size)).pdfData { context in
            context.beginPage()
            let cg = context.cgContext
            cg.saveGState()
            // The renderer is top-left/y-down; PDFPage.draw expects PDF space (bottom-left/y-up).
            cg.translateBy(x: -crop.minX, y: crop.height + crop.minY)
            cg.scaleBy(x: 1, y: -1)
            page.draw(with: .cropBox, to: cg)
            cg.restoreGState()
            if let drawing { InkRenderer.draw(drawing, in: cg) }
        }
    }
}

/// Defaults for new text boxes.
enum TextBox {
    static let defaultFontSize: CGFloat = 18
    static let fontSizes: [CGFloat] = [12, 14, 18, 24, 32, 44]

    /// Helvetica is one of the PDF standard fonts, so every viewer renders it the same. (The iOS
    /// system font has no PDF name; PDFKit would fall back to Times.)
    static func font(size: CGFloat) -> UIFont {
        UIFont(name: "Helvetica", size: size) ?? .systemFont(ofSize: size)
    }

    static func make(bounds: CGRect) -> PDFAnnotation {
        let annotation = PDFAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.contents = ""
        annotation.font = font(size: defaultFontSize)
        annotation.fontColor = .black
        annotation.color = .clear
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        return annotation
    }

    nonisolated static func isTextBox(_ annotation: PDFAnnotation) -> Bool {
        let type = annotation.type ?? ""
        return type == "FreeText" || type == PDFAnnotationSubtype.freeText.rawValue
    }
}
