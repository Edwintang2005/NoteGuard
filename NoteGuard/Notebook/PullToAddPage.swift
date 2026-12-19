import UIKit

/// Scrolling on past the end of the last page and letting go adds a page after it, like pull to
/// refresh at the bottom. A hint at the bottom of the screen fills as you pull and says when
/// letting go will add the page.
final class PullToAddPage {
    /// How far past the end (in points on screen) the notebook must be pulled.
    static let threshold: CGFloat = 110

    /// Called when the user lets go far enough past the end.
    var onAdd: (() -> Void)?

    /// The hint; the owner adds it to its view and places it.
    let hint = PullHintView()

    private weak var scrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var isArmed = false
    private let haptics = UIImpactFeedbackGenerator(style: .medium)

    /// Follows the PDF view's scroll view. Safe to call again with the same one.
    func attach(to scrollView: UIScrollView?) {
        guard let scrollView, scrollView !== self.scrollView else { return }
        self.scrollView?.panGestureRecognizer.removeTarget(self, action: #selector(panned(_:)))
        self.scrollView = scrollView
        // A notebook shorter than the screen must still be able to pull.
        scrollView.alwaysBounceVertical = true
        scrollView.panGestureRecognizer.addTarget(self, action: #selector(panned(_:)))
        offsetObservation = scrollView.observe(\.contentOffset, options: []) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.update() }
        }
    }

    /// How far the content is pulled up past its end, in points on screen (0 if it isn't).
    static func overscroll(of scrollView: UIScrollView) -> CGFloat {
        let inset = scrollView.adjustedContentInset
        let end = max(scrollView.contentSize.height + inset.bottom - scrollView.bounds.height, -inset.top)
        return max(0, scrollView.contentOffset.y - end)
    }

    private func update() {
        guard let scrollView else { return }
        let pulling = scrollView.isTracking && scrollView.panGestureRecognizer.state != .possible
        let progress = pulling ? min(Self.overscroll(of: scrollView) / Self.threshold, 1) : 0
        hint.progress = progress
        let armed = progress >= 1
        if armed != isArmed {
            isArmed = armed
            hint.isArmed = armed
            if armed { haptics.impactOccurred() } else { haptics.prepare() }
        }
    }

    @objc private func panned(_ pan: UIPanGestureRecognizer) {
        switch pan.state {
        case .began:
            haptics.prepare()
        case .ended:
            guard let scrollView, Self.overscroll(of: scrollView) >= Self.threshold else { break }
            isArmed = false
            hint.isArmed = false
            hint.progress = 0
            // After the scroll view has started settling back, so jumping to the page wins.
            DispatchQueue.main.async { [weak self] in self?.onAdd?() }
        default:
            break
        }
        update()
    }
}

/// "Pull to add a page" / "Release to add a page", shown at the bottom while pulling.
final class PullHintView: UIView {
    private let icon = UIImageView(image: UIImage(systemName: "plus.circle"))
    private let label = UILabel()

    var progress: CGFloat = 0 {
        didSet {
            alpha = progress
            isHidden = progress == 0
            transform = CGAffineTransform(translationX: 0, y: (1 - progress) * 16)
        }
    }

    var isArmed = false {
        didSet {
            guard isArmed != oldValue else { return }
            label.text = isArmed ? "Release to add a page" : "Pull to add a page"
            icon.image = UIImage(systemName: isArmed ? "plus.circle.fill" : "plus.circle")
            icon.tintColor = isArmed ? .tintColor : .secondaryLabel
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        alpha = 0
        isUserInteractionEnabled = false

        let blur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        blur.layer.cornerRadius = 18
        blur.layer.cornerCurve = .continuous
        blur.clipsToBounds = true
        blur.translatesAutoresizingMaskIntoConstraints = false
        addSubview(blur)

        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
        label.text = "Pull to add a page"
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        let row = UIStackView(arrangedSubviews: [icon, label])
        row.spacing = 8
        row.alignment = .center
        row.translatesAutoresizingMaskIntoConstraints = false
        blur.contentView.addSubview(row)

        NSLayoutConstraint.activate([
            blur.topAnchor.constraint(equalTo: topAnchor),
            blur.bottomAnchor.constraint(equalTo: bottomAnchor),
            blur.leadingAnchor.constraint(equalTo: leadingAnchor),
            blur.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: blur.contentView.topAnchor, constant: 8),
            row.bottomAnchor.constraint(equalTo: blur.contentView.bottomAnchor, constant: -8),
            row.leadingAnchor.constraint(equalTo: blur.contentView.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(equalTo: blur.contentView.trailingAnchor, constant: -16),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
