import Testing
import UIKit
import SwiftUI
import PencilKit
@testable import NoteGuard

@Suite("Editor")
struct EditorTests {
    @Test func canvasUndoIsPassedToTheDocument() {
        let documentUndo = UndoManager()
        let canvas = InkCanvasView()
        canvas.documentUndoManager = documentUndo
        let canvasUndo = try! #require(canvas.undoManager)

        // What PencilKit registers on the canvas goes nowhere…
        final class Box { var value = 0 }
        let box = Box()
        canvasUndo.registerUndo(withTarget: box) { $0.value = -1 }
        #expect(!documentUndo.canUndo)

        // …while undo asked of the canvas (palette buttons, gestures) reaches the document.
        documentUndo.registerUndo(withTarget: box) { $0.value = 1 }
        documentUndo.setActionName("Draw")
        #expect(canvasUndo.canUndo)
        #expect(canvasUndo.undoActionName == "Draw")
        canvasUndo.undo()
        #expect(box.value == 1)
    }

    /// The bar must fit (with Close and the shield on it) from a third-width Split View up.
    @Test(arguments: [320.0, 375, 507, 694, 1032, 1366])
    func toolbarFitsTheWindow(width: Double) {
        let actions = NotebookActions(
            close: {}, undo: {}, redo: {}, rename: {}, share: {}, print: {}, insertTextBox: {},
            insertPhoto: {}, insertImageFile: {}, addPage: { _ in }, duplicatePage: {}, toggleBookmark: {},
            saveTemplate: {}, deleteTemplate: { _ in }, deletePage: {}, toggleSidebar: {}, editZones: {},
            goToPage: {}, find: {})
        let chrome = NotebookChrome(title: "A rather long lecture title, week 11 — revision notes.pdf")
        // The widest page counter a long deck shows.
        chrome.pageNumber = 888
        chrome.pageCount = 888
        let host = UIHostingController(rootView: NotebookToolbar(chrome: chrome, store: DeadZoneStore(), actions: actions))
        let size = host.sizeThatFits(in: CGSize(width: width, height: 200))
        #expect(size.width <= width + 0.5, "needs \(size.width) of \(width) points")
    }
}
