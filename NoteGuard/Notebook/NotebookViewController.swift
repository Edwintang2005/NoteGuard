import UIKit
import SwiftUI
import PDFKit
import PencilKit
import PhotosUI
import UniformTypeIdentifiers
import Combine
import os

enum InteractionMode {
    /// One finger scrolls. Text boxes and images can be tapped, dragged, resized and (double-tap)
    /// edited; handwriting is left alone. Notebooks open in this mode.
    case scroll
    /// The tool palette is open (its lasso selects handwriting); one finger or the stylus draws
    /// with its tool; two fingers scroll.
    case draw
    /// Laser pointer: a fading red dot for presenting; nothing is drawn. Two fingers scroll.
    case laser
}

/// Observable state for the notebook's top bar.
final class NotebookChrome: ObservableObject {
    @Published var title: String
    @Published var mode: InteractionMode = .scroll
    @Published var laserStyle: LaserStyle = .saved
    @Published var isSidebarVisible = false
    @Published var isCurrentPageBookmarked = false
    @Published var customTemplates: [CustomTemplate] = []
    /// 1-based number of the page on screen, and how many pages there are.
    @Published var pageNumber = 1
    @Published var pageCount = 1
    @Published var isPalmRestOn = PalmRestView.isOn

    init(title: String) { self.title = title }
}

/// Shows an open PDF with a PencilKit canvas over each page, the system tool palette (the same
/// one Markup in the Files app uses), the page sidebar and the Select tool.
final class NotebookViewController: UIViewController {
    typealias Renamer = (_ url: URL, _ newName: String, _ completion: @escaping (Result<URL, Error>) -> Void) -> Void

    private let document: NoteDocument
    private let rename: Renamer
    private let onClosed: () -> Void
    /// The bar's state (internal so tests can read the page number and switch modes).
    let chrome: NotebookChrome
    private let pdfView = PDFView()
    private lazy var sidebar = PageSidebar(document: document)
    private lazy var objectEditor = ObjectEditor(pdfView: pdfView, document: document)
    private var laser: LaserPointer?
    private let toolPicker = PKToolPicker()
    private var toolbarHost: UIHostingController<NotebookToolbar>?
    /// Canvases (and their shape helpers) for the pages PDFKit currently has on screen.
    private var canvases: [ObjectIdentifier: PKCanvasView] = [:]
    private var shapeAssists: [ObjectIdentifier: ShapeAssist] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var isClosing = false
    /// Undo or redo is putting ink back on a canvas, so the change isn't recorded as a new step.
    private var isSettingInk = false
    private var inkResolutionTimer: Timer?
    /// Run once the notebook has closed (e.g. opening the next file); kept if closing is called off.
    private var closeCompletions: [() -> Void] = []
    /// A "couldn't save" alert is on screen, so another failure doesn't stack a second one.
    private var isShowingSaveFailure = false
    /// The open colour picker's delegate (the picker only holds it weakly).
    private var colorPicker: ColorPickerSession?
    /// Screens presented over the notebook that haven't gone away yet (weak, so one that never
    /// appeared can't keep the palette hidden forever).
    private let coveringControllers = NSHashTable<UIViewController>.weakObjects()
    private let log = Logger(subsystem: "NoteGuard", category: "Notebook")
    private let palmRest = PalmRestView()
    private var palmRestHeight: NSLayoutConstraint?
    /// Keeps the "pull to add a page" hint above the palm rest while that's showing.
    private var pullHintAbovePalmRest: NSLayoutConstraint?
    private let pullToAddPage = PullToAddPage()
    private let scrollBarGrab = ScrollBarGrab()
    private var palmRestFraction = PalmRestView.savedFraction
    /// The notebook has been put back where it was last read (done once, after the first layout).
    private var hasRestoredPosition = false

    /// Every notebook open in any window, to stop one file being opened twice.
    private static let openNotebooks = NSHashTable<NotebookViewController>.weakObjects()

    static func openNotebook(for url: URL) -> NotebookViewController? {
        let target = url.standardizedFileURL.resolvingSymlinksInPath()
        return openNotebooks.allObjects.first {
            $0.document.fileURL.standardizedFileURL.resolvingSymlinksInPath() == target
        }
    }

    init(document: NoteDocument, rename: @escaping Renamer, onClosed: @escaping () -> Void) {
        self.document = document
        self.rename = rename
        self.onClosed = onClosed
        self.chrome = NotebookChrome(title: document.localizedName)
        super.init(nibName: nil, bundle: nil)
        Self.openNotebooks.add(self)
        // Over, not instead of, the Files browser: with .fullScreen UIKit removes the browser (an
        // out-of-process view) from the window while a notebook is open and re-attaches it on
        // close, which could leave part of the file list blank until the app restarted.
        modalPresentationStyle = .overFullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// One undo stack for every page and object; PencilKit and the palette use the responder chain.
    override var undoManager: UndoManager? { document.undoManager }

    /// The palette is shown for this controller, so it stays up whichever page is under your pen.
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground

        pdfView.pageOverlayViewProvider = self
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displayBox = .cropBox
        pdfView.autoScales = true
        pdfView.pageShadowsEnabled = true
        pdfView.backgroundColor = .secondarySystemBackground
        pdfView.document = document.pdf
        pdfView.isFindInteractionEnabled = true // the system find bar: matches highlighted, next/previous

        sidebar.isHidden = true
        sidebar.alpha = 0
        sidebar.onSelect = { [weak self] page in self?.pdfView.go(to: page) }
        sidebar.onMove = { [weak self] from, to in self?.document.movePage(from: from, to: to) }
        sidebar.menuProvider = { [weak self] page in self?.pageMenu(for: page) ?? UIMenu() }
        sidebar.onRemoveBookmark = { [weak self] outline in self?.document.removeBookmark(outline) }

        // Thumbnails on the left, like most notes apps.
        let content = UIStackView(arrangedSubviews: [sidebar, pdfView])
        content.axis = .horizontal
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)

        let toolbar = UIHostingController(rootView: NotebookToolbar(chrome: chrome, store: .shared, actions: makeActions()))
        toolbar.sizingOptions = .intrinsicContentSize
        toolbar.view.backgroundColor = .clear
        toolbar.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(toolbar)
        view.addSubview(toolbar.view)
        toolbar.didMove(toParent: self)
        toolbarHost = toolbar
        laser = LaserPointer(target: pdfView, container: view, above: content)
        laser?.style = chrome.laserStyle
        laser?.ignoresTouch = { [weak self] point, view in self?.scrollBarGrab.contains(point, in: view) ?? false }
        chrome.$laserStyle
            .sink { [weak self] style in
                LaserStyle.saved = style
                self?.laser?.style = style
            }
            .store(in: &cancellables)

        // Above the pages and the laser, below the toolbar.
        palmRest.translatesAutoresizingMaskIntoConstraints = false
        palmRest.isHidden = true
        palmRest.containerHeight = { [weak content] in content?.bounds.height ?? 0 }
        palmRest.onResize = { [weak self] fraction in
            self?.palmRestFraction = fraction
            self?.view.setNeedsLayout()
        }
        palmRest.ignoresTouch = { [weak self] point, view in self?.scrollBarGrab.contains(point, in: view) ?? false }
        view.addSubview(palmRest)
        let palmRestHeight = palmRest.heightAnchor.constraint(equalToConstant: 200)
        self.palmRestHeight = palmRestHeight

        // Shown at the bottom while the last page is pulled up past the end; above the pages,
        // below the palm rest and toolbar.
        let pullHint = pullToAddPage.hint
        pullHint.translatesAutoresizingMaskIntoConstraints = false
        view.insertSubview(pullHint, belowSubview: palmRest)
        pullToAddPage.onAdd = { [weak self] in self?.addPageAtEnd() }
        let pullHintBottom = pullHint.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20)
        pullHintBottom.priority = .defaultHigh
        pullHintAbovePalmRest = pullHint.bottomAnchor.constraint(lessThanOrEqualTo: palmRest.topAnchor, constant: -12)

        let guide = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            palmRest.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            palmRest.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            palmRest.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            palmRestHeight,
            pullHint.centerXAnchor.constraint(equalTo: pdfView.centerXAnchor),
            pullHint.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
            pullHintBottom,
            toolbar.view.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            // Full width: SwiftUI centres the bar itself. Sizing the host to the bar's intrinsic
            // width let it lag behind changes (counter digits, renames) and squeeze the title.
            toolbar.view.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 12),
            toolbar.view.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -12),
            content.topAnchor.constraint(equalTo: toolbar.view.bottomAnchor, constant: 6),
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        // The system palette: all Markup tools, colour picker, widths, ruler, lasso, undo/redo.
        // Its position (docked edge or floating) and selected tool are remembered between launches.
        toolPicker.stateAutosaveName = "NoteGuard.toolPicker"
        toolPicker.showsDrawingPolicyControls = false // fingers and stylus both draw
        toolPicker.colorUserInterfaceStyle = .light   // pages are white, so keep ink colours true
        toolPicker.addObserver(self)
        updatePalmRestItem()

        objectEditor.onTapElsewhere = { [weak self] point in self?.followLink(at: point) ?? false }
        objectEditor.onChooseOtherColor = { [weak self] initial, apply in self?.chooseColor(initial: initial, then: apply) }
        objectEditor.onTextEditingChanged = { [weak self] editing in
            if !editing { self?.syncPalette() }
        }

        document.onPagesChanged = { [weak self] in self?.pagesDidChange() }
        document.onBookmarksChanged = { [weak self] in
            self?.sidebar.reloadBookmarks()
            self?.sidebar.reloadPages()
            self?.updatePageState()
        }
        document.onAnnotationsChanged = { [weak self] page in
            self?.sidebar.invalidateThumbnail(for: page)
            self?.objectEditor.validateSelection() // e.g. undo removed the selected image
        }
        document.onReloaded = { [weak self] in self?.documentReloaded() }

        // Autosaves happen in the background; tell the user when one can't be written.
        NotificationCenter.default.publisher(for: UIDocument.stateChangedNotification, object: document)
            .compactMap { ($0.object as? UIDocument)?.documentState }
            .removeDuplicates()
            .sink { [weak self] state in
                guard let self, state.contains(.savingError), !isClosing else { return }
                showSaveFailure(retry: { [weak self] in self?.saveNow() })
            }
            .store(in: &cancellables)

        // Zooming changes how far each page (and its canvas) is magnified; keep ink sharp.
        NotificationCenter.default.publisher(for: .PDFViewScaleChanged, object: pdfView)
            .sink { [weak self] _ in self?.refreshInkResolution() }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: pdfView)
            .sink { [weak self] _ in self?.updatePageState() }
            .store(in: &cancellables)

        // @Published emits before the value changes, so use the emitted value directly.
        chrome.$mode
            .sink { [weak self] mode in self?.applyMode(mode) }
            .store(in: &cancellables)

        chrome.$isPalmRestOn
            .dropFirst()
            .sink { [weak self] on in
                PalmRestView.isOn = on
                self?.updatePalmRest(on: on)
                self?.updatePalmRestItem(on: on)
            }
            .store(in: &cancellables)

        // Remember where the notebook was being read, in case the app is closed from here.
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)
            .sink { [weak self] _ in self?.saveReadingPosition() }
            .store(in: &cancellables)

        chrome.customTemplates = TemplateLibrary.shared.all()
        updatePageState() // the page counter is right from the start
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        palmRestHeight?.constant = (pdfView.superview?.bounds.height ?? view.bounds.height) * palmRestFraction
        restoreReadingPosition()
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(title: "Find", action: #selector(findFromKeyboard), input: "f", modifierFlags: .command)]
    }

    @objc private func findFromKeyboard() { startFind() }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        objectEditor.follow(scrollView: documentScrollView)
        // Dragging a text box or image moves it; dragging anywhere else scrolls.
        if let scrollPan = documentScrollView?.panGestureRecognizer { objectEditor.takePriority(over: scrollPan) }
        pullToAddPage.attach(to: documentScrollView)
        scrollBarGrab.attach(to: documentScrollView)
        applyMode(chrome.mode)
        updatePageState()
    }

    // MARK: Links and layers

    /// Hand mode: tapping a link follows it. Internal links jump to their page, web links open in
    /// the browser, and "show/hide" links (layered slides) reveal or hide their pop-up.
    private func followLink(at viewPoint: CGPoint) -> Bool {
        guard let page = pdfView.page(for: viewPoint, nearest: false) else { return false }
        let point = pdfView.convert(viewPoint, to: page)
        guard let link = page.annotations.last(where: { $0.type == "Link" && $0.bounds.insetBy(dx: -4, dy: -4).contains(point) })
        else { return false }

        if let pdf = document.pdf as? NotebookPDF {
            let changes = pdf.layerChanges(for: link, on: page)
            if !changes.isEmpty {
                for change in changes {
                    pdf.optionalContent.apply(stateArray: change.state, preserveRadioGroups: change.preserveRadioGroups)
                }
                redrawAllPages()
                return true
            }
        }
        if let destination = link.destination {
            pdfView.go(to: destination)
            return true
        }
        switch link.action {
        case let action as PDFActionGoTo:
            pdfView.go(to: action.destination)
        case let action as PDFActionURL:
            if let url = action.url { UIApplication.shared.open(url) }
        case let action as PDFActionNamed:
            perform(action.name)
        default:
            return false
        }
        return true
    }

    private func perform(_ name: PDFActionNamedName) {
        switch name {
        case .nextPage: pdfView.goToNextPage(nil)
        case .previousPage: pdfView.goToPreviousPage(nil)
        case .firstPage: pdfView.goToFirstPage(nil)
        case .lastPage: pdfView.goToLastPage(nil)
        case .goBack: pdfView.goBack(nil)
        case .goForward: pdfView.goForward(nil)
        default: break
        }
    }

    /// After a layer changes, PDFKit must re-render page content it has cached. It has no public
    /// "redraw this page" call, and nudging its private tile layers leaves seams, so reload the
    /// document into the view and return to the same spot and zoom. Thumbnails are rebuilt too.
    /// The file changed elsewhere and the document read it again: show the new pages and drop
    /// everything that belonged to the old ones (canvases, selections, cached thumbnails).
    private func documentReloaded() {
        log.notice("\(self.document.fileURL.lastPathComponent, privacy: .public) changed elsewhere; reloaded")
        objectEditor.endEditing()
        objectEditor.deselect()
        let anchor = readingPosition()
        let anchorIndex = anchor.flatMap { pdfView.document?.index(for: $0.page) }
        let autoScales = pdfView.autoScales
        let scale = pdfView.scaleFactor
        for canvas in canvases.values { toolPicker.removeObserver(canvas) }
        canvases.removeAll()
        shapeAssists.removeAll()
        pdfView.document = document.pdf
        pdfView.autoScales = autoScales
        if !autoScales { pdfView.scaleFactor = scale }
        pdfView.layoutDocumentView()
        if let anchor, let anchorIndex, let page = document.pdf.page(at: min(anchorIndex, document.pdf.pageCount - 1)) {
            pdfView.go(to: PDFDestination(page: page, at: anchor.point))
        }
        sidebar.reloadAll()
        updatePageState()
        applyMode(chrome.mode)
    }

    // MARK: Reading position

    /// Opens where the notebook was last read. Waits for the first layout, since PDFKit can't
    /// scroll to a point before it knows its size.
    private func restoreReadingPosition() {
        guard !hasRestoredPosition, pdfView.bounds.width > 0, pdfView.bounds.height > 0 else { return }
        hasRestoredPosition = true
        guard let saved = ReadingPositions.shared.position(for: document.fileURL), saved.page > 0 || saved.y.isFinite,
              document.pdf.pageCount > 0,
              let page = document.pdf.page(at: min(max(saved.page, 0), document.pdf.pageCount - 1)) else { return }
        pdfView.layoutDocumentView()
        let box = page.bounds(for: pdfView.displayBox)
        let point = CGPoint(x: min(max(saved.x, box.minX), box.maxX), y: min(max(saved.y, box.minY), box.maxY))
        pdfView.go(to: PDFDestination(page: page, at: point))
        updatePageState()
    }

    private func saveReadingPosition() {
        guard hasRestoredPosition, let position = readingPosition(), let index = document.index(of: position.page) else { return }
        ReadingPositions.shared.save(.init(page: index, x: position.point.x, y: position.point.y), for: document.fileURL)
    }

    // MARK: Find and go to page

    private func startFind() {
        objectEditor.endEditing()
        if chrome.mode != .scroll { chrome.mode = .scroll } // the pen palette would sit over the find bar
        pdfView.findInteraction.presentFindNavigator(showingReplace: false)
    }

    private func promptGoToPage() {
        let count = document.pdf.pageCount
        let alert = UIAlertController(title: "Go to Page", message: "Page 1 to \(count)", preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = "\(self.chrome.pageNumber)"
            // Not .numberPad: on iPad that floats over the alert and hides its "Page 1 to N".
            field.keyboardType = .numbersAndPunctuation
            field.returnKeyType = .go
            field.accessibilityLabel = "Page number"
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in self?.syncPalette() })
        alert.addAction(UIAlertAction(title: "Go", style: .default) { [weak self, weak alert] _ in
            guard let self else { return }
            syncPalette()
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let number = Int(text) else { return }
            goToPage(number: number)
        })
        present(alert, animated: true)
    }

    /// Jumps to page `number` (1-based), clamped to the notebook's pages.
    func goToPage(number: Int) {
        let count = document.pdf.pageCount
        guard count > 0, let page = document.pdf.page(at: min(max(number, 1), count) - 1) else { return }
        pdfView.go(to: page)
        updatePageState()
    }

    // MARK: Palm rest

    /// Shown while the pen is out and Palm Rest is on.
    private func updatePalmRest(on: Bool? = nil, mode: InteractionMode? = nil) {
        let show = (on ?? chrome.isPalmRestOn) && (mode ?? chrome.mode) == .draw
        pullHintAbovePalmRest?.isActive = show
        guard palmRest.isHidden == show else { return }
        if show {
            palmRest.alpha = 0
            palmRest.isHidden = false
        }
        UIView.animate(withDuration: 0.2, animations: {
            self.palmRest.alpha = show ? 1 : 0
        }, completion: { _ in
            if !show { self.palmRest.isHidden = true }
        })
    }

    /// A Palm Rest switch in the pen palette itself, where it's needed.
    private func updatePalmRestItem(on: Bool? = nil) {
        let on = on ?? chrome.isPalmRestOn
        let item = UIBarButtonItem(image: UIImage(systemName: on ? "hand.raised.fingers.spread.fill" : "hand.raised.fingers.spread"),
                                   primaryAction: UIAction { [weak self] _ in self?.chrome.isPalmRestOn.toggle() })
        item.accessibilityLabel = on ? "Turn off palm rest" : "Turn on palm rest"
        toolPicker.accessoryItem = item
    }

    private func redrawAllPages() {
        for index in 0..<document.pdf.pageCount {
            if let page = document.pdf.page(at: index) { sidebar.invalidateThumbnail(for: page) }
        }
        let anchor = readingPosition()
        let autoScales = pdfView.autoScales
        let scale = pdfView.scaleFactor
        pdfView.document = nil
        pdfView.document = document.pdf
        pdfView.autoScales = autoScales
        if !autoScales { pdfView.scaleFactor = scale }
        pdfView.layoutDocumentView()
        if let anchor { pdfView.go(to: PDFDestination(page: anchor.page, at: anchor.point)) }
        applyMode(chrome.mode)
    }

    // MARK: Lasso

    /// Picking the lasso in the palette switches to NoteGuard's own lasso, which can also resize.
    private func isLassoSelected(in mode: InteractionMode) -> Bool {
        guard mode == .draw else { return false }
        return toolPicker.selectedToolItem is PKToolPickerLassoItem || toolPicker.selectedToolItem.tool is PKLassoTool
    }

    private func updateLassos(for mode: InteractionMode? = nil) {
        for canvas in canvases.values {
            if let host = canvas.superview as? PageCanvasHost { updateLasso(in: host, mode: mode) }
        }
    }

    private func updateLasso(in host: PageCanvasHost, mode: InteractionMode? = nil) {
        let mode = mode ?? chrome.mode
        let lassoOn = isLassoSelected(in: mode)
        host.lasso.isActive = lassoOn
        host.canvas.isUserInteractionEnabled = mode == .draw && !lassoOn
    }

    /// One undo step for an ink change; works whether or not the page is still on screen.
    private func registerInkUndo(before: PKDrawing, after: PKDrawing, page: PDFPage, actionName: String) {
        document.undoManager.registerUndo(withTarget: self) { controller in
            controller.setInk(before, on: page)
            controller.registerInkUndo(before: after, after: before, page: page, actionName: actionName)
        }
        document.undoManager.setActionName(actionName)
    }

    private func setInk(_ drawing: PKDrawing, on page: PDFPage) {
        if let canvas = canvases[ObjectIdentifier(page)] {
            isSettingInk = true
            canvas.drawing = canvas.drawing.replacingStrokes(with: drawing) // saved through the canvas delegate
            isSettingInk = false
        } else {
            document.setDrawing(drawing, for: page)
            sidebar.invalidateThumbnail(for: page)
        }
    }

    // MARK: Ink resolution

    /// Zooming changes how far PDFKit magnifies each page; re-render ink to match (see
    /// `PageCanvasHost`).
    /// Re-renders ink for the new zoom once a pinch settles. During a pinch PDFKit reports the
    /// scale continuously, and re-rendering every page's ink at each step made zooming stutter.
    private func refreshInkResolution() {
        inkResolutionTimer?.invalidate()
        let timer = Timer(timeInterval: 0.15, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.inkResolutionTimer = nil
                for canvas in self.canvases.values { (canvas.superview as? PageCanvasHost)?.refreshResolution() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        inkResolutionTimer = timer
    }

    // MARK: Rotation

    /// PDFView refits its pages on rotation while the ink canvases and selection layer follow a
    /// beat later, which looks glitchy. Cover the pages with a snapshot during the turn, then refit,
    /// return to the same spot on the same page, and fade back in.
    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        guard view.window != nil else { return }
        let anchor = readingPosition()
        let cover = pdfView.snapshotView(afterScreenUpdates: false)
        if let cover {
            cover.frame = pdfView.convert(pdfView.bounds, to: view)
            view.insertSubview(cover, aboveSubview: pdfView.superview ?? pdfView)
        }
        pdfView.alpha = 0
        coordinator.animate(alongsideTransition: { _ in
            cover?.alpha = 0
        }, completion: { [weak self] _ in
            guard let self else { return }
            cover?.removeFromSuperview()
            pdfView.autoScales = true // fit the page width to the new orientation
            pdfView.layoutDocumentView()
            if let anchor { pdfView.go(to: PDFDestination(page: anchor.page, at: anchor.point)) }
            objectEditor.refresh()
            refreshInkResolution()
            UIView.animate(withDuration: 0.2) { self.pdfView.alpha = 1 }
        })
    }

    /// The page and the point on it at the top-left of the screen.
    private func readingPosition() -> (page: PDFPage, point: CGPoint)? {
        let corner = CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.minY + 1)
        guard let page = pdfView.page(for: corner, nearest: true) else { return nil }
        let visible = pdfView.convert(pdfView.bounds, to: page)
        let box = page.bounds(for: pdfView.displayBox)
        // PDF space has y going up, so the top of the screen is the rect's maxY.
        return (page, CGPoint(x: box.minX, y: min(visible.maxY, box.maxY)))
    }

    // MARK: Modes and tools

    private var currentTool: PKTool {
        toolPicker.selectedToolItem.tool ?? PKInkingTool(.pen, color: .black, width: 3)
    }

    /// The palette is open exactly while drawing, and nothing (a sheet, picker, alert or popover)
    /// is shown over the notebook. Call again after anything that may have taken first responder.
    private func syncPalette(for mode: InteractionMode? = nil) {
        let covered = coveringControllers.allObjects.contains { !$0.isBeingDismissed }
        let visible = (mode ?? chrome.mode) == .draw && !isClosing && !covered
        // Registered for the page canvases too: touching a canvas can make it first responder, and
        // the palette must stay up (or down) whichever responder is current.
        toolPicker.setVisible(visible, forFirstResponder: self)
        for canvas in canvases.values { toolPicker.setVisible(visible, forFirstResponder: canvas) }
        if visible, !isFirstResponder, !canvases.values.contains(where: \.isFirstResponder) {
            becomeFirstResponder()
        } else if !visible {
            // The palette only updates when the first responder changes, so step aside: otherwise
            // it can stay on screen over a sheet even after being told to hide.
            if isFirstResponder { resignFirstResponder() }
            canvases.values.first(where: \.isFirstResponder)?.resignFirstResponder()
        }
    }

    /// The palette floats above the whole app, so it would sit on top of anything the notebook
    /// presents (the photo picker, share sheet, alerts...). Hide it for as long as that's up.
    override func present(_ controller: UIViewController, animated: Bool, completion: (() -> Void)? = nil) {
        // Counted from the request, not from when it appears: some screens (the photo picker)
        // load first and only show up a moment later.
        coveringControllers.add(controller)
        super.present(controller, animated: animated, completion: completion)
        syncPalette()
        // Bring the palette back once the presented screen has left, however it was closed
        // (a button, a swipe down, tapping outside a popover).
        PresentationEndWatcher.attach(to: controller) { [weak self, weak controller] in
            guard let self else { return }
            if let controller { coveringControllers.remove(controller) }
            syncPalette()
        }
    }

    private var documentScrollView: UIScrollView? {
        func find(in view: UIView) -> UIScrollView? {
            for sub in view.subviews {
                if let scroll = sub as? UIScrollView, !(scroll is PKCanvasView) { return scroll }
                if let found = find(in: sub) { return found }
            }
            return nil
        }
        return find(in: pdfView)
    }

    private func applyMode(_ mode: InteractionMode) {
        // Called before `chrome.mode` changes, so it still holds the mode being left. Closing the
        // pen drawer ends a drawing session: save now rather than on the next autosave.
        if chrome.mode == .draw, mode != .draw { saveNow() }
        for canvas in canvases.values { canvas.isUserInteractionEnabled = mode == .draw }
        // Drawing and pointing: one finger acts, two scroll. Scroll mode: one finger scrolls.
        // (One finger on the scroll bar drags it in every mode.)
        scrollBarGrab.fingersToScroll = mode == .scroll ? 1 : 2
        objectEditor.isActive = mode == .scroll
        // Markup mode hands touches to the ink canvases; outside drawing it's off, so PDFKit's own
        // long-press text selection (and Copy) works on the PDF's text.
        if pdfView.isInMarkupMode != (mode == .draw) { pdfView.isInMarkupMode = mode == .draw }
        updateLassos(for: mode)
        laser?.isActive = mode == .laser
        updatePalmRest(mode: mode)
        guard mode == .draw else { return syncPalette(for: mode) }
        // Building the palette can hold the app up for a second or more, so let the tap on Pen finish
        // first. If iOS can't settle in time that the tap wasn't a system swipe, it goes on treating
        // later touches as possible ones, and the page ignores two-finger drags.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.syncPalette() }
    }

    private func saveNow() {
        guard document.hasUnsavedChanges else { return }
        document.autosave { [weak self] success in
            guard !success else { return }
            Task { @MainActor in
                guard let self else { return }
                self.log.error("Saving after drawing failed")
                self.showSaveFailure(retry: { [weak self] in self?.saveNow() })
            }
        }
    }

    // MARK: Colours

    /// The system colour picker, for "Other…" when recolouring ink or text.
    private func chooseColor(initial: UIColor?, then apply: @escaping (UIColor) -> Void) {
        let session = ColorPickerSession { [weak self] color in
            apply(color)
            self?.colorPicker = nil
        }
        colorPicker = session
        present(session.makePicker(initial: initial), animated: true)
    }

    // MARK: Save failures

    /// Saves, then runs `body` only if the file on disk is now up to date. On failure the user is
    /// told and can try again or save a copy, so nothing is shared, printed or moved stale.
    private func afterSaving(_ body: @escaping () -> Void) {
        Task { [weak self] in
            guard let self else { return }
            if await document.save(to: document.fileURL, for: .forOverwriting) {
                body()
            } else {
                showSaveFailure(retry: { [weak self] in self?.afterSaving(body) })
            }
        }
    }

    /// Explains that the notebook couldn't be written to its file and offers a way out.
    /// `discard`, when given, adds a destructive "close without saving" choice.
    private func showSaveFailure(retry: @escaping () -> Void, discard: (() -> Void)? = nil, cancel: (() -> Void)? = nil) {
        guard !isShowingSaveFailure else { return }
        isShowingSaveFailure = true
        let alert = UIAlertController(
            title: "Couldn’t save “\(chrome.title)”",
            message: "Your changes are still here. The file may have been moved or deleted, its location may be offline, or this iPad may be out of space. Try again, or save a copy somewhere else.",
            preferredStyle: .alert)
        func add(_ title: String, _ style: UIAlertAction.Style, _ action: @escaping () -> Void) {
            alert.addAction(UIAlertAction(title: title, style: style) { [weak self] _ in
                self?.isShowingSaveFailure = false
                action()
            })
        }
        add("Try Again", .default, retry)
        add("Save a Copy…", .default) { [weak self] in self?.exportCopy() }
        if let discard { add("Close Without Saving", .destructive, discard) }
        add(discard == nil ? "Cancel" : "Keep Editing", .cancel, cancel ?? {})
        presentOnTop(alert)
    }

    /// Writes the notebook as it is now to a new file the user picks.
    private func exportCopy() {
        do {
            guard let data = try document.contents(forType: document.fileType ?? "com.adobe.pdf") as? Data else {
                throw NoteDocument.DocumentError.unwritable
            }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(document.fileURL.lastPathComponent)
            try data.write(to: copy)
            presentOnTop(UIDocumentPickerViewController(forExporting: [copy], asCopy: true))
        } catch {
            showAlert("Couldn’t make a copy", message: error.localizedDescription)
        }
    }

    private func presentOnTop(_ controller: UIViewController) {
        var top: UIViewController = self
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        top.present(controller, animated: true)
    }

    // MARK: Actions

    private func makeActions() -> NotebookActions {
        NotebookActions(
            close: { [weak self] in self?.close() },
            undo: { [weak self] in self?.document.undoManager.undo() },
            redo: { [weak self] in self?.document.undoManager.redo() },
            rename: { [weak self] in self?.promptRename() },
            share: { [weak self] in self?.share() },
            print: { [weak self] in self?.printDocument() },
            insertTextBox: { [weak self] in
                guard let self else { return }
                chrome.mode = .scroll
                objectEditor.insertTextBox()
            },
            insertPhoto: { [weak self] in self?.pickPhoto() },
            insertImageFile: { [weak self] in self?.pickImageFile() },
            addPage: { [weak self] source in self?.addPage(source) },
            duplicatePage: { [weak self] in
                guard let self, let page = pdfView.currentPage else { return }
                duplicate(page)
            },
            toggleBookmark: { [weak self] in
                guard let self, let page = pdfView.currentPage else { return }
                toggleBookmark(page)
            },
            saveTemplate: { [weak self] in
                guard let self, let page = pdfView.currentPage else { return }
                saveAsTemplate(page)
            },
            deleteTemplate: { [weak self] template in self?.confirmDeleteTemplate(template) },
            deletePage: { [weak self] in
                guard let self, let page = pdfView.currentPage else { return }
                confirmDelete(page)
            },
            toggleSidebar: { [weak self] in self?.toggleSidebar() },
            editZones: { [weak self] in
                if let self { ZoneEditorPresenter.present(from: self) }
            },
            goToPage: { [weak self] in self?.promptGoToPage() },
            find: { [weak self] in self?.startFind() }
        )
    }

    /// Where popovers (share, print) point: under the middle of the bar, which is centred in its
    /// full-width host and changes layout with the window's width.
    private var titleAnchor: CGRect {
        guard let bar = toolbarHost?.view else { return .zero }
        let frame = bar.convert(bar.bounds, to: view)
        return CGRect(x: frame.midX - 60, y: frame.minY, width: 120, height: frame.height)
    }

    private func promptText(title: String, message: String? = nil, initial: String, action: String,
                            completion: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.clearButtonMode = .whileEditing
            field.autocapitalizationType = .sentences
            field.returnKeyType = .done
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in
            self?.syncPalette()
        })
        alert.addAction(UIAlertAction(title: action, style: .default) { [weak self, weak alert] _ in
            self?.syncPalette()
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !text.isEmpty { completion(text) }
        })
        present(alert, animated: true)
    }

    private func promptRename() {
        promptText(title: "Rename notebook", initial: chrome.title, action: "Rename") { [weak self] name in
            guard let self, name != chrome.title else { return }
            performRename(to: name)
        }
    }

    private func performRename(to name: String) {
        // Save first so nothing in memory is lost if the file moves under us.
        afterSaving { [weak self] in
            guard let self else { return }
            rename(document.fileURL, name) { [weak self] result in
                guard let self else { return }
                switch result {
                case let .success(url):
                    ReadingPositions.shared.move(from: document.fileURL, to: url)
                    chrome.title = url.deletingPathExtension().lastPathComponent
                case let .failure(error):
                    showAlert("Couldn't rename", message: error.localizedDescription)
                }
            }
        }
    }

    private func share() {
        afterSaving { [weak self] in
            guard let self else { return }
            let sheet = UIActivityViewController(activityItems: [document.fileURL], applicationActivities: nil)
            sheet.popoverPresentationController?.sourceView = view
            sheet.popoverPresentationController?.sourceRect = titleAnchor
            present(sheet, animated: true)
        }
    }

    private func printDocument() {
        afterSaving { [weak self] in
            guard let self else { return }
            let printer = UIPrintInteractionController.shared
            let info = UIPrintInfo.printInfo()
            info.jobName = chrome.title
            info.outputType = .general
            printer.printInfo = info
            printer.printingItem = document.fileURL
            // The print options are a popover that doesn't go through `present`.
            toolPicker.setVisible(false, forFirstResponder: self)
            for canvas in canvases.values { toolPicker.setVisible(false, forFirstResponder: canvas) }
            printer.present(from: titleAnchor, in: view, animated: true) { [weak self] _, _, _ in
                self?.syncPalette()
            }
        }
    }

    private func showAlert(_ title: String, message: String?) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }

    // MARK: Images

    private func pickPhoto() {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func pickImageFile() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    private func insert(_ image: UIImage) {
        chrome.mode = .scroll
        objectEditor.insertImage(image)
        syncPalette()
    }

    // MARK: Pages

    private var currentPageIndex: Int {
        guard let page = pdfView.currentPage, let index = document.index(of: page) else {
            return max(document.pdf.pageCount - 1, 0)
        }
        return index
    }

    private func addPage(_ source: PageSource) {
        let size = pdfView.currentPage?.bounds(for: .cropBox).size ?? PageTemplate.a4
        guard let page = source.makePage(size: size) else { return }
        document.insert(page, at: currentPageIndex + 1)
        pdfView.go(to: page)
    }

    /// After the notebook is pulled past its end: another page of the last page's paper (its
    /// template, built-in or saved), or a blank page after an imported document's last page.
    private func addPageAtEnd() {
        guard !isClosing, let last = document.pdf.page(at: document.pdf.pageCount - 1),
              let page = PageSource.continuation(of: last, customTemplates: TemplateLibrary.shared.all())
        else { return }
        document.insert(page, at: document.pdf.pageCount)
        pdfView.go(to: page)
    }

    private func duplicate(_ page: PDFPage) {
        if let copy = document.duplicate(page) { pdfView.go(to: copy) }
    }

    private func toggleBookmark(_ page: PDFPage) {
        if let existing = document.bookmark(for: page) {
            document.removeBookmark(existing)
        } else {
            let number = (document.index(of: page) ?? 0) + 1
            promptText(title: "Bookmark page \(number)", initial: "Page \(number)", action: "Add") { [weak self] label in
                self?.document.addBookmark(for: page, label: label)
            }
        }
    }

    private func saveAsTemplate(_ page: PDFPage) {
        promptText(title: "Save as template",
                   message: "The page, including its handwriting, becomes a template for new pages and notebooks.",
                   initial: "My Template", action: "Save") { [weak self] name in
            guard let self else { return }
            do {
                try TemplateLibrary.shared.save(document.flattenedTemplateData(for: page), named: name)
                chrome.customTemplates = TemplateLibrary.shared.all()
            } catch {
                showAlert("Couldn't save the template", message: error.localizedDescription)
            }
        }
    }

    private func confirmDeleteTemplate(_ template: CustomTemplate) {
        let alert = UIAlertController(title: "Delete “\(template.name)”?",
                                      message: "Pages already made from it aren't affected.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            try? TemplateLibrary.shared.delete(template)
            self?.chrome.customTemplates = TemplateLibrary.shared.all()
        })
        present(alert, animated: true)
    }

    private func confirmDelete(_ page: PDFPage) {
        guard document.pdf.pageCount > 1 else {
            showAlert("Can't delete the only page", message: nil)
            return
        }
        let number = (document.index(of: page) ?? 0) + 1
        let alert = UIAlertController(title: "Delete page \(number)?", message: "You can undo this.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in
            self?.document.remove(page)
        })
        present(alert, animated: true)
    }

    /// The long-press menu for a page in the sidebar.
    private func pageMenu(for page: PDFPage) -> UIMenu {
        let bookmarked = document.bookmark(for: page) != nil
        return UIMenu(children: [
            UIAction(title: "Duplicate", image: UIImage(systemName: "plus.square.on.square")) { [weak self] _ in
                self?.duplicate(page)
            },
            UIAction(title: bookmarked ? "Remove Bookmark" : "Bookmark",
                     image: UIImage(systemName: bookmarked ? "bookmark.slash" : "bookmark")) { [weak self] _ in
                self?.toggleBookmark(page)
            },
            UIAction(title: "Save as Template…", image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
                self?.saveAsTemplate(page)
            },
            UIAction(title: "Delete…", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
                self?.confirmDelete(page)
            },
        ])
    }

    private func toggleSidebar() {
        chrome.isSidebarVisible.toggle()
        let show = chrome.isSidebarVisible
        // Settle the current layout first, so the panel animates from the left edge rather than
        // from wherever its zero-sized frame last was.
        view.layoutIfNeeded()
        if show { sidebar.reloadPages() }
        UIView.animate(withDuration: 0.3, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
            self.sidebar.isHidden = !show
            self.sidebar.alpha = show ? 1 : 0
            self.view.layoutIfNeeded()
        }
    }

    private func pagesDidChange() {
        objectEditor.validateSelection()
        sidebar.reloadBookmarks() // page numbers moved; bookmarks of deleted pages are gone
        pdfView.layoutDocumentView()
        sidebar.reloadPages()
        updatePageState()
    }

    private func updatePageState() {
        let page = pdfView.currentPage
        chrome.isCurrentPageBookmarked = page.flatMap { document.bookmark(for: $0) } != nil
        sidebar.currentPage = page
        let count = document.pdf.pageCount
        let number = page.flatMap { document.index(of: $0) }.map { $0 + 1 } ?? 1
        if chrome.pageCount != count { chrome.pageCount = count }
        if chrome.pageNumber != number { chrome.pageNumber = number }
    }

    // MARK: Closing

    /// Saves and closes the notebook. If saving fails the notebook stays open and the user
    /// decides: try again, save a copy, close without saving, or keep editing.
    func close(completion: (() -> Void)? = nil) {
        if let completion { closeCompletions.append(completion) }
        guard !isClosing else { return }
        isClosing = true
        objectEditor.endEditing()
        syncPalette() // isClosing hides it
        Task { [weak self] in
            guard let self else { return }
            if document.hasUnsavedChanges, !(await document.save(to: document.fileURL, for: .forOverwriting)) {
                log.error("Saving \(self.document.fileURL.lastPathComponent, privacy: .public) on close failed")
                isClosing = false
                syncPalette()
                showSaveFailure(
                    retry: { [weak self] in self?.close() },
                    discard: { [weak self] in
                        guard let self else { return }
                        isClosing = true
                        document.updateChangeCount(.cleared)
                        Task { await self.finishClosing() }
                    })
                return
            }
            await finishClosing()
        }
    }

    private func finishClosing() async {
        saveReadingPosition()
        // Everything is saved (or deliberately dropped), so this only closes the file.
        if !(await document.close()) { log.error("Closing \(self.document.fileURL.lastPathComponent, privacy: .public) failed") }
        Self.openNotebooks.remove(self)
        PageRenderCache.shared.removeAll() // rewritten slides belong to this notebook
        onClosed()
        let completions = closeCompletions
        closeCompletions = []
        dismiss(animated: true) { completions.forEach { $0() } }
    }
}

// MARK: - Tool palette

extension NotebookViewController: PKToolPickerObserver {
    // The palette is only on screen in draw mode, so a tool change never needs to switch modes.
    // (Restoring the saved tool fires this on open too, which used to start notebooks in draw mode.)

    func toolPickerSelectedToolItemDidChange(_ toolPicker: PKToolPicker) {
        updateLassos()
    }
}

// MARK: - Page overlays

extension NotebookViewController: PDFPageOverlayViewProvider {
    func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        let key = ObjectIdentifier(page)
        if let existing = canvases[key]?.superview { return existing }

        let canvas = InkCanvasView()
        canvas.documentUndoManager = document.undoManager
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.overrideUserInterfaceStyle = .light // keep ink colours true in Dark Mode
        canvas.drawing = document.drawings[key] ?? PKDrawing()
        canvas.tool = currentTool
        canvas.isRulerActive = toolPicker.isRulerActive
        canvas.isUserInteractionEnabled = chrome.mode == .draw
        canvas.delegate = self // after loading the drawing, so opening doesn't mark the file edited
        toolPicker.addObserver(canvas) // follows the palette's tool and ruler
        toolPicker.setVisible(chrome.mode == .draw, forFirstResponder: canvas)
        canvases[key] = canvas
        shapeAssists[key] = ShapeAssist(canvas: canvas)
        let host = PageCanvasHost(canvas: canvas)
        host.page = page
        host.ignoresTouch = { [weak self] point, view in self?.scrollBarGrab.contains(point, in: view) ?? false }
        host.lasso.onChooseOtherColor = { [weak self] initial, apply in self?.chooseColor(initial: initial, then: apply) }
        host.lasso.onCommit = { [weak self, weak page] before, after, name in
            guard let self, let page else { return }
            registerInkUndo(before: before, after: after, page: page, actionName: name)
        }
        updateLasso(in: host)
        return host
    }

    func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        let key = ObjectIdentifier(page)
        if let canvas = canvases.removeValue(forKey: key) { toolPicker.removeObserver(canvas) }
        shapeAssists[key] = nil
    }
}

extension NotebookViewController: PKCanvasViewDelegate {
    /// Every ink change on a canvas: save it to the document and record it as one undo step
    /// (PencilKit's own undo is switched off; see `InkCanvasView`).
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        // The canvas's own host knows its page: no search through the document on every stroke.
        guard let page = (canvasView.superview as? PageCanvasHost)?.page else { return }
        let key = ObjectIdentifier(page)
        let host = canvasView.superview as? PageCanvasHost
        host?.lasso.drawingChangedElsewhere()
        let before = document.drawings[key] ?? PKDrawing()
        let after = canvasView.drawing
        document.setDrawing(after, for: page)
        sidebar.invalidateThumbnail(for: page)

        // Undo/redo putting ink back, and lasso edits (which record one step when they finish),
        // aren't new steps.
        guard !isSettingInk, host?.lasso.isApplying != true else { return }
        let assist = shapeAssists[key]
        let name = assist?.currentActionName
            ?? (canvasView.tool is PKEraserTool || after.strokes.count < before.strokes.count ? "Erase" : "Draw")
        registerInkUndo(before: before, after: after, page: page, actionName: name)

        // A stroke that ended on a held shape: swap in the shape on the next turn of the run loop,
        // so it's an undo step of its own (undo once to get the freehand stroke back).
        if assist?.hasPendingShape == true {
            DispatchQueue.main.async { [weak assist] in assist?.applyPendingShapeNow() }
        }
    }
}

// MARK: - Image pickers

extension NotebookViewController: PHPickerViewControllerDelegate, UIDocumentPickerDelegate {
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
            syncPalette()
            return
        }
        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage else { return }
            DispatchQueue.main.async { self?.insert(image) }
        }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let image = UIImage(contentsOfFile: url.path) else {
            syncPalette()
            return
        }
        insert(image)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        syncPalette()
    }
}


/// An invisible view placed inside a presented screen that reports when that screen leaves the
/// window, i.e. when it has been dismissed by any route.
private final class PresentationEndWatcher: UIView {
    private var onEnd: (() -> Void)?
    private var wasOnScreen = false

    static func attach(to controller: UIViewController, onEnd: @escaping () -> Void) {
        let watcher = PresentationEndWatcher(frame: .zero)
        watcher.onEnd = onEnd
        watcher.isHidden = true
        watcher.isUserInteractionEnabled = false
        watcher.isAccessibilityElement = false
        controller.view.addSubview(watcher)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { wasOnScreen = true; return }
        guard wasOnScreen, let onEnd else { return }
        self.onEnd = nil
        // Let UIKit finish clearing `presentedViewController` first.
        DispatchQueue.main.async { onEnd() }
        removeFromSuperview()
    }
}
