import Testing
import UIKit
import PDFKit
import PencilKit
@testable import NoteGuard

/// Speed and size checks on a notebook with real-world amounts of ink. The limits are generous
/// (CI machines vary); the printed numbers are what to compare between changes.
@Suite("Performance", .serialized)
struct PerformanceTests {
    /// A page of handwriting: `lines` rows of wavy strokes, like words.
    private func handwriting(lines: Int = 25, wordsPerLine: Int = 6) -> PKDrawing {
        var strokes: [PKStroke] = []
        for line in 0..<lines {
            for word in 0..<wordsPerLine {
                let x0: Double = 50 + Double(word) * 80
                let y0: Double = 90 + Double(line) * 28
                // Kept as separate typed steps: the one-line form times out the type checker on CI.
                let points: [CGPoint] = (0..<40).map { (i: Int) -> CGPoint in
                    let t = Double(i)
                    let wave: Double = sin(t * 0.9) * 6
                    let jitter = Double(i % 7)
                    return CGPoint(x: x0 + t * 1.6, y: y0 + wave + jitter)
                }
                strokes.append(makeStroke(points, width: 2.5))
            }
        }
        return PKDrawing(strokes: strokes)
    }

    private func inkedNotebook(pages: Int) async throws -> (NoteDocument, URL) {
        let url = try makeNotebook()
        let document = NoteDocument(fileURL: url)
        try #require(await document.open())
        for i in 1..<pages {
            if let page = PageTemplate.lined.makePage(size: PageTemplate.a4) { document.insert(page, at: i) }
        }
        let ink = handwriting()
        for i in 0..<pages {
            if let page = document.pdf.page(at: i) { document.setDrawing(ink, for: page) }
        }
        return (document, url)
    }

    @Test func savingInkStaysFastAndSmall() async throws {
        let (document, url) = try await inkedNotebook(pages: 20)
        let clock = ContinuousClock()
        let firstSave = try clock.measure { _ = try document.contents(forType: "com.adobe.pdf") }
        #expect(await document.save(to: url, for: .forOverwriting))
        let size = try Data(contentsOf: url).count
        print("PERF 20 pages x 150 strokes: first save \(firstSave), file \(size / 1024) KB, \(size / 20 / 1024) KB per page")

        // A later autosave in the same session, after a stroke on one page.
        let page = try #require(document.pdf.page(at: 3))
        var drawing = try #require(document.drawings[ObjectIdentifier(page)])
        drawing.strokes.append(makeStroke([CGPoint(x: 60, y: 760), CGPoint(x: 300, y: 770)]))
        document.setDrawing(drawing, for: page)
        let laterSave = try clock.measure { _ = try document.contents(forType: "com.adobe.pdf") }
        print("PERF autosave after one more stroke: \(laterSave)")

        #expect(firstSave < .seconds(20))
        #expect(laterSave < .seconds(20))
        #expect(laterSave * 2 < firstSave, "an autosave only redraws the page that changed")
        #expect(size / 20 < 120 * 1024, "a page of handwriting stays well under 120 KB")
        _ = await document.close()
    }

    @Test func thumbnailsAreQuickToDraw() async throws {
        let (document, _) = try await inkedNotebook(pages: 10)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for i in 0..<document.pdf.pageCount {
                guard let page = document.pdf.page(at: i) else { continue }
                _ = PageSidebar.renderThumbnail(page: page, drawing: document.drawings[ObjectIdentifier(page)],
                                                width: 150, screenScale: 2)
            }
        }
        print("PERF 10 inked thumbnails: \(elapsed)")
        #expect(elapsed < .seconds(10))
        _ = await document.close()
    }
}
