import Foundation

/// Rewrites a page's content stream so Apple's PDF renderer shows what other viewers show.
///
/// Two things are handled:
///
/// - **Optional content (layers).** Marked content tagged `/OC /name BDC … EMC`, and form XObjects
///   with an `/OC` entry, are dropped when their layer is hidden. Apple's renderer ignores layers,
///   so without this, "print only" content and closed pop-ups are drawn on screen.
/// - **Text used as a clipping mask.** LaTeX packages colour link text by showing the glyphs in a
///   clipping render mode (`4`–`7 Tr`) and then filling an enormous rectangle, which the clip
///   limits to the letters. Apple's renderer can lose that clip and flood the whole page with the
///   colour. Here the clip-only text is removed and, where the huge fill would have painted it,
///   the same text is drawn normally in the fill colour instead.
///
/// The result is only used for display; the saved file keeps its original content.
nonisolated enum ContentStreamRewriter {
    struct Hooks {
        /// Whether the marked-content property `name` (from `/Resources /Properties`) is a hidden layer.
        var isPropertyHidden: (String) -> Bool
        /// Whether the XObject `name` (from `/Resources /XObject`) belongs to a hidden layer.
        var isXObjectHidden: (String) -> Bool
    }

    /// Quick test for whether `content` uses anything this rewriter changes.
    static func mightNeedRewrite(_ content: [UInt8]) -> Bool {
        usesOptionalContent(content) || content.containsClipRenderMode()
    }

    /// Whether `content` marks any of its parts as belonging to a layer.
    static func usesOptionalContent(_ content: [UInt8]) -> Bool {
        content.containsSequence(Array("/OC".utf8))
    }

    /// The rewritten stream, or `nil` if nothing needed changing.
    static func rewrite(_ content: [UInt8], hooks: Hooks) -> [UInt8]? {
        var rewriter = Rewriter(source: content, hooks: hooks)
        rewriter.run()
        return rewriter.changed ? rewriter.output : nil
    }
}

// MARK: - Rewriting

nonisolated private struct Rewriter {
    let source: [UInt8]
    let hooks: ContentStreamRewriter.Hooks
    var output: [UInt8] = []
    var changed = false

    /// One operation inside a text object, with the render mode it was shown in.
    private struct TextItem {
        var op: Operation
        var mode = 0
        var hidden = false
        var isShow: Bool { Rewriter.showOperators.contains(op.name) }
    }

    /// Text shown in a clipping mode whose clip is in force: kept so it can be drawn when the clip
    /// is painted through.
    private struct ClipText {
        /// Text-state operators (font, spacing…) in force when the text began.
        var prefix: [UInt8]
        var items: [TextItem]
    }

    private struct GraphicsState {
        var renderMode = 0
        var clipTexts: [ClipText] = []
        /// Latest text-state operator of each kind (`Tf`, `Tc`…), as source bytes.
        var textState: [String: [UInt8]] = [:]
    }

    static let showOperators: Set<String> = ["Tj", "TJ", "'", "\""]
    private static let textStateOperators = ["Tf", "Tc", "Tw", "Tz", "TL", "Ts"]
    private static let pathOperators: Set<String> = ["m", "l", "c", "v", "y", "h", "re", "W", "W*"]
    private static let paintOperators: Set<String> = ["f", "F", "f*", "B", "B*", "b", "b*", "S", "s", "n"]
    /// Operators that only change the graphics state. Inside a hidden layer these are still
    /// written, since content after the layer may rely on them.
    private static let stateOperators: Set<String> = [
        "q", "Q", "cm", "w", "J", "j", "M", "d", "ri", "i", "gs",
        "CS", "cs", "SC", "SCN", "sc", "scn", "G", "g", "RG", "rg", "K", "k",
        "Tc", "Tw", "Tz", "TL", "Tf", "Tr", "Ts", "BX", "EX", "d0", "d1",
    ]

    private var states = [GraphicsState()]
    /// Inside a hidden layer: how many marked-content sections deep.
    private var hiddenDepth = 0

    // Text object being collected (BT … ET).
    private var inText = false
    private var textItems: [TextItem] = []
    private var textPrefix: [UInt8] = []
    private var textShownInClipMode = false
    private var textHasHidden = false

    // Path being built since the last painting operator (including any W / W* clip).
    private var pathOps: [Operation] = []

    init(source: [UInt8], hooks: ContentStreamRewriter.Hooks) {
        self.source = source
        self.hooks = hooks
        output.reserveCapacity(source.count)
    }

    private var state: GraphicsState {
        get { states[states.count - 1] }
        set { states[states.count - 1] = newValue }
    }

    private var hidden: Bool { hiddenDepth > 0 }

    mutating func run() {
        var lexer = ContentLexer(bytes: source)
        while let op = lexer.next() { handle(op) }
        // Unbalanced streams: write whatever is still buffered.
        for item in textItems { emit(item.op) }
        for op in pathOps { emit(op) }
    }

    /// Whether `op` opens a marked-content section belonging to a hidden layer.
    private func opensHiddenLayer(_ op: Operation) -> Bool {
        guard op.name == "BDC", op.operands.count >= 2, case .name("OC") = op.operands[0],
              case let .name(property) = op.operands[1] else { return false }
        return hooks.isPropertyHidden(property)
    }

    /// Tracks marked content while hidden, and enters a hidden layer. Returns true if `op` was
    /// consumed (dropped).
    private mutating func handleMarkedContent(_ op: Operation) -> Bool {
        if hidden {
            switch op.name {
            case "BDC", "BMC": hiddenDepth += 1
            case "EMC": hiddenDepth -= 1
            default: return false
            }
            changed = true
            return true
        }
        if opensHiddenLayer(op) {
            hiddenDepth = 1
            changed = true
            return true
        }
        return false
    }

    private mutating func trackState(_ op: Operation) {
        switch op.name {
        case "q": states.append(state)
        case "Q": if states.count > 1 { states.removeLast() }
        case "Tr": if let mode = op.operands.first?.number { state.renderMode = Int(mode) }
        case let name where Self.textStateOperators.contains(name):
            state.textState[name] = Array(source[op.range]) + [0x0A]
        default: break
        }
    }

    private mutating func handle(_ op: Operation) {
        if inText {
            collectText(op)
            return
        }
        if handleMarkedContent(op) { return }

        switch op.name {
        case "BT":
            inText = true
            textItems = [TextItem(op: op)]
            textPrefix = Self.textStateOperators.flatMap { state.textState[$0] ?? [] }
            textShownInClipMode = false
            textHasHidden = false
        case "Do", "sh", "BI":
            if hidden {
                changed = true
            } else if op.name == "Do", case let .name(name)? = op.operands.first, hooks.isXObjectHidden(name) {
                changed = true
            } else if !state.clipTexts.isEmpty {
                paintThroughTextClip(op)
            } else {
                emit(op)
            }
        case let name where Self.pathOperators.contains(name):
            pathOps.append(op)
        case let name where Self.paintOperators.contains(name):
            paint(op)
        default:
            if hidden && !Self.stateOperators.contains(op.name) {
                changed = true
                return
            }
            trackState(op)
            emit(op)
        }
    }

    // MARK: Text

    private mutating func collectText(_ op: Operation) {
        // Marked content inside a text object: hidden text is kept as invisible text (mode 3), so
        // the text after it still lands where it should.
        if op.name == "BDC" || op.name == "BMC" || op.name == "EMC", hidden || opensHiddenLayer(op) {
            _ = handleMarkedContent(op)
            textHasHidden = true
            return
        }
        trackState(op)
        var item = TextItem(op: op)
        if item.isShow {
            item.mode = state.renderMode
            item.hidden = hidden
            if hidden {
                textHasHidden = true
            } else if state.renderMode >= 4 {
                textShownInClipMode = true
            }
        }
        textItems.append(item)
        if op.name == "ET" { finishText() }
    }

    private mutating func finishText() {
        inText = false
        defer { textItems = [] }
        guard textShownInClipMode || textHasHidden else {
            for item in textItems { emit(item.op) }
            return
        }
        changed = true
        let inner = Array(textItems.dropFirst().dropLast())
        // The text as it looks, without the clip: clipping modes 4–6 also paint (as 0–2), 7 only
        // clips (so is invisible, 3). Not wrapped in q/Q, so font and spacing changes carry on.
        append("BT\n")
        render(inner) { item in
            if item.hidden { return 3 }
            return item.mode < 4 ? item.mode : (item.mode == 7 ? 3 : item.mode - 4)
        }
        append("ET\n\(state.renderMode) Tr\n")
        if textShownInClipMode {
            state.clipTexts.append(ClipText(prefix: textPrefix, items: inner))
        }
    }

    /// Writes text operations, setting each show's render mode to `mode(item)` and leaving out the
    /// original `Tr` operators.
    private mutating func render(_ items: [TextItem], mode: (TextItem) -> Int) {
        var current: Int?
        for item in items where item.op.name != "Tr" {
            if item.isShow {
                let m = mode(item)
                if m != current {
                    append("\(m) Tr\n")
                    current = m
                }
            }
            emit(item.op)
        }
    }

    /// Draws the clip-mode text in force, with only its clipping glyphs visible.
    private mutating func drawClipTexts(mode: Int) {
        for clip in state.clipTexts {
            append("q BT\n")
            output.append(contentsOf: clip.prefix)
            render(clip.items) { ($0.hidden || $0.mode < 4) ? 3 : mode }
            append("ET Q\n")
        }
    }

    /// An image, shading or form drawn while clip-mode text limits it: re-create that clip
    /// around just this operation.
    private mutating func paintThroughTextClip(_ op: Operation) {
        changed = true
        append("q\n")
        drawClipTexts(mode: 7)
        emit(op)
        append("Q\n")
    }

    // MARK: Paths

    private mutating func paint(_ op: Operation) {
        defer { pathOps = [] }
        let clips = pathOps.contains { $0.name == "W" || $0.name == "W*" }
        if hidden {
            // Drop the painting, but keep a clip the layer sets for what follows.
            changed = true
            if clips {
                for path in pathOps { emit(path) }
                append("n\n")
            }
            return
        }
        guard !state.clipTexts.isEmpty, op.name != "n" else {
            for path in pathOps { emit(path) }
            emit(op)
            return
        }
        // A fill limited to clip-mode text (how LaTeX colours link text): draw that text in the
        // colour instead, since Apple's renderer can lose the clip and paint the whole shape.
        changed = true
        let mode: Int
        switch op.name {
        case "S", "s": mode = 1
        case "B", "B*", "b", "b*": mode = 2
        default: mode = 0
        }
        drawClipTexts(mode: mode)
        if clips {
            for path in pathOps { emit(path) }
            append("n\n")
        }
    }

    // MARK: Output

    private mutating func emit(_ op: Operation) {
        output.append(contentsOf: source[op.range])
        output.append(0x0A)
    }

    private mutating func append(_ text: String) {
        output.append(contentsOf: Array(text.utf8))
    }
}

// MARK: - Lexing

nonisolated struct Operation {
    enum Operand {
        case number(Double)
        case name(String)
        case other

        var number: Double? {
            if case let .number(value) = self { return value }
            return nil
        }
    }

    var operands: [Operand]
    var name: String
    /// Bytes of the whole operation (operands and operator) in the source.
    var range: Range<Int>
}

/// Splits a content stream into operations. Strings, arrays, dictionaries and inline images are
/// kept intact as single operands.
nonisolated struct ContentLexer {
    let bytes: [UInt8]
    var index = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func next() -> Operation? {
        var operands: [Operation.Operand] = []
        var start: Int?
        while true {
            skipWhitespaceAndComments()
            guard index < bytes.count else { return nil }
            let tokenStart = index
            if start == nil { start = tokenStart }
            let byte = bytes[index]
            switch byte {
            case UInt8(ascii: "/"):
                index += 1
                let nameStart = index
                while index < bytes.count, Self.isRegular(bytes[index]) { index += 1 }
                operands.append(.name(Self.name(bytes[nameStart..<index])))
            case UInt8(ascii: "("):
                skipLiteralString()
                operands.append(.other)
            case UInt8(ascii: "<"):
                if index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "<") { skipDictionary() } else { skipHexString() }
                operands.append(.other)
            case UInt8(ascii: "["):
                skipArray()
                operands.append(.other)
            case UInt8(ascii: "]"), UInt8(ascii: ">"), UInt8(ascii: ")"), UInt8(ascii: "{"), UInt8(ascii: "}"):
                index += 1 // stray delimiter; ignore
            default:
                while index < bytes.count, Self.isRegular(bytes[index]) { index += 1 }
                let word = String(decoding: bytes[tokenStart..<index], as: UTF8.self)
                if let value = Double(word) {
                    operands.append(.number(value))
                } else if word == "true" || word == "false" || word == "null" {
                    operands.append(.other)
                } else {
                    if word == "BI" { skipInlineImage() }
                    return Operation(operands: operands, name: word, range: start!..<index)
                }
            }
        }
    }

    // MARK: Skipping

    private mutating func skipWhitespaceAndComments() {
        while index < bytes.count {
            let byte = bytes[index]
            if Self.isWhitespace(byte) {
                index += 1
            } else if byte == UInt8(ascii: "%") {
                while index < bytes.count, bytes[index] != 0x0A, bytes[index] != 0x0D { index += 1 }
            } else {
                return
            }
        }
    }

    private mutating func skipLiteralString() {
        var depth = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            if byte == UInt8(ascii: "\\") {
                index += 1
            } else if byte == UInt8(ascii: "(") {
                depth += 1
            } else if byte == UInt8(ascii: ")") {
                depth -= 1
                if depth == 0 { return }
            }
        }
    }

    private mutating func skipHexString() {
        while index < bytes.count, bytes[index] != UInt8(ascii: ">") { index += 1 }
        index += 1
    }

    private mutating func skipDictionary() {
        var depth = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "("), depth > 0 {
                skipLiteralString()
                continue
            }
            if byte == UInt8(ascii: "<"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "<") {
                depth += 1
                index += 2
            } else if byte == UInt8(ascii: ">"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: ">") {
                depth -= 1
                index += 2
                if depth == 0 { return }
            } else {
                index += 1
            }
        }
    }

    private mutating func skipArray() {
        var depth = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "(") {
                skipLiteralString()
                continue
            }
            index += 1
            if byte == UInt8(ascii: "[") {
                depth += 1
            } else if byte == UInt8(ascii: "]") {
                depth -= 1
                if depth == 0 { return }
            }
        }
    }

    /// After `BI`: the image dictionary, `ID`, binary data, then `EI`. The whole image becomes part
    /// of the `BI` operation's range.
    private mutating func skipInlineImage() {
        // Find the ID keyword.
        while index + 1 < bytes.count {
            if bytes[index] == UInt8(ascii: "I"), bytes[index + 1] == UInt8(ascii: "D"),
               index > 0, Self.isWhitespace(bytes[index - 1]) || bytes[index - 1] == UInt8(ascii: ">") {
                index += 3
                break
            }
            index += 1
        }
        // Find whitespace, EI, whitespace/end.
        while index + 2 < bytes.count {
            if Self.isWhitespace(bytes[index]), bytes[index + 1] == UInt8(ascii: "E"), bytes[index + 2] == UInt8(ascii: "I"),
               index + 3 == bytes.count || !Self.isRegular(bytes[index + 3]) {
                index += 3
                return
            }
            index += 1
        }
        index = bytes.count
    }

    /// A name's characters with `#xx` escapes decoded.
    static func name(_ raw: ArraySlice<UInt8>) -> String {
        var out: [UInt8] = []
        var i = raw.startIndex
        while i < raw.endIndex {
            if raw[i] == UInt8(ascii: "#"), i + 2 < raw.endIndex,
               let value = UInt8(String(decoding: raw[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                out.append(value)
                i += 3
            } else {
                out.append(raw[i])
                i += 1
            }
        }
        return PDFName.decode(out)
    }

    // MARK: Character classes

    static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 || byte == 0x0C || byte == 0x00
    }

    static func isDelimiter(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"),
             UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"),
             UInt8(ascii: "/"), UInt8(ascii: "%"):
            return true
        default:
            return false
        }
    }

    static func isRegular(_ byte: UInt8) -> Bool { !isWhitespace(byte) && !isDelimiter(byte) }
}

nonisolated private extension Array where Element == UInt8 {
    func containsSequence(_ needle: [UInt8]) -> Bool {
        guard !needle.isEmpty, needle.count <= count else { return false }
        let first = needle[0]
        var i = 0
        while i <= count - needle.count {
            if self[i] == first, Array(self[i..<(i + needle.count)]) == needle { return true }
            i += 1
        }
        return false
    }

    /// Whether a text render mode 4–7 (one that clips) is set anywhere.
    func containsClipRenderMode() -> Bool {
        guard count >= 4 else { return false }
        for i in 0..<(count - 3) where self[i + 2] == UInt8(ascii: "T") && self[i + 3] == UInt8(ascii: "r") {
            let digit = self[i]
            if digit >= UInt8(ascii: "4"), digit <= UInt8(ascii: "7"), ContentLexer.isWhitespace(self[i + 1]),
               i == 0 || !ContentLexer.isRegular(self[i - 1]) {
                return true
            }
        }
        return false
    }
}
