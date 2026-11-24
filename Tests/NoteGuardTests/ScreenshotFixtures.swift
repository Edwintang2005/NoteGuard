import Testing
import UIKit
import PDFKit
import PencilKit
@testable import NoteGuard

/// Builds the sample notebooks used for the App Store screenshots, straight into the app's own
/// Documents folder ("On My iPad › NoteGuard"), complete with ink, highlights and text boxes.
///
/// Off by default. To regenerate (on the iPad Pro 13-inch simulator):
///
///     TEST_RUNNER_NOTEGUARD_FIXTURES=1 xcodebuild test -project NoteGuard.xcodeproj -scheme NoteGuard \
///       -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' CODE_SIGNING_ALLOWED=NO \
///       -derivedDataPath build/DerivedData -only-testing:NoteGuardTests/ScreenshotFixtures
@Suite("Screenshot fixtures", .enabled(if: ProcessInfo.processInfo.environment["NOTEGUARD_FIXTURES"] != nil))
struct ScreenshotFixtures {
    private let a4 = PageTemplate.a4

    @Test func makeSampleNotebooks() async throws {
        // A clean shield: no zones (no red tint in the shots) and the setup question already answered.
        DeadZoneStore.shared.shapes = []
        DeadZoneStore.shared.isEnabled = true
        DeadZoneStore.shared.hasShownSetup = true
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for old in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: old)
        }
        // Written oldest first so the browser's date order looks natural.
        try await planner(in: folder)
        try await physicsSlides(in: folder)
        try await calculus(in: folder)
        try await biologyLecture(in: folder)
    }

    // MARK: Biology lecture (the hero notebook)

    private func biologyLecture(in folder: URL) async throws {
        let url = folder.appendingPathComponent("Biology – Lecture 4.pdf")
        try lectureData().write(to: url)
        let document = NoteDocument(fileURL: url)
        #expect(await document.open())
        let first = try #require(document.pdf.page(at: 0))
        let second = try #require(document.pdf.page(at: 1))

        // Page 1: highlights, a circled total with an arrow to an exam note, a bracket.
        var ink: [PKStroke] = []
        ink += highlight(from: CGPoint(x: 56, y: 172), to: CGPoint(x: 520, y: 172))
        ink += highlight(from: CGPoint(x: 56, y: 189), to: CGPoint(x: 300, y: 189))
        ink.append(pen(underline(from: CGPoint(x: 56, y: 94), to: CGPoint(x: 380, y: 96)), color: Ink.blue, width: 2.2))
        ink.append(pen(ellipse(center: CGPoint(x: 489, y: 575), rx: 27, ry: 14, turns: 1.12), color: Ink.red, width: 2.2))
        ink.append(pen(curve([CGPoint(x: 508, y: 562), CGPoint(x: 536, y: 528), CGPoint(x: 544, y: 486)]), color: Ink.red, width: 2))
        ink.append(pen([CGPoint(x: 535, y: 497), CGPoint(x: 544, y: 484), CGPoint(x: 553, y: 497)], color: Ink.red, width: 2))
        ink += Hand.write("EXAM!", baseline: CGPoint(x: 518, y: 474), size: 15, color: Ink.red, seed: 3)
        ink.append(pen(curve([CGPoint(x: 50, y: 643), CGPoint(x: 44, y: 648), CGPoint(x: 44, y: 690),
                              CGPoint(x: 38, y: 697), CGPoint(x: 44, y: 704), CGPoint(x: 44, y: 744), CGPoint(x: 50, y: 749)]),
                       color: Ink.blue, width: 2))
        ink += Hand.write("KEY", baseline: CGPoint(x: 12, y: 701), size: 8, color: Ink.blue, seed: 8)
        ink.append(pen(ellipse(center: CGPoint(x: 295, y: 289), rx: 50, ry: 13, turns: 1.08), color: Ink.green, width: 2))
        document.setDrawing(PKDrawing(strokes: ink), for: first)
        addText("Twice per glucose!", color: Ink.blue, size: 13, topLeft: CGPoint(x: 236, y: 352), width: 140, on: first, in: document)

        // Page 2: a few highlights and a question.
        var ink2: [PKStroke] = []
        ink2 += highlight(from: CGPoint(x: 72, y: 358), to: CGPoint(x: 300, y: 358), color: Ink.highlightGreen)
        ink2 += highlight(from: CGPoint(x: 72, y: 433), to: CGPoint(x: 330, y: 433), color: Ink.highlightGreen)
        ink2.append(pen(ellipse(center: CGPoint(x: 108, y: 233), rx: 40, ry: 12, turns: 1.1), color: Ink.red, width: 2))
        ink2 += Hand.write("RATE-LIMITING STEP", baseline: CGPoint(x: 372, y: 239), size: 10, color: Ink.red, seed: 12)
        document.setDrawing(PKDrawing(strokes: ink2), for: second)

        // Page 3: handwritten notes on lined paper.
        let lined = try #require(PageSource.builtIn(.lined).makePage(size: a4))
        document.insert(lined, at: 2)
        var notes: [PKStroke] = []
        notes += Hand.write("LECTURE 4 - SUMMARY", baseline: CGPoint(x: 76, y: 101), size: 17, color: Ink.black, seed: 1)
        notes.append(pen(underline(from: CGPoint(x: 76, y: 110), to: CGPoint(x: 320, y: 111)), color: Ink.black, width: 1.8))
        let lines = [
            "GLYCOLYSIS → 2 PYRUVATE + 2 ATP",
            "NO OXYGEN NEEDED (ANAEROBIC)",
            "KREBS CYCLE: 2 TURNS PER GLUCOSE",
            "ETC MAKES MOST ATP (~34)",
            "O2 = FINAL ELECTRON ACCEPTOR",
            "",
            "TOTAL ≈ 36-38 ATP PER GLUCOSE",
        ]
        for (i, line) in lines.enumerated() where !line.isEmpty {
            let color = i == 6 ? Ink.blue : Ink.black
            notes += Hand.write(line, baseline: CGPoint(x: 76, y: 154 + CGFloat(i) * 26), size: 14, color: color, seed: 20 + i)
        }
        notes += highlight(from: CGPoint(x: 72, y: 303), to: CGPoint(x: 410, y: 303))
        notes += Hand.write("? ASK TUTOR: WHY 36 VS 38", baseline: CGPoint(x: 76, y: 362), size: 14, color: Ink.red, seed: 40)
        notes.append(pen(star(center: CGPoint(x: 436, y: 302), radius: 12), color: Ink.red, width: 1.1))

        // A flow diagram, more notes and a sketch further down the page.
        notes += Hand.write("FLOW:", baseline: CGPoint(x: 76, y: 414), size: 13, color: Ink.black, seed: 41)
        let boxes: [(String, CGFloat, CGFloat)] = [("GLUCOSE", 80, 96), ("PYRUVATE", 206, 104), ("KREBS", 340, 74), ("ETC", 444, 56)]
        for (i, box) in boxes.enumerated() {
            let rect = CGRect(x: box.1, y: 440, width: box.2, height: 34)
            notes.append(pen(roughRect(rect), color: Ink.blue, width: 1.3))
            notes += Hand.write(box.0, baseline: CGPoint(x: rect.minX + 9, y: rect.maxY - 10), size: 12, color: Ink.blue, seed: 42 + i)
            if i < boxes.count - 1 {
                let next = boxes[i + 1].1
                notes.append(pen([CGPoint(x: rect.maxX + 4, y: rect.midY), CGPoint(x: next - 5, y: rect.midY)], color: Ink.black, width: 1.3))
                notes.append(pen([CGPoint(x: next - 12, y: rect.midY - 5), CGPoint(x: next - 5, y: rect.midY), CGPoint(x: next - 12, y: rect.midY + 5)],
                                 color: Ink.black, width: 1.3))
            }
        }
        notes += Hand.write("REMEMBER:", baseline: CGPoint(x: 76, y: 544), size: 13, color: Ink.black, seed: 50)
        notes += Hand.write("FERMENTATION = 2 ATP ONLY", baseline: CGPoint(x: 96, y: 570), size: 13, color: Ink.black, seed: 51)
        notes += Hand.write("LACTIC ACID → MUSCLE FATIGUE", baseline: CGPoint(x: 96, y: 596), size: 13, color: Ink.black, seed: 52)
        // Mitochondrion: outer membrane and folded cristae.
        notes.append(pen(ellipse(center: CGPoint(x: 230, y: 700), rx: 130, ry: 48, turns: 1.02), color: Ink.green, width: 1.6))
        let cristae = (0...120).map { i -> CGPoint in
            let t = CGFloat(i) / 120
            return CGPoint(x: 118 + t * 224, y: 700 + sin(t * .pi * 9) * 26 * sin(t * .pi))
        }
        notes.append(pen(cristae, color: Ink.green, width: 1.4))
        notes += Hand.write("CRISTAE = MORE", baseline: CGPoint(x: 392, y: 676), size: 11, color: Ink.green, seed: 53)
        notes += Hand.write("SURFACE AREA", baseline: CGPoint(x: 392, y: 692), size: 11, color: Ink.green, seed: 54)
        notes.append(pen(curve([CGPoint(x: 388, y: 690), CGPoint(x: 362, y: 698), CGPoint(x: 334, y: 704)]), color: Ink.green, width: 1.3))
        notes += Hand.write("MITOCHONDRION", baseline: CGPoint(x: 168, y: 776), size: 12, color: Ink.black, seed: 55)
        document.setDrawing(PKDrawing(strokes: notes), for: lined)

        // Page 4: Cornell notes.
        let cornell = try #require(PageSource.builtIn(.cornell).makePage(size: a4))
        document.insert(cornell, at: 3)
        var cues: [PKStroke] = []
        cues += Hand.write("CELLULAR RESPIRATION", baseline: CGPoint(x: 40, y: 62), size: 20, color: Ink.black, seed: 50)
        for (i, cue) in ["WHERE?", "ATP YIELD?", "ROLE OF O2?"].enumerated() {
            cues += Hand.write(cue, baseline: CGPoint(x: 16, y: 138 + CGFloat(i) * 104), size: 12, color: Ink.blue, seed: 60 + i)
        }
        let cornellNotes = [
            (138, "CYTOPLASM → MITOCHONDRIA"),
            (164, "MATRIX + INNER MEMBRANE"),
            (242, "2 + 2 + ~34"),
            (268, "≈ 38 MAX, LESS IN PRACTICE"),
            (346, "ACCEPTS ELECTRONS AT END"),
            (372, "OF THE CHAIN → WATER"),
        ]
        for (i, note) in cornellNotes.enumerated() {
            cues += Hand.write(note.1, baseline: CGPoint(x: 180, y: CGFloat(note.0)), size: 13, color: Ink.black, seed: 70 + i)
        }
        cues += Hand.write("GLUCOSE + O2 → CO2 + H2O + ATP.", baseline: CGPoint(x: 18, y: 746), size: 13, color: Ink.black, seed: 90)
        cues += Hand.write("MOST ENERGY COMES FROM THE ETC.", baseline: CGPoint(x: 18, y: 772), size: 13, color: Ink.black, seed: 91)
        document.setDrawing(PKDrawing(strokes: cues), for: cornell)

        document.addBookmark(for: first, label: "Overview")
        document.addBookmark(for: lined, label: "My summary")
        #expect(await document.save(to: url, for: .forOverwriting))
        _ = await document.close()
    }

    private func lectureData() -> Data {
        UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: a4)).pdfData { context in
            // Page 1
            context.beginPage()
            Text.draw("BIOL1001 · Cell Biology · Week 4", at: CGPoint(x: 56, y: 44), size: 10, weight: .semibold, color: .gray)
            Text.draw("Lecture 4: Cellular Respiration", at: CGPoint(x: 56, y: 62), size: 24, weight: .bold)
            Text.draw("How cells turn glucose into usable energy", at: CGPoint(x: 56, y: 104), size: 13, color: .darkGray)

            Text.draw("1. Overview", at: CGPoint(x: 56, y: 140), size: 15, weight: .semibold)
            Text.draw("Cellular respiration releases the energy stored in glucose and captures it as ATP, the cell's energy currency. It happens in three stages, the last two inside the mitochondria.",
                      in: CGRect(x: 56, y: 164, width: 480, height: 60), size: 12)

            Text.draw("2. The three stages", at: CGPoint(x: 56, y: 236), size: 15, weight: .semibold)
            let stages = [("Glycolysis", "cytoplasm", "2 ATP"), ("Krebs cycle", "mitochondrial matrix", "2 ATP"),
                          ("Electron transport", "inner membrane", "~34 ATP")]
            let colors = [UIColor(red: 0.89, green: 0.94, blue: 1, alpha: 1), UIColor(red: 0.9, green: 0.97, blue: 0.91, alpha: 1),
                          UIColor(red: 1, green: 0.95, blue: 0.88, alpha: 1)]
            for (i, stage) in stages.enumerated() {
                let box = CGRect(x: 56 + CGFloat(i) * 168, y: 270, width: 142, height: 78)
                let path = UIBezierPath(roundedRect: box, cornerRadius: 10)
                colors[i].setFill(); path.fill()
                UIColor(white: 0.7, alpha: 1).setStroke(); path.lineWidth = 0.8; path.stroke()
                Text.draw(stage.0, in: box.insetBy(dx: 8, dy: 10), size: 13, weight: .semibold, align: .center)
                Text.draw(stage.1, in: box.insetBy(dx: 8, dy: 10).offsetBy(dx: 0, dy: 20), size: 10, color: .darkGray, align: .center)
                Text.draw(stage.2, in: box.insetBy(dx: 8, dy: 10).offsetBy(dx: 0, dy: 38), size: 12, weight: .bold, color: UIColor(red: 0.1, green: 0.35, blue: 0.75, alpha: 1), align: .center)
                if i < 2 {
                    let arrow = UIBezierPath()
                    arrow.move(to: CGPoint(x: box.maxX + 4, y: box.midY)); arrow.addLine(to: CGPoint(x: box.maxX + 22, y: box.midY))
                    arrow.move(to: CGPoint(x: box.maxX + 16, y: box.midY - 5)); arrow.addLine(to: CGPoint(x: box.maxX + 22, y: box.midY))
                    arrow.addLine(to: CGPoint(x: box.maxX + 16, y: box.midY + 5))
                    UIColor.darkGray.setStroke(); arrow.lineWidth = 1.4; arrow.stroke()
                }
            }

            Text.draw("3. The overall equation", at: CGPoint(x: 56, y: 384), size: 15, weight: .semibold)
            Text.draw("C₆H₁₂O₆ + 6 O₂  →  6 CO₂ + 6 H₂O + energy (ATP)", at: CGPoint(x: 76, y: 412), size: 14, weight: .medium)

            Text.draw("4. ATP yield per glucose", at: CGPoint(x: 56, y: 452), size: 15, weight: .semibold)
            let rows = [("Stage", "Where", "ATP"), ("Glycolysis", "Cytoplasm", "2"), ("Krebs cycle", "Mitochondrial matrix", "2"),
                        ("Electron transport chain", "Inner membrane", "~34"), ("Total", "", "~38")]
            for (i, row) in rows.enumerated() {
                let y = 480 + CGFloat(i) * 22
                let bold = i == 0 || i == rows.count - 1
                if i == 0 { UIColor(white: 0.94, alpha: 1).setFill(); UIRectFill(CGRect(x: 56, y: y - 3, width: 480, height: 22)) }
                Text.draw(row.0, at: CGPoint(x: 64, y: y), size: 12, weight: bold ? .semibold : .regular)
                Text.draw(row.1, at: CGPoint(x: 260, y: y), size: 12, weight: bold ? .semibold : .regular)
                Text.draw(row.2, at: CGPoint(x: 480, y: y), size: 12, weight: bold ? .semibold : .regular)
                UIColor(white: 0.85, alpha: 1).setFill(); UIRectFill(CGRect(x: 56, y: y + 19, width: 480, height: 0.6))
            }

            Text.draw("5. Why oxygen matters", at: CGPoint(x: 56, y: 616), size: 15, weight: .semibold)
            let bullets = ["Oxygen is the final electron acceptor in the electron transport chain.",
                           "Without it the chain stops, and cells fall back on fermentation.",
                           "Fermentation yields only the 2 ATP from glycolysis.",
                           "This is why muscles tire quickly during intense exercise."]
            for (i, bullet) in bullets.enumerated() {
                Text.draw("•  " + bullet, at: CGPoint(x: 60, y: 646 + CGFloat(i) * 28), size: 12)
            }
            Text.draw("BIOL1001 · Lecture 4", at: CGPoint(x: 56, y: 806), size: 9, color: .gray)
            Text.draw("1", at: CGPoint(x: 530, y: 806), size: 9, color: .gray)

            // Page 2
            context.beginPage()
            Text.draw("Glycolysis in detail", at: CGPoint(x: 56, y: 56), size: 22, weight: .bold)
            Text.draw("Ten enzyme-catalysed steps split one glucose (6 carbons) into two pyruvate (3 carbons each).",
                      in: CGRect(x: 56, y: 92, width: 480, height: 40), size: 12, color: .darkGray)
            Text.draw("Energy investment phase", at: CGPoint(x: 56, y: 150), size: 15, weight: .semibold)
            let invest = ["1.  Hexokinase phosphorylates glucose (uses 1 ATP)", "2.  Isomerase: glucose-6-P → fructose-6-P",
                          "3.  PFK-1 adds a second phosphate (uses 1 ATP)", "4.  Aldolase splits the 6-carbon sugar in two",
                          "5.  Isomerase: DHAP → G3P"]
            for (i, step) in invest.enumerated() { Text.draw(step, at: CGPoint(x: 72, y: 176 + CGFloat(i) * 25), size: 12) }
            Text.draw("Energy payoff phase", at: CGPoint(x: 56, y: 312), size: 15, weight: .semibold)
            let payoff = ["6.  G3P dehydrogenase produces NADH", "7.  Phosphoglycerate kinase makes ATP",
                          "8.  Mutase rearranges the phosphate", "9.  Enolase removes water",
                          "10. Pyruvate kinase makes ATP and pyruvate"]
            for (i, step) in payoff.enumerated() { Text.draw(step, at: CGPoint(x: 72, y: 326 + CGFloat(i) * 25), size: 12) }
            // Rate-limiting step callout sits on line 3 of the investment list (y ≈ 226), circled in ink.
            let note = CGRect(x: 56, y: 490, width: 480, height: 86)
            UIColor(red: 0.95, green: 0.97, blue: 1, alpha: 1).setFill(); UIBezierPath(roundedRect: note, cornerRadius: 10).fill()
            Text.draw("Net yield per glucose", in: note.insetBy(dx: 16, dy: 12), size: 13, weight: .semibold)
            Text.draw("2 ATP (4 made − 2 used) · 2 NADH · 2 pyruvate", in: note.insetBy(dx: 16, dy: 12).offsetBy(dx: 0, dy: 24), size: 13)
            Text.draw("BIOL1001 · Lecture 4", at: CGPoint(x: 56, y: 806), size: 9, color: .gray)
            Text.draw("2", at: CGPoint(x: 530, y: 806), size: 9, color: .gray)
        }
    }

    // MARK: Other notebooks for the file browser

    private func calculus(in folder: URL) async throws {
        let url = folder.appendingPathComponent("Calculus – Problem Set 6.pdf")
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: a4)).pdfData { context in
            context.beginPage()
            Text.draw("MATH1131 · Problem Set 6", at: CGPoint(x: 56, y: 50), size: 20, weight: .bold)
            Text.draw("Derivatives and turning points", at: CGPoint(x: 56, y: 80), size: 12, color: .darkGray)
            let problems = ["1.  Differentiate f(x) = 3x² − 4x + 1.", "2.  Find the turning point of f and say whether it is a minimum.",
                            "3.  Sketch y = f(x), marking the intercepts."]
            for (i, problem) in problems.enumerated() { Text.draw(problem, at: CGPoint(x: 56, y: 120 + CGFloat(i) * 210), size: 13) }
        }
        try data.write(to: url)
        let document = NoteDocument(fileURL: url)
        #expect(await document.open())
        let page = try #require(document.pdf.page(at: 0))
        var ink: [PKStroke] = []
        ink += Hand.write("F'(X) = 6X - 4", baseline: CGPoint(x: 80, y: 172), size: 16, color: Ink.blue, seed: 100)
        ink += Hand.write("6X - 4 = 0  →  X = 2/3", baseline: CGPoint(x: 80, y: 382), size: 16, color: Ink.blue, seed: 101)
        ink += Hand.write("F''(X) = 6 > 0  → MINIMUM", baseline: CGPoint(x: 80, y: 410), size: 16, color: Ink.blue, seed: 102)
        // Axes and a parabola.
        ink.append(pen([CGPoint(x: 120, y: 760), CGPoint(x: 470, y: 760)], color: Ink.black, width: 1.6))
        ink.append(pen([CGPoint(x: 220, y: 580), CGPoint(x: 220, y: 790)], color: Ink.black, width: 1.6))
        let curvePoints = stride(from: -0.6, through: 1.95, by: 0.05).map { x -> CGPoint in
            let y = 3 * x * x - 4 * x + 1
            return CGPoint(x: 220 + x * 120, y: 760 - y * 55)
        }
        ink.append(pen(curvePoints, color: Ink.red, width: 2.2))
        ink += Hand.write("(2/3, -1/3)", baseline: CGPoint(x: 300, y: 800), size: 12, color: Ink.red, seed: 103)
        ink.append(pen(ellipse(center: CGPoint(x: 300, y: 778), rx: 4, ry: 4, turns: 1), color: Ink.red, width: 2))
        document.setDrawing(PKDrawing(strokes: ink), for: page)
        #expect(await document.save(to: url, for: .forOverwriting))
        _ = await document.close()
    }

    private func planner(in folder: URL) async throws {
        let url = folder.appendingPathComponent("Weekly Planner.pdf")
        try PageTemplate.planner.pdfData().write(to: url)
        let document = NoteDocument(fileURL: url)
        #expect(await document.open())
        let page = try #require(document.pdf.page(at: 0))
        let band = (a4.height - 30 - 80) / 7
        var ink: [PKStroke] = Hand.write("17 NOV", baseline: CGPoint(x: 112, y: 48), size: 15, color: Ink.black, seed: 200)
        let entries: [(Int, String, UIColor)] = [
            (0, "BIO LECTURE 9AM", Ink.blue), (0, "GYM 6PM", Ink.black), (1, "CALC PROBLEM SET DUE", Ink.red),
            (2, "LAB REPORT DRAFT", Ink.black), (3, "TUTORIAL 2PM", Ink.blue), (4, "STUDY GROUP - LIBRARY", Ink.black),
            (5, "REST!", Ink.green),
        ]
        var count = [Int: Int]()
        for (day, text, color) in entries {
            let row = count[day, default: 0]
            count[day] = row + 1
            let baseline = 80 + CGFloat(day) * band + 40 + CGFloat(row) * 24
            ink += Hand.write(text, baseline: CGPoint(x: 52, y: baseline), size: 13, color: color, seed: 210 + day * 3 + row)
        }
        ink += highlight(from: CGPoint(x: 48, y: 80 + band + 33), to: CGPoint(x: 270, y: 80 + band + 33))
        document.setDrawing(PKDrawing(strokes: ink), for: page)
        #expect(await document.save(to: url, for: .forOverwriting))
        _ = await document.close()
    }

    private func physicsSlides(in folder: URL) async throws {
        let url = folder.appendingPathComponent("Physics – Waves (Slides).pdf")
        let size = CGSize(width: 960, height: 540)
        let data = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: size)).pdfData { context in
            let navy = UIColor(red: 0.08, green: 0.16, blue: 0.32, alpha: 1)
            context.beginPage()
            navy.setFill(); UIRectFill(CGRect(origin: .zero, size: size))
            Text.draw("Waves and Oscillations", at: CGPoint(x: 70, y: 200), size: 48, weight: .bold, color: .white)
            Text.draw("PHYS1121 · Lecture 9", at: CGPoint(x: 70, y: 270), size: 22, color: UIColor(white: 0.8, alpha: 1))

            context.beginPage()
            Text.draw("Anatomy of a wave", at: CGPoint(x: 60, y: 40), size: 32, weight: .bold, color: navy)
            let wave = UIBezierPath()
            for i in 0...400 {
                let x = 80 + CGFloat(i) * 2
                let y = 290 - sin(CGFloat(i) / 400 * 4 * .pi) * 110
                if i == 0 { wave.move(to: CGPoint(x: x, y: y)) } else { wave.addLine(to: CGPoint(x: x, y: y)) }
            }
            UIColor.systemBlue.setStroke(); wave.lineWidth = 4; wave.stroke()
            UIColor.gray.setFill(); UIRectFill(CGRect(x: 70, y: 290, width: 820, height: 1.5))
            Text.draw("wavelength λ", at: CGPoint(x: 300, y: 440), size: 20, color: navy)
            Text.draw("amplitude A", at: CGPoint(x: 150, y: 140), size: 20, color: navy)

            context.beginPage()
            Text.draw("The wave equation", at: CGPoint(x: 60, y: 40), size: 32, weight: .bold, color: navy)
            Text.draw("v = f λ", at: CGPoint(x: 360, y: 210), size: 64, weight: .semibold, color: navy)
            Text.draw("speed = frequency × wavelength", at: CGPoint(x: 300, y: 320), size: 22, color: .darkGray)
        }
        try data.write(to: url)
    }

    // MARK: Ink helpers

    private enum Ink {
        static let light = UITraitCollection(userInterfaceStyle: .light)
        static let black = UIColor(white: 0.08, alpha: 1)
        static let blue = UIColor.systemBlue.resolvedColor(with: light)
        static let red = UIColor.systemRed.resolvedColor(with: light)
        static let green = UIColor.systemGreen.resolvedColor(with: light)
        // See-through, like a real highlighter: the ink sits above the page, not blended into it.
        static let highlightYellow = UIColor(red: 1, green: 0.84, blue: 0.0, alpha: 0.38)
        static let highlightGreen = UIColor(red: 0.45, green: 0.88, blue: 0.35, alpha: 0.36)
    }

    private func pen(_ points: [CGPoint], color: UIColor, width: CGFloat) -> PKStroke {
        Hand.stroke(points, ink: PKInk(.pen, color: color), width: width * Hand.penScale)
    }

    private func highlight(from a: CGPoint, to b: CGPoint, color: UIColor = Ink.highlightYellow) -> [PKStroke] {
        let points = (0...40).map { i -> CGPoint in
            let t = CGFloat(i) / 40
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sin(t * 5) * 0.8)
        }
        return [Hand.stroke(points, ink: PKInk(.marker, color: color), width: 15, taper: false)]
    }

    private func underline(from a: CGPoint, to b: CGPoint) -> [CGPoint] {
        (0...30).map { i in
            let t = CGFloat(i) / 30
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t + sin(t * 3.2) * 1.2)
        }
    }

    private func ellipse(center: CGPoint, rx: CGFloat, ry: CGFloat, turns: CGFloat) -> [CGPoint] {
        let steps = 90
        return (0...steps).map { i in
            let t = CGFloat(i) / CGFloat(steps) * turns * 2 * .pi - 2.2
            let wobble = 1 + 0.04 * sin(t * 2.3)
            return CGPoint(x: center.x + cos(t) * rx * wobble, y: center.y + sin(t) * ry * wobble + t * 0.5)
        }
    }

    private func curve(_ points: [CGPoint]) -> [CGPoint] { Hand.smooth(points) }

    private func roughRect(_ r: CGRect) -> [CGPoint] {
        let corners = [CGPoint(x: r.minX + 1, y: r.minY), CGPoint(x: r.maxX, y: r.minY + 1), CGPoint(x: r.maxX - 1, y: r.maxY),
                       CGPoint(x: r.minX, y: r.maxY - 1), CGPoint(x: r.minX + 2, y: r.minY - 1)]
        return corners
    }

    private func star(center: CGPoint, radius: CGFloat) -> [CGPoint] {
        (0...10).map { i in
            let angle = -CGFloat.pi / 2 + CGFloat(i) * 4 * .pi / 5
            return CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        }
    }

    private func addText(_ text: String, color: UIColor, size: CGFloat, topLeft: CGPoint, width: CGFloat,
                         on page: PDFPage, in document: NoteDocument) {
        let height = size * 1.9
        let pageHeight = page.bounds(for: .cropBox).height
        let box = TextBox.make(bounds: CGRect(x: topLeft.x, y: pageHeight - topLeft.y - height, width: width, height: height))
        box.contents = text
        box.font = TextBox.font(size: size)
        box.fontColor = color
        document.addAnnotation(box, to: page, actionName: "Add Text Box")
    }
}

// MARK: - Text on generated pages

private enum Text {
    static func draw(_ string: String, at point: CGPoint, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = .black) {
        (string as NSString).draw(at: point, withAttributes: attributes(size: size, weight: weight, color: color, align: .left))
    }

    static func draw(_ string: String, in rect: CGRect, size: CGFloat, weight: UIFont.Weight = .regular, color: UIColor = .black,
                     align: NSTextAlignment = .left) {
        (string as NSString).draw(in: rect, withAttributes: attributes(size: size, weight: weight, color: color, align: align))
    }

    private static func attributes(size: CGFloat, weight: UIFont.Weight, color: UIColor, align: NSTextAlignment) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = align
        paragraph.lineSpacing = 3
        return [.font: UIFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color, .paragraphStyle: paragraph]
    }
}

// MARK: - Printed handwriting

/// Neat, slightly slanted print handwriting built from simple pen strokes, with a little
/// deterministic wobble so it doesn't look machine-made.
private enum Hand {
    typealias Glyph = (width: CGFloat, strokes: [[CGPoint]])
    /// PencilKit's pen draws roughly half the point size it's given; this makes widths read as points.
    static let penScale: CGFloat = 2.2

    static func write(_ text: String, baseline: CGPoint, size: CGFloat, color: UIColor, seed: Int) -> [PKStroke] {
        var strokes: [PKStroke] = []
        var x = baseline.x
        for (index, character) in text.uppercased().enumerated() {
            guard let glyph = glyphs[character] else { x += size * 0.4; continue }
            let jitter = CGFloat(sin(Double(seed * 31 + index * 7))) * 0.04
            for path in glyph.strokes {
                let points = densify(path).enumerated().map { i, p -> CGPoint in
                    let slant = (1 - p.y) * 0.14
                    let wobbleX = sin(CGFloat(i) * 0.35 + CGFloat(seed + index)) * 0.012
                    let wobbleY = cos(CGFloat(i) * 0.29 + CGFloat(seed * 2 + index)) * 0.012
                    return CGPoint(x: x + (p.x * (1 + jitter) + slant + wobbleX) * size,
                                   y: baseline.y - size + (p.y * (1 - jitter * 0.5) + wobbleY) * size)
                }
                strokes.append(stroke(points, ink: PKInk(.pen, color: color), width: max(1.3, size * 0.11) * penScale))
            }
            x += (glyph.width + 0.2) * size
        }
        return strokes
    }

    static func stroke(_ points: [CGPoint], ink: PKInk, width: CGFloat, taper: Bool = true) -> PKStroke {
        let count = max(points.count - 1, 1)
        let samples = points.enumerated().map { i, p -> PKStrokePoint in
            let t = CGFloat(i) / CGFloat(count)
            let w = taper ? width * (0.75 + 0.25 * sin(.pi * t)) : width
            return PKStrokePoint(location: p, timeOffset: Double(i) * 0.008, size: CGSize(width: w, height: w),
                                 opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
        }
        return PKStroke(ink: ink, path: PKStrokePath(controlPoints: samples, creationDate: Date()), transform: .identity, mask: nil)
    }

    /// Catmull-Rom through `points`.
    static func smooth(_ points: [CGPoint], steps: Int = 12) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var out: [CGPoint] = []
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, points.count - 1)]
            for s in 0..<steps {
                let t = CGFloat(s) / CGFloat(steps), t2 = t * t, t3 = t2 * t
                func axis(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
                }
                out.append(CGPoint(x: axis(p0.x, p1.x, p2.x, p3.x), y: axis(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        out.append(points[points.count - 1])
        return out
    }

    /// Straight segments sampled finely (curves are already finely sampled arcs).
    private static func densify(_ path: [CGPoint]) -> [CGPoint] {
        guard path.count > 1 else { return path + path }
        var out: [CGPoint] = []
        for i in 0..<(path.count - 1) {
            let a = path[i], b = path[i + 1]
            let steps = max(2, Int(hypot(b.x - a.x, b.y - a.y) / 0.04))
            for s in 0..<steps {
                let t = CGFloat(s) / CGFloat(steps)
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        out.append(path[path.count - 1])
        return out
    }

    private static func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

    /// Points on an ellipse in glyph space (y down), angles in turns of π.
    private static func arc(_ cx: CGFloat, _ cy: CGFloat, _ rx: CGFloat, _ ry: CGFloat, from: CGFloat, to: CGFloat) -> [CGPoint] {
        let steps = 16
        return (0...steps).map { i in
            let a = (from + (to - from) * CGFloat(i) / CGFloat(steps)) * .pi
            return p(cx + rx * cos(a), cy + ry * sin(a))
        }
    }

    private static let glyphs: [Character: Glyph] = {
        var g: [Character: Glyph] = [:]
        g["A"] = (0.66, [[p(0, 1), p(0.33, 0), p(0.66, 1)], [p(0.13, 0.62), p(0.53, 0.62)]])
        g["B"] = (0.56, [[p(0, 1), p(0, 0)], [p(0, 0)] + arc(0.26, 0.24, 0.26, 0.24, from: -0.5, to: 0.5) + [p(0, 0.48)],
                         [p(0, 0.48)] + arc(0.28, 0.74, 0.28, 0.26, from: -0.5, to: 0.5) + [p(0, 1)]])
        g["C"] = (0.6, [arc(0.32, 0.5, 0.32, 0.5, from: -0.3, to: -1.7)])
        g["D"] = (0.6, [[p(0, 0), p(0, 1)], [p(0, 0)] + arc(0.08, 0.5, 0.5, 0.5, from: -0.5, to: 0.5) + [p(0, 1)]])
        g["E"] = (0.52, [[p(0.52, 0), p(0, 0), p(0, 1), p(0.52, 1)], [p(0, 0.5), p(0.42, 0.5)]])
        g["F"] = (0.5, [[p(0.52, 0), p(0, 0), p(0, 1)], [p(0, 0.48), p(0.4, 0.48)]])
        g["G"] = (0.64, [arc(0.32, 0.5, 0.32, 0.5, from: -0.3, to: -1.95) + [p(0.64, 0.58), p(0.38, 0.58)]])
        g["H"] = (0.56, [[p(0, 0), p(0, 1)], [p(0.56, 0), p(0.56, 1)], [p(0, 0.5), p(0.56, 0.5)]])
        g["I"] = (0.12, [[p(0.06, 0), p(0.06, 1)]])
        g["J"] = (0.46, [[p(0.44, 0), p(0.44, 0.72)] + arc(0.24, 0.74, 0.2, 0.26, from: 0, to: 0.95)])
        g["K"] = (0.56, [[p(0, 0), p(0, 1)], [p(0.54, 0), p(0, 0.58)], [p(0.18, 0.42), p(0.58, 1)]])
        g["L"] = (0.48, [[p(0, 0), p(0, 1), p(0.48, 1)]])
        g["M"] = (0.76, [[p(0, 1), p(0, 0), p(0.38, 0.68), p(0.76, 0), p(0.76, 1)]])
        g["N"] = (0.6, [[p(0, 1), p(0, 0), p(0.6, 1), p(0.6, 0)]])
        g["O"] = (0.66, [arc(0.33, 0.5, 0.33, 0.5, from: -0.5, to: 1.55)])
        g["P"] = (0.54, [[p(0, 1), p(0, 0)], [p(0, 0)] + arc(0.26, 0.25, 0.28, 0.25, from: -0.5, to: 0.5) + [p(0, 0.5)]])
        g["Q"] = (0.66, [arc(0.33, 0.5, 0.33, 0.5, from: -0.5, to: 1.55), [p(0.4, 0.72), p(0.7, 1.05)]])
        g["R"] = (0.56, [[p(0, 1), p(0, 0)], [p(0, 0)] + arc(0.26, 0.25, 0.28, 0.25, from: -0.5, to: 0.5) + [p(0, 0.5), p(0.56, 1)]])
        g["S"] = (0.54, [[p(0.52, 0.12), p(0.3, 0), p(0.08, 0.06), p(0.02, 0.26), p(0.18, 0.44), p(0.42, 0.55),
                          p(0.54, 0.74), p(0.46, 0.94), p(0.24, 1), p(0, 0.88)].smoothed])
        g["T"] = (0.58, [[p(0, 0), p(0.58, 0)], [p(0.29, 0), p(0.29, 1)]])
        g["U"] = (0.58, [[p(0, 0), p(0, 0.66)] + arc(0.29, 0.68, 0.29, 0.32, from: 1, to: 0) + [p(0.58, 0)]])
        g["V"] = (0.6, [[p(0, 0), p(0.3, 1), p(0.6, 0)]])
        g["W"] = (0.86, [[p(0, 0), p(0.2, 1), p(0.43, 0.3), p(0.66, 1), p(0.86, 0)]])
        g["X"] = (0.58, [[p(0, 0), p(0.58, 1)], [p(0.58, 0), p(0, 1)]])
        g["Y"] = (0.58, [[p(0, 0), p(0.29, 0.52), p(0.58, 0)], [p(0.29, 0.52), p(0.29, 1)]])
        g["Z"] = (0.56, [[p(0, 0), p(0.56, 0), p(0, 1), p(0.58, 1)]])
        g["0"] = (0.52, [arc(0.26, 0.5, 0.26, 0.5, from: -0.5, to: 1.55)])
        g["1"] = (0.3, [[p(0.02, 0.2), p(0.22, 0), p(0.22, 1)]])
        g["2"] = (0.52, [[p(0.02, 0.2), p(0.14, 0.04), p(0.3, 0), p(0.47, 0.08), p(0.5, 0.28), p(0.38, 0.5), p(0, 1)].smoothed + [p(0.54, 1)]])
        g["3"] = (0.5, [[p(0.04, 0.1), p(0.25, 0), p(0.46, 0.1), p(0.46, 0.32), p(0.22, 0.47), p(0.48, 0.6), p(0.5, 0.84), p(0.28, 1), p(0, 0.9)].smoothed])
        g["4"] = (0.56, [[p(0.42, 1), p(0.42, 0), p(0, 0.66), p(0.58, 0.66)]])
        g["5"] = (0.5, [[p(0.5, 0), p(0.08, 0), p(0.04, 0.44)], [p(0.04, 0.44), p(0.28, 0.38), p(0.48, 0.5), p(0.52, 0.74), p(0.42, 0.94), p(0.22, 1), p(0, 0.92)].smoothed])
        g["6"] = (0.52, [[p(0.46, 0.04), p(0.26, 0), p(0.06, 0.24), p(0.02, 0.64), p(0.12, 0.94), p(0.3, 1), p(0.48, 0.88), p(0.5, 0.64), p(0.3, 0.5), p(0.06, 0.6)].smoothed])
        g["7"] = (0.52, [[p(0, 0), p(0.54, 0), p(0.18, 1)]])
        g["8"] = (0.52, [arc(0.26, 0.25, 0.21, 0.25, from: 0.5, to: 2.55), arc(0.26, 0.74, 0.26, 0.26, from: -0.5, to: 1.55)])
        g["9"] = (0.52, [arc(0.26, 0.3, 0.25, 0.3, from: 0, to: 2.05), [p(0.51, 0.3), p(0.44, 1)]])
        g["!"] = (0.14, [[p(0.07, 0), p(0.07, 0.68)], [p(0.07, 0.94), p(0.075, 0.99)]])
        g["?"] = (0.48, [[p(0.02, 0.2), p(0.18, 0.02), p(0.38, 0), p(0.48, 0.18), p(0.42, 0.36), p(0.24, 0.5), p(0.22, 0.7)].smoothed,
                         [p(0.22, 0.94), p(0.225, 0.99)]])
        g["-"] = (0.32, [[p(0, 0.56), p(0.32, 0.56)]])
        g["+"] = (0.48, [[p(0, 0.56), p(0.48, 0.56)], [p(0.24, 0.32), p(0.24, 0.8)]])
        g["="] = (0.48, [[p(0, 0.44), p(0.48, 0.44)], [p(0, 0.7), p(0.48, 0.7)]])
        g[":"] = (0.14, [[p(0.07, 0.34), p(0.075, 0.39)], [p(0.07, 0.9), p(0.075, 0.95)]])
        g["."] = (0.14, [[p(0.07, 0.94), p(0.075, 0.99)]])
        g[","] = (0.14, [[p(0.08, 0.9), p(0.03, 1.12)]])
        g["'"] = (0.12, [[p(0.06, 0), p(0.05, 0.22)]])
        g["/"] = (0.4, [[p(0.4, 0), p(0, 1)]])
        g["("] = (0.26, [arc(0.32, 0.5, 0.28, 0.58, from: 1.3, to: 0.7)])
        g[")"] = (0.26, [arc(-0.06, 0.5, 0.28, 0.58, from: -0.3, to: 0.3)])
        g[">"] = (0.42, [[p(0, 0.3), p(0.42, 0.56), p(0, 0.82)]])
        g["~"] = (0.5, [[p(0, 0.58), p(0.12, 0.46), p(0.26, 0.56), p(0.38, 0.62), p(0.5, 0.5)].smoothed])
        g["≈"] = (0.5, [[p(0, 0.46), p(0.12, 0.36), p(0.26, 0.46), p(0.38, 0.52), p(0.5, 0.4)].smoothed,
                        [p(0, 0.7), p(0.12, 0.6), p(0.26, 0.7), p(0.38, 0.76), p(0.5, 0.64)].smoothed])
        g["→"] = (0.74, [[p(0, 0.56), p(0.72, 0.56)], [p(0.52, 0.38), p(0.74, 0.56), p(0.52, 0.74)]])
        g[" "] = (0.22, [])
        return g
    }()
}

private extension Array where Element == CGPoint {
    var smoothed: [CGPoint] { Hand_smooth(self) }
}

/// Free function so the glyph table (a static initialiser) can smooth without touching `Hand`'s
/// own static state while it's being built.
private func Hand_smooth(_ points: [CGPoint]) -> [CGPoint] {
    guard points.count > 2 else { return points }
    var out: [CGPoint] = []
    for i in 0..<(points.count - 1) {
        let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[Swift.min(i + 2, points.count - 1)]
        for s in 0..<6 {
            let t = CGFloat(s) / 6, t2 = t * t, t3 = t2 * t
            func axis(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
            }
            out.append(CGPoint(x: axis(p0.x, p1.x, p2.x, p3.x), y: axis(p0.y, p1.y, p2.y, p3.y)))
        }
    }
    out.append(points[points.count - 1])
    return out
}
