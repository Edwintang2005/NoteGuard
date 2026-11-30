import UIKit
import SwiftUI
import Combine

/// The editor's working copy of the zone map. Nothing reaches the shield until Done, so Cancel
/// throws changes away and Undo can step back through them.
final class EditorState: ObservableObject {
    enum Tool: String, CaseIterable, Identifiable {
        case freehand, brush, rectangle, ellipse
        var id: String { rawValue }

        var title: String {
            switch self {
            case .freehand: "Outline"
            case .brush: "Brush"
            case .rectangle: "Rectangle"
            case .ellipse: "Ellipse"
            }
        }

        var symbol: String {
            switch self {
            case .freehand: "lasso"
            case .brush: "paintbrush.pointed"
            case .rectangle: "rectangle"
            case .ellipse: "oval"
            }
        }
    }

    enum BrushSize: CGFloat, CaseIterable, Identifiable {
        case small = 24, medium = 44, large = 72
        var id: CGFloat { rawValue }
        var title: String {
            switch self {
            case .small: "Thin"
            case .medium: "Medium"
            case .large: "Wide"
            }
        }
    }

    @Published var tool: Tool = .freehand
    @Published var brushSize: BrushSize = .medium
    @Published var selectedID: UUID?
    @Published private(set) var shapes: [DeadZoneShape]
    @Published private(set) var history: [[DeadZoneShape]] = []
    let original: [DeadZoneShape]

    init(shapes: [DeadZoneShape]) {
        self.shapes = shapes
        original = shapes
    }

    var canUndo: Bool { !history.isEmpty }
    var hasChanges: Bool { shapes != original }

    /// Records the current map as an undo step, then applies `change`.
    func edit(_ change: (inout [DeadZoneShape]) -> Void) {
        history.append(shapes)
        if history.count > 100 { history.removeFirst() }
        change(&shapes)
        if let selectedID, !shapes.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    /// Changes geometry without a new undo step (the step was recorded when the drag began).
    func update(_ change: (inout [DeadZoneShape]) -> Void) {
        change(&shapes)
    }

    func undo() {
        guard let previous = history.popLast() else { return }
        shapes = previous
        if let selectedID, !shapes.contains(where: { $0.id == selectedID }) { self.selectedID = nil }
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        edit { $0.removeAll { $0.id == id } }
    }

    func clearAll() {
        edit { $0.removeAll() }
    }
}

/// Full-screen surface for drawing, moving and resizing dead zones directly over the glass.
///
/// - Outline: trace around the crack; it closes when you lift.
/// - Brush: paint over the crack; the zone is the painted band.
/// - Rectangle / Ellipse: drag across the area.
/// - Tap a zone to select it, then drag it to move or drag a corner handle to resize.
///
/// Built to cope with the crack itself firing touches:
/// - A zone only moves once it's selected, and only when the touch travels; a ghost touch inside
///   a zone (where a crack's touches land) just selects it.
/// - Only one touch edits at a time, but a touch that hasn't moved gives way to a new one, so a
///   stuck ghost touch can't lock the real finger out.
/// - A tap on empty space never makes a zone, and everything can be undone or cancelled.
final class MaskEditorCanvas: UIView {
    private let editor: EditorState
    private var cancellables = Set<AnyCancellable>()

    /// A zone's geometry in this view's coordinates. `points` is empty for rectangles/ellipses.
    private struct LocalGeometry {
        var rect: CGRect
        var points: [CGPoint]
    }

    private enum Drag {
        case creating(start: CGPoint, current: CGPoint)
        case tracing(points: [CGPoint])
        case selecting
        case moving(id: UUID, startTouch: CGPoint, original: LocalGeometry)
        case resizing(id: UUID, anchor: CGPoint, original: LocalGeometry)
    }

    private var drag: Drag?
    private var activeTouch: UITouch?
    private var activeStart: CGPoint = .zero
    /// The active touch has travelled far enough to count as a drag (and its undo step is recorded).
    private var activeMoved = false

    private let handleRadius: CGFloat = 11
    private let handleHitRadius: CGFloat = 32
    private let minimumSize: CGFloat = 16
    private let traceSpacing: CGFloat = 3
    /// Movement under this is a tap (or a resting ghost touch), not a drag.
    private let moveThreshold: CGFloat = 8

    init(editor: EditorState) {
        self.editor = editor
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        contentMode = .redraw
        isMultipleTouchEnabled = true

        editor.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async {
                    self?.setNeedsDisplay()
                    self?.updateAccessibility()
                }
            }
            .store(in: &cancellables)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay()
        updateAccessibility()
    }

    // MARK: Coordinate helpers

    private var fixedSpace: UICoordinateSpace? { window?.windowScene?.screen.fixedCoordinateSpace }

    private func localGeometry(of shape: DeadZoneShape) -> LocalGeometry? {
        guard let space = fixedSpace else { return nil }
        let size = space.bounds.size
        if shape.kind == .freehand {
            let pts = shape.points(in: size).map { space.convert($0, to: self) }
            return LocalGeometry(rect: DeadZoneShape.boundingBox(of: pts), points: pts)
        }
        return LocalGeometry(rect: space.convert(shape.rect(in: size), to: self), points: [])
    }

    /// Converts local geometry back to normalised fixed-space values.
    private func normalized(_ g: LocalGeometry, kind: DeadZoneShape.Kind) -> (rect: CGRect, points: [CGPoint]?)? {
        guard let space = fixedSpace else { return nil }
        let size = space.bounds.size
        if kind == .freehand {
            let fixed = g.points.map { convert($0, to: space) }
            return (DeadZoneShape.normalize(DeadZoneShape.boundingBox(of: fixed), in: size),
                    fixed.map { DeadZoneShape.normalize($0, in: size) })
        }
        return (DeadZoneShape.normalize(convert(g.rect, to: space), in: size), nil)
    }

    private func apply(_ id: UUID, _ g: LocalGeometry) {
        guard let kind = editor.shapes.first(where: { $0.id == id })?.kind,
              let n = normalized(g, kind: kind) else { return }
        editor.update { shapes in
            guard let i = shapes.firstIndex(where: { $0.id == id }) else { return }
            shapes[i].normalizedRect = n.rect
            shapes[i].normalizedPoints = n.points
        }
    }

    private func addShape(kind: DeadZoneShape.Kind, _ g: LocalGeometry) {
        guard g.rect.width >= minimumSize || g.rect.height >= minimumSize,
              kind != .freehand || g.points.count >= 3,
              kind == .freehand || (g.rect.width >= minimumSize && g.rect.height >= minimumSize),
              let n = normalized(g, kind: kind) else { return }
        let shape = DeadZoneShape(kind: kind, normalizedRect: n.rect, normalizedPoints: n.points)
        editor.edit { $0.append(shape) }
        editor.selectedID = shape.id
    }

    /// A finished outline or brush stroke. Outlines drawn along the crack rather than around it
    /// (thinner than a fingertip) become a brush band, so the zone actually covers the crack.
    private func finishTrace(_ points: [CGPoint]) {
        let outline: [CGPoint]?
        if editor.tool == .brush || DeadZoneShape.isSliver(points) {
            let width = editor.tool == .brush ? editor.brushSize.rawValue : EditorState.BrushSize.medium.rawValue
            outline = DeadZoneShape.brushOutline(along: points, width: width)
        } else {
            outline = points
        }
        guard let outline else { return }
        addShape(kind: .freehand, LocalGeometry(rect: DeadZoneShape.boundingBox(of: outline), points: outline))
    }

    /// Re-maps geometry into a new bounding box (scales freehand points with it).
    private static func remap(_ g: LocalGeometry, to r1: CGRect) -> LocalGeometry {
        let r0 = g.rect
        let pts = g.points.map { p in
            CGPoint(x: r1.minX + (r0.width > 0 ? (p.x - r0.minX) / r0.width : 0) * r1.width,
                    y: r1.minY + (r0.height > 0 ? (p.y - r0.minY) / r0.height : 0) * r1.height)
        }
        return LocalGeometry(rect: r1, points: pts)
    }

    private static func rect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    private static func corners(of r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
         CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY)]
    }

    private func clamped(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX), y: min(max(p.y, bounds.minY), bounds.maxY))
    }

    private func isHit(_ shape: DeadZoneShape, at p: CGPoint) -> Bool {
        guard let space = fixedSpace else { return false }
        let path = shape.path(from: space, to: self).cgPath
        // Also accept touches just on the outline, so thin zones are easy to grab.
        return path.contains(p) || DeadZoneShape.outlineBand(of: path, distance: 12).contains(p)
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if activeTouch != nil {
            // Already editing. A touch that hasn't moved is probably a ghost or a resting finger:
            // let the new one take over (nothing has changed yet, so there's nothing to undo).
            guard !activeMoved else { return }
            drag = nil
            activeTouch = nil
        }
        guard let touch = touches.first else { return }
        activeTouch = touch
        activeMoved = false
        let p = touch.location(in: self)
        activeStart = p

        // 1. A corner handle of the selected zone → resize, anchored on the opposite corner.
        if let id = editor.selectedID,
           let shape = editor.shapes.first(where: { $0.id == id }),
           let g = localGeometry(of: shape) {
            let corners = Self.corners(of: g.rect)
            if let i = corners.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= handleHitRadius }) {
                drag = .resizing(id: id, anchor: corners[3 - i], original: g)
                return
            }
        }

        // 2. On a zone (topmost first): move it if it's the selected one, otherwise just select it.
        for shape in editor.shapes.reversed() where isHit(shape, at: p) {
            guard let g = localGeometry(of: shape) else { continue }
            if shape.id == editor.selectedID {
                drag = .moving(id: shape.id, startTouch: p, original: g)
            } else {
                editor.selectedID = shape.id
                drag = .selecting
            }
            return
        }

        // 3. Empty space → start a new zone (it only counts once the touch moves).
        switch editor.tool {
        case .freehand, .brush: drag = .tracing(points: [p])
        case .rectangle, .ellipse: drag = .creating(start: p, current: p)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch), let drag else { return }
        let p = clamped(touch.location(in: self))
        if !activeMoved {
            guard hypot(p.x - activeStart.x, p.y - activeStart.y) >= moveThreshold else { return }
            activeMoved = true
            switch drag {
            case .moving, .resizing: editor.edit { _ in } // one undo step for the whole drag
            default: break
            }
        }

        switch drag {
        case .selecting:
            break
        case let .creating(start, _):
            self.drag = .creating(start: start, current: p)
            setNeedsDisplay()
        case var .tracing(points):
            if let last = points.last, hypot(last.x - p.x, last.y - p.y) >= traceSpacing {
                points.append(p)
                self.drag = .tracing(points: points)
                setNeedsDisplay()
            }
        case let .moving(id, startTouch, original):
            // Keep the zone on screen, so it can always be reached again.
            let dx = min(max(p.x - startTouch.x, bounds.minX - original.rect.minX), bounds.maxX - original.rect.maxX)
            let dy = min(max(p.y - startTouch.y, bounds.minY - original.rect.minY), bounds.maxY - original.rect.maxY)
            apply(id, LocalGeometry(rect: original.rect.offsetBy(dx: dx, dy: dy),
                                    points: original.points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }))
        case let .resizing(id, anchor, original):
            var r = Self.rect(from: anchor, to: p)
            r.size.width = max(r.width, minimumSize)
            r.size.height = max(r.height, minimumSize)
            apply(id, Self.remap(original, to: r))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        switch drag {
        case let .creating(start, _) where activeMoved:
            addShape(kind: editor.tool == .ellipse ? .ellipse : .rectangle,
                     LocalGeometry(rect: Self.rect(from: start, to: clamped(touch.location(in: self))), points: []))
        case let .tracing(points) where activeMoved:
            finishTrace(points)
        case .creating, .tracing:
            editor.selectedID = nil // a tap on empty space: deselect, never a new zone
        default:
            break
        }
        finishDrag()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        finishDrag()
    }

    private func finishDrag() {
        drag = nil
        activeTouch = nil
        activeMoved = false
        setNeedsDisplay()
    }

    // MARK: Accessibility

    /// Each zone is an element VoiceOver can find, with Select and Delete actions.
    private func updateAccessibility() {
        guard let space = fixedSpace else { return }
        accessibilityElements = editor.shapes.enumerated().map { index, shape in
            let element = UIAccessibilityElement(accessibilityContainer: self)
            let kind = switch shape.kind {
            case .rectangle: "rectangle"
            case .ellipse: "ellipse"
            case .freehand: "outline"
            }
            element.accessibilityLabel = "Dead zone \(index + 1), \(kind)"
            element.accessibilityValue = shape.id == editor.selectedID ? "Selected" : nil
            element.accessibilityFrameInContainerSpace = shape.path(from: space, to: self).bounds
            element.accessibilityTraits = .button
            let id = shape.id
            element.accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "Delete zone") { [weak self] _ in
                    self?.editor.edit { $0.removeAll { $0.id == id } }
                    return true
                },
            ]
            return element
        }
    }

    override func accessibilityActivate() -> Bool { false }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        drawGrid()
        guard let space = fixedSpace else { return }

        for shape in editor.shapes {
            let selected = shape.id == editor.selectedID
            let tint: UIColor = selected ? .systemBlue : .systemRed
            let body = shape.path(from: space, to: self)

            tint.withAlphaComponent(0.25).setFill()
            body.fill()
            tint.setStroke()
            body.lineWidth = selected ? 2.5 : 1.5
            body.lineJoinStyle = .round
            body.stroke()

            if selected, let g = localGeometry(of: shape) {
                if shape.kind == .freehand {
                    let box = UIBezierPath(rect: g.rect)
                    box.setLineDash([4, 4], count: 2, phase: 0)
                    box.lineWidth = 1
                    UIColor.systemBlue.withAlphaComponent(0.6).setStroke()
                    box.stroke()
                }
                for c in Self.corners(of: g.rect) {
                    let handle = UIBezierPath(ovalIn: CGRect(x: c.x - handleRadius, y: c.y - handleRadius,
                                                             width: handleRadius * 2, height: handleRadius * 2))
                    UIColor.white.setFill()
                    handle.fill()
                    UIColor.systemBlue.setStroke()
                    handle.lineWidth = 2
                    handle.stroke()
                }
            }
        }

        drawCreationPreview()

        if editor.shapes.isEmpty, drag == nil {
            drawHint(editor.tool == .brush ? "Paint over the cracked area to mask it"
                                           : "Trace around the cracked area to mask it")
        }
    }

    private func drawCreationPreview() {
        guard activeMoved else { return }
        switch drag {
        case let .creating(start, current):
            let r = Self.rect(from: start, to: current)
            let preview = editor.tool == .ellipse ? UIBezierPath(ovalIn: r) : UIBezierPath(rect: r)
            strokePreview(preview)
        case let .tracing(points):
            if editor.tool == .brush {
                // The band being painted, as wide as the zone it will make.
                let line = UIBezierPath()
                line.move(to: points[0])
                for p in points.dropFirst() { line.addLine(to: p) }
                line.lineWidth = editor.brushSize.rawValue
                line.lineCapStyle = .round
                line.lineJoinStyle = .round
                UIColor.systemRed.withAlphaComponent(0.25).setStroke()
                line.stroke()
            } else {
                strokePreview(UIBezierPath(cgPath: DeadZoneShape.polygon(points)))
            }
        default:
            return
        }
    }

    private func strokePreview(_ preview: UIBezierPath) {
        UIColor.systemRed.withAlphaComponent(0.15).setFill()
        preview.fill()
        preview.setLineDash([6, 4], count: 2, phase: 0)
        preview.lineWidth = 2
        preview.lineJoinStyle = .round
        UIColor.systemRed.setStroke()
        preview.stroke()
    }

    private func drawGrid() {
        let spacing: CGFloat = 40
        let grid = UIBezierPath()
        var x: CGFloat = 0
        while x <= bounds.width { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: bounds.height)); x += spacing }
        var y: CGFloat = 0
        while y <= bounds.height { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: bounds.width, y: y)); y += spacing }
        grid.lineWidth = 0.5
        UIColor.separator.setStroke()
        grid.stroke()
    }

    private func drawHint(_ text: String) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.preferredFont(forTextStyle: .title3),
            .foregroundColor: UIColor.secondaryLabel,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let origin = CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2)
        (text as NSString).draw(at: origin, withAttributes: attrs)
    }
}

struct MaskEditorCanvasView: UIViewRepresentable {
    let editor: EditorState

    func makeUIView(context: Context) -> MaskEditorCanvas { MaskEditorCanvas(editor: editor) }
    func updateUIView(_ uiView: MaskEditorCanvas, context: Context) {}
}
