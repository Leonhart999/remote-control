import Foundation

enum ModifierState: Equatable {
    case off
    /// Held down for the next key only.
    case armed
    /// Held down until tapped again.
    case locked
}

/// Sticky Ctrl / Alt / Shift / Win on the key bar, as on Android (FullscreenScreen.kt
/// toggleStickyModifier): one tap presses the modifier on the computer and arms it, the next key
/// releases it; a second tap within 380 ms locks it down until it is tapped again.
/// Methods return the key events to send, in order (`down` false = release).
struct ModifierLatch {
    struct KeyEvent: Equatable {
        var scan: Int
        var down: Bool
    }

    static let lockWindowMs: Int64 = 380

    private(set) var states: [Int: ModifierState] = [:]
    private var lastTapMs: [Int: Int64] = [:]

    func state(_ scan: Int) -> ModifierState { states[scan] ?? .off }

    var anyActive: Bool { states.values.contains { $0 != .off } }

    var shiftActive: Bool { state(Scan.shift) != .off }

    /// Scan codes of the modifiers held now, in a stable order.
    var activeScans: [Int] {
        states.filter { $0.value != .off }.map(\.key).sorted()
    }

    /// A shortcut such as 复制 (Ctrl+C) presses its own modifier only when that modifier is not
    /// already held; otherwise the shortcut's release would lift a held Ctrl under the latch.
    func shortcutNeedsModifier(_ scan: Int) -> Bool { state(scan) == .off }

    /// What was just typed into the draft: the new text minus the old one when the old text is
    /// its prefix, else nil (an edit in the middle, a deletion, a paste that replaced text).
    static func appended(old: String, new: String) -> String? {
        guard new.count > old.count, new.hasPrefix(old) else { return nil }
        return String(new.dropFirst(old.count))
    }

    mutating func toggle(_ scan: Int, nowMs: Int64) -> [KeyEvent] {
        let prev = state(scan)
        let prevTap = lastTapMs[scan] ?? 0
        lastTapMs[scan] = nowMs
        switch prev {
        case .off:
            states[scan] = .armed
            return [KeyEvent(scan: scan, down: true)]
        case .armed:
            if nowMs - prevTap <= Self.lockWindowMs {
                states[scan] = .locked
                return []
            }
            states[scan] = .off
            return [KeyEvent(scan: scan, down: false)]
        case .locked:
            states[scan] = .off
            return [KeyEvent(scan: scan, down: false)]
        }
    }

    /// Locks a modifier down in one step (the accessibility action 锁定, where a double tap
    /// within `lockWindowMs` is not possible). Presses it first when it was up.
    mutating func lock(_ scan: Int) -> [KeyEvent] {
        let prev = state(scan)
        states[scan] = .locked
        lastTapMs[scan] = nil
        return prev == .off ? [KeyEvent(scan: scan, down: true)] : []
    }

    /// After a key went out: armed modifiers come up, locked ones stay down.
    mutating func releaseArmed() -> [KeyEvent] {
        let armed = states.filter { $0.value == .armed }.map(\.key).sorted()
        for scan in armed { states[scan] = .off }
        return armed.map { KeyEvent(scan: $0, down: false) }
    }

    /// Everything comes up (key bar closed, session left).
    mutating func releaseAll() -> [KeyEvent] {
        let held = activeScans
        for scan in held { states[scan] = .off }
        return held.map { KeyEvent(scan: $0, down: false) }
    }
}
