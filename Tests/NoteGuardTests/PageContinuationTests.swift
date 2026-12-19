import Testing
import UIKit
import PDFKit
import PencilKit
@testable import NoteGuard

@Suite("Pulling past the end adds a page")
struct PageContinuationTests {
    private func open(_ url: URL) async throws -> NoteDocument {
        let document = NoteDocument(fileURL: url)
        let opened = await document.open()
        try #require(opened)
        return document
    }

    /// A one-page "imported" PDF: a slide with a title and a box, not one of NoteGuard's papers.
    private func slide(size: CGSize = CGSize(width: 960, height: 540)) throws -> PDFPage {
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            context.beginPage()
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            ("Lecture 4: Eigenvalues" as NSString).draw(at: CGPoint(x: 60, y: 50), withAttributes: [
                .font: UIFont.boldSystemFont(ofSize: 40), .foregroundColor: UIColor.black,
            ])
            UIColor.systemBlue.setStroke()
            UIBezierPath(rect: CGRect(x: 60, y: 140, width: size.width - 120, height: size.height - 200)).stroke()
        }
        return try #require(PDFDocument(data: data)?.page(at: 0))
    }

    private func builtIn(_ source: PageSource?) -> PageTemplate? {
        if case let .builtIn(template) = source { template } else { nil }
    }

    @Test(arguments: PageTemplate.allCases)
    func everyTemplateIsRecognised(template: PageTemplate) throws {
        let page = try #require(template.makePage(size: PageTemplate.a4))
        #expect(builtIn(PageSource.matching(page, customTemplates: [])) == template)
    }

    @Test func templatesAreRecognisedAtOtherSizes() throws {
        let letterLandscape = CGSize(width: 792, height: 612)
        let page = try #require(PageTemplate.dotted.makePage(size: letterLandscape))
        #expect(builtIn(PageSource.matching(page, customTemplates: [])) == .dotted)
        let next = try #require(PageSource.continuation(of: page, customTemplates: []))
        #expect(next.bounds(for: .cropBox).size == letterLandscape)
        #expect(builtIn(PageSource.matching(next, customTemplates: [])) == .dotted)
    }

    @Test func importedPagesContinueWithABlankPageOfTheSameSize() throws {
        let page = try slide()
        #expect(PageSource.matching(page, customTemplates: []) == nil)
        let next = try #require(PageSource.continuation(of: page, customTemplates: []))
        #expect(next.bounds(for: .cropBox).size == CGSize(width: 960, height: 540))
        #expect(builtIn(PageSource.matching(next, customTemplates: [])) == .blank)
    }

    @Test func aRotatedImportedPageGetsABlankPageTurnedTheSameWay() throws {
        let page = try slide(size: CGSize(width: 540, height: 960))
        page.rotation = 90
        let next = try #require(PageSource.continuation(of: page, customTemplates: []))
        #expect(next.bounds(for: .cropBox).size == CGSize(width: 960, height: 540))
        #expect(next.rotation == 0)
    }

    @Test func savedTemplatesAreRecognisedAndContinued() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = TemplateLibrary(directory: folder)
        let slideData = try #require(try slide().dataRepresentation)
        let custom = try library.save(slideData, named: "Lecture slide")
        try library.save(PageTemplate.grid.pdfData(), named: "My grid")

        let page = try #require(custom.makePage())
        guard case let .custom(found) = PageSource.matching(page, customTemplates: library.all()) else {
            Issue.record("the saved template wasn't recognised")
            return
        }
        #expect(found == custom)

        // A saved copy of a built-in paper still counts as the built-in.
        let grid = try #require(PageTemplate.grid.makePage(size: PageTemplate.a4))
        #expect(builtIn(PageSource.matching(grid, customTemplates: library.all())) == .grid)
    }

    @Test func handwritingTextBoxesAndImagesDontHideThePaper() async throws {
        let url = try makeNotebook(.cornell)
        let document = try await open(url)
        let first = try #require(document.pdf.page(at: 0))
        document.setDrawing(PKDrawing(strokes: [makeStroke([CGPoint(x: 80, y: 200), CGPoint(x: 400, y: 260)], width: 6)]), for: first)
        let box = TextBox.make(bounds: CGRect(x: 100, y: 300, width: 300, height: 120))
        box.contents = "Notes about the lecture"
        document.addAnnotation(box, to: first, actionName: "Add Text")

        // A page added at the end, written on too, then everything saved and opened again.
        let added = try #require(PageSource.continuation(of: first, customTemplates: []))
        document.insert(added, at: document.pdf.pageCount)
        document.setDrawing(PKDrawing(strokes: [makeStroke([CGPoint(x: 60, y: 600), CGPoint(x: 500, y: 640)])]), for: added)
        let saved = await document.save(to: url, for: .forOverwriting)
        #expect(saved)
        _ = await document.close()

        let reopened = try await open(url)
        #expect(reopened.pdf.pageCount == 2)
        for index in 0..<2 {
            let page = try #require(reopened.pdf.page(at: index))
            #expect(builtIn(PageSource.matching(page, customTemplates: [])) == .cornell, "page \(index + 1)")
        }
        _ = await reopened.close()
    }
}
