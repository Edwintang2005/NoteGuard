import Testing
import UIKit
import PDFKit
import PencilKit
@testable import NoteGuard

@Suite("Incremental saving")
struct IncrementalSaveTests {
    let line = makeStroke([CGPoint(x: 80, y: 120), CGPoint(x: 300, y: 140)])

    private func open(_ url: URL) async throws -> NoteDocument {
        let document = NoteDocument(fileURL: url)
        let opened = await document.open()
        try #require(opened)
        return document
    }

    private func save(_ document: NoteDocument) async {
        let saved = await document.save(to: document.fileURL, for: .forOverwriting)
        #expect(saved)
    }

    @Test func repeatedSavesReplaceRatherThanPileUp() async throws {
        let url = try makeNotebook()
        let originalSize = try Data(contentsOf: url).count
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        document.setDrawing(PKDrawing(strokes: [line]), for: page)
        await save(document)
        let first = try Data(contentsOf: url).count
        await save(document)
        await save(document)
        let third = try Data(contentsOf: url).count
        #expect(first > originalSize)
        #expect(third == first, "each save starts again from the opened file")
        _ = await document.close()
    }

    @Test func textBoxFontSizeAndTextSurvive() async throws {
        let url = try makeNotebook(.blank)
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        let box = TextBox.make(bounds: CGRect(x: 100, y: 600, width: 220, height: 40))
        box.contents = "Größe (24 pt) ✓"
        box.font = TextBox.font(size: 24)
        document.addAnnotation(box, to: page, actionName: "Add Text Box")
        await save(document)
        _ = await document.close()

        let reopened = try await open(url)
        let read = try #require(reopened.pdf.page(at: 0)?.annotations.first(where: TextBox.isTextBox))
        #expect(read.contents == "Größe (24 pt) ✓")
        #expect(read.font?.pointSize == 24)
        #expect(read.font?.familyName == "Helvetica")
        _ = await reopened.close()
    }

    @Test func textBoxColourIsUndoableAndSaved() async throws {
        let url = try makeNotebook(.blank)
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        let box = TextBox.make(bounds: CGRect(x: 100, y: 600, width: 220, height: 40))
        box.contents = "Colourful"
        document.addAnnotation(box, to: page, actionName: "Add Text Box")
        let red = UIColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)
        document.setFontColor(red, of: box, on: page)
        #expect(document.undoManager.undoActionName == "Text Colour")
        document.undoManager.undo()
        #expect(box.fontColor?.matches(.black) == true)
        document.undoManager.redo()
        await save(document)
        _ = await document.close()

        let reopened = try await open(url)
        let read = try #require(reopened.pdf.page(at: 0)?.annotations.first(where: TextBox.isTextBox))
        // PDFKit reads the file's device RGB back through a colour-space conversion: close, not exact.
        var (r, g, b, a): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        #expect(read.fontColor?.getRed(&r, green: &g, blue: &b, alpha: &a) == true)
        #expect(abs(r - 0.9) < 0.05 && abs(g - 0.1) < 0.05 && abs(b - 0.1) < 0.05,
                "saved colour: \(String(describing: read.fontColor))")
        _ = await reopened.close()
    }

    @Test func addedMovedAndDeletedPagesAreSaved() async throws {
        let url = try makeNotebook(.lined)
        let document = try await open(url)
        let first = try #require(document.pdf.page(at: 0))
        let grid = try #require(PageSource.builtIn(.grid).makePage(size: PageTemplate.a4))
        let dotted = try #require(PageSource.builtIn(.dotted).makePage(size: PageTemplate.a4))
        document.insert(grid, at: 1)
        document.insert(dotted, at: 2)
        document.setDrawing(PKDrawing(strokes: [line]), for: grid)
        document.movePage(from: 2, to: 0) // dotted, lined, grid
        let duplicate = try #require(document.duplicate(first)) // dotted, lined, lined copy, grid
        document.remove(dotted) // lined, lined copy, grid
        #expect(document.index(of: duplicate) == 1)
        await save(document)
        _ = await document.close()

        let reopened = try await open(url)
        #expect(reopened.pdf.pageCount == 3)
        let reopenedGrid = try #require(reopened.pdf.page(at: 2))
        #expect(reopened.drawings[ObjectIdentifier(reopenedGrid)]?.strokes.count == 1, "ink stays with its page")
        // The duplicate draws the same lined template as the first page.
        let a = try #require(reopened.pdf.page(at: 0)).thumbnail(of: CGSize(width: 60, height: 85), for: .cropBox).pngData()
        let b = try #require(reopened.pdf.page(at: 1)).thumbnail(of: CGSize(width: 60, height: 85), for: .cropBox).pngData()
        #expect(a == b)
        _ = await reopened.close()
    }

    /// Streams copied into a save are remembered by address. The ink's appearance is rendered into
    /// a throwaway PDF just for the save; once that was freed, a new page's embedded font could
    /// reuse a stream address and be saved as part of the ink, so labels on Cornell and planner
    /// pages came back in a substitute font.
    @Test(arguments: [PageTemplate.cornell, .planner])
    func newPagesWrittenOnKeepTheirFonts(template: PageTemplate) async throws {
        let url = try makeNotebook(.blank)
        let document = try await open(url)
        for _ in 0..<3 {
            let page = try #require(template.makePage(size: PageTemplate.a4))
            document.insert(page, at: document.pdf.pageCount)
            document.setDrawing(PKDrawing(strokes: [line]), for: page)
        }
        await save(document)
        _ = await document.close()

        let reference = try #require(template.makePage(size: PageTemplate.a4).flatMap(PageFingerprint.init))
        let reopened = try await open(url)
        for index in 1..<reopened.pdf.pageCount {
            let page = try #require(reopened.pdf.page(at: index))
            let fingerprint = try #require(PageFingerprint(page))
            #expect(fingerprint.difference(from: reference) == 0, "page \(index + 1) should look exactly like the template")
        }
        _ = await reopened.close()
    }

    /// Each page's ink appearance is its own, in the first save and in later autosaves (which add
    /// the encoded appearance kept from the first under new object numbers).
    @Test func eachPageKeepsItsOwnInkAcrossSaves() async throws {
        let url = try makeNotebook(.blank)
        let document = try await open(url)
        let second = try #require(PageTemplate.blank.makePage(size: PageTemplate.a4))
        document.insert(second, at: 1)
        let first = try #require(document.pdf.page(at: 0))
        // Thick ink near the top of page 1 and near the bottom of page 2 (page space is y-down).
        let top = makeStroke([CGPoint(x: 60, y: 80), CGPoint(x: 520, y: 90)], width: 14)
        let bottom = makeStroke([CGPoint(x: 60, y: 760), CGPoint(x: 520, y: 770)], width: 14)
        document.setDrawing(PKDrawing(strokes: [top]), for: first)
        document.setDrawing(PKDrawing(strokes: [bottom]), for: second)
        await save(document)
        await save(document) // reuses the encoded ink
        _ = await document.close()

        // What another app draws: the file's appearance streams, in the top and bottom halves.
        let raw = try #require(PDFDocument(url: url))
        func ink(onPage index: Int) throws -> (top: Int, bottom: Int) {
            let page = try #require(raw.page(at: index))
            let box = page.bounds(for: .cropBox)
            let half = CGSize(width: box.width, height: box.height / 2)
            func dark(_ offset: CGFloat) -> Int {
                darkPixelCount(size: half) { context in
                    context.translateBy(x: -box.minX, y: box.height + box.minY - offset)
                    context.scaleBy(x: 1, y: -1)
                    page.draw(with: .cropBox, to: context)
                }
            }
            return (dark(0), dark(half.height))
        }
        let page1 = try ink(onPage: 0), page2 = try ink(onPage: 1)
        #expect(page1.top > 500 && page1.bottom == 0, "page 1: \(page1)")
        #expect(page2.top == 0 && page2.bottom > 500, "page 2: \(page2)")
    }

    @Test func bookmarksRemovedAndAddedAreSaved() async throws {
        let url = try makeNotebook()
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        let second = try #require(PageSource.builtIn(.blank).makePage(size: PageTemplate.a4))
        document.insert(second, at: 1)
        document.addBookmark(for: page, label: "Intro")
        document.addBookmark(for: second, label: "Ünïcode")
        await save(document)
        _ = await document.close()

        let reopened = try await open(url)
        #expect(reopened.bookmarks.map(\.label) == ["Intro", "Ünïcode"])
        #expect(reopened.bookmarks.last.flatMap { reopened.index(of: $0.page) } == 1)
        _ = await reopened.close()
    }

    /// Bookmarks from the file keep what NoteGuard doesn't edit (colour, style, how they zoom)
    /// when another bookmark is added.
    @Test func originalBookmarksKeepTheirAttributes() async throws {
        let url = try temporaryPDF(pdfData(objects: [
            "<< /Type /Catalog /Pages 2 0 R /Outlines 5 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> /Contents 4 0 R >>",
            "<< >> STREAM:0.9 g 0 0 200 200 re f",
            "<< /Type /Outlines /First 6 0 R /Last 6 0 R /Count 1 >>",
            "<< /Title (Chapter) /Parent 5 0 R /Dest [3 0 R /Fit] /C [1 0 0] /F 2 >>",
        ]))
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        document.addBookmark(for: page, label: "Mine")
        await save(document)
        _ = await document.close()

        let saved = try PDFFile(bytes: Array(Data(contentsOf: url)))
        let catalog = try #require(saved.rootReference.flatMap { saved.resolvedDictionary(.reference($0.0, $0.1)) })
        let outlines = try #require(saved.resolvedDictionary(catalog["Outlines"]))
        let first = try #require(saved.resolvedDictionary(outlines["First"]))
        #expect(first["C"] != nil, "colour kept")
        #expect(first["F"] != nil, "style kept")
        #expect(saved.resolve(first["Dest"])?.arrayValue?.count == 2, "still /Fit, not rewritten as /XYZ")
        let second = try #require(saved.resolvedDictionary(first["Next"]))
        #expect(second["Title"] == .text("Mine"))
    }

    @Test func duplicatedPagesKeepTheirLinks() async throws {
        let url = try temporaryPDF(handmadePDF(annotations: [
            "/Type /Annot /Subtype /Link /Rect [10 10 50 50] /Border [0 0 0] /A << /S /URI /URI (https://example.com/) >>",
        ]))
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        _ = try #require(document.duplicate(page))
        await save(document)
        _ = await document.close()

        let reopened = try #require(PDFDocument(url: url))
        #expect(reopened.pageCount == 2)
        for index in 0..<2 {
            let links = try #require(reopened.page(at: index)).annotations.filter { $0.type == "Link" }
            #expect(links.count == 1, "page \(index + 1) has its link")
            #expect((links.first?.action as? PDFActionURL)?.url?.absoluteString == "https://example.com/")
        }
    }

    /// Names that aren't UTF-8 (older files use Latin-1) must be written back byte for byte, or
    /// the resources they name can't be found.
    @Test func namesThatArentUTF8RoundTrip() async throws {
        let latin1: [UInt8] = [0x49, 0x6D, 0xE9] // "Imé" in Latin-1
        let name = PDFName.decode(latin1)
        #expect(PDFName.encode(name) == latin1)
        #expect(PDFSerializer.nameToken(name) == "/Im#E9")
        #expect(PDFSerializer.nameToken("Ünï") == "/#C3#9Cn#C3#AF", "UTF-8 names are unchanged")

        // A duplicated page writes its resources afresh; its graphic must still be found.
        let url = try temporaryPDF(pdfData(objects: [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /XObject << /Im#E9 5 0 R >> >> /Contents 4 0 R >>",
            "<< >> STREAM:/Im#E9 Do",
            "<< /Type /XObject /Subtype /Form /BBox [0 0 200 200] >> STREAM:0 g 0 0 200 200 re f",
        ]))
        let document = try await open(url)
        let original = try #require(document.pdf.page(at: 0))
        _ = try #require(document.duplicate(original))
        await save(document)
        _ = await document.close()

        let saved = try PDFFile(bytes: Array(Data(contentsOf: url)))
        let copy = try #require(saved.pages().last)
        let xobjects = try #require(saved.resolvedDictionary(saved.resolvedDictionary(copy.dictionary["Resources"])?["XObject"]))
        #expect(xobjects[name] != nil, "the resource keeps its exact name")
    }

    /// A page's ink worth of strokes, so its share of the file is easy to see.
    private func scribble(rows: Int = 30) -> PKDrawing {
        PKDrawing(strokes: (0..<rows).map { row in
            makeStroke((0..<40).map { CGPoint(x: 40 + Double($0) * 12, y: 60 + Double(row) * 22 + Double($0 % 3)) })
        })
    }

    @Test func aLaterSessionOnlyRewritesTheInkItChanged() async throws {
        let url = try makeNotebook()
        let document = try await open(url)
        for index in 1...3 {
            document.insert(try #require(PageSource.builtIn(.lined).makePage(size: PageTemplate.a4)), at: index)
        }
        for index in 0..<4 { document.setDrawing(scribble(), for: try #require(document.pdf.page(at: index))) }
        await save(document)
        _ = await document.close()
        let afterFirst = try Data(contentsOf: url)

        // A new session: one more stroke on one page.
        let second = try await open(url)
        let page = try #require(second.pdf.page(at: 2))
        var drawing = try #require(second.drawings[ObjectIdentifier(page)])
        drawing.strokes.append(line)
        second.setDrawing(drawing, for: page)
        await save(second)
        _ = await second.close()
        let afterSecond = try Data(contentsOf: url)

        #expect(afterSecond.starts(with: afterFirst), "the first session's update stays as it was")
        let appended = String(decoding: afterSecond.suffix(from: afterFirst.count), as: UTF8.self)
        let pageObjects = appended.components(separatedBy: "/Type /Page").count - 1 - (appended.components(separatedBy: "/Type /Pages").count - 1)
        #expect(pageObjects == 1, "only the edited page is written again")
        #expect(appended.components(separatedBy: "/NoteGuardInk").count - 1 == 1, "with only its own ink")

        let third = try await open(url)
        let counts = (0..<4).map { third.drawings[ObjectIdentifier(third.pdf.page(at: $0)!)]?.strokes.count }
        #expect(counts == [30, 30, 31, 30])

        // Opening and saving without changes leaves the file byte for byte as it was.
        await save(third)
        _ = await third.close()
        #expect(try Data(contentsOf: url) == afterSecond)
    }

    @Test func inkThatCantBeReadIsKeptNotDeleted() async throws {
        // NoteGuard ink whose stroke data won't decode (say, from a newer PencilKit), with a black
        // square as its appearance so every viewer still shows it.
        let square = "0 g 20 20 40 40 re f"
        let url = try temporaryPDF(handmadePDF(
            annotations: ["/Type /Annot /Subtype /Stamp /Rect [0 0 200 200] /NoteGuardInk (AAAA) /AP << /N 6 0 R >>"],
            extra: ["<< /Type /XObject /Subtype /Form /BBox [0 0 200 200] /Length \(square.utf8.count) >>\nstream\n\(square)\nendstream"]))
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        #expect(document.drawings[ObjectIdentifier(page)] == nil)
        document.setDrawing(PKDrawing(strokes: [line]), for: page)
        await save(document)
        _ = await document.close()

        let saved = try PDFFile(bytes: [UInt8](try Data(contentsOf: url)))
        let annots = try #require(saved.resolve(saved.pages().first?.dictionary["Annots"])?.arrayValue)
        let ink = annots.compactMap { saved.resolvedDictionary($0) }.filter(InkAnnotation.carriesInk)
        #expect(ink.count == 2, "the unreadable ink is still there, next to the new stroke")
        #expect(ink.contains { $0["NoteGuardInk"] == .string(Array("AAAA".utf8)) })
    }

    @Test func inkSavedBeforeCompressionStillOpens() async throws {
        // Earlier versions stored PencilKit's data as plain base64.
        let drawing = PKDrawing(strokes: [line])
        let plain = drawing.dataRepresentation().base64EncodedString()
        let url = try temporaryPDF(handmadePDF(annotations: [
            "/Type /Annot /Subtype /Stamp /Rect [0 0 200 200] /NoteGuardInk (\(plain))",
        ]))
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        #expect(document.drawings[ObjectIdentifier(page)]?.strokes.count == 1)
        _ = await document.close()

        // And new saves are compressed (and read back).
        #expect(InkAnnotation.encoded(drawing).hasPrefix("z1:"))
        #expect(InkAnnotation.encoded(drawing).count < plain.count)
    }

    @Test func otherAppsTextBoxesAreKeptUntilEdited() async throws {
        let url = try temporaryPDF(handmadePDF(annotations: [
            "/Type /Annot /Subtype /FreeText /Rect [20 120 180 160] /Contents (From Acrobat) /DA (/Helv 12 Tf 0 g) /Q 1 /C [1 1 0] /T (Alice)",
        ]))
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        document.setDrawing(PKDrawing(strokes: [line]), for: page)
        await save(document)

        func freeTexts() throws -> [PDFDictionary] {
            let saved = try PDFFile(bytes: [UInt8](try Data(contentsOf: url)))
            let annots = saved.resolve(saved.pages().first?.dictionary["Annots"])?.arrayValue ?? []
            return annots.compactMap { saved.resolvedDictionary($0) }.filter { $0["Subtype"]?.nameValue == "FreeText" }
        }
        var texts = try freeTexts()
        #expect(texts.count == 1)
        #expect(texts.first?["T"] == .string(Array("Alice".utf8)), "untouched: author, alignment and colour kept")
        #expect(texts.first?["Q"]?.int == 1)

        // Once edited in NoteGuard it's written afresh, once.
        let box = try #require(page.annotations.first(where: TextBox.isTextBox))
        document.setText("Edited", bounds: box.bounds, of: box, on: page)
        await save(document)
        _ = await document.close()
        texts = try freeTexts()
        #expect(texts.count == 1)
        #expect(texts.first?["Contents"] == .string(Array("Edited".utf8)))
    }

    @Test func aFileChangedElsewhereIsReloadedAndStillSaves() async throws {
        let url = try makeNotebook()
        let document = try await open(url)
        var reloads = 0
        document.onReloaded = { reloads += 1 }

        // Another device (or app) writes a two-page version of the file.
        let otherURL = try makeNotebook(.grid)
        let other = try await open(otherURL)
        other.insert(try #require(PageSource.builtIn(.blank).makePage(size: PageTemplate.a4)), at: 1)
        await save(other)
        _ = await other.close()
        try Data(contentsOf: otherURL).write(to: url)

        let reverted = await document.revert(toContentsOf: url)
        #expect(reverted)
        #expect(reloads == 1)
        #expect(document.pdf.pageCount == 2)
        #expect(!document.undoManager.canUndo, "undo steps for the old pages are gone")

        // Ink written after the reload lands on the new pages and is saved.
        let page = try #require(document.pdf.page(at: 1))
        document.setDrawing(PKDrawing(strokes: [line]), for: page)
        await save(document)
        _ = await document.close()
        let reopened = try await open(url)
        #expect(reopened.pdf.pageCount == 2)
        #expect(reopened.drawings[ObjectIdentifier(try #require(reopened.pdf.page(at: 1)))]?.strokes.count == 1)
        _ = await reopened.close()
    }

    @Test func damagedFilesAreRejectedNotCrashedOn() throws {
        let good = [UInt8](handmadePDF(annotations: []))
        let text = String(decoding: good, as: UTF8.self)
        func variant(_ transform: (String) -> String) -> [UInt8] { Array(transform(text).utf8) }
        let startxref = text.range(of: "startxref\n")!.upperBound
        let tail = String(text[startxref...])
        let cases: [[UInt8]] = [
            variant { $0.replacingOccurrences(of: "startxref\n" + tail, with: "startxref\n-40\n%%EOF\n") },
            variant { $0.replacingOccurrences(of: "startxref\n" + tail, with: "startxref\n99999999\n%%EOF\n") },
            variant { $0.replacingOccurrences(of: "xref\n0 5", with: "xref\n0 -6") },
            variant { $0.replacingOccurrences(of: "xref\n0 5", with: "xref\n0 99999999") },
            variant { $0.replacingOccurrences(of: "0000000009 00000 n", with: "9999999999 00000 n") },
            variant { $0.replacingOccurrences(of: "/Length 22", with: "/Length 4 0 R") }, // its own number
            variant { $0.replacingOccurrences(of: "/Length 22", with: "/Length -5") },
            variant { $0.replacingOccurrences(of: "/Resources << >>", with: "/Resources " + String(repeating: "[", count: 5000)) },
            variant { $0.replacingOccurrences(of: "trailer\n<<", with: "trailer\n<< /Prev -3") },
            Array(good.prefix(good.count / 2)),
            [],
        ]
        for bytes in cases {
            // Either a usable file or an error; never a trap.
            if let file = try? PDFFile(bytes: bytes) {
                for page in file.pages() { _ = file.resolve(page.dictionary["Contents"]) }
                for number in 0..<10 { _ = file.decodedStream(file.object(number)) }
            }
        }
        #expect(Flate.unpredict([1, 2, 3], columns: 0) == nil)
        #expect(Flate.unpredict([1, 2, 3], columns: -4) == nil)
    }

    /// A small PDF that stores its objects in an object stream and its cross references in a
    /// compressed xref stream, as LaTeX (pdfTeX, dvipdfmx) output usually does.
    private func objectStreamPDF() -> Data {
        let content = Array("0 g 50 50 100 100 re f".utf8)
        var file = Array("%PDF-1.5\n".utf8)
        // Objects 1 (catalog), 2 (pages), 3 (page) live in object stream 5.
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 /MediaBox [0 0 200 200] >>",
            "<< /Type /Page /Parent 2 0 R /Contents 4 0 R /Resources << >> >>",
        ]
        var header = ""
        var body = ""
        for (i, object) in objects.enumerated() {
            header += "\(i + 1) \(body.utf8.count) "
            body += object + "\n"
        }
        let objStm = Array((header + "\n" + body).utf8)
        let first = (header + "\n").utf8.count
        var offsets: [Int: Int] = [:]
        offsets[4] = file.count
        file += Array("4 0 obj\n<< /Length \(content.count) >>\nstream\n".utf8) + content + Array("\nendstream\nendobj\n".utf8)
        let packed = Flate.encode(objStm)
        offsets[5] = file.count
        file += Array("5 0 obj\n<< /Type /ObjStm /N 3 /First \(first) /Filter /FlateDecode /Length \(packed.count) >>\nstream\n".utf8)
        file += packed + Array("\nendstream\nendobj\n".utf8)
        // xref stream (object 6), with a PNG Up predictor like real files.
        let xrefOffset = file.count
        var rows: [[UInt8]] = []
        rows.append([0, 0, 0, 0, 0xFF])
        for i in 0..<3 { rows.append([2, 0, 0, 5, UInt8(i)]) }
        for number in [4, 5] {
            let o = offsets[number]!
            rows.append([1, UInt8(o >> 16 & 0xFF), UInt8(o >> 8 & 0xFF), UInt8(o & 0xFF), 0])
        }
        rows.append([1, UInt8(xrefOffset >> 16 & 0xFF), UInt8(xrefOffset >> 8 & 0xFF), UInt8(xrefOffset & 0xFF), 0])
        var predicted: [UInt8] = []
        var previous = [UInt8](repeating: 0, count: 5)
        for row in rows {
            predicted.append(2)
            for (x, byte) in row.enumerated() { predicted.append(byte &- previous[x]) }
            previous = row
        }
        let xref = Flate.encode(predicted)
        file += Array("6 0 obj\n<< /Type /XRef /Size 7 /W [1 3 1] /Root 1 0 R /Filter /FlateDecode /DecodeParms << /Predictor 12 /Columns 5 >> /Length \(xref.count) >>\nstream\n".utf8)
        file += xref + Array("\nendstream\nendobj\nstartxref\n\(xrefOffset)\n%%EOF\n".utf8)
        return Data(file)
    }

    @Test func readsAndUpdatesObjectStreamFiles() async throws {
        let original = objectStreamPDF()
        let parsed = try PDFFile(bytes: [UInt8](original))
        #expect(parsed.usesXRefStreams)
        #expect(parsed.pages().map(\.number) == [3])
        #expect(parsed.pages().first?.inherited["MediaBox"] != nil, "inherited from the page tree")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try original.write(to: url)
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 0))
        document.setDrawing(PKDrawing(strokes: [line]), for: page)
        await save(document)
        _ = await document.close()

        let data = try Data(contentsOf: url)
        #expect(data.starts(with: original))
        let updated = try PDFFile(bytes: [UInt8](data))
        #expect(updated.usesXRefStreams, "the update uses an xref stream like the original")
        let reopened = try await open(url)
        let reopenedPage = try #require(reopened.pdf.page(at: 0))
        #expect(reopened.drawings[ObjectIdentifier(reopenedPage)]?.strokes.count == 1)
        _ = await reopened.close()
    }

    /// The real lecture slides from this bug, when available on this Mac (skipped elsewhere).
    @Test func realLectureSlidesStayIntact() async throws {
        let source = URL(fileURLWithPath: "/Users/Edwin_1/Downloads/Lecture slides-20261114/LectureSlides/Lecture_1.pdf")
        guard let original = try? Data(contentsOf: source) else { return }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try original.write(to: url)
        let document = try await open(url)
        let page = try #require(document.pdf.page(at: 6))
        document.setDrawing(PKDrawing(strokes: [line]), for: page)
        await save(document)
        _ = await document.close()

        let data = try Data(contentsOf: url)
        #expect(data.starts(with: original))
        #expect(data.count - original.count < 200_000, "only the changes are appended (\(data.count - original.count) bytes)")
        let reopened = try await open(url)
        #expect(reopened.pdf.pageCount == 36)
        let reopenedPage = try #require(reopened.pdf.page(at: 6))
        #expect(reopened.drawings[ObjectIdentifier(reopenedPage)]?.strokes.count == 1)
        let cg = try #require(CGPDFDocument(url as CFURL))
        #expect(cg.catalog?.dictionary("OCProperties") != nil)
        _ = await reopened.close()
    }
}
