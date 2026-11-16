import UIKit
import PencilKit

/// A page's PencilKit canvas whose ink undo is handled by the notebook, not by PencilKit.
///
/// PencilKit registers each stroke's undo against the canvas itself. PDFKit throws a page's canvas
/// away when the page scrolls off screen, and those undo steps then do nothing (or, for one that
/// held the canvas loosely, crash). So PencilKit gets an undo manager that ignores registrations,
/// and the notebook records every ink change as a before/after step on the document's undo
/// manager instead (see `NotebookViewController.canvasViewDrawingDidChange`), which works whether
/// or not the page is still on screen.
///
/// Undo and redo asked of the canvas (the palette's buttons, three-finger swipes, ⌘Z) are passed
/// on to the document, so they still work.
final class InkCanvasView: PKCanvasView {
    private let forwarding = ForwardingUndoManager()

    /// The undo manager that undo and redo requests are passed to.
    var documentUndoManager: UndoManager? {
        get { forwarding.target }
        set { forwarding.target = newValue }
    }

    override var undoManager: UndoManager? { forwarding }
}

/// Ignores every registration; passes undo and redo to `target`.
private final class ForwardingUndoManager: UndoManager {
    weak var target: UndoManager?

    override init() {
        super.init()
        disableUndoRegistration()
    }

    override var canUndo: Bool { target?.canUndo ?? false }
    override var canRedo: Bool { target?.canRedo ?? false }
    override var undoActionName: String { target?.undoActionName ?? "" }
    override var redoActionName: String { target?.redoActionName ?? "" }
    override func undo() { target?.undo() }
    override func redo() { target?.redo() }
}

extension PKDrawing {
    /// This drawing edited to hold exactly `other`'s strokes.
    ///
    /// PencilKit drawings merge like a shared document: each records which strokes it has seen
    /// added and removed. A canvas folds every new stroke into the drawing it was working on, so
    /// handing it an *older* copy of the drawing (say, the state before a stroke, for undo) brings
    /// the removed stroke back with the next one. Editing the current drawing instead records the
    /// removal, so it sticks. Always use this to put different ink on a live canvas.
    func replacingStrokes(with other: PKDrawing) -> PKDrawing {
        var edited = self
        edited.strokes = other.strokes
        return edited
    }
}
