import UIKit

/// Lets one finger drag the notebook's scroll bar while drawing or pointing, as in scroll mode.
///
/// The system scroll bar is held with a long press and then moved by the scroll view's own pan.
/// While drawing, both are out of reach: the ink canvas under the bar takes the touch, and the pan
/// needs two fingers. So whatever sits over the pages asks `contains` and leaves touches on the
/// bar alone, and for as long as the bar is held the pan accepts one finger.
final class ScrollBarGrab: NSObject {
    /// How far around the (very thin) bar a touch still counts as on it.
    private static let reach = CGSize(width: 16, height: 10)

    /// Fingers needed to scroll when the bar isn't being held.
    var fingersToScroll = 1 {
        didSet { updatePan() }
    }

    private weak var scrollView: UIScrollView?
    private var isHeld = false {
        didSet { updatePan() }
    }

    /// Follows the PDF view's scroll view. Safe to call again with the same one.
    func attach(to scrollView: UIScrollView?) {
        guard let scrollView, scrollView !== self.scrollView else { return }
        for press in Self.presses(of: self.scrollView) { press.removeTarget(self, action: #selector(pressed(_:))) }
        self.scrollView = scrollView
        for press in Self.presses(of: scrollView) { press.addTarget(self, action: #selector(pressed(_:))) }
        updatePan()
    }

    /// Whether `point` (in `view`) is on the scroll bar. Always false while the bar is faded out,
    /// so you can write right up to the edge of the page.
    func contains(_ point: CGPoint, in view: UIView) -> Bool {
        guard let scrollView, let bar = Self.visibleBar(of: scrollView) else { return false }
        return bar.frame.insetBy(dx: -Self.reach.width, dy: -Self.reach.height)
            .contains(scrollView.convert(point, from: view))
    }

    /// The vertical bar, if it's showing: the thin upright view the scroll view keeps at its edge.
    private static func visibleBar(of scrollView: UIScrollView) -> UIView? {
        scrollView.subviews.last { view in
            !view.isHidden && view.alpha > 0.01 && view.frame.width > 0 && view.frame.width <= 16
                && view.frame.height > view.frame.width && view.frame.minX > scrollView.bounds.midX
        }
    }

    /// The scroll view's own long presses, which are what hold its bars.
    private static func presses(of scrollView: UIScrollView?) -> [UIGestureRecognizer] {
        (scrollView?.gestureRecognizers ?? []).filter { $0 is UILongPressGestureRecognizer }
    }

    @objc private func pressed(_ press: UIGestureRecognizer) {
        switch press.state {
        case .began:
            isHeld = press.view.map { contains(press.location(in: $0), in: $0) } ?? false
        case .ended, .cancelled, .failed:
            isHeld = false
        default:
            break
        }
    }

    private func updatePan() {
        let fingers = isHeld ? 1 : fingersToScroll
        guard let pan = scrollView?.panGestureRecognizer, pan.minimumNumberOfTouches != fingers else { return }
        pan.minimumNumberOfTouches = fingers
    }
}
