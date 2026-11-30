import SwiftUI

struct NotebookActions {
    var close: () -> Void
    var undo: () -> Void
    var redo: () -> Void
    var rename: () -> Void
    var share: () -> Void
    var print: () -> Void
    var insertTextBox: () -> Void
    var insertPhoto: () -> Void
    var insertImageFile: () -> Void
    var addPage: (PageSource) -> Void
    var duplicatePage: () -> Void
    var toggleBookmark: () -> Void
    var saveTemplate: () -> Void
    var deleteTemplate: (CustomTemplate) -> Void
    var deletePage: () -> Void
    var toggleSidebar: () -> Void
    var editZones: () -> Void
    var goToPage: () -> Void
    var find: () -> Void
}

/// Document bar: title menu, interaction modes (scroll, draw, laser), insert, undo/redo, pages,
/// sidebar and the shield. The pen opens the system tool palette, which you can move anywhere.
struct NotebookToolbar: View {
    @ObservedObject var chrome: NotebookChrome
    @ObservedObject var store: DeadZoneStore
    let actions: NotebookActions

    var body: some View {
        // The widest layout that fits: everything; then with the title shortened and the less
        // used buttons folded into a menu; then without the title; then with Undo in the menu too. Close and the shield are
        // always there, so the notebook can always be closed and the shield turned off.
        ViewThatFits(in: .horizontal) {
            bar { full(titleWidth: 280) }
            bar { compact(titleWidth: 150) }
            bar { tight(withUndo: true) }
            bar { tight(withUndo: false) }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge) // a bar of icons can't grow without end
        .frame(maxWidth: .infinity) // centred in the full-width host
    }

    private func bar<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 2) { content() }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            // The glass is a separate layer behind the buttons, not the bar itself: a menu opened from
            // a button inside a glass view morphs out of that view, which hid the whole toolbar.
            .background { Capsule().fill(.clear).glassEffect(.regular, in: .capsule) }
            .fixedSize()
    }

    @ViewBuilder private func full(titleWidth: CGFloat) -> some View {
        closeButton
        titleMenu(maxWidth: titleWidth)
        Divider().frame(height: 24)
        modeButtons
        insertMenu
        undoButton
        redoButton
        pageNumberButton
        findButton
        pagesMenu
        sidebarButton
        ShieldMenu(store: store, onEditZones: actions.editZones)
            .frame(minWidth: 44, minHeight: 44).contentShape(.rect) // its label can show a count
    }

    @ViewBuilder private func compact(titleWidth: CGFloat) -> some View {
        closeButton
        titleMenu(maxWidth: titleWidth)
        Divider().frame(height: 24)
        modeButtons
        insertMenu
        undoButton
        pageNumberButton
        findButton
        moreMenu(includingTitle: false, includingUndo: false)
        ShieldMenu(store: store, onEditZones: actions.editZones)
            .frame(minWidth: 44, minHeight: 44).contentShape(.rect) // its label can show a count
    }

    @ViewBuilder private func tight(withUndo: Bool) -> some View {
        closeButton
        modeButtons
        if withUndo { undoButton }
        moreMenu(includingTitle: true, includingUndo: !withUndo)
        ShieldMenu(store: store, onEditZones: actions.editZones)
            .frame(minWidth: 44, minHeight: 44).contentShape(.rect) // its label can show a count
    }

    // MARK: Pieces

    private var closeButton: some View {
        Button(action: actions.close) {
            Image(systemName: "chevron.backward").toolbarTarget()
        }
        .accessibilityLabel("Save and close")
    }

    private func titleMenu(maxWidth: CGFloat) -> some View {
        Menu {
            titleMenuItems
        } label: {
            HStack(spacing: 4) {
                Text(chrome.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down.circle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .font(.subheadline)
            }
            .frame(maxWidth: maxWidth, minHeight: 44)
            .padding(.horizontal, 6)
            .contentShape(.rect)
        }
        .accessibilityLabel("Document menu, \(chrome.title)")
    }

    @ViewBuilder private var titleMenuItems: some View {
        Button("Rename…", systemImage: "pencil", action: actions.rename)
        Button("Share…", systemImage: "square.and.arrow.up", action: actions.share)
        Button("Print…", systemImage: "printer", action: actions.print)
    }

    @ViewBuilder private var modeButtons: some View {
        modeButton(.scroll, symbol: "hand.raised", label: "Hand", hint: "Scroll, and move text boxes and images")
        penButton
        laserButton
    }

    /// Tap: pen on or off. Long-press: Palm Rest.
    private var penButton: some View {
        let active = chrome.mode == .draw
        return Menu {
            Toggle(isOn: $chrome.isPalmRestOn) {
                Label("Palm Rest", systemImage: "hand.raised.fingers.spread")
            }
        } label: {
            Image(systemName: "pencil.tip.crop.circle")
                .symbolVariant(active ? .fill : .none)
                .toolbarTarget(highlighted: active)
        } primaryAction: {
            chrome.mode = active ? .scroll : .draw
        }
        .accessibilityLabel("Pen")
        .accessibilityHint("Draw and annotate. Long-press to turn the palm rest on or off.")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// The current page and the page count; tap to jump to a page.
    private var pageNumberButton: some View {
        Button(action: actions.goToPage) {
            Text("\(chrome.pageNumber) / \(chrome.pageCount)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel("Page \(chrome.pageNumber) of \(chrome.pageCount)")
        .accessibilityHint("Go to a page")
    }

    private var findButton: some View {
        Button(action: actions.find) { Image(systemName: "magnifyingglass").toolbarTarget() }
            .accessibilityLabel("Find in notebook")
    }

    private var insertMenu: some View {
        Menu {
            insertMenuItems
        } label: {
            Image(systemName: "plus.circle").toolbarTarget()
        }
        .accessibilityLabel("Insert")
    }

    @ViewBuilder private var insertMenuItems: some View {
        Button("Text Box", systemImage: "character.textbox", action: actions.insertTextBox)
        Button("Photo…", systemImage: "photo", action: actions.insertPhoto)
        Button("Image from Files…", systemImage: "folder", action: actions.insertImageFile)
        Divider()
        Menu("Page After This One", systemImage: "doc.badge.plus") {
            ForEach(PageTemplate.allCases) { template in
                Button(template.title, systemImage: template.symbol) { actions.addPage(.builtIn(template)) }
            }
            if !chrome.customTemplates.isEmpty {
                Section("My Templates") {
                    ForEach(chrome.customTemplates) { template in
                        Button(template.name, systemImage: "doc.richtext") { actions.addPage(.custom(template)) }
                    }
                }
            }
        }
    }

    private var undoButton: some View {
        Button(action: actions.undo) { Image(systemName: "arrow.uturn.backward").toolbarTarget() }
            .accessibilityLabel("Undo")
    }

    private var redoButton: some View {
        Button(action: actions.redo) { Image(systemName: "arrow.uturn.forward").toolbarTarget() }
            .accessibilityLabel("Redo")
    }

    private var sidebarButton: some View {
        Button(action: actions.toggleSidebar) {
            Image(systemName: "sidebar.leading")
                .symbolVariant(chrome.isSidebarVisible ? .fill : .none)
                .toolbarTarget()
        }
        .accessibilityLabel("Pages and bookmarks")
    }

    /// What doesn't fit in a narrow window.
    private func moreMenu(includingTitle: Bool, includingUndo: Bool) -> some View {
        Menu {
            if includingUndo {
                Button("Undo", systemImage: "arrow.uturn.backward", action: actions.undo)
            }
            if includingTitle {
                Section(chrome.title) { titleMenuItems }
                Menu("Insert", systemImage: "plus.circle") { insertMenuItems }
            }
            Button("Redo", systemImage: "arrow.uturn.forward", action: actions.redo)
            if includingTitle {
                Button("Go to Page… (\(chrome.pageNumber) of \(chrome.pageCount))", systemImage: "arrow.right.doc.on.clipboard",
                       action: actions.goToPage)
                Button("Find", systemImage: "magnifyingglass", action: actions.find)
            }
            Button(chrome.isSidebarVisible ? "Hide Pages and Bookmarks" : "Show Pages and Bookmarks",
                   systemImage: "sidebar.leading", action: actions.toggleSidebar)
            Menu("This Page", systemImage: "doc.on.doc") { pagesMenuItems }
        } label: {
            Image(systemName: "ellipsis.circle").toolbarTarget()
        }
        .accessibilityLabel("More")
    }

    /// Tap: laser on or off. Long-press: choose fading lines or a plain dot.
    private var laserButton: some View {
        let active = chrome.mode == .laser
        return Menu {
            Picker("Laser Style", selection: $chrome.laserStyle) {
                ForEach(LaserStyle.allCases) { style in
                    Label(style.title, systemImage: style.symbol).tag(style)
                }
            }
        } label: {
            Image(systemName: chrome.laserStyle.symbol)
                .symbolVariant(active ? .fill : .none)
                .toolbarTarget(highlighted: active)
        } primaryAction: {
            chrome.mode = active ? .scroll : .laser
        }
        .accessibilityLabel("Laser, \(chrome.laserStyle.title)")
        .accessibilityHint("Long-press to choose lines or a dot.")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// Tapping the active mode again (pen or laser) goes back to scrolling, which closes the palette.
    private func modeButton(_ mode: InteractionMode, symbol: String, label: String, hint: String) -> some View {
        Button {
            chrome.mode = chrome.mode == mode ? .scroll : mode
        } label: {
            Image(systemName: symbol)
                .symbolVariant(chrome.mode == mode ? .fill : .none)
                .toolbarTarget(highlighted: chrome.mode == mode)
        }
        .accessibilityLabel(label)
        .accessibilityHint(hint)
        .accessibilityAddTraits(chrome.mode == mode ? .isSelected : [])
    }

    private var pagesMenu: some View {
        Menu {
            pagesMenuItems
        } label: {
            Image(systemName: "doc.on.doc").toolbarTarget()
        }
        .accessibilityLabel("This page")
    }

    @ViewBuilder private var pagesMenuItems: some View {
            Button("Duplicate This Page", systemImage: "plus.square.on.square", action: actions.duplicatePage)
            Button(chrome.isCurrentPageBookmarked ? "Remove Bookmark" : "Bookmark This Page",
                   systemImage: chrome.isCurrentPageBookmarked ? "bookmark.slash" : "bookmark",
                   action: actions.toggleBookmark)
            Button("Save Page as Template…", systemImage: "square.and.arrow.down", action: actions.saveTemplate)
            if !chrome.customTemplates.isEmpty {
                Menu("Delete a Template", systemImage: "trash") {
                    ForEach(chrome.customTemplates) { template in
                        Button(template.name, role: .destructive) { actions.deleteTemplate(template) }
                    }
                }
            }
            Divider()
            Button("Delete This Page…", systemImage: "trash", role: .destructive, action: actions.deletePage)
    }
}

private extension View {
    /// A 44-point touch target (the minimum for a finger or a passive stylus), with a tinted
    /// circle behind the icon when it's the active mode.
    func toolbarTarget(highlighted: Bool = false) -> some View {
        frame(width: 44, height: 44)
            .background(highlighted ? Color.accentColor.opacity(0.18) : .clear, in: .circle)
            .contentShape(.rect)
    }
}
