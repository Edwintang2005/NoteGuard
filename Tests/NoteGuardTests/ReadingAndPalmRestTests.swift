import Testing
import UIKit
import PencilKit
import PDFKit
@testable import NoteGuard

@Suite("Reading position, page jumps and palm rest", .serialized)
struct ReadingAndPalmRestTests {
    private func store() -> (ReadingPositions, UserDefaults) {
        let name = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (ReadingPositions(defaults: defaults, limit: 3), defaults)
    }

    @Test func positionsAreRememberedAndFollowRenames() {
        let (positions, _) = store()
        let a = URL(fileURLWithPath: "/tmp/a.pdf"), b = URL(fileURLWithPath: "/tmp/b.pdf")
        #expect(positions.position(for: a) == nil)
        positions.save(.init(page: 4, x: 0, y: 700), for: a)
        #expect(positions.position(for: a) == .init(page: 4, x: 0, y: 700))
        positions.move(from: a, to: b)
        #expect(positions.position(for: a) == nil)
        #expect(positions.position(for: b)?.page == 4)
    }

    /// iOS gives the app a new container folder on every update; a notebook in NoteGuard's own
    /// folder must keep its place.
    @Test func positionsSurviveAppUpdates() {
        let (positions, _) = store()
        let before = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/864D8B09-529E-4466-B09D-1AB7E1F5A0B1/Documents/Lecture.pdf")
        let after = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/E2D78F73-3841-4C43-ADDB-5E0E1D5D9C22/Documents/Lecture.pdf")
        positions.save(.init(page: 9, x: 0, y: 0), for: before)
        #expect(positions.position(for: after)?.page == 9)
        #expect(ReadingPositions.path(URL(fileURLWithPath: "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/A.pdf"))
                == "/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs/A.pdf", "other paths are left as they are")
    }

    @Test func onlyTheMostRecentNotebooksAreKept() {
        let (positions, _) = store()
        for i in 0..<5 {
            positions.save(.init(page: i, x: 0, y: 0, updated: Date(timeIntervalSince1970: Double(i))),
                           for: URL(fileURLWithPath: "/tmp/\(i).pdf"))
        }
        #expect(positions.position(for: URL(fileURLWithPath: "/tmp/0.pdf")) == nil)
        #expect(positions.position(for: URL(fileURLWithPath: "/tmp/1.pdf")) == nil)
        #expect(positions.position(for: URL(fileURLWithPath: "/tmp/4.pdf"))?.page == 4)
    }

    @Test func palmRestSizeStaysInBounds() {
        #expect(PalmRestView.clamp(0) == PalmRestView.minFraction)
        #expect(PalmRestView.clamp(2) == PalmRestView.maxFraction)
        #expect(PalmRestView.clamp(0.3) == 0.3)
    }

    // MARK: In a notebook

    private func notebook(pages: Int) async throws -> (NotebookViewController, NoteDocument, UIWindow) {
        let url = try makeNotebook()
        let document = NoteDocument(fileURL: url)
        try #require(await document.open())
        for i in 1..<pages {
            if let page = PageTemplate.lined.makePage(size: PageTemplate.a4) { document.insert(page, at: i) }
        }
        let controller = NotebookViewController(document: document, rename: { _, _, _ in }, onClosed: {})
        let window = try host(controller)
        return (controller, document, window)
    }

    /// Shows `controller` in a window of its own, in the test host's scene.
    private func host(_ controller: UIViewController) throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 820, height: 1180)
        window.rootViewController = controller
        window.isHidden = false
        controller.view.layoutIfNeeded()
        return window
    }

    @Test func aNotebookReopensWhereItWasRead() async throws {
        let (first, document, window) = try await notebook(pages: 6)
        #expect(first.chrome.pageCount == 6)
        first.goToPage(number: 5)
        #expect(first.chrome.pageNumber == 5)
        first.goToPage(number: 99)
        #expect(first.chrome.pageNumber == 6, "a page past the end goes to the last page")
        first.goToPage(number: 4)
        await withCheckedContinuation { continuation in first.close { continuation.resume() } }
        defer { ReadingPositions.shared.forget(document.fileURL) } // keep the app's own settings clean
        window.isHidden = true

        let again = NoteDocument(fileURL: document.fileURL)
        try #require(await again.open())
        let controller = NotebookViewController(document: again, rename: { _, _, _ in }, onClosed: {})
        let window2 = try host(controller)
        #expect(controller.chrome.pageNumber == 4, "opens on the page it was closed on")
        window2.isHidden = true
        _ = await again.close()
    }

    @Test func thePalmRestCatchesTouchesWhileThePenIsOut() async throws {
        let wasOn = PalmRestView.isOn
        defer { PalmRestView.isOn = wasOn }
        let (controller, document, window) = try await notebook(pages: 1)
        let view = controller.view!
        let nearBottom = CGPoint(x: view.bounds.midX, y: view.bounds.maxY - 20)

        controller.chrome.isPalmRestOn = true
        controller.chrome.mode = .scroll
        view.layoutIfNeeded()
        #expect(!(view.hitTest(nearBottom, with: nil) is PalmRestView), "not in the way when the pen is put away")

        controller.chrome.mode = .draw
        view.layoutIfNeeded()
        #expect(view.hitTest(nearBottom, with: nil) is PalmRestView, "a resting hand lands on the palm rest")
        let above = CGPoint(x: view.bounds.midX, y: view.bounds.midY - 100)
        #expect(!(view.hitTest(above, with: nil) is PalmRestView), "writing above it isn't blocked")

        controller.chrome.isPalmRestOn = false
        try await Task.sleep(for: .milliseconds(400)) // fade-out
        #expect(!(view.hitTest(nearBottom, with: nil) is PalmRestView))
        controller.chrome.mode = .scroll
        window.isHidden = true
        _ = await document.close()
    }

    // MARK: Scroll bar

    private func scrollView(in view: UIView) -> UIScrollView? {
        for sub in view.subviews {
            if let scroll = sub as? UIScrollView, !(scroll is PKCanvasView),
               String(describing: type(of: scroll)).hasPrefix("PDF") { return scroll }
            if let found = scrollView(in: sub) { return found }
        }
        return nil
    }

    /// What a touch at `point` lands on, from the innermost view out.
    private func viewsHit(at point: CGPoint, in view: UIView) -> [UIView] {
        Array(sequence(first: view.hitTest(point, with: nil), next: { $0?.superview }).compactMap { $0 })
    }

    @Test func theScrollBarCanBeGrabbedWhileDrawing() async throws {
        let wasOn = PalmRestView.isOn
        defer { PalmRestView.isOn = wasOn }
        let (controller, document, window) = try await notebook(pages: 6)
        let view = controller.view!
        try await Task.sleep(for: .milliseconds(300)) // appear, and lay out the pages
        let scroll = try #require(scrollView(in: view))

        controller.chrome.isPalmRestOn = false
        controller.chrome.mode = .draw
        view.layoutIfNeeded()
        #expect(scroll.panGestureRecognizer.minimumNumberOfTouches == 2, "one finger draws")

        // The system's bar, wherever it is on the first page.
        scroll.flashScrollIndicators()
        let bar = try #require(scroll.subviews.last { $0.frame.width <= 16 && $0.frame.height > 20 })
        let onBar = scroll.convert(CGPoint(x: bar.frame.midX - 8, y: bar.frame.midY), to: view)
        bar.alpha = 1
        #expect(!viewsHit(at: onBar, in: view).contains { $0 is PageCanvasHost }, "the bar is showing: leave it the touch")
        let beside = CGPoint(x: onBar.x - 60, y: onBar.y)
        #expect(viewsHit(at: beside, in: view).contains { $0 is PageCanvasHost }, "writing next to it still works")

        // Once the bar has faded, the edge of the page is for writing again.
        bar.alpha = 0
        #expect(viewsHit(at: onBar, in: view).contains { $0 is PageCanvasHost })

        controller.chrome.mode = .scroll
        #expect(scroll.panGestureRecognizer.minimumNumberOfTouches == 1)

        // Nor does the palm rest cover it, with the bar down at the end of the notebook.
        controller.chrome.mode = .draw
        controller.chrome.isPalmRestOn = true
        scroll.contentOffset.y = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        view.layoutIfNeeded()
        scroll.layoutIfNeeded()
        let onLowBar = scroll.convert(CGPoint(x: bar.frame.midX - 8, y: bar.frame.midY), to: view)
        bar.alpha = 0
        #expect(viewsHit(at: onLowBar, in: view).contains { $0 is PalmRestView }, "no bar: a resting hand is ignored")
        bar.alpha = 1
        #expect(!viewsHit(at: onLowBar, in: view).contains { $0 is PalmRestView })
        controller.chrome.isPalmRestOn = false
        controller.chrome.mode = .scroll
        window.isHidden = true
        _ = await document.close()
    }
}
