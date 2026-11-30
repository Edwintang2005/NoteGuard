import UIKit
import SwiftUI

/// Presents the full-screen dead-zone editor from anywhere in the app.
enum ZoneEditorPresenter {
    static func present(from presenter: UIViewController) {
        var top = presenter
        while let next = top.presentedViewController { top = next }

        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(
            MaskEditorView(shapes: DeadZoneStore.shared.shapes,
                           screenSize: { [weak host] in host?.view.window?.windowScene?.screen.bounds.size },
                           onClose: { [weak host] in host?.dismiss(animated: true) })
                .environmentObject(DeadZoneStore.shared)
        )
        host.modalPresentationStyle = .fullScreen
        top.present(host, animated: true)
    }

    /// The one-time question on first launch. Most people have a working screen, so nothing about
    /// masking is set up unless they say part of theirs misbehaves.
    static func askOnFirstLaunch(from presenter: UIViewController) {
        let alert = UIAlertController(
            title: "Is part of your screen unreliable?",
            message: "If a crack or damaged area registers touches you didn't make, NoteGuard can ignore touches in that part of the screen. You can set this up later from the shield button too.",
            preferredStyle: .alert)
        // Marked as asked only once answered, so an interrupted question comes back next launch.
        alert.addAction(UIAlertAction(title: "No, My Screen Is Fine", style: .cancel) { _ in
            DeadZoneStore.shared.hasShownSetup = true
        })
        alert.addAction(UIAlertAction(title: "Mask Off Part of the Screen", style: .default) { [weak presenter] _ in
            DeadZoneStore.shared.hasShownSetup = true
            if let presenter { present(from: presenter) }
        })
        presenter.present(alert, animated: true)
    }

    /// The shield's settings as a small sheet. Used by the Files browser, whose bar buttons can't
    /// show menus: the browser runs in another process and only passes on plain taps.
    static func presentSettings(from presenter: UIViewController) {
        var top = presenter
        while let next = top.presentedViewController { top = next }
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        host.rootView = AnyView(
            ShieldSettingsView(
                onEditZones: { [weak host, weak presenter] in
                    host?.dismiss(animated: true) {
                        if let presenter { present(from: presenter) }
                    }
                },
                onDone: { [weak host] in host?.dismiss(animated: true) })
            .environmentObject(DeadZoneStore.shared)
        )
        host.modalPresentationStyle = .formSheet
        host.preferredContentSize = CGSize(width: 520, height: 480)
        top.present(host, animated: true)
    }
}

/// The shield's settings in a sheet: on/off, whether zones are drawn, the zone editor, and the
/// blocked-touch counter. With nothing masked yet it explains the feature and offers to set it up.
struct ShieldSettingsView: View {
    @EnvironmentObject private var store: DeadZoneStore
    let onEditZones: () -> Void
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                if store.shapes.isEmpty {
                    Section {
                        Text("If a crack or damaged area registers touches you didn't make, mask it off and NoteGuard ignores touches that start there. The rest of the screen works as normal.")
                            .foregroundStyle(.secondary)
                        Button("Mask Off Part of the Screen…", systemImage: "square.dashed", action: onEditZones)
                    }
                } else {
                    Section {
                        Toggle("Shield On", isOn: $store.isEnabled)
                        Toggle("Show Zones & Blocked Touches", isOn: $store.showsZones)
                    } footer: {
                        Text(store.isEnabled
                             ? "Touches that start inside a masked area are ignored."
                             : "The shield is off: every part of the screen takes touches.")
                    }
                    Section {
                        Button("Edit Dead Zones…", systemImage: "square.dashed", action: onEditZones)
                    }
                    Section {
                        LabeledContent("Blocked Touches", value: "\(store.blockedCount)")
                            .monospacedDigit()
                        Button("Reset Counter", systemImage: "arrow.counterclockwise") { store.resetBlockedCount() }
                            .disabled(store.blockedCount == 0)
                    }
                }
            }
            .navigationTitle("Touch Shield")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
        }
    }
}

/// The shield status + settings menu for SwiftUI toolbars. For people who haven't masked anything
/// it's a plain, quiet icon whose menu only offers to set masking up.
struct ShieldMenu: View {
    @ObservedObject var store: DeadZoneStore
    let onEditZones: () -> Void

    var body: some View {
        Menu {
            if store.shapes.isEmpty {
                Button("Mask Off Part of the Screen…", systemImage: "square.dashed", action: onEditZones)
            } else {
                Toggle("Shield on", isOn: $store.isEnabled)
                Toggle("Show zones & blocked touches", isOn: $store.showsZones)
                Button("Edit dead zones…", systemImage: "square.dashed", action: onEditZones)
                Button("Reset blocked counter", systemImage: "arrow.counterclockwise") { store.resetBlockedCount() }
            }
        } label: {
            if store.shapes.isEmpty {
                Image(systemName: "shield")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: store.isEnabled ? "checkmark.shield.fill" : "shield.slash")
                        .foregroundStyle(store.isEnabled ? Color.green : Color.secondary)
                    Text(store.isEnabled ? "\(store.blockedCount)" : "Off")
                        .monospacedDigit()
                }
            }
        }
        .accessibilityLabel(store.shapes.isEmpty ? "Mask off part of the screen" : "Dead-zone shield")
    }

}
