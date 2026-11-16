import UIKit

/// The colours offered for recolouring selected ink and text boxes: the tool palette's swatches,
/// plus "Other…" for the system colour picker.
enum ColorChoices {
    static let named: [(name: String, color: UIColor)] = {
        let light = UITraitCollection(userInterfaceStyle: .light) // ink colours don't follow Dark Mode
        return [
            ("Black", UIColor.black),
            ("Blue", UIColor.systemBlue.resolvedColor(with: light)),
            ("Green", UIColor.systemGreen.resolvedColor(with: light)),
            ("Yellow", UIColor.systemYellow.resolvedColor(with: light)),
            ("Red", UIColor.systemRed.resolvedColor(with: light)),
        ]
    }()

    /// A "Colour" submenu: a swatch per colour (ticked when it's `current`) and "Other…".
    static func menu(title: String = "Colour", current: UIColor?,
                     pick: @escaping (UIColor) -> Void, other: @escaping () -> Void) -> UIMenu {
        var items: [UIMenuElement] = named.map { choice in
            UIAction(title: choice.name, image: swatch(choice.color),
                     state: current.map { $0.matches(choice.color) } == true ? .on : .off) { _ in pick(choice.color) }
        }
        items.append(UIAction(title: "Other…", image: UIImage(systemName: "paintpalette")) { _ in other() })
        return UIMenu(title: title, image: UIImage(systemName: "paintbrush"), children: items)
    }

    private static func swatch(_ color: UIColor) -> UIImage? {
        UIImage(systemName: "circle.fill")?.withTintColor(color, renderingMode: .alwaysOriginal)
    }
}

extension UIColor {
    /// Same red, green and blue (ignoring opacity), to within rounding.
    func matches(_ other: UIColor) -> Bool {
        var (r1, g1, b1, a1): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        var (r2, g2, b2, a2): (CGFloat, CGFloat, CGFloat, CGFloat) = (0, 0, 0, 0)
        guard getRed(&r1, green: &g1, blue: &b1, alpha: &a1), other.getRed(&r2, green: &g2, blue: &b2, alpha: &a2) else {
            return false
        }
        return abs(r1 - r2) < 0.01 && abs(g1 - g2) < 0.01 && abs(b1 - b2) < 0.01
    }
}

/// Shows the system colour picker and reports the colour chosen once it's dismissed.
final class ColorPickerSession: NSObject, UIColorPickerViewControllerDelegate {
    private let completion: (UIColor) -> Void
    private var chosen = false

    init(completion: @escaping (UIColor) -> Void) {
        self.completion = completion
    }

    func makePicker(initial: UIColor?) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false // opacity stays as it was (highlighters stay see-through)
        if let initial { picker.selectedColor = initial }
        picker.delegate = self
        return picker
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        chosen = true
    }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        if chosen { completion(viewController.selectedColor) }
    }
}
