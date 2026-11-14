import UIKit
import Combine

/// The touch shield for one window scene.
///
/// Small transparent windows float above the whole app. Hit-testing is the trick: for a point
/// inside a dead zone a shield window claims the touch and quietly discards it; for any other
/// point it returns `nil`, so UIKit hands the touch to the app's real window underneath. Because
/// blocked touches land in a *different window*, they can't disturb a stroke, scroll or gesture
/// that is already in progress in the app.
///
/// Only touches that *start* in a zone are blocked. A stylus stroke that begins outside and
/// drifts into a zone keeps going.
///
/// The windows together cover the zones and as little else as possible. Some system UI — notably
/// the Files browser — runs in another process, and the system won't deliver touches to it through
/// a window above it, even a pass-through one, so every point a window covers is dead there. One
/// window around all the zones could cover most of the screen (two small zones in opposite
/// corners), so each zone gets its own windows, cut into strips along its outline.
final class SceneShield {
    private weak var scene: UIWindowScene?
    private let store: DeadZoneStore
    private var windows: [ShieldWindow] = []
    private var cancellables = Set<AnyCancellable>()

    init(windowScene: UIWindowScene, store: DeadZoneStore) {
        scene = windowScene
        self.store = store
        // Only what changes the shape of the shield; not the blocked-touch counter, which ticks
        // with every ghost touch.
        Publishers.Merge4(store.$shapes.map { _ in () }, store.$isEnabled.map { _ in () },
                          store.$isEditing.map { _ in () }, store.$showsZones.map { _ in () })
            .receive(on: DispatchQueue.main) // @Published fires before the new value lands
            .sink { [weak self] in self?.update() }
            .store(in: &cancellables)
        update()
    }

    /// Fits the windows around the zones in the scene's current orientation and size.
    /// Call again whenever the scene rotates or resizes.
    func update() {
        guard let scene, store.isEnabled, !store.isEditing, !store.shapes.isEmpty else {
            layOut([])
            return
        }
        let fixed = scene.screen.fixedCoordinateSpace
        let sceneSpace = scene.effectiveGeometry.coordinateSpace
        let paths = store.shapes.map { $0.path(from: fixed, to: sceneSpace).cgPath }
        // Zones outside this scene (e.g. a narrow Split View) need no window here.
        layOut(ShieldLayout.pieces(covering: paths, within: sceneSpace.bounds))
    }

    private func layOut(_ frames: [CGRect]) {
        guard let scene else { return }
        while windows.count < frames.count { windows.append(ShieldWindow(windowScene: scene, store: store)) }
        for (index, window) in windows.enumerated() {
            guard index < frames.count else {
                window.isHidden = true
                continue
            }
            if window.frame != frames[index] { window.frame = frames[index] }
            window.isHidden = false
            window.overlay.setNeedsDisplay()
        }
    }
}

/// Splits zone outlines into a few rectangles that cover them closely.
enum ShieldLayout {
    /// Rectangles (in the same space as `paths`) that together cover every path, clipped to
    /// `bounds`, using at most about `maxPieces` of them.
    static func pieces(covering paths: [CGPath], within bounds: CGRect, maxPieces: Int = 48) -> [CGRect] {
        let bounds = bounds.integral
        var cell: CGFloat = 24
        while true {
            let pieces = paths.flatMap { cover($0, within: bounds, cell: cell) }
            if pieces.count <= maxPieces || cell >= 512 { return pieces }
            cell *= 2 // coarser strips: a little more dead area, far fewer windows
        }
    }

    /// Cells of a `cell`-sized grid that touch the path, joined into runs along each row, and runs
    /// with the same span in consecutive rows joined into one rectangle.
    static func cover(_ path: CGPath, within bounds: CGRect, cell: CGFloat) -> [CGRect] {
        // Whole points throughout, so neighbouring strips meet exactly: an overlap would tint twice.
        let box = path.boundingBoxOfPath.intersection(bounds).integral
        guard !box.isNull, box.width > 0, box.height > 0 else { return [] }
        if path.isRect(nil) { return [box] } // fills its box exactly
        let columns = Int((box.width / cell).rounded(.up))
        let rows = Int((box.height / cell).rounded(.up))
        func cellRect(column: Int, row: Int, span: Int = 1) -> CGRect {
            CGRect(x: box.minX + CGFloat(column) * cell, y: box.minY + CGFloat(row) * cell,
                   width: CGFloat(span) * cell, height: cell).intersection(box)
        }
        var done: [CGRect] = []
        var open: [CGRect] = [] // runs from the previous row that may continue down
        for row in 0..<rows {
            var runs: [CGRect] = []
            var start: Int?
            for column in 0...columns {
                let hit = column < columns && path.intersects(CGPath(rect: cellRect(column: column, row: row), transform: nil))
                if hit, start == nil { start = column }
                if !hit, let first = start {
                    runs.append(cellRect(column: first, row: row, span: column - first))
                    start = nil
                }
            }
            var next: [CGRect] = []
            for run in runs {
                if let above = open.firstIndex(where: { $0.minX == run.minX && $0.maxX == run.maxX }) {
                    var grown = open.remove(at: above)
                    grown.size.height = run.maxY - grown.minY
                    next.append(grown)
                } else {
                    next.append(run)
                }
            }
            done += open
            open = next
        }
        return done + open
    }
}

/// One piece of the shield: claims touches that start inside a zone, lets everything else through.
final class ShieldWindow: UIWindow {
    private let store: DeadZoneStore
    let overlay: ShieldOverlayView

    init(windowScene: UIWindowScene, store: DeadZoneStore) {
        self.store = store
        self.overlay = ShieldOverlayView(store: store)
        super.init(windowScene: windowScene)
        windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
        backgroundColor = .clear
        clipsToBounds = false // blocked-touch flashes can spill past the zone's edge
        rootViewController = ShieldViewController(overlay: overlay)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// A ghost touch landing here must never take keyboard focus from the notebook (which would
    /// drop the keyboard or the tool palette).
    override var canBecomeKey: Bool { false }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let space = windowScene?.screen.fixedCoordinateSpace else { return nil }
        let fixed = convert(point, to: space)
        return store.blocks(fixedPoint: fixed, screenSize: space.bounds.size) ? overlay : nil
    }
}

private final class ShieldViewController: UIViewController {
    private let overlay: ShieldOverlayView

    init(overlay: ShieldOverlayView) {
        self.overlay = overlay
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() { view = overlay }
    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
    override var prefersStatusBarHidden: Bool { false }
}

/// Draws the zones (when "Show zones" is on), flashes blocked touches, and acts as the sink
/// that receives and ignores every blocked touch.
final class ShieldOverlayView: UIView {
    private let store: DeadZoneStore

    init(store: DeadZoneStore) {
        self.store = store
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isMultipleTouchEnabled = true
        clipsToBounds = false
        isAccessibilityElement = false

    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var fixedSpace: UICoordinateSpace? { window?.windowScene?.screen.fixedCoordinateSpace }

    override func layoutSubviews() {
        super.layoutSubviews()
        setNeedsDisplay() // rotation / resize
    }

    override func draw(_ rect: CGRect) {
        guard store.showsZones, store.isEnabled, !store.isEditing, let space = fixedSpace else { return }
        for shape in store.shapes {
            let body = shape.path(from: space, to: self)
            UIColor.systemRed.withAlphaComponent(0.16).setFill()
            body.fill()
            UIColor.systemRed.withAlphaComponent(0.55).setStroke()
            body.lineWidth = 1.5
            body.stroke()
        }
    }

    /// Flashed by the piece that received the touch, so neighbouring pieces don't each draw one.
    private func flashMarker(at point: CGPoint) {
        guard store.showsZones else { return }
        let marker = UIView(frame: CGRect(x: 0, y: 0, width: 36, height: 36))
        marker.center = point
        marker.layer.cornerRadius = 18
        marker.backgroundColor = UIColor.systemRed.withAlphaComponent(0.35)
        marker.layer.borderColor = UIColor.systemRed.cgColor
        marker.layer.borderWidth = 2
        marker.isUserInteractionEnabled = false
        addSubview(marker)
        UIView.animate(withDuration: 0.7, delay: 0, options: [.curveEaseOut], animations: {
            marker.alpha = 0
            marker.transform = CGAffineTransform(scaleX: 1.8, y: 1.8)
        }, completion: { _ in marker.removeFromSuperview() })
    }

    // MARK: Touch sink — record, then ignore.

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let space = fixedSpace else { return }
        for touch in touches {
            let point = touch.location(in: self)
            store.recordBlocked(at: convert(point, to: space))
            flashMarker(at: point)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {}
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {}
}
