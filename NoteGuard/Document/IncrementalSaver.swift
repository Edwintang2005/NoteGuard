import UIKit
import PDFKit
import PencilKit

/// Saves a notebook by appending an incremental update to the PDF it was opened from, the way
/// Acrobat does, instead of letting PDFKit rewrite the whole file.
///
/// PDFKit on iOS re-generates every page when it saves: it drops layers (optional content) and
/// bakes its own rendering into the page content, which ruins files such as LaTeX Beamer slides
/// for every app. An incremental update leaves the original bytes untouched and adds only:
/// NoteGuard's annotations (ink, text boxes, images) with their appearance streams, the page
/// objects whose annotation lists changed, and, when pages were added, removed or reordered, a
/// new page list (and outline, when bookmarks changed).
///
/// Every save starts again from the bytes the file had when it was opened, so autosaves replace
/// each other's update rather than piling up.
nonisolated struct IncrementalSaver {
    /// What the original file looked like when it was opened.
    struct Baseline {
        let file: PDFFile
        /// Original page objects, in order.
        let pages: [PDFFile.Page]
        /// The pages PDFKit loaded, held so the identities used as keys below stay unique.
        let livePages: [PDFPage]
        /// Page (by identity) → its object number and generation in the original file.
        let pageNumbers: [ObjectIdentifier: (Int, Int)]
        /// The CGPDFPage behind each original page, to recognise copies made by Duplicate.
        let cgPageNumbers: [OpaquePointer: (Int, Int)]
        /// Original page object number → what each entry of its /Annots array is.
        let roles: [Int: [AnnotationRole]]
        /// Original page object number → loaded text boxes and images that couldn't be paired
        /// with an entry (see `AnnotationRole.unpaired`), with how they looked when loaded.
        let unpaired: [Int: [(PDFAnnotation, Signature)]]
        /// Bookmarks as loaded, by identity, with the dictionary each came from.
        let outlineItems: [ObjectIdentifier: OriginalOutlineItem]

        init?(bytes: [UInt8], pdf: PDFDocument) {
            guard let file = try? PDFFile(bytes: bytes), !file.isEncrypted, file.rootReference != nil else { return nil }
            let pages = file.pages()
            guard pages.count == pdf.pageCount, !pages.isEmpty else { return nil }
            var livePages: [PDFPage] = []
            var pageNumbers: [ObjectIdentifier: (Int, Int)] = [:]
            var cgPageNumbers: [OpaquePointer: (Int, Int)] = [:]
            var roles: [Int: [AnnotationRole]] = [:]
            var unpaired: [Int: [(PDFAnnotation, Signature)]] = [:]
            for (index, original) in pages.enumerated() {
                guard let page = pdf.page(at: index) else { return nil }
                livePages.append(page)
                pageNumbers[ObjectIdentifier(page)] = (original.number, original.generation)
                if let ref = page.pageRef { cgPageNumbers[OpaquePointer(Unmanaged.passUnretained(ref).toOpaque())] = (original.number, original.generation) }
                let (pageRoles, pageUnpaired) = Self.classify(original, live: page, in: file)
                roles[original.number] = pageRoles
                if !pageUnpaired.isEmpty { unpaired[original.number] = pageUnpaired }
            }
            self.file = file
            self.pages = pages
            self.livePages = livePages
            self.pageNumbers = pageNumbers
            self.cgPageNumbers = cgPageNumbers
            self.roles = roles
            self.unpaired = unpaired
            outlineItems = Self.matchOutline(pdf.outlineRoot, file: file)
        }

        /// Pairs PDFKit's bookmarks with the outline dictionaries in the file by walking both trees
        /// in step. A level whose item count doesn't match is left unpaired (written afresh).
        private static func matchOutline(_ root: PDFOutline?, file: PDFFile) -> [ObjectIdentifier: OriginalOutlineItem] {
            guard let root, let catalog = file.rootReference.flatMap({ file.resolvedDictionary(.reference($0.0, $0.1)) }),
                  let outlines = file.resolvedDictionary(catalog["Outlines"]) else { return [:] }
            var result: [ObjectIdentifier: OriginalOutlineItem] = [:]
            var visited = 0
            func walk(_ node: PDFOutline, _ dictionary: PDFDictionary, depth: Int) {
                guard depth < 64 else { return }
                var chain: [PDFDictionary] = []
                var next = dictionary["First"]
                while let current = file.resolvedDictionary(next), chain.count <= node.numberOfChildren, visited < 100_000 {
                    chain.append(current)
                    visited += 1
                    next = current["Next"]
                }
                guard chain.count == node.numberOfChildren else { return }
                for (index, dict) in chain.enumerated() {
                    guard let child = node.child(at: index) else { continue }
                    result[ObjectIdentifier(child)] = OriginalOutlineItem(child)
                        .with(dictionary: dict)
                    walk(child, dict, depth: depth + 1)
                }
            }
            walk(root, outlines, depth: 0)
            return result
        }

        /// Works out which of a page's original annotations NoteGuard loaded into the editor (and so
        /// is responsible for writing back) and which it must leave exactly as they are.
        private static func classify(_ original: PDFFile.Page, live: PDFPage,
                                     in file: PDFFile) -> ([AnnotationRole], [(PDFAnnotation, Signature)]) {
            let entries = file.resolve(original.dictionary["Annots"])?.arrayValue ?? []
            let dicts = entries.map { file.resolvedDictionary($0) }
            var roles = [AnnotationRole](repeating: .foreign, count: entries.count)
            var unpaired: [(PDFAnnotation, Signature)] = []

            // Ink: loading swaps each readable ink stamp for the live canvas. One that couldn't be read
            // is still on the page as a plain stamp, and has to be kept rather than replaced.
            let inkIndices = dicts.indices.filter { dicts[$0].map(InkAnnotation.carriesInk) ?? false }
            if !inkIndices.isEmpty {
                let someUnread = live.annotations.contains(where: InkAnnotation.carriesInk)
                for i in inkIndices where !someUnread || InkAnnotation.drawing(from: dicts[i]!) != nil {
                    roles[i] = .ink
                }
            }

            // Text boxes (anyone's) and NoteGuard images: pair each with the annotation PDFKit loaded
            // for it, so it's kept byte for byte until it's edited in NoteGuard.
            func pair(original isMatch: (PDFDictionary) -> Bool, live isLive: (PDFAnnotation) -> Bool) {
                let originals = dicts.indices.filter { roles[$0].isForeign && (dicts[$0].map(isMatch) ?? false) }
                var lives = live.annotations.filter(isLive)
                if originals.count == lives.count {
                    for (i, annotation) in zip(originals, lives) { roles[i] = .managed(annotation, Signature(annotation)) }
                    return
                }
                var leftover: [Int] = []
                for i in originals {
                    let rect = file.rect(dicts[i]?["Rect"])
                    if let rect, let match = lives.firstIndex(where: { $0.bounds.isClose(to: rect) }) {
                        let annotation = lives.remove(at: match)
                        roles[i] = .managed(annotation, Signature(annotation))
                    } else {
                        leftover.append(i)
                    }
                }
                guard !lives.isEmpty else { return } // leftovers have no live copy: leave them alone
                for i in leftover { roles[i] = .unpaired }
                unpaired += lives.map { ($0, Signature($0)) }
            }
            pair(original: { $0["Subtype"]?.nameValue == "FreeText" }, live: TextBox.isTextBox)
            pair(original: { $0["NoteGuardImage"] != nil }, live: { $0 is ImageAnnotation })

            // Pop-ups belong to their parent annotation.
            for i in dicts.indices where dicts[i]?["Subtype"]?.nameValue == "Popup" {
                guard let parent = dicts[i]?["Parent"]?.reference,
                      let p = entries.firstIndex(where: { $0.reference?.0 == parent.0 }), !roles[p].isForeign else { continue }
                roles[i] = .popup(parent: p)
            }
            return (roles, unpaired)
        }
    }

    /// A bookmark as it was loaded, to tell whether it has been changed since.
    struct OriginalOutlineItem {
        /// Held so the identity used as its key stays unique.
        let item: PDFOutline
        var dictionary = PDFDictionary()
        let label: String?
        let page: PDFPage?
        let point: CGPoint?

        init(_ item: PDFOutline) {
            self.item = item
            label = item.label
            page = item.destination?.page
            point = item.destination?.point
        }

        func with(dictionary: PDFDictionary) -> Self {
            var copy = self
            copy.dictionary = dictionary
            return copy
        }

        /// Whether `item` still goes where it went when loaded.
        func hasSameTarget(as item: PDFOutline) -> Bool {
            guard item.destination?.page === page else { return false }
            switch (item.destination?.point, point) {
            case (nil, nil): return true
            case let (a?, b?):
                func same(_ x: CGFloat, _ y: CGFloat) -> Bool { (!x.isFinite && !y.isFinite) || abs(x - y) < 0.01 }
                return same(a.x, b.x) && same(a.y, b.y)
            default: return false
            }
        }
    }

    /// What an entry of an original page's /Annots array is to NoteGuard.
    enum AnnotationRole {
        /// Not NoteGuard's to change (links, form fields, unreadable ink): always kept as it was.
        case foreign
        /// NoteGuard ink that was loaded into the editor; replaced only when that page's ink changes.
        case ink
        /// Loaded as an editable text box or image; kept as it was until edited or deleted.
        case managed(PDFAnnotation, Signature)
        /// A text box or image that couldn't be paired with what PDFKit loaded. Kept unless one of
        /// the page's unpaired live annotations changes, in which case they're all written afresh.
        case unpaired
        /// A pop-up that goes with the annotation at `parent`.
        case popup(parent: Int)

        var isForeign: Bool { if case .foreign = self { true } else { false } }
    }

    /// The properties of a text box or image that NoteGuard can edit.
    struct Signature: Equatable {
        let bounds: CGRect
        let contents: String?
        let fontName: String?
        let fontSize: CGFloat?
        let fontColor: [CGFloat]?
        let border: CGFloat?

        init(_ annotation: PDFAnnotation) {
            bounds = annotation.bounds
            contents = annotation.contents
            fontName = annotation.font?.fontName
            fontSize = annotation.font?.pointSize
            fontColor = annotation.fontColor?.cgColor.components
            border = annotation.border?.lineWidth
        }
    }

    enum SaveError: Error { case unsupported(String) }

    let baseline: Baseline
    let pdf: PDFDocument
    let drawings: [ObjectIdentifier: PKDrawing]
    /// Pages whose ink changed since the file was opened. Other pages keep their saved ink objects,
    /// so an edit never re-writes (or re-renders) the whole notebook's ink.
    let editedInk: Set<ObjectIdentifier>
    let outlineChanged: Bool
    /// Each page's ink revision (bumped on every change), and finished ink kept between saves, so
    /// an autosave only redraws pages whose ink changed since the last save.
    let inkRevisions: [ObjectIdentifier: Int]
    let inkCache: InkSaveCache?
    /// Duplicated page → the page it was copied from (see `NoteDocument.duplicate`).
    let duplicateSources: [ObjectIdentifier: PDFPage]

    private var writer: UpdateWriter

    init(baseline: Baseline, pdf: PDFDocument, drawings: [ObjectIdentifier: PKDrawing],
         editedInk: Set<ObjectIdentifier>, outlineChanged: Bool,
         inkRevisions: [ObjectIdentifier: Int] = [:], inkCache: InkSaveCache? = nil,
         duplicateSources: [ObjectIdentifier: PDFPage] = [:]) {
        self.duplicateSources = duplicateSources
        self.baseline = baseline
        self.pdf = pdf
        self.drawings = drawings
        self.editedInk = editedInk
        self.outlineChanged = outlineChanged
        self.inkRevisions = inkRevisions
        self.inkCache = inkCache
        writer = UpdateWriter(file: baseline.file)
    }

    // MARK: Building the update

    mutating func data() throws -> Data {
        let file = baseline.file
        guard let root = file.rootReference, var catalog = file.resolvedDictionary(.reference(root.0, root.1)),
              case let .reference(pagesRootNumber, pagesRootGeneration)? = catalog["Pages"] else {
            throw SaveError.unsupported("no page tree")
        }

        // Which object each current page will be.
        var pageRefs: [(PDFPage, Int, Int, isNew: Bool)] = []
        var usedOriginals = Set<Int>()
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { continue }
            if let (number, generation) = baseline.pageNumbers[ObjectIdentifier(page)], !usedOriginals.contains(number) {
                usedOriginals.insert(number)
                pageRefs.append((page, number, generation, false))
            } else {
                pageRefs.append((page, writer.allocate(), 0, true))
            }
        }
        let originalOrder = baseline.pages.map(\.number)
        let structureChanged = pageRefs.map(\.1) != originalOrder

        let pagesRoot = PDFValue.reference(pagesRootNumber, pagesRootGeneration)
        for (page, number, generation, isNew) in pageRefs {
            let original = isNew ? nil : baseline.pages.first { $0.number == number }
            let (annots, annotsChanged) = try annotations(for: page, original: original, isNew: isNew,
                                                          pageRef: .reference(number, generation))
            if !isNew, !structureChanged, !annotsChanged {
                continue // untouched page: keep the original object as is
            }

            var dict: PDFDictionary
            if let original {
                dict = original.dictionary
                if structureChanged {
                    // Flattened into one page list: carry over anything the old tree supplied.
                    for (key, value) in original.inherited.entries where dict[key] == nil { dict[key] = value }
                    dict["Parent"] = pagesRoot
                }
            } else {
                dict = try newPageDictionary(for: page, parent: pagesRoot)
            }
            dict["Annots"] = annots.isEmpty ? nil : .array(annots)
            writer.set(number, generation: generation, .dictionary(dict))
        }

        if structureChanged {
            var pagesDict = file.resolvedDictionary(pagesRoot) ?? PDFDictionary()
            pagesDict["Type"] = .name("Pages")
            pagesDict["Kids"] = .array(pageRefs.map { .reference($0.1, $0.2) })
            pagesDict["Count"] = .number(pageRefs.count)
            pagesDict["Parent"] = nil
            writer.set(pagesRootNumber, generation: pagesRootGeneration, .dictionary(pagesDict))
        }

        if outlineChanged {
            let refs = Dictionary(pageRefs.map { (ObjectIdentifier($0.0), PDFValue.reference($0.1, $0.2)) }, uniquingKeysWith: { a, _ in a })
            catalog["Outlines"] = writeOutline(refs: refs)
            if catalog["Outlines"] == nil { catalog["PageMode"] = nil }
            writer.set(root.0, generation: root.1, .dictionary(catalog))
        }

        return writer.finish()
    }

    // MARK: Annotations

    /// The page's annotation list: original entries that are still valid, kept by reference, then
    /// fresh objects for whatever NoteGuard added or changed. Also says whether it differs from the
    /// original list.
    private mutating func annotations(for page: PDFPage, original: PDFFile.Page?, isNew: Bool,
                                      pageRef: PDFValue) throws -> ([PDFValue], Bool) {
        let live = page.annotations
        let liveIDs = Set(live.map(ObjectIdentifier.init))
        func intact(_ annotation: PDFAnnotation, _ signature: Signature) -> Bool {
            liveIDs.contains(ObjectIdentifier(annotation)) && Signature(annotation) == signature
        }
        let inkChanged = isNew || editedInk.contains(ObjectIdentifier(page))
        var annots: [PDFValue] = []
        var changed = false
        var keptLive = Set<ObjectIdentifier>()

        if original == nil, let source = duplicatedOriginal(of: page) {
            // A duplicate of an original page: copies of its links and other apps' annotations
            // (NoteGuard's own come from the live page below).
            let entries = baseline.file.resolve(source.dictionary["Annots"])?.arrayValue ?? []
            let roles = baseline.roles[source.number] ?? []
            for (i, role) in roles.enumerated() where i < entries.count && role.isForeign {
                guard var dict = baseline.file.resolvedDictionary(entries[i]) else { continue }
                dict["P"] = pageRef
                dict["Popup"] = nil
                annots.append(writer.add(.dictionary(dict)))
                changed = true
            }
        }

        if let original {
            let entries = baseline.file.resolve(original.dictionary["Annots"])?.arrayValue ?? []
            let roles = baseline.roles[original.number] ?? []
            let unpaired = baseline.unpaired[original.number] ?? []
            let unpairedIntact = unpaired.allSatisfy { intact($0.0, $0.1) }
            if unpairedIntact { keptLive.formUnion(unpaired.map { ObjectIdentifier($0.0) }) }

            var keep = [Bool](repeating: true, count: entries.count)
            for (i, role) in roles.enumerated() where i < entries.count {
                switch role {
                case .foreign, .popup: break
                case .ink: keep[i] = !inkChanged
                case .unpaired: keep[i] = unpairedIntact
                case let .managed(annotation, signature):
                    keep[i] = intact(annotation, signature)
                    if keep[i] { keptLive.insert(ObjectIdentifier(annotation)) }
                }
            }
            for (i, role) in roles.enumerated() where i < entries.count {
                if case let .popup(parent) = role { keep[i] = keep[parent] }
            }
            for (i, entry) in entries.enumerated() {
                if keep[i] { annots.append(entry) } else { changed = true }
            }
        }

        for annotation in live where !keptLive.contains(ObjectIdentifier(annotation)) {
            if let image = annotation as? ImageAnnotation {
                var dict = baseAnnotation(subtype: "Stamp", rect: image.bounds, pageRef: pageRef)
                dict["NoteGuardImage"] = .string(Array(image.imageData.base64EncodedString().utf8))
                dict["AP"] = .dictionary(PDFDictionary([("N", try appearance(of: image))]))
                annots.append(writer.add(.dictionary(dict)))
                changed = true
            } else if TextBox.isTextBox(annotation) {
                annots.append(writer.add(.dictionary(try textBoxDictionary(annotation, pageRef: pageRef))))
                changed = true
            }
            // Anything else on a live page (links, other apps' markup) is an original entry, kept above.
        }

        if inkChanged, let drawing = drawings[ObjectIdentifier(page)], !drawing.strokes.isEmpty {
            let ink = try renderedInk(drawing, on: page)
            var dict = baseAnnotation(subtype: "Stamp", rect: ink.bounds, pageRef: pageRef)
            dict["NoteGuardInk"] = .string(Array(ink.encoded.utf8))
            dict["AP"] = .dictionary(PDFDictionary([("N", try inkForm(ink, on: page))]))
            annots.append(writer.add(.dictionary(dict)))
            changed = true
        }
        return (annots, changed)
    }

    /// The original page a new page was duplicated from, if it was.
    private func duplicatedOriginal(of page: PDFPage) -> PDFFile.Page? {
        var number: Int?
        // Follow copies of copies back to a page from the file.
        var current = page
        for _ in 0..<64 {
            guard let source = duplicateSources[ObjectIdentifier(current)] else { break }
            if let (original, _) = baseline.pageNumbers[ObjectIdentifier(source)] {
                number = original
                break
            }
            current = source
        }
        if number == nil, let cgPage = page.pageRef {
            number = baseline.cgPageNumbers[OpaquePointer(Unmanaged.passUnretained(cgPage).toOpaque())]?.0
        }
        guard let number else { return nil }
        return baseline.pages.first { $0.number == number }
    }

    private func baseAnnotation(subtype: String, rect: CGRect, pageRef: PDFValue) -> PDFDictionary {
        PDFDictionary([
            ("Type", .name("Annot")),
            ("Subtype", .name(subtype)),
            ("Rect", rectangle(rect)),
            ("P", pageRef),
            ("F", .number(4)), // print
        ])
    }

    private mutating func textBoxDictionary(_ annotation: PDFAnnotation, pageRef: PDFValue) throws -> PDFDictionary {
        let font = annotation.font ?? UIFont(name: "Helvetica", size: 18) ?? .systemFont(ofSize: 18)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 1
        (annotation.fontColor ?? .black).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let fontName = font.fontName.replacingOccurrences(of: " ", with: "")
        let da = "/\(fontName) \(PDFValue.format(Double(font.pointSize))) Tf \(PDFValue.format(Double(red))) \(PDFValue.format(Double(green))) \(PDFValue.format(Double(blue))) rg"
        var dict = baseAnnotation(subtype: "FreeText", rect: annotation.bounds, pageRef: pageRef)
        dict["Contents"] = .text(annotation.contents ?? "")
        dict["DA"] = .string(Array(da.utf8))
        dict["BS"] = .dictionary(PDFDictionary([("W", .number(Int(annotation.border?.lineWidth ?? 0)))]))
        dict["AP"] = .dictionary(PDFDictionary([("N", try appearance(of: annotation))]))
        return dict
    }

    /// Draws `annotation` into a one-page PDF the size of its rectangle and turns that page into a
    /// form XObject, so the appearance is exactly what PDFKit would draw.
    private mutating func appearance(of annotation: PDFAnnotation) throws -> PDFValue {
        try formXObject(fromPDF: try Self.render(annotation), bounds: annotation.bounds)
    }

    /// A page's ink, drawn and encoded, from the cache when its ink hasn't changed since last time.
    private func renderedInk(_ drawing: PKDrawing, on page: PDFPage) throws -> InkSaveCache.Entry {
        let key = ObjectIdentifier(page)
        let revision = inkRevisions[key] ?? 0
        let bounds = page.bounds(for: .cropBox)
        if let cached = inkCache?[key], cached.revision == revision, cached.bounds == bounds,
           cached.strokeCount == drawing.strokes.count {
            return cached
        }
        let ink = InkAnnotation(drawing: drawing, pageBounds: bounds)
        let entry = InkSaveCache.Entry(revision: revision, strokeCount: drawing.strokes.count, bounds: ink.bounds,
                                       encoded: ink.encodedInk, appearance: try Self.render(ink), form: nil)
        inkCache?[key] = entry
        return entry
    }

    /// A page's ink appearance as a form XObject. The objects are encoded once per change of ink
    /// and kept, so a later autosave adds them again (under new numbers) instead of re-encoding.
    private mutating func inkForm(_ ink: InkSaveCache.Entry, on page: PDFPage) throws -> PDFValue {
        if let form = ink.form { return writer.add(form) }
        guard let appearance = ink.appearance else { throw SaveError.unsupported("ink appearance") }
        let mark = writer.mark
        let root = try formXObject(fromPDF: appearance, bounds: ink.bounds)
        if let form = writer.bundle(since: mark, root: root) {
            inkCache?.setForm(form, for: ObjectIdentifier(page), revision: ink.revision)
        }
        return root
    }

    /// `annotation` drawn into a one-page PDF the size of its rectangle.
    private static func render(_ annotation: PDFAnnotation) throws -> Data {
        var box = annotation.bounds
        let data = NSMutableData()
        guard box.width > 0, box.height > 0, let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
            throw SaveError.unsupported("appearance context")
        }
        context.beginPDFPage(nil)
        InkAnnotation.whileWriting { annotation.draw(with: .mediaBox, in: context) }
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// The page of a one-page PDF (from `render`) as a form XObject in the update.
    private mutating func formXObject(fromPDF data: Data, bounds: CGRect) throws -> PDFValue {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider),
              let page = document.page(at: 1) else { throw SaveError.unsupported("appearance render") }
        var form = PDFDictionary([
            ("Type", .name("XObject")),
            ("Subtype", .name("Form")),
            ("BBox", rectangle(bounds)),
        ])
        if let resources = page.inheritedDictionary("Resources") {
            form["Resources"] = writer.importDictionary(resources, from: document)
        }
        form["Filter"] = .name("FlateDecode")
        let content = withExtendedLifetime(document) { page.contentBytes() }
        return writer.add(.stream(form, Flate.encode(content)))
    }

    // MARK: New pages

    /// A page added in NoteGuard (from a template, another PDF, or a duplicate).
    private mutating func newPageDictionary(for page: PDFPage, parent: PDFValue) throws -> PDFDictionary {
        guard let cgPage = page.pageRef else { throw SaveError.unsupported("page without content") }
        // A duplicate of an original page shares its content and resources.
        if let original = duplicatedOriginal(of: page) {
            var dict = original.dictionary
            for (key, value) in original.inherited.entries where dict[key] == nil { dict[key] = value }
            dict["Parent"] = parent
            dict["Annots"] = nil
            return dict
        }
        var dict = PDFDictionary([
            ("Type", .name("Page")),
            ("Parent", parent),
            ("MediaBox", rectangle(cgPage.getBoxRect(.mediaBox))),
        ])
        let crop = cgPage.getBoxRect(.cropBox)
        if crop != cgPage.getBoxRect(.mediaBox) { dict["CropBox"] = rectangle(crop) }
        if cgPage.rotationAngle != 0 { dict["Rotate"] = .number(Int(cgPage.rotationAngle)) }
        if let resources = cgPage.inheritedDictionary("Resources") {
            dict["Resources"] = writer.importDictionary(resources, from: cgPage.document ?? cgPage)
        }
        let content = cgPage.contentBytes()
        dict["Contents"] = writer.add(.stream(PDFDictionary([("Filter", .name("FlateDecode"))]), Flate.encode(content)))
        return dict
    }

    // MARK: Outline

    private mutating func writeOutline(refs: [ObjectIdentifier: PDFValue]) -> PDFValue? {
        guard let root = pdf.outlineRoot, root.numberOfChildren > 0 else { return nil }
        let rootNumber = writer.allocate()
        let count = writeChildren(of: root, parent: rootNumber, refs: refs)
        guard let (first, last) = count.ends else { return nil }
        writer.set(rootNumber, generation: 0, .dictionary(PDFDictionary([
            ("Type", .name("Outlines")),
            ("First", .reference(first, 0)),
            ("Last", .reference(last, 0)),
            ("Count", .number(count.total)),
        ])))
        return .reference(rootNumber, 0)
    }

    /// Writes the children of `node`; returns the first/last object numbers and how many descendants.
    private mutating func writeChildren(of node: PDFOutline, parent: Int, refs: [ObjectIdentifier: PDFValue]) -> (ends: (Int, Int)?, total: Int) {
        var items: [(PDFOutline, Int)] = []
        for i in 0..<node.numberOfChildren {
            if let child = node.child(at: i) { items.append((child, writer.allocate())) }
        }
        var total = 0
        for (index, (item, number)) in items.enumerated() {
            var dict = PDFDictionary([("Title", .text(item.label ?? "Untitled"))])
            var keepsTarget = false
            if let original = baseline.outlineItems[ObjectIdentifier(item)], original.item === item {
                // A bookmark from the file: keep everything it had (colour, style, named
                // destinations, other kinds of action), updating only what was edited.
                dict = original.dictionary
                for key in ["Parent", "Prev", "Next", "First", "Last", "Count"] { dict[key] = nil }
                if item.label != original.label { dict["Title"] = .text(item.label ?? "Untitled") }
                let pageStillThere = original.page.map { refs[ObjectIdentifier($0)] != nil } ?? true
                keepsTarget = original.hasSameTarget(as: item) && pageStillThere
                if !keepsTarget { for key in ["Dest", "A", "SD"] { dict[key] = nil } }
            }
            dict["Parent"] = .reference(parent, 0)
            if index > 0 { dict["Prev"] = .reference(items[index - 1].1, 0) }
            if index + 1 < items.count { dict["Next"] = .reference(items[index + 1].1, 0) }
            if keepsTarget {
                // Kept as it was.
            } else if let destination = item.destination, let page = destination.page, let pageRef = refs[ObjectIdentifier(page)] {
                let point = destination.point
                let top: PDFValue = point.y.isFinite && point.y < 1e6 ? .number(Double(point.y)) : .null
                let left: PDFValue = point.x.isFinite && point.x < 1e6 ? .number(Double(point.x)) : .null
                dict["Dest"] = .array([pageRef, .name("XYZ"), left, top, .null])
            } else if let action = item.action as? PDFActionURL, let url = action.url {
                dict["A"] = .dictionary(PDFDictionary([("S", .name("URI")), ("URI", .string(Array(url.absoluteString.utf8)))]))
            }
            let children = writeChildren(of: item, parent: number, refs: refs)
            if let (first, last) = children.ends {
                dict["First"] = .reference(first, 0)
                dict["Last"] = .reference(last, 0)
                dict["Count"] = .number(item.isOpen ? children.total : -children.total)
            }
            writer.set(number, generation: 0, .dictionary(dict))
            total += 1 + (item.isOpen ? children.total : 0)
        }
        guard let first = items.first?.1, let last = items.last?.1 else { return (nil, 0) }
        return ((first, last), total)
    }

    private func rectangle(_ rect: CGRect) -> PDFValue {
        .array([rect.minX, rect.minY, rect.maxX, rect.maxY].map { .number(Double($0)) })
    }
}

// MARK: - Ink kept between saves

/// Each page's finished ink (drawn appearance and encoded strokes) from the last save, so the
/// next autosave only redraws pages whose ink changed. Belongs to one open document.
nonisolated final class InkSaveCache: @unchecked Sendable {
    struct Entry {
        let revision: Int
        let strokeCount: Int
        let bounds: CGRect
        let encoded: String
        /// The ink drawn into a one-page PDF; dropped once `form` holds it encoded for saving.
        var appearance: Data?
        var form: ObjectBundle?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private let lock = NSLock()

    subscript(key: ObjectIdentifier) -> Entry? {
        get { lock.withLock { entries[key] } }
        set { lock.withLock { entries[key] = newValue } }
    }

    func removeAll() { lock.withLock { entries.removeAll() } }

    /// Keeps the encoded appearance of a page's ink, if the ink is still at `revision`.
    func setForm(_ form: ObjectBundle, for key: ObjectIdentifier, revision: Int) {
        lock.withLock {
            guard entries[key]?.revision == revision else { return }
            entries[key]?.form = form
            entries[key]?.appearance = nil
        }
    }
}

/// Objects written into one save that a later save can add again under new numbers: they refer
/// only to each other.
nonisolated struct ObjectBundle {
    fileprivate let objects: [(number: Int, value: PDFValue)]
    fileprivate let root: Int
}

// MARK: - Writing the update

/// Collects new and replaced objects and appends them, with a cross-reference section, to the
/// original bytes.
nonisolated struct UpdateWriter {
    private let file: PDFFile
    private var nextNumber: Int
    private var objects: [(number: Int, generation: Int, value: PDFValue)] = []
    private var importedStreams: [OpaquePointer: PDFValue] = [:]
    /// The documents imported from, held until the update is written. `importedStreams` is keyed
    /// by address: if a document were freed (an ink appearance rendered just for this save), a
    /// stream of the next one could reuse an address and be written as the earlier stream (a
    /// template's embedded font replaced by part of the ink, say).
    private var importSources: [AnyObject] = []

    init(file: PDFFile) {
        self.file = file
        nextNumber = file.size
    }

    mutating func allocate() -> Int {
        defer { nextNumber += 1 }
        return nextNumber
    }

    mutating func set(_ number: Int, generation: Int, _ value: PDFValue) {
        objects.removeAll { $0.number == number }
        objects.append((number, generation, value))
    }

    /// Where the next added object will go, for `bundle(since:root:)`.
    var mark: Int { objects.count }

    /// The objects added since `mark`, with `root` the one that refers to the rest, or nil if any
    /// of them refers to an object outside the set (it couldn't be renumbered on its own).
    func bundle(since mark: Int, root: PDFValue) -> ObjectBundle? {
        guard case let .reference(rootNumber, 0) = root, mark <= objects.count else { return nil }
        let added = objects[mark...]
        let numbers = Set(added.map(\.number))
        guard numbers.contains(rootNumber), added.allSatisfy({ $0.generation == 0 }),
              added.allSatisfy({ $0.value.references.isSubset(of: numbers) }) else { return nil }
        return ObjectBundle(objects: added.map { ($0.number, $0.value) }, root: rootNumber)
    }

    /// Adds a bundle's objects under new numbers; returns a reference to its root.
    mutating func add(_ bundle: ObjectBundle) -> PDFValue {
        var numbers: [Int: Int] = [:]
        for object in bundle.objects { numbers[object.number] = allocate() }
        for object in bundle.objects {
            objects.append((numbers[object.number]!, 0, object.value.renumbered(numbers)))
        }
        return .reference(numbers[bundle.root]!, 0)
    }

    /// Adds a new indirect object and returns a reference to it.
    mutating func add(_ value: PDFValue) -> PDFValue {
        let number = allocate()
        objects.append((number, 0, value))
        return .reference(number, 0)
    }

    // MARK: Importing from CGPDF

    /// Copies a dictionary from another PDF (CoreGraphics' view of it). Streams become new objects,
    /// shared ones only once. `owner` (the document, or something that keeps it alive) is held
    /// until the update is written.
    mutating func importDictionary(_ dict: CGPDFDictionaryRef, from owner: AnyObject) -> PDFValue {
        if !importSources.contains(where: { $0 === owner }) { importSources.append(owner) }
        return importDictionary(dict, depth: 0)
    }

    private mutating func importDictionary(_ dict: CGPDFDictionaryRef, depth: Int) -> PDFValue {
        var entries: [(String, CGPDFObjectRef)] = []
        CGPDFDictionaryApplyBlock(dict, { key, object, _ in
            entries.append((PDFName.decode(cString: key), object))
            return true
        }, nil)
        var out = PDFDictionary()
        for (name, object) in entries where name != "Parent" {
            out[name] = importObject(object, depth: depth + 1)
        }
        return .dictionary(out)
    }

    private mutating func importObject(_ object: CGPDFObjectRef, depth: Int) -> PDFValue {
        guard depth < 40 else { return .null }
        switch CGPDFObjectGetType(object) {
        case .null: return .null
        case .boolean:
            var value: CGPDFBoolean = 0
            CGPDFObjectGetValue(object, .boolean, &value)
            return .bool(value != 0)
        case .integer:
            var value: CGPDFInteger = 0
            CGPDFObjectGetValue(object, .integer, &value)
            return .number(value)
        case .real:
            var value: CGPDFReal = 0
            CGPDFObjectGetValue(object, .real, &value)
            return .number(Double(value))
        case .name:
            var value: UnsafePointer<CChar>?
            CGPDFObjectGetValue(object, .name, &value)
            return .name(value.map(PDFName.decode(cString:)) ?? "")
        case .string:
            var value: CGPDFStringRef?
            CGPDFObjectGetValue(object, .string, &value)
            guard let value, let bytes = CGPDFStringGetBytePtr(value) else { return .string([]) }
            return .string(Array(UnsafeBufferPointer(start: bytes, count: CGPDFStringGetLength(value))))
        case .array:
            var value: CGPDFArrayRef?
            CGPDFObjectGetValue(object, .array, &value)
            guard let value else { return .array([]) }
            var items: [PDFValue] = []
            for index in 0..<CGPDFArrayGetCount(value) {
                var item: CGPDFObjectRef?
                if CGPDFArrayGetObject(value, index, &item), let item { items.append(importObject(item, depth: depth + 1)) }
            }
            return .array(items)
        case .dictionary:
            var value: CGPDFDictionaryRef?
            CGPDFObjectGetValue(object, .dictionary, &value)
            return value.map { importDictionary($0, depth: depth + 1) } ?? .null
        case .stream:
            var value: CGPDFStreamRef?
            CGPDFObjectGetValue(object, .stream, &value)
            guard let value else { return .null }
            if let existing = importedStreams[value.rawValue] { return existing }
            var format = CGPDFDataFormat.raw
            let data = [UInt8]((CGPDFStreamCopyData(value, &format) as Data?) ?? Data())
            var dict = PDFDictionary()
            if let streamDict = CGPDFStreamGetDictionary(value), case let .dictionary(imported) = importDictionary(streamDict, depth: depth + 1) {
                dict = imported
            }
            for key in ["Length", "Filter", "DecodeParms", "DL"] { dict[key] = nil }
            let encoded: [UInt8]
            switch format {
            case .jpegEncoded:
                dict["Filter"] = .name("DCTDecode")
                encoded = data
            case .JPEG2000:
                dict["Filter"] = .name("JPXDecode")
                encoded = data
            default:
                dict["Filter"] = .name("FlateDecode")
                encoded = Flate.encode(data)
            }
            let reference = add(.stream(dict, encoded))
            importedStreams[value.rawValue] = reference
            return reference
        @unknown default:
            return .null
        }
    }

    // MARK: Output

    func finish() -> Data {
        // Nothing changed (or every change was undone): the file as it was opened.
        guard !objects.isEmpty else { return Data(file.bytes) }
        var out = file.bytes
        if out.last != 0x0A { out.append(0x0A) }
        var offsets: [(Int, Int, Int)] = [] // number, generation, offset
        for (number, generation, value) in objects.sorted(by: { $0.number < $1.number }) {
            offsets.append((number, generation, out.count))
            out += Array("\(number) \(generation) obj\n".utf8)
            PDFSerializer.write(value, to: &out)
            out += Array("\nendobj\n".utf8)
        }

        var trailer = PDFDictionary()
        for key in ["Root", "Info", "ID"] { trailer[key] = file.trailer[key] }
        trailer["Prev"] = .number(file.lastXRefOffset)

        if file.usesXRefStreams {
            let xrefNumber = nextNumber
            let xrefOffset = out.count
            var entries = offsets
            entries.append((xrefNumber, 0, xrefOffset))
            entries.sort { $0.0 < $1.0 }
            var index: [PDFValue] = []
            var data: [UInt8] = []
            var i = 0
            while i < entries.count {
                var j = i
                while j + 1 < entries.count, entries[j + 1].0 == entries[j].0 + 1 { j += 1 }
                index += [.number(entries[i].0), .number(j - i + 1)]
                for entry in entries[i...j] {
                    data.append(1)
                    data += [UInt8((entry.2 >> 24) & 0xFF), UInt8((entry.2 >> 16) & 0xFF), UInt8((entry.2 >> 8) & 0xFF), UInt8(entry.2 & 0xFF)]
                    data += [UInt8((entry.1 >> 8) & 0xFF), UInt8(entry.1 & 0xFF)]
                }
                i = j + 1
            }
            trailer["Type"] = .name("XRef")
            trailer["Size"] = .number(xrefNumber + 1)
            trailer["W"] = .array([.number(1), .number(4), .number(2)])
            trailer["Index"] = .array(index)
            out += Array("\(xrefNumber) 0 obj\n".utf8)
            PDFSerializer.write(.stream(trailer, data), to: &out)
            out += Array("\nendobj\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8)
        } else {
            let xrefOffset = out.count
            out += Array("xref\n".utf8)
            let sorted = offsets.sorted { $0.0 < $1.0 }
            var i = 0
            while i < sorted.count {
                var j = i
                while j + 1 < sorted.count, sorted[j + 1].0 == sorted[j].0 + 1 { j += 1 }
                out += Array("\(sorted[i].0) \(j - i + 1)\n".utf8)
                for entry in sorted[i...j] {
                    out += Array(String(format: "%010d %05d n \n", entry.2, entry.1).utf8)
                }
                i = j + 1
            }
            trailer["Size"] = .number(nextNumber)
            out += Array("trailer\n".utf8)
            PDFSerializer.write(.dictionary(trailer), to: &out)
            out += Array("\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8)
        }
        return Data(out)
    }
}

private extension CGRect {
    /// Equal to within a point on every edge (PDFKit may round a rectangle it read).
    nonisolated func isClose(to other: CGRect) -> Bool {
        abs(minX - other.minX) <= 1 && abs(minY - other.minY) <= 1 && abs(maxX - other.maxX) <= 1 && abs(maxY - other.maxY) <= 1
    }
}

private extension PDFValue {
    /// The object numbers this value refers to.
    nonisolated var references: Set<Int> {
        switch self {
        case let .reference(number, _): [number]
        case let .array(items): items.reduce(into: []) { $0.formUnion($1.references) }
        case let .dictionary(dict), let .stream(dict, _):
            dict.entries.reduce(into: []) { $0.formUnion($1.value.references) }
        default: []
        }
    }

    /// The same value with references to the objects in `numbers` pointed at their new numbers.
    nonisolated func renumbered(_ numbers: [Int: Int]) -> PDFValue {
        switch self {
        case let .reference(number, generation):
            numbers[number].map { .reference($0, 0) } ?? .reference(number, generation)
        case let .array(items):
            .array(items.map { $0.renumbered(numbers) })
        case let .dictionary(dict):
            .dictionary(dict.renumbered(numbers))
        case let .stream(dict, bytes):
            .stream(dict.renumbered(numbers), bytes)
        default:
            self
        }
    }
}

private extension PDFDictionary {
    nonisolated func renumbered(_ numbers: [Int: Int]) -> PDFDictionary {
        PDFDictionary(entries.map { ($0.key, $0.value.renumbered(numbers)) })
    }
}
