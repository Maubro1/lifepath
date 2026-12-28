import SwiftUI
import UIKit

/// Sideways dragging over a chart. Up and down still scrolls the page, and the swipe that goes back waits for this one.
struct SidewaysPan: UIGestureRecognizerRepresentable {
    enum Phase { case began, moved, ended }
    /// The finger's place, how far it went since the start, and its speed, in points.
    var action: (Phase, _ at: CGFloat, _ moved: CGFloat, _ speed: CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let v = (g as? UIPanGestureRecognizer)?.velocity(in: g.view) else { return false }
            return abs(v.x) > abs(v.y)
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other.view is UIScrollView)
        }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.maximumNumberOfTouches = 1
        g.delegate = context.coordinator
        return g
    }
    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let phase: Phase = g.state == .began ? .began : g.state == .changed ? .moved : .ended
        action(phase, context.converter.localLocation.x, g.translation(in: g.view).x, g.velocity(in: g.view).x)
    }
}
