import UIKit
import Combine

/// One masked region of the glass: a rectangle, an ellipse, or a freehand outline.
///
/// Geometry is stored in the screen's *fixed* coordinate space (portrait, home button at the
/// bottom), normalised to 0...1. That keeps the zone glued to the physical crack through
/// rotation, Split View and Stage Manager, whatever the app's window happens to be doing.
struct DeadZoneShape: Codable, Identifiable, Equatable {
    enum Kind: String, Codable, CaseIterable, Identifiable {
        case rectangle, ellipse, freehand
        var id: String { rawValue }
    }

    var id = UUID()
    var kind: Kind
    /// Bounding box (all kinds).
    var normalizedRect: CGRect
    /// Closed outline for `.freehand`; nil for the other kinds.
    var normalizedPoints: [CGPoint]?

    // MARK: Fixed-space geometry

    func rect(in screenSize: CGSize) -> CGRect {
        CGRect(x: normalizedRect.minX * screenSize.width,
               y: normalizedRect.minY * screenSize.height,
               width: normalizedRect.width * screenSize.width,
               height: normalizedRect.height * screenSize.height)
    }

    func points(in screenSize: CGSize) -> [CGPoint] {
        (normalizedPoints ?? []).map { CGPoint(x: $0.x * screenSize.width, y: $0.y * screenSize.height) }
    }

    /// The outline in fixed-space points.
    func fixedPath(screenSize: CGSize) -> CGPath {
        switch kind {
        case .rectangle: CGPath(rect: rect(in: screenSize), transform: nil)
        case .ellipse: CGPath(ellipseIn: rect(in: screenSize), transform: nil)
        case .freehand: Self.polygon(points(in: screenSize))
        }
    }

    /// Exactly the area the user masked: no margin, so every touch outside the outline counts.
    func contains(_ point: CGPoint, screenSize: CGSize) -> Bool {
        fixedPath(screenSize: screenSize).contains(point)
    }

    /// The outline converted into another coordinate space (e.g. a view), point by point so it
    /// stays exact when the interface is rotated relative to the glass.
    func path(from fixedSpace: UICoordinateSpace, to target: UICoordinateSpace) -> UIBezierPath {
        let size = fixedSpace.bounds.size
        switch kind {
        case .rectangle:
            return UIBezierPath(rect: fixedSpace.convert(rect(in: size), to: target))
        case .ellipse:
            return UIBezierPath(ovalIn: fixedSpace.convert(rect(in: size), to: target))
        case .freehand:
            let local = points(in: size).map { fixedSpace.convert($0, to: target) }
            return UIBezierPath(cgPath: Self.polygon(local))
        }
    }

    // MARK: Helpers

    static func polygon(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        for p in points.dropFirst() { path.addLine(to: p) }
        path.closeSubpath()
        return path
    }

    /// A band `distance` wide either side of the outline. Only the zone editor uses it, so thin
    /// zones are easy to grab; it never blocks touches.
    static func outlineBand(of path: CGPath, distance: CGFloat) -> CGPath {
        path.copy(strokingWithWidth: distance * 2, lineCap: .round, lineJoin: .round, miterLimit: 10)
    }

    static func normalize(_ rect: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: rect.minX / size.width, y: rect.minY / size.height,
               width: rect.width / size.width, height: rect.height / size.height)
    }

    static func normalize(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x / size.width, y: point.y / size.height)
    }

    /// The outline of a band `width` wide along `points` (a brush stroke), as one closed polygon.
    /// Self-overlaps are merged; nil if there's nothing to outline.
    static func brushOutline(along points: [CGPoint], width: CGFloat) -> [CGPoint]? {
        guard let first = points.first, width > 0 else { return nil }
        let line = CGMutablePath()
        line.move(to: first)
        if points.count == 1 {
            line.addLine(to: CGPoint(x: first.x + 0.5, y: first.y)) // a dab still gets a round blob
        } else {
            for p in points.dropFirst() { line.addLine(to: p) }
        }
        let band = line.copy(strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 10)
            .normalized().flattened(threshold: 0.5)
        // The outer boundary is the subpath enclosing the most area (others are holes from loops).
        var subpaths: [[CGPoint]] = []
        band.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint: subpaths.append([e.points[0]])
            case .addLineToPoint: if !subpaths.isEmpty { subpaths[subpaths.count - 1].append(e.points[0]) }
            default: break // flattened: no curves; closeSubpath needs no point
            }
        }
        guard let outer = subpaths.max(by: { abs(area(of: $0)) < abs(area(of: $1)) }), outer.count >= 3 else { return nil }
        return simplified(outer, spacing: 2)
    }

    /// Signed area of a closed polygon (shoelace formula).
    static func area(of points: [CGPoint]) -> CGFloat {
        guard points.count >= 3 else { return 0 }
        var sum: CGFloat = 0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            sum += a.x * b.y - b.x * a.y
        }
        return sum / 2
    }

    static func perimeter(of points: [CGPoint]) -> CGFloat {
        guard points.count >= 2 else { return 0 }
        return points.indices.reduce(0) { total, i in
            let a = points[i], b = points[(i + 1) % points.count]
            return total + hypot(b.x - a.x, b.y - a.y)
        }
    }

    /// A traced outline that's really a line (drawn along the crack rather than around it): its
    /// average thickness is under `thickness` points, so as a zone it would block almost nothing.
    static func isSliver(_ points: [CGPoint], thickness: CGFloat = 10) -> Bool {
        let p = perimeter(of: points)
        guard p > 0 else { return true }
        return 2 * abs(area(of: points)) / p < thickness
    }

    /// Drops points closer than `spacing` to the previous kept one.
    static func simplified(_ points: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        var out: [CGPoint] = []
        for p in points where out.last.map({ hypot($0.x - p.x, $0.y - p.y) >= spacing }) ?? true { out.append(p) }
        return out
    }

    static func boundingBox(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .null }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { $0.union(CGRect(origin: $1, size: .zero)) }
    }
}

/// The user's dead-zone map plus shield settings, persisted across launches.
final class DeadZoneStore: ObservableObject {
    static let shared = DeadZoneStore()

    @Published var shapes: [DeadZoneShape] = [] { didSet { save() } }
    /// Master switch for the shield.
    @Published var isEnabled = true { didSet { save() } }
    /// Tint the zones on screen and flash each touch that gets blocked.
    @Published var showsZones = true { didSet { save() } }
    /// While the zone editor is open the shield steps aside so zones can be moved and resized.
    @Published var isEditing = false
    @Published private(set) var blockedCount = 0

    /// Fires with the fixed-space location of every blocked touch.
    let blockedTouch = PassthroughSubject<CGPoint, Never>()

    private struct Persisted: Codable {
        var shapes: [DeadZoneShape]
        var isEnabled: Bool
        /// Older versions blocked a margin around each zone. Still decoded, and ignored.
        var padding: Double?
        var showsZones: Bool

        init(shapes: [DeadZoneShape], isEnabled: Bool, showsZones: Bool) {
            self.shapes = shapes
            self.isEnabled = isEnabled
            self.showsZones = showsZones
        }

        /// Forgiving, so a future version's data (a new field, a new kind of zone) never makes the
        /// whole map unreadable: missing settings get defaults, and zones that can't be read are
        /// skipped rather than taking the others down with them.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            shapes = (try? c.decode([Lossy<DeadZoneShape>].self, forKey: .shapes))?.compactMap(\.value) ?? []
            isEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isEnabled)) ?? true
            showsZones = (try? c.decodeIfPresent(Bool.self, forKey: .showsZones)) ?? true
            padding = nil
        }
    }

    /// Decodes a value if it can, without failing the surrounding array.
    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    /// Where unreadable zone data is kept, so it isn't lost by being overwritten on the next save.
    private let backupKey = "deadZones.v1.unreadable"

    private let defaultsKey = "deadZones.v1"
    private let setupKey = "deadZones.setupShown"
    private var isLoading = false

    /// Whether the first-launch zone setup has been shown on this device. Zones and this flag live
    /// in this device's UserDefaults (not iCloud), since a crack belongs to one particular iPad.
    var hasShownSetup: Bool {
        get { UserDefaults.standard.bool(forKey: setupKey) }
        set { UserDefaults.standard.set(newValue, forKey: setupKey) }
    }

    init() {
        load()
        applySettingsOverride()
        // The Settings app's "Turn Off Touch Shield" switch is the way out if a zone ever covers
        // the controls needed to turn the shield off. It's read whenever NoteGuard comes back.
        settingsObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettingsOverride() }
        }
    }

    private static let settingsTurnOffKey = "shield.turnOffFromSettings"
    private var settingsObserver: NSObjectProtocol?

    private func applySettingsOverride() {
        guard UserDefaults.standard.bool(forKey: Self.settingsTurnOffKey) else { return }
        UserDefaults.standard.set(false, forKey: Self.settingsTurnOffKey)
        isEnabled = false
    }

    func blocks(fixedPoint: CGPoint, screenSize: CGSize) -> Bool {
        guard isEnabled, !isEditing else { return false }
        return shapes.contains { $0.contains(fixedPoint, screenSize: screenSize) }
    }

    func recordBlocked(at fixedPoint: CGPoint) {
        blockedCount += 1
        blockedTouch.send(fixedPoint)
    }

    func resetBlockedCount() { blockedCount = 0 }

    // MARK: Persistence

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return }
        guard let saved = try? JSONDecoder().decode(Persisted.self, from: data) else {
            // Not even the outline of the data could be read: keep a copy before anything saves.
            if UserDefaults.standard.data(forKey: backupKey) == nil {
                UserDefaults.standard.set(data, forKey: backupKey)
            }
            return
        }
        isLoading = true
        shapes = saved.shapes
        isEnabled = saved.isEnabled
        showsZones = saved.showsZones
        isLoading = false
    }

    private func save() {
        guard !isLoading else { return }
        let snapshot = Persisted(shapes: shapes, isEnabled: isEnabled, showsZones: showsZones)
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
