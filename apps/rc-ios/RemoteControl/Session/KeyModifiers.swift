import QuartzCore
import SwiftUI

/// Sticky Ctrl / Alt / Shift / Win shared by the key bar, the PC keyboard and screen taps.
/// See `ModifierLatch`; this sends its key events to the computer.
final class KeyModifiers: ObservableObject {
    @Published private(set) var latch = ModifierLatch()
    weak var model: AppModel?
    /// Runs before a modifier goes down or up: sends a held-back trackpad tap first.
    var beforeChange: () -> Void = {}

    func state(_ scan: Int) -> ModifierState { latch.state(scan) }
    var anyActive: Bool { latch.anyActive }
    var shiftActive: Bool { latch.shiftActive }

    func toggle(_ scan: Int) {
        beforeChange()
        let events = latch.toggle(scan, nowMs: Int64(CACurrentMediaTime() * 1000))
        send(events)
    }

    /// Locks a modifier down at once (accessibility action), without the timed double tap.
    func lock(_ scan: Int) {
        guard latch.state(scan) != .locked else { return }
        beforeChange()
        send(latch.lock(scan))
    }

    /// After a key or click went out: armed modifiers come up, locked ones stay.
    func releaseArmed() {
        guard latch.anyActive else { return }
        send(latch.releaseArmed())
    }

    func releaseAll() {
        guard latch.anyActive else { return }
        send(latch.releaseAll())
    }

    /// The computer already released everything (`rc_release_all`): just clear the state.
    func forget() {
        guard latch.anyActive else { return }
        latch = ModifierLatch()
    }

    private func send(_ events: [ModifierLatch.KeyEvent]) {
        for e in events { model?.sendKey(e.scan, down: e.down) }
    }
}
