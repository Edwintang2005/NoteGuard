import Testing
import UIKit
import PDFKit
import PencilKit
@testable import NoteGuard

@Suite("Layered PDFs")
struct LayeredPDFTests {
    private func rewrite(_ content: String, hidden: Set<String> = []) -> String? {
        let hooks = ContentStreamRewriter.Hooks(isPropertyHidden: { hidden.contains($0) }, isXObjectHidden: { _ in false })
        return ContentStreamRewriter.rewrite(Array(content.utf8), hooks: hooks).map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func plainContentIsLeftAlone() {
        #expect(rewrite("q 0 0 1 rg 10 10 50 50 re f Q BT /F1 12 Tf (Hi) Tj ET") == nil)
    }

    @Test func hiddenLayersAreDroppedAndVisibleOnesKept() throws {
        let out = try #require(rewrite("/OC /off BDC 1 0 0 rg 0 0 9 9 re f /Span BMC (x) Tj EMC EMC /OC /on BDC 0 0 1 rg 1 1 5 5 re f EMC",
                                       hidden: ["off"]))
        #expect(!out.contains("0 0 9 9 re"), "the hidden layer paints nothing (its colour change is kept as state)")
        #expect(!out.contains("(x)"))
        #expect(out.contains("0 0 1 rg"))
        #expect(out.contains("1 1 5 5 re"))
    }

    /// LaTeX colours link text by clipping to the glyphs and filling a huge rectangle; Apple's
    /// renderer floods the page with that colour. The rewrite paints the text in the colour instead.
    @Test func clipTextWithHugeFillBecomesColouredText() throws {
        let out = try #require(rewrite("q 7 Tr BT /F1 14 Tf 20 30 Td [<0038>]TJ ET 0 0 1 rg -88888 -88888 99999 99999 re f 0 Tr Q"))
        #expect(!out.contains("99999"), "the page-sized fill is gone")
        #expect(out.contains("0 0 1 rg"))
        #expect(out.contains("0 Tr\n[<0038>]TJ"))
        #expect(out.contains("[<0038>]TJ"))
    }

    @Test func stringsAndInlineImagesSurviveLexing() throws {
        let content = "BT /F1 9 Tf (a (nested) \\) paren) Tj ET BI /W 1 /H 1 /CS /G /BPC 8 ID \u{0}EI\u{1} EI /OC /x BDC 0 0 1 1 re f EMC"
        let out = try #require(rewrite(content, hidden: ["x"]))
        #expect(out.contains("(a (nested) \\) paren) Tj"))
        #expect(out.contains("BI /W 1"))
        #expect(!out.contains("re f"))
    }

    /// Without a huge fill too: a fill limited to clip-mode text is the text in that colour, not a
    /// solid box where the clip was lost.
    @Test func clipTextWithSmallFillBecomesColouredTextNotABox() throws {
        let out = try #require(rewrite("q 7 Tr BT /F1 14 Tf 20 30 Td (Link) Tj ET 0 0 1 rg 15 25 60 20 re f Q"))
        #expect(!out.contains("15 25 60 20 re"), "the box isn't painted")
        #expect(out.contains("0 Tr\n(Link) Tj"))
    }

    @Test func invisibleTextStaysInvisibleNextToClipText() throws {
        let out = try #require(rewrite("BT /F1 12 Tf 3 Tr (hidden) Tj 4 Tr (shown) Tj 7 Tr (clip) Tj ET"))
        #expect(out.contains("3 Tr\n(hidden) Tj"), "mode 3 text isn't made visible")
        #expect(out.contains("0 Tr\n(shown) Tj"), "mode 4 fills, like mode 0")
        #expect(!out.contains("0 Tr\n(clip) Tj"), "mode 7 only clips")
    }

    /// The font set inside rewritten text must still apply to the text after it.
    @Test func textStateFromRewrittenTextCarriesOn() throws {
        let out = try #require(rewrite("BT /F2 9 Tf 7 Tr (x) Tj ET 0 Tr BT (y) Tj ET"))
        #expect(out.contains("/F2 9 Tf"))
        #expect(!out.contains("Q"), "not wrapped in q/Q, which would undo the font change")
        #expect(out.contains("(y) Tj"))
    }

    @Test func hiddenLayersKeepGraphicsStateChanges() throws {
        let out = try #require(rewrite("/OC /off BDC q 2 0 0 2 0 0 cm /F3 10 Tf 1 0 0 rg 0 0 9 9 re f EMC BT (after) Tj ET Q",
                                       hidden: ["off"]))
        #expect(out.contains("q\n"), "the save is kept, so the later Q still matches")
        #expect(out.contains("2 0 0 2 0 0 cm"))
        #expect(out.contains("/F3 10 Tf"))
        #expect(out.contains("1 0 0 rg"))
        #expect(!out.contains("9 9 re"), "but nothing is painted")
        #expect(out.contains("(after) Tj"))
    }

    @Test func hiddenTextInsideATextObjectKeepsTheRestInPlace() throws {
        let out = try #require(rewrite("BT 10 10 Td /OC /off BDC (gone) Tj EMC (stays) Tj ET", hidden: ["off"]))
        #expect(out.contains("3 Tr\n(gone) Tj"), "drawn invisibly, so the following text doesn't move")
        #expect(out.contains("(stays) Tj"))
        #expect(!out.contains("BDC"))
    }

    @Test func clippingPathsKeepTheirOrder() throws {
        let out = try #require(rewrite("q 0 0 50 50 re W n /OC /off BDC 0 0 9 9 re f EMC 0 0 100 100 re f Q", hidden: ["off"]))
        #expect(out.contains("0 0 50 50 re\nW\nn"))
        let hiddenClip = try #require(rewrite("/OC /off BDC 0 0 50 50 re W n 0 0 9 9 re f EMC", hidden: ["off"]))
        #expect(hiddenClip.contains("0 0 50 50 re\nW\nn"), "a clip set inside a hidden layer still applies")
        #expect(!hiddenClip.contains("9 9 re"))
    }

    @Test func namesWithEscapesAreDecoded() throws {
        let out = try #require(rewrite("/OC /L#20one BDC 0 0 9 9 re f EMC", hidden: ["L one"]))
        #expect(!out.contains("9 9 re"))
    }

    // MARK: Layer logic

    /// A one-page 200 × 200 PDF. Objects 5 and 6 are layers A and B; `config` goes into the
    /// default configuration, `properties` into the page's /Properties, `extra` are objects 7, ….
    private func layerPDF(content: String, config: String, properties: String = "/A 5 0 R /B 6 0 R",
                          xobjects: String = "", annots: String = "", extra: [String] = []) -> Data {
        pdfData(objects: [
            "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [5 0 R 6 0 R] /D << \(config) >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Properties << \(properties) >> /XObject << \(xobjects) >> >> /Contents 4 0 R /Annots [\(annots)] >>",
            "<< >> STREAM:\(content)",
            "<< /Type /OCG /Name (A) >>",
            "<< /Type /OCG /Name (B) >>",
        ] + extra)
    }

    /// Layer A paints the left half, layer B the right half.
    private let halves = "/OC /A BDC 0 g 0 0 100 200 re f EMC /OC /B BDC 0 g 100 0 100 200 re f EMC"

    @Test func embeddedGraphicsInAHiddenLayerAreHidden() throws {
        let data = layerPDF(content: "/Fm1 Do", config: "/OFF [5 0 R]", xobjects: "/Fm1 7 0 R",
                            extra: ["<< /Type /XObject /Subtype /Form /BBox [0 0 200 200] /OC 5 0 R >> STREAM:0 g 50 50 100 100 re f"])
        let pdf = try #require(NotebookPDF(data: data))
        let page = try #require(pdf.page(at: 0))
        #expect(darkPixels(page) < 50, "the graphic's layer starts hidden")
    }

    @Test func radioGroupsShowOneLayerAtATime() throws {
        let data = layerPDF(content: halves, config: "/OFF [6 0 R] /RBGroups [[5 0 R 6 0 R]]", annots: "7 0 R 8 0 R",
                            extra: [
                                "<< /Type /Annot /Subtype /Link /Rect [0 0 10 10] /A << /S /SetOCGState /State [/ON 6 0 R] >> >>",
                                "<< /Type /Annot /Subtype /Link /Rect [20 0 30 10] /A << /S /SetOCGState /State [/ON 5 0 R] /PreserveRB false >> >>",
                            ])
        let pdf = try #require(NotebookPDF(data: data))
        let page = try #require(pdf.page(at: 0))
        let half = darkPixels(page)
        #expect(half > 15_000 && half < 25_000, "only A shows at first")

        let links = page.annotations.filter { $0.type == "Link" }.sorted { $0.bounds.minX < $1.bounds.minX }
        try #require(links.count == 2)
        let showB = try #require(pdf.layerChanges(for: links[0], on: page).first)
        #expect(showB.preserveRadioGroups)
        pdf.optionalContent.apply(stateArray: showB.state, preserveRadioGroups: showB.preserveRadioGroups)
        let swapped = darkPixels(page)
        #expect(swapped > 15_000 && swapped < 25_000, "turning B on turns A off")

        let showABesideB = try #require(pdf.layerChanges(for: links[1], on: page).first)
        #expect(!showABesideB.preserveRadioGroups)
        pdf.optionalContent.apply(stateArray: showABesideB.state, preserveRadioGroups: showABesideB.preserveRadioGroups)
        #expect(darkPixels(page) > 35_000, "with /PreserveRB false, A comes on and B stays on")
    }

    @Test func visibilityExpressionsAreEvaluated() throws {
        let data = layerPDF(content: "/OC /Not BDC 0 g 0 0 100 200 re f EMC /OC /And BDC 0 g 100 0 100 200 re f EMC",
                            config: "/OFF [6 0 R]",
                            properties: "/Not 7 0 R /And 8 0 R",
                            extra: [
                                "<< /Type /OCMD /OCGs [5 0 R] /VE [/Not 6 0 R] >>",
                                "<< /Type /OCMD /VE [/And 5 0 R [/Or 6 0 R [/Not 5 0 R]]] >>",
                            ])
        let pdf = try #require(NotebookPDF(data: data))
        let dark = darkPixels(try #require(pdf.page(at: 0)))
        // /VE wins over /OCGs: "not B" is visible (B is off); "A and (B or not A)" is hidden.
        #expect(dark > 15_000 && dark < 25_000)
    }

    @Test func layerChangesChainedAfterOtherActionsAreFound() throws {
        let data = layerPDF(content: halves, config: "/OFF [6 0 R]", annots: "7 0 R",
                            extra: ["<< /Type /Annot /Subtype /Link /Rect [0 0 10 10] /A << /S /Named /N /NextPage /Next [<< /S /SetOCGState /State [/OFF 5 0 R] >> << /S /SetOCGState /State [/ON 6 0 R] /Next << /S /SetOCGState /State [/Toggle 5 0 R] >> >>] >> >>"])
        let pdf = try #require(NotebookPDF(data: data))
        let page = try #require(pdf.page(at: 0))
        let link = try #require(page.annotations.first { $0.type == "Link" })
        let changes = pdf.layerChanges(for: link, on: page)
        #expect(changes.count == 3)
        for change in changes { pdf.optionalContent.apply(stateArray: change.state) }
        #expect(darkPixels(page) > 35_000, "A off, B on, then A toggled back on: both halves")
    }

    // MARK: End to end

    /// A one-page PDF with a black square in a layer that starts hidden, and a link that toggles it.
    private func layeredPDF() -> Data {
        let content = "/OC /L1 BDC 0 g 50 50 100 100 re f EMC"
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [5 0 R] /D << /OFF [5 0 R] >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Properties << /L1 5 0 R >> >> /Contents 4 0 R /Annots [6 0 R] >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /OCG /Name (Square) >>",
            "<< /Type /Annot /Subtype /Link /Rect [10 10 30 30] /Border [0 0 0] /A << /S /SetOCGState /State [/Toggle 5 0 R] >> >>",
        ]
        var file = "%PDF-1.5\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(file.utf8.count)
            file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = file.utf8.count
        file += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { file += String(format: "%010d 00000 n \n", offset) }
        file += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(file.utf8)
    }

    private func darkPixels(_ page: PDFPage) -> Int {
        darkPixelCount(size: CGSize(width: 200, height: 200)) { context in
            // darkPixelCount gives a top-left origin; PDF pages draw bottom-left.
            context.translateBy(x: 0, y: 200)
            context.scaleBy(x: 1, y: -1)
            page.draw(with: .mediaBox, to: context)
        }
    }

    @Test func hiddenLayerIsNotDrawnUntilItsLinkIsTapped() throws {
        let pdf = try #require(NotebookPDF(data: layeredPDF()))
        let page = try #require(pdf.page(at: 0))
        #expect(page is NotebookPDFPage)
        #expect(pdf.optionalContent.hasLayers)
        #expect(darkPixels(page) < 50, "the square's layer starts hidden")

        let link = try #require(page.annotations.first { $0.type == "Link" })
        let toggle = try #require(pdf.layerChanges(for: link, on: page).first?.state)
        pdf.optionalContent.apply(stateArray: toggle)
        #expect(darkPixels(page) > 5_000, "the link shows the square")

        pdf.optionalContent.apply(stateArray: toggle)
        #expect(darkPixels(page) < 50, "and tapping again hides it")
    }

    @Test func writingOnALayeredPDFKeepsItsLayersAndOriginalBytes() async throws {
        let original = layeredPDF()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        try original.write(to: url)
        let document = NoteDocument(fileURL: url)
        let opened = await document.open()
        try #require(opened)
        let page = try #require(document.pdf.page(at: 0))
        document.setDrawing(PKDrawing(strokes: [makeStroke([CGPoint(x: 20, y: 20), CGPoint(x: 150, y: 150)])]), for: page)
        let saved = await document.save(to: url, for: .forOverwriting)
        #expect(saved)
        _ = await document.close()

        let data = try Data(contentsOf: url)
        #expect(data.starts(with: original), "the original bytes are untouched; changes are appended")
        let reopened = try #require(CGPDFDocument(url as CFURL))
        #expect(reopened.catalog?.dictionary("OCProperties") != nil, "other apps still get the layers")

        // The link that toggles the layer is still there, alongside the ink.
        let raw = try #require(PDFDocument(url: url)?.page(at: 0))
        #expect(raw.annotations.contains { $0.type == "Link" })
        #expect(raw.annotations.contains { InkAnnotation.drawing(from: $0) != nil })

        let again = NoteDocument(fileURL: url)
        let reopenedOK = await again.open()
        try #require(reopenedOK)
        let reopenedPage = try #require(again.pdf.page(at: 0))
        #expect(again.drawings[ObjectIdentifier(reopenedPage)]?.strokes.count == 1)
        #expect(darkPixels(reopenedPage) < 50, "the hidden layer is still hidden")
        _ = await again.close()
    }

    /// A deck of `pages` slides, each with content in a layer, like a long Beamer lecture.
    private func layeredDeck(pages: Int) -> Data {
        let content = "/OC /L1 BDC 0 g 50 50 100 100 re f EMC 1 0 0 rg 10 10 20 20 re f"
        var objects = [
            "<< /Type /Catalog /Pages 2 0 R /OCProperties << /OCGs [4 0 R] /D << /OFF [4 0 R] >> >> >>",
            "<< /Type /Pages /Kids [\((0..<pages).map { "\($0 + 5) 0 R" }.joined(separator: " "))] /Count \(pages) >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            "<< /Type /OCG /Name (Square) >>",
        ]
        for _ in 0..<pages {
            objects.append("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << /Properties << /L1 4 0 R >> >> /Contents 3 0 R >>")
        }
        var file = "%PDF-1.5\n"
        var offsets: [Int] = []
        for (index, object) in objects.enumerated() {
            offsets.append(file.utf8.count)
            file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
        }
        let xref = file.utf8.count
        file += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
        for offset in offsets { file += String(format: "%010ld 00000 n \n", offset) }
        file += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
        return Data(file.utf8)
    }

    @Test func aLongDeckKeepsOnlyRecentSlidesInMemory() throws {
        PageRenderCache.shared.removeAll()
        let pdf = try #require(NotebookPDF(data: layeredDeck(pages: 60)))
        for index in 0..<pdf.pageCount {
            let page = try #require(pdf.page(at: index))
            #expect(darkPixels(page) < 50, "slide \(index + 1): the hidden layer stays hidden")
        }
        #expect(PageRenderCache.shared.count <= PageRenderCache.capacity,
                "\(PageRenderCache.shared.count) slides held after drawing 60")
        // A slide that was dropped from the cache still draws correctly when it comes back.
        #expect(darkPixels(try #require(pdf.page(at: 0))) < 50)
        PageRenderCache.shared.removeAll()
    }
}
