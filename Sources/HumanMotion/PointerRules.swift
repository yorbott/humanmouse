import Foundation

/// Decides from the movements of a real mouse whether the user is back: a few points within
/// half a second. Less than that can be a bumped desk or an optical mouse twitching by itself.
struct HandDetector {
    static let distance = 4.0
    static let window = 0.5

    private(set) var isBack = false
    private var total = 0.0
    private var since = -Double.infinity

    mutating func moved(by distance: Double, at time: Double) {
        if time - since > HandDetector.window {
            since = time
            total = 0
        }
        total += distance
        if total >= HandDetector.distance { isBack = true }
    }
}

/// Whether going from `a` (where the pointer was last put) to `b` is a visible step: at least
/// half a physical pixel. A real mouse reports nothing while it lies still; without this, the
/// tremor of a resting hand would be sent as more than a hundred movements a second.
func isVisibleStep(from a: Vec2, to b: Vec2, scale: Double) -> Bool {
    max(abs(b.x - a.x), abs(b.y - a.y)) * scale >= 0.5
}
