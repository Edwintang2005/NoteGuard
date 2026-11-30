import UIKit
import PencilKit
@testable import NoteGuard

/// A PencilKit stroke through `points` with a constant width.
func makeStroke(_ points: [CGPoint], width: CGFloat = 3, ink: PKInk = PKInk(.pen, color: .black)) -> PKStroke {
    let samples = points.enumerated().map { i, p in
        PKStrokePoint(location: p, timeOffset: Double(i) * 0.01, size: CGSize(width: width, height: width),
                      opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
    }
    return PKStroke(ink: ink, path: PKStrokePath(controlPoints: samples, creationDate: Date()), transform: .identity, mask: nil)
}

/// Points every `spacing` along the polygon through `corners` (closed if `closed`), with a small,
/// deterministic wobble so recognisers see something hand-drawn.
func roughPath(_ corners: [CGPoint], closed: Bool, spacing: CGFloat = 4, wobble: CGFloat = 2) -> [CGPoint] {
    let vertices = closed ? corners + [corners[0]] : corners
    var out: [CGPoint] = []
    var n = 0
    for i in 0..<(vertices.count - 1) {
        let a = vertices[i], b = vertices[i + 1]
        let steps = max(1, Int(hypot(b.x - a.x, b.y - a.y) / spacing))
        for s in 0..<steps {
            let t = CGFloat(s) / CGFloat(steps)
            let jitter = sin(CGFloat(n) * 0.9) * wobble
            out.append(CGPoint(x: a.x + (b.x - a.x) * t + jitter, y: a.y + (b.y - a.y) * t - jitter))
            n += 1
        }
    }
    out.append(vertices[vertices.count - 1])
    return out
}

/// A fresh one-page notebook file in a temporary folder.
func makeNotebook(_ template: PageTemplate = .lined) throws -> URL {
    try PageSource.builtIn(template).makeNotebookFile()
}

/// Runs `body` as its own undo group, so tests can undo operations one at a time.
func undoGroup(_ document: NoteDocument, _ body: () -> Void) {
    document.undoManager.groupsByEvent = false
    document.undoManager.beginUndoGrouping()
    body()
    document.undoManager.endUndoGrouping()
}

/// Draws with `draw` into a transparent RGBA bitmap (top-left origin) and returns the alpha channel.
func alphaChannel(size: CGSize, _ draw: (CGContext) -> Void) -> [UInt8] {
    let width = Int(size.width), height = Int(size.height)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        draw(context)
    }
    return stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
}

/// Draws with `draw` over white (top-left origin) and counts near-black pixels.
func darkPixelCount(size: CGSize, _ draw: (CGContext) -> Void) -> Int {
    let width = Int(size.width), height = Int(size.height)
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        draw(context)
    }
    return stride(from: 0, to: pixels.count, by: 4).filter { i in
        pixels[i] < 60 && pixels[i + 1] < 60 && pixels[i + 2] < 60
    }.count
}

/// A one-page, 200 × 200 PDF written by hand, with `annotations` (dictionary source, without the
/// `<< >>`) attached to the page as objects 5, 6, …, and any `extra` objects after them.
func handmadePDF(annotations: [String], extra: [String] = []) -> Data {
    let content = "0.9 g 0 0 200 200 re f"
    let annotRefs = annotations.indices.map { "\($0 + 5) 0 R" }.joined(separator: " ")
    var objects = [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 200] /Resources << >> /Contents 4 0 R /Annots [\(annotRefs)] >>",
        "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
    ]
    objects += annotations.map { "<< \($0) >>" }
    objects += extra
    return pdfData(objects: objects)
}

/// A PDF made of `objects` (sources without `obj`/`endobj`), numbered from 1; object 1 is the
/// catalog. Streams can be written as `<< … >>` followed by `STREAM:` and their content, and get
/// their /Length filled in.
func pdfData(objects: [String]) -> Data {
    let objects = objects.map { object -> String in
        guard let range = object.range(of: " STREAM:") else { return object }
        let dict = object[..<range.lowerBound].dropLast(2) // without the closing >>
        let content = object[range.upperBound...]
        return "\(dict) /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream"
    }
    var file = "%PDF-1.5\n"
    var offsets: [Int] = []
    for (index, object) in objects.enumerated() {
        offsets.append(file.utf8.count)
        file += "\(index + 1) 0 obj\n\(object)\nendobj\n"
    }
    let xref = file.utf8.count
    file += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for offset in offsets { file += String(format: "%010ld 00000 n \n", offset) }
    file += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    return Data(file.utf8)
}

func temporaryPDF(_ data: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
    try data.write(to: url)
    return url
}
