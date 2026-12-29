import Testing
import UIKit
import PDFKit
import PencilKit
import UIKit.UIGestureRecognizerSubclass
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

    @Test func lettingGoAddsAPageExactlyWhenTheHintSaysSo() async {
        let scrollView = StubScrollView(frame: CGRect(x: 0, y: 0, width: 800, height: 1000))
        scrollView.contentSize = CGSize(width: 800, height: 3000) // scrolls to 2000
        let pan = scrollView.pan
        pan.minimumNumberOfTouches = 2 // as while drawing
        let pull = PullToAddPage()
        var added = 0
        pull.onAdd = { added += 1 }
        pull.attach(to: scrollView)

        /// Two fingers pull to `offset`, then lift one after the other. The page snaps back in
        /// between, as it does when the fingers also pinched slightly.
        func pullAndLetGo(via offsets: [CGFloat], zoom: CGFloat = 1) async -> Bool {
            scrollView.zoom = 1
            pan.send(.began, touches: 2)
            scrollView.zoom = zoom
            for offset in offsets {
                scrollView.contentOffset.y = offset
                pan.send(.changed, touches: 2)
            }
            let promised = pull.hint.isArmed
            pan.touches = 1
            scrollView.contentOffset.y = 2000
            pan.send(.ended, touches: 0)
            #expect(pull.hint.isHidden)
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            return promised
        }

        #expect(await pullAndLetGo(via: [2060, 2150]))
        #expect(added == 1)
        // Changing your mind, or zooming out at the end of the notebook, adds nothing.
        #expect(await !pullAndLetGo(via: [2150, 2060]))
        #expect(await !pullAndLetGo(via: [2150], zoom: 0.6))
        #expect(added == 1)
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

/// A scroll view whose pan and zoom the test sets by hand.
private final class StubScrollView: UIScrollView {
    let pan = StubPan()
    var zoom: CGFloat = 1
    override var panGestureRecognizer: UIPanGestureRecognizer { pan }
    override var zoomScale: CGFloat {
        get { zoom }
        set { zoom = newValue }
    }
}

private final class StubPan: UIPanGestureRecognizer {
    var touches = 0
    private var stubState = UIGestureRecognizer.State.possible
    private var receiver: (target: Any, action: Selector)?

    override var numberOfTouches: Int { touches }
    override var state: UIGestureRecognizer.State {
        get { stubState }
        set { stubState = newValue }
    }

    override func addTarget(_ target: Any, action: Selector) {
        receiver = (target, action)
    }

    func send(_ state: UIGestureRecognizer.State, touches: Int) {
        self.touches = touches
        stubState = state
        guard let receiver else { return }
        UIApplication.shared.sendAction(receiver.action, to: receiver.target, from: self, for: nil)
    }
}
