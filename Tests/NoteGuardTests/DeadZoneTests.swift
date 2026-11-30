import Testing
import Foundation
import CoreGraphics
import UIKit
@testable import NoteGuard

@Suite("Dead zones")
struct DeadZoneTests {
    let screen = CGSize(width: 1000, height: 1000)

    @Test func rectangleBlocksExactlyItsArea() {
        let zone = DeadZoneShape(kind: .rectangle, normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2))
        #expect(zone.contains(CGPoint(x: 150, y: 150), screenSize: screen))
        #expect(zone.contains(CGPoint(x: 299, y: 150), screenSize: screen))
        // One point outside the edge is a valid touch: there's no margin.
        #expect(!zone.contains(CGPoint(x: 301, y: 150), screenSize: screen))
        #expect(!zone.contains(CGPoint(x: 150, y: 99), screenSize: screen))
    }

    @Test func storeIgnoresTheOldPaddingSetting() throws {
        // Older versions saved a padding margin (and blocked touches in it).
        let defaults = UserDefaults.standard
        let previous = defaults.data(forKey: "deadZones.v1")
        defer { defaults.set(previous, forKey: "deadZones.v1") }
        let json = #"{"shapes":[{"id":"6E1B0D6A-4E0B-4C3B-9A49-1E8D5A2C9F11","kind":"rectangle","normalizedRect":[[0.1,0.1],[0.2,0.2]]}],"isEnabled":true,"padding":30,"showsZones":true}"#
        defaults.set(Data(json.utf8), forKey: "deadZones.v1")

        let store = DeadZoneStore()
        #expect(store.shapes.count == 1)
        #expect(store.blocks(fixedPoint: CGPoint(x: 150, y: 150), screenSize: screen))
        #expect(!store.blocks(fixedPoint: CGPoint(x: 305, y: 150), screenSize: screen))
    }

    @Test func ellipseExcludesItsBoundingBoxCorners() {
        let zone = DeadZoneShape(kind: .ellipse, normalizedRect: CGRect(x: 0, y: 0, width: 0.4, height: 0.4))
        #expect(zone.contains(CGPoint(x: 200, y: 200), screenSize: screen))
        #expect(!zone.contains(CGPoint(x: 10, y: 10), screenSize: screen))
    }

    @Test func freehandUsesItsOutlineNotItsBox() {
        // An L shape: the notch at the top right is inside the bounding box but outside the zone.
        let points = [CGPoint(x: 0.1, y: 0.1), CGPoint(x: 0.2, y: 0.1), CGPoint(x: 0.2, y: 0.3),
                      CGPoint(x: 0.4, y: 0.3), CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0.1, y: 0.4)]
        let zone = DeadZoneShape(kind: .freehand, normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.3, height: 0.3),
                                 normalizedPoints: points)
        #expect(zone.contains(CGPoint(x: 150, y: 350), screenSize: screen))
        #expect(!zone.contains(CGPoint(x: 350, y: 150), screenSize: screen))
    }

    @Test func zonesSavedBeforeFreehandExistedStillDecode() throws {
        // Version 1 had no normalizedPoints key.
        let json = #"{"id":"6E1B0D6A-4E0B-4C3B-9A49-1E8D5A2C9F11","kind":"rectangle","normalizedRect":[[0.1,0.2],[0.3,0.4]]}"#
        let zone = try JSONDecoder().decode(DeadZoneShape.self, from: Data(json.utf8))
        #expect(zone.kind == .rectangle)
        #expect(zone.normalizedPoints == nil)
        #expect(zone.normalizedRect == CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4))
    }

    @Test func normaliseRoundTrips() {
        let rect = CGRect(x: 120, y: 40, width: 300, height: 90)
        let n = DeadZoneShape.normalize(rect, in: screen)
        #expect(DeadZoneShape(kind: .rectangle, normalizedRect: n).rect(in: screen) == rect)
    }

    // MARK: Shield windows

    private let screenBounds = CGRect(x: 0, y: 0, width: 1024, height: 1366)

    private func area(_ rects: [CGRect]) -> CGFloat { rects.reduce(0) { $0 + $1.width * $1.height } }

    @Test func aRectangleNeedsOneWindowOfExactlyItsSize() {
        let zone = CGRect(x: 100, y: 200, width: 150, height: 80)
        #expect(ShieldLayout.pieces(covering: [CGPath(rect: zone, transform: nil)], within: screenBounds) == [zone])
    }

    @Test func zonesInOppositeCornersDontCoverTheScreenBetween() {
        let paths = [CGPath(ellipseIn: CGRect(x: 10, y: 10, width: 60, height: 60), transform: nil),
                     CGPath(ellipseIn: CGRect(x: 950, y: 1290, width: 60, height: 60), transform: nil)]
        let pieces = ShieldLayout.pieces(covering: paths, within: screenBounds)
        #expect(area(pieces) < 2 * 100 * 100, "about the zones' own size, not the space between them")
        #expect(!pieces.contains { $0.contains(CGPoint(x: 512, y: 683)) }, "the middle of the screen stays live")
    }

    @Test func aDiagonalCrackIsCoveredByStripsNotItsBoundingBox() throws {
        // A thin band along the diagonal, as traced around a long crack.
        let band = DeadZoneShape.polygon([CGPoint(x: 0, y: 30), CGPoint(x: 30, y: 0), CGPoint(x: 1024, y: 1336),
                                          CGPoint(x: 994, y: 1366)])
        let pieces = ShieldLayout.pieces(covering: [band], within: screenBounds)
        #expect(pieces.count <= 48)
        for (i, a) in pieces.enumerated() {
            for b in pieces[(i + 1)...] where a.intersects(b) {
                #expect(a.intersection(b).isEmpty, "strips meet without overlapping (overlaps tint twice)")
            }
        }
        #expect(area(pieces) < area([screenBounds]) * 0.3, "\(Int(area(pieces) / area([screenBounds]) * 100))% of the screen")
        // Every point of the zone is still inside some window, so it's still blocked.
        for t in stride(from: 0.02, to: 0.98, by: 0.01) {
            let point = CGPoint(x: 15 + (1009 - 15) * t, y: 15 + (1351 - 15) * t)
            #expect(band.contains(point))
            #expect(pieces.contains { $0.contains(point) }, "\(point) is covered")
        }
    }

    @Test func zonesOutsideTheSceneGetNoWindow() {
        let narrow = CGRect(x: 0, y: 0, width: 320, height: 1366) // a Split View slice
        let zone = CGPath(rect: CGRect(x: 600, y: 100, width: 100, height: 100), transform: nil)
        #expect(ShieldLayout.pieces(covering: [zone], within: narrow).isEmpty)
    }

    // MARK: Zone editor

    @Test func aLineTracedAlongACrackIsASliver() {
        let line = (0...40).map { CGPoint(x: 100 + Double($0) * 10, y: 300 + Double($0) * 4) }
        let ring = (0..<60).map { i -> CGPoint in
            let a = Double(i) / 60 * 2 * .pi
            return CGPoint(x: 300 + cos(a) * 120, y: 300 + sin(a) * 60)
        }
        #expect(DeadZoneShape.isSliver(line), "a line back and forth has almost no area")
        #expect(!DeadZoneShape.isSliver(ring), "an outline around an area is a real zone")
    }

    @Test func aBrushStrokeCoversABandAlongIt() throws {
        let stroke = (0...20).map { CGPoint(x: 100 + Double($0) * 20, y: 200 + Double($0) * 10) }
        let outline = try #require(DeadZoneShape.brushOutline(along: stroke, width: 40))
        let path = DeadZoneShape.polygon(outline)
        for p in stroke { #expect(path.contains(p), "\(p) on the stroke is covered") }
        // 15 points either side of the line is inside a 40-point band; 30 points is not.
        let length = (20.0 * 20.0 + 10.0 * 10.0).squareRoot()
        let normal = CGPoint(x: -10 / length, y: 20 / length)
        let mid = stroke[10]
        #expect(path.contains(CGPoint(x: mid.x + normal.x * 15, y: mid.y + normal.y * 15)))
        #expect(!path.contains(CGPoint(x: mid.x + normal.x * 30, y: mid.y + normal.y * 30)))
        #expect(!DeadZoneShape.isSliver(outline))
    }

    @Test func aBrushStrokeThatLoopsBackIsStillOneZone() throws {
        let loop = (0...80).map { i -> CGPoint in
            let a = Double(i) / 80 * 2.2 * .pi
            return CGPoint(x: 300 + cos(a) * 100, y: 300 + sin(a) * 100)
        }
        let outline = try #require(DeadZoneShape.brushOutline(along: loop, width: 30))
        let path = DeadZoneShape.polygon(outline)
        #expect(path.contains(CGPoint(x: 400, y: 300)), "on the stroke")
        #expect(outline.count < 2000, "simplified (\(outline.count) points)")
    }

    @Test func editorChangesOnlyReachTheShieldOnDone() {
        let first = DeadZoneShape(kind: .rectangle, normalizedRect: CGRect(x: 0.1, y: 0.1, width: 0.1, height: 0.1))
        let editor = EditorState(shapes: [first])
        #expect(!editor.hasChanges)
        editor.edit { $0.append(DeadZoneShape(kind: .ellipse, normalizedRect: CGRect(x: 0.5, y: 0.5, width: 0.2, height: 0.2))) }
        editor.selectedID = first.id
        editor.deleteSelected()
        #expect(editor.shapes.count == 1)
        #expect(editor.selectedID == nil)
        #expect(editor.hasChanges)

        editor.undo()
        #expect(editor.shapes.count == 2, "delete undone")
        editor.clearAll()
        #expect(editor.shapes.isEmpty)
        editor.undo()
        editor.undo()
        #expect(editor.shapes == [first], "back to how it started")
        #expect(!editor.hasChanges)
        #expect(!editor.canUndo)
    }

    @Test func unreadableZonesAreSkippedNotEverythingLost() throws {
        let defaults = UserDefaults.standard
        let key = "deadZones.v1", backup = "deadZones.v1.unreadable"
        let previous = defaults.data(forKey: key), previousBackup = defaults.data(forKey: backup)
        defer {
            defaults.set(previous, forKey: key)
            defaults.set(previousBackup, forKey: backup)
        }
        defaults.removeObject(forKey: backup)

        // One zone of a kind this version doesn't know, one it does, and a setting it doesn't know.
        let json = #"{"shapes":[{"id":"6E1B0D6A-4E0B-4C3B-9A49-1E8D5A2C9F11","kind":"hexagon","normalizedRect":[[0.1,0.1],[0.2,0.2]]},{"id":"7E1B0D6A-4E0B-4C3B-9A49-1E8D5A2C9F11","kind":"rectangle","normalizedRect":[[0.5,0.5],[0.2,0.2]]}],"isEnabled":false,"showsZones":true,"futureSetting":3}"#
        defaults.set(Data(json.utf8), forKey: key)
        let store = DeadZoneStore()
        #expect(store.shapes.count == 1, "the readable zone survives")
        #expect(store.isEnabled == false)

        // Data that can't be read at all is kept aside before anything saves over it.
        defaults.set(Data("not json".utf8), forKey: key)
        _ = DeadZoneStore()
        #expect(defaults.data(forKey: backup) == Data("not json".utf8))
    }
}
