import UIKit

/// A band along the bottom of a notebook where touches are ignored, so a hand resting on the
/// glass while writing with a passive stylus doesn't leave marks or scroll the page. Shown while
/// the pen is out and Palm Rest is on. Drag its handle to make it taller or shorter.
///
/// It works by being in the way: a touch that lands on it is delivered to it and goes no further,
/// while the stylus touching the page above it draws as usual.
final class PalmRestView: UIView, UIGestureRecognizerDelegate {
    /// The band's height as a fraction of the notebook's, remembered between launches.
    static var savedFraction: CGFloat {
        get {
            let value = UserDefaults.standard.double(forKey: fractionKey)
            return value > 0 ? clamp(CGFloat(value)) : 0.28
        }
        set { UserDefaults.standard.set(Double(clamp(newValue)), forKey: fractionKey) }
    }

    static var isOn: Bool {
        get { UserDefaults.standard.bool(forKey: onKey) }
        set { UserDefaults.standard.set(newValue, forKey: onKey) }
    }

    private static let fractionKey = "NoteGuard.palmRest.fraction"
    private static let onKey = "NoteGuard.palmRest.on"
    static let minFraction: CGFloat = 0.1
    static let maxFraction: CGFloat = 0.6
    static func clamp(_ value: CGFloat) -> CGFloat { min(max(value, minFraction), maxFraction) }

    /// Touches wider than this (in points) are a palm or the side of a hand, never a drag of the
    /// handle. A fingertip or passive stylus is well under it.
    static let palmRadius: CGFloat = 28

    /// Called with the new fraction while the handle is dragged.
    var onResize: ((CGFloat) -> Void)?
    /// The height the band is being sized against (the notebook's).
    var containerHeight: () -> CGFloat = { 0 }
    /// Touches to leave for what's underneath (the scroll bar), given a point in a view.
    var ignoresTouch: ((CGPoint, UIView) -> Bool)?

    private let handle = UIView()
    private let grip = UIView()
    private let border = CALayer()
    private let label = PaddedLabel()
    private var dragStartFraction: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.tintColor.withAlphaComponent(0.07)
        layer.addSublayer(border)

        label.text = "Palm rest"
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = .secondaryLabel
        // Readable over the page's own text.
        label.backgroundColor = .systemBackground.withAlphaComponent(0.85)
        label.layer.cornerRadius = 8
        label.layer.masksToBounds = true
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        // A generous strip along the top edge to grab, with a small grip drawn in its middle.
        handle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(handle)
        grip.backgroundColor = .tertiaryLabel
        grip.layer.cornerRadius = 3
        grip.translatesAutoresizingMaskIntoConstraints = false
        handle.addSubview(grip)

        NSLayoutConstraint.activate([
            handle.topAnchor.constraint(equalTo: topAnchor),
            handle.centerXAnchor.constraint(equalTo: centerXAnchor),
            handle.widthAnchor.constraint(equalToConstant: 160),
            handle.heightAnchor.constraint(equalToConstant: 36),
            grip.centerXAnchor.constraint(equalTo: handle.centerXAnchor),
            grip.centerYAnchor.constraint(equalTo: handle.centerYAnchor),
            grip.widthAnchor.constraint(equalToConstant: 48),
            grip.heightAnchor.constraint(equalToConstant: 6),
            label.topAnchor.constraint(equalTo: handle.bottomAnchor, constant: 2),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])

        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        drag.maximumNumberOfTouches = 1
        drag.delegate = self
        handle.addGestureRecognizer(drag)

        // The border is a layer colour, which doesn't follow Dark Mode by itself.
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: PalmRestView, _: UITraitCollection) in
            view.setNeedsLayout()
        }

        isAccessibilityElement = true
        accessibilityLabel = "Palm rest"
        accessibilityHint = "Touches here are ignored. Swipe up or down with one finger to make it taller or shorter."
        accessibilityTraits = .adjustable
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        border.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        border.backgroundColor = UIColor.tintColor.withAlphaComponent(0.35).cgColor
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if ignoresTouch?(point, self) == true { return nil }
        return super.hitTest(point, with: event)
    }

    // MARK: Resizing

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touch.majorRadius < Self.palmRadius
    }

    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
        let height = containerHeight()
        guard height > 0 else { return }
        switch gesture.state {
        case .began:
            dragStartFraction = bounds.height / height
        case .changed, .ended:
            // Dragging up makes the band taller.
            let fraction = Self.clamp(dragStartFraction - gesture.translation(in: superview).y / height)
            onResize?(fraction)
            if gesture.state == .ended { Self.savedFraction = fraction }
        default:
            break
        }
    }

    override func accessibilityIncrement() { step(by: 0.05) }
    override func accessibilityDecrement() { step(by: -0.05) }

    private func step(by delta: CGFloat) {
        let height = containerHeight()
        guard height > 0 else { return }
        let fraction = Self.clamp(bounds.height / height + delta)
        Self.savedFraction = fraction
        onResize?(fraction)
    }
}

/// A label with a little room around its text, for a pill-shaped background.
private final class PaddedLabel: UILabel {
    private let insets = UIEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)

    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: insets)) }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }
}
