import SwiftUI

/// Full-screen editor for mapping the cracked area. The shield is paused while this is open, and
/// changes only take effect on Done: Cancel puts everything back as it was.
struct MaskEditorView: View {
    @EnvironmentObject private var store: DeadZoneStore
    @StateObject private var editor: EditorState
    @State private var panelAtTop = true
    @State private var confirmingClear = false
    @State private var confirmingDiscard = false
    /// Closes the editor (presented from UIKit).
    let onClose: () -> Void
    /// The whole display's size in the current orientation, to tell when the window is smaller.
    let screenSize: () -> CGSize?

    init(shapes: [DeadZoneShape], screenSize: @escaping () -> CGSize?, onClose: @escaping () -> Void) {
        _editor = StateObject(wrappedValue: EditorState(shapes: shapes))
        self.screenSize = screenSize
        self.onClose = onClose
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: panelAtTop ? .top : .bottom) {
                MaskEditorCanvasView(editor: editor)
                    .ignoresSafeArea()
                VStack(spacing: 10) {
                    if !panelAtTop { partialScreenNote(proxy) }
                    panel
                    if panelAtTop { partialScreenNote(proxy) }
                }
                .padding()
            }
        }
        // Cracks often run along an edge: tracing there mustn't trigger Home or Control Centre.
        .defersSystemGestures(on: .all)
        .persistentSystemOverlays(.hidden)
        .onAppear { store.isEditing = true }
        .onDisappear { store.isEditing = false }
        .confirmationDialog("Remove all dead zones?", isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Remove All Zones", role: .destructive) { editor.clearAll() }
        } message: {
            Text("You can undo this, or tap Cancel to keep the zones you had.")
        }
        .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard Changes", role: .destructive, action: onClose)
            Button("Keep Editing", role: .cancel) {}
        }
    }

    // MARK: Panel

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            // One row when there's room; two in a narrow window (Split View, Slide Over).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    title
                    toolPicker.frame(width: 220)
                    if editor.tool == .brush { brushSizePicker.frame(width: 190) }
                    Spacer(minLength: 8)
                    editButtons
                    closeButtons
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        title
                        Spacer(minLength: 8)
                        closeButtons
                    }
                    toolPicker
                    if editor.tool == .brush { brushSizePicker }
                    HStack { editButtons }
                }
            }

            Text(helpText)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: 760)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
    }

    private var title: some View {
        Text("Dead Zones").font(.headline)
    }

    private var toolPicker: some View {
        Picker("New zone shape", selection: $editor.tool) {
            ForEach(EditorState.Tool.allCases) { tool in
                Image(systemName: tool.symbol).tag(tool)
                    .accessibilityLabel(tool.title)
            }
        }
        .pickerStyle(.segmented)
    }

    private var brushSizePicker: some View {
        Picker("Brush width", selection: $editor.brushSize) {
            ForEach(EditorState.BrushSize.allCases) { size in
                Text(size.title).tag(size)
            }
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private var editButtons: some View {
        Button {
            editor.undo()
        } label: {
            Label("Undo", systemImage: "arrow.uturn.backward")
        }
        .disabled(!editor.canUndo)

        Button(role: .destructive) {
            editor.deleteSelected()
        } label: {
            Label("Delete", systemImage: "trash")
        }
        .disabled(editor.selectedID == nil)

        Button("Clear All", role: .destructive) { confirmingClear = true }
            .disabled(editor.shapes.isEmpty)

        Button {
            withAnimation(.snappy) { panelAtTop.toggle() }
        } label: {
            Image(systemName: panelAtTop ? "arrow.down.to.line" : "arrow.up.to.line")
        }
        .accessibilityLabel(panelAtTop ? "Move panel to bottom" : "Move panel to top")
    }

    @ViewBuilder private var closeButtons: some View {
        Button("Cancel") {
            if editor.hasChanges { confirmingDiscard = true } else { onClose() }
        }
        Button("Done") {
            store.shapes = editor.shapes
            onClose()
        }
        .buttonStyle(.borderedProminent)
    }

    private var helpText: String {
        let draw = switch editor.tool {
        case .freehand: "Outline: trace around the crack; it closes when you lift."
        case .brush: "Brush: paint over the crack. The zone is the band you paint."
        case .rectangle: "Rectangle: drag across the area."
        case .ellipse: "Ellipse: drag across the area."
        }
        return draw + " Tap a zone to select it, then drag it to move or drag a corner to resize. Only touches inside a zone are ignored. Nothing changes until you tap Done."
    }

    /// In Split View or a smaller window the editor only covers part of the glass.
    @ViewBuilder private func partialScreenNote(_ proxy: GeometryProxy) -> some View {
        let window = proxy.size
        if let screen = screenSize(), window.width < screen.width - 1 || window.height < screen.height - 60 {
            Label("NoteGuard isn't using the whole screen, so zones outside this window can't be seen here. Make NoteGuard full screen to map the whole display.",
                  systemImage: "rectangle.split.2x1")
                .font(.footnote)
                .padding(12)
                .frame(maxWidth: 760, alignment: .leading)
                .glassEffect(.regular, in: .rect(cornerRadius: 16))
        }
    }
}
