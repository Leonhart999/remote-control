import QuartzCore
import SwiftUI

/// Sticky Ctrl / Alt / Shift / Win shared by the key bar, the PC keyboard and screen taps.
/// See `ModifierLatch`; this sends its key events to the computer.
final class KeyModifiers: ObservableObject {
    @Published private(set) var latch = ModifierLatch()
    weak var model: AppModel?

    func state(_ scan: Int) -> ModifierState { latch.state(scan) }
    var anyActive: Bool { latch.anyActive }
    var shiftActive: Bool { latch.shiftActive }

    func toggle(_ scan: Int) {
        let events = latch.toggle(scan, nowMs: Int64(CACurrentMediaTime() * 1000))
        send(events)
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

    private func send(_ events: [ModifierLatch.KeyEvent]) {
        for e in events { model?.sendKey(e.scan, down: e.down) }
    }
}
