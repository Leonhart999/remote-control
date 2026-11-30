import SwiftUI
import UIKit

/// Lets SwiftUI controls reach the UIKit screen view (zoom reset, wheels, keyboard focus).
@MainActor
final class ScreenController: ObservableObject {
    @Published var zoomed = false
    @Published var zoomScale: CGFloat = 1
    weak var view: RemoteScreenView?

    func resetZoom() { view?.resetZoom() }
    /// Before wheel steps: in direct mode the host cursor goes to the last tapped spot so
    /// Windows scrolls the pane under the finger, not wherever the mouse was.
    func prepareWheel() { view?.prepareWheel() }
    /// Pan wheel: `nx`, `ny` in -1…1 (stick deflection), `dt` seconds since the last step.
    func panStep(nx: CGFloat, ny: CGFloat, dt: CGFloat) { view?.panByWheel(nx: nx, ny: ny, dt: dt) }
    /// Pan wheel let go.
    func panEnded() { view?.panWheelEnded() }
    /// Sends a trackpad tap that is still waiting for a possible double tap.
    func flushPendingTap() { view?.flushPendingTap() }
    /// The picture is about to change (another monitor): drop any gesture in progress.
    func cancelInput() { view?.cancelInput() }
    /// Gives the hardware keyboard back to the remote screen.
    func focusScreen() { _ = view?.becomeFirstResponder() }
}

/// The remote desktop: video, host cursor, and all touch / pencil / trackpad / keyboard input.
/// Finger gestures run through the state machines shared with Android (TouchGestureLogic):
///
/// Trackpad mode: 1-finger move = pointer with acceleration (no glide), tap = left click,
/// double tap = double click, tap then press and drag = left drag, hold 0.35 s and lift = right
/// click, 2-finger tap = right click, 2-finger parallel drag = scroll, pinch = local zoom,
/// 3-finger tap = key bar.
///
/// Direct mode: tap = left click at the finger, drag = left drag (auto-pans at the edges),
/// hold and lift / 2-finger tap = right click, 2-finger parallel drag = scroll, pinch = zoom,
/// 3-finger tap = key bar. On a virtual display direct mode passes up to 10 fingers through
/// as Windows touch input.
final class RemoteScreenView: UIView {
    // Inputs from SwiftUI.
    var streamSize = CGSize(width: 1920, height: 1080) { didSet { if streamSize != oldValue { relayout() } } }
    var monitorSize: CGSize?
    var touchMode: TouchMode = .trackpad { didSet { if touchMode != oldValue { relayout() } } }
    var virtualDisplayActive = false
    var cursorGlyph: CursorGlyph? { didSet { updateCursor() } }
    var cursorVisible = true { didSet { if cursorVisible != oldValue { updateCursor() } } }
    var cursorMetaKind = 0
    var toggleKeyboardHandler: () -> Void = {}
    /// After a gesture's click went out: armed key bar modifiers come up.
    var releaseModifiersHandler: () -> Void = {}
    /// True for a modifier scan code the key bar holds down on the computer.
    var latchedModifier: (Int) -> Bool = { _ in false }
    /// Restarts the toolbar's idle timer.
    var onScreenInteraction: () -> Void = {}
    /// Shows a brief toast when Apple Pencil double-tap toggles eraser mode.
    var onToast: (String) -> Void = { _ in }
    /// Top area covered by the open key bar (points), for IME lift calculation.
    var topCoveredInset: CGFloat = 0 { didSet { if topCoveredInset != oldValue { setNeedsLayout() } } }
    /// Keyboard frame in the screen's coordinate space.
    var keyboardFrame: CGRect? { didSet { if keyboardFrame != oldValue { setNeedsLayout() } } }
    var isActive = false
    weak var controller: ScreenController?

    private let bridge = RcBridge.shared
    private let video: VideoPipeline
    private weak var model: AppModel?
    private let cursorLayer = CALayer()

    // Local view of the picture.
    private var zoom: CGFloat = 1
    private var pan = CGPoint.zero
    /// The exact pan used by the video frame, including IME lift.
    private var drawPan = CGPoint.zero
    private var cursorNorm = CGPoint(x: 0.5, y: 0.5)
    private var lastTapNorm = CGPoint(x: 0.5, y: 0.5)
    private var pendingDirectFocus: CGPoint?
    private var pencilEraserMode = false
    private var pencilStrokeFlags = 0
    private var lastPenNorm = CGPoint(x: 0.5, y: 0.5)

    // Tuning in points (Android uses the same numbers in dp).
    private let touchSlop: CGFloat = 8
    private let dragMicroSlop: CGFloat = 6
    private let pinchSlop: CGFloat = 18
    private let doubleTapMaxDist: CGFloat = 44
    private let autoPanMargin: CGFloat = 28

    private enum Route { case none, trackpad, direct, native }

    private var active: [UITouch] = []
    private var route = Route.none
    private var lastMouseSentMs: Double = 0
    private var lastPanMouseMs: Double = 0
    private var longPressTimer: Timer?
    private var pendingTapTimer: Timer?
    private var edgeTimer: Timer?
    private var dragPos = CGPoint.zero
    /// A mouse button went down during the current gesture.
    private var pressedInGesture = false
    private lazy var trackpad = TrackpadGestureController(
        touchSlop: touchSlop,
        dragMicroSlopPx: dragMicroSlop,
        doubleTapMaxDistPx: doubleTapMaxDist,
        pinchSlopPx: pinchSlop,
        callbacks: self
    )
    private lazy var direct = DirectGestureController(touchSlop: touchSlop, pinchSlopPx: pinchSlop, callbacks: self)

    // Native touch passthrough on a virtual display: slot per finger (0…9).
    private var slots: [ObjectIdentifier: Int] = [:]
    private var slotNorm: [Int: CGPoint] = [:]
    private var nativeStart = CGPoint.zero
    private var nativeDownMs: Double = 0
    private var nativeMaxTravel: CGFloat = 0
    private var nativeMulti = false

    // Apple Pencil and iPad trackpad / mouse.
    private var penTouch: UITouch?
    private var pointerTouch: UITouch?
    private var pointerButton = 0
    private var scrollRemainder = CGPoint.zero

    private let lightHaptic = UIImpactFeedbackGenerator(style: .light)
    private let mediumHaptic = UIImpactFeedbackGenerator(style: .medium)
    private let selectionHaptic = UISelectionFeedbackGenerator()

    init(video: VideoPipeline, model: AppModel) {
        self.video = video
        self.model = model
        super.init(frame: .zero)
        backgroundColor = .black
        isMultipleTouchEnabled = true

        cursorLayer.magnificationFilter = .linear
        cursorLayer.isHidden = true
        cursorLayer.shadowColor = UIColor.black.cgColor
        cursorLayer.shadowOpacity = 0.25
        cursorLayer.shadowRadius = 1
        cursorLayer.shadowOffset = .zero
        layer.addSublayer(cursorLayer)

        NotificationCenter.default.addObserver(
            self, selector: #selector(appWillLeave), name: UIApplication.didEnterBackgroundNotification, object: nil
        )

        let hover = UIHoverGestureRecognizer(target: self, action: #selector(onHover(_:)))
        addGestureRecognizer(hover)
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(onScroll(_:)))
        scroll.allowedScrollTypesMask = .all
        scroll.maximumNumberOfTouches = 0 // trackpad / mouse wheel only, never fingers
        addGestureRecognizer(scroll)

        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Going to the background: a held-back tap must not click later, nothing stays pressed.
    @objc private func appWillLeave() {
        cancelGesture()
        trackpad.cancelPendingTap()
        pendingTapTimer?.invalidate()
        pendingTapTimer = nil
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        longPressTimer?.invalidate()
        pendingTapTimer?.invalidate()
        edgeTimer?.invalidate()
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        relayout()
    }

    private var container: CGSize { bounds.size }

    private var hasTypingOverlay: Bool { topCoveredInset > 0 || keyboardFrame != nil }

    private var bottomCoveredInset: CGFloat {
        guard let keyboardFrame, let window else { return 0 }
        let localFrame = window.screen.coordinateSpace.convert(keyboardFrame, to: self)
        return ImeLift.bottomOcclusion(keyboard: localFrame, bounds: bounds)
    }

    private func relayout() {
        pan = ViewMapping.clampPan(pan, scale: zoom, container: container, stream: streamSize)
        let focus = touchMode == .direct ? lastTapNorm : cursorNorm
        let lift = ImeLift.compute(
            focusNorm: focus,
            container: container,
            stream: streamSize,
            scale: zoom,
            pan: pan,
            topCovered: topCoveredInset,
            bottomCovered: bottomCoveredInset
        )
        drawPan = CGPoint(x: pan.x, y: pan.y + lift)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isActive, model?.layer == .fullscreen, video.isHost(self) {
            // The hub preview shares the video layer; take it back only while fullscreen is active.
            if video.displayLayer.superlayer !== layer {
                layer.insertSublayer(video.displayLayer, at: 0)
            }
            if let f = ViewMapping.videoFrame(container: container, stream: streamSize, scale: zoom, pan: drawPan) {
                video.displayLayer.frame = f
            }
            video.displayLayer.cornerRadius = 0
        }
        CATransaction.commit()
        updateCursor()
        let z = zoom > 1.02
        if controller?.zoomed != z { controller?.zoomed = z }
        let badgeScale = (zoom * 10).rounded() / 10
        if let ctrl = controller, ctrl.zoomScale != badgeScale {
            ctrl.zoomScale = badgeScale
        }
    }

    func resetZoom() {
        zoom = 1
        pan = .zero
        relayout()
    }

    func prepareWheel() {
        if touchMode == .direct { bridge.mouseMove(lastTapNorm.x, lastTapNorm.y) }
    }

    private func toStream(_ p: CGPoint) -> CGPoint? {
        ViewMapping.screenToStream(p, container: container, stream: streamSize, scale: zoom, pan: drawPan)
    }

    private func toScreen(_ n: CGPoint) -> CGPoint? {
        ViewMapping.streamToScreen(n, container: container, stream: streamSize, scale: zoom, pan: drawPan)
    }

    private func updateCursor() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard touchMode == .trackpad, cursorVisible, let g = cursorGlyph, let pos = toScreen(cursorNorm) else {
            cursorLayer.isHidden = true
            return
        }
        // The host draws the cursor at its display size (bigger than the bitmap on high-DPI
        // monitors); drawn at that size times view points per host pixel, it is as large as on the PC.
        var s = ViewMapping.hostToScreenScale(container: container, stream: streamSize, monitor: monitorSize, zoom: zoom)
        let longest = CGFloat(max(g.displayWidth, g.displayHeight)) * s
        if longest < 16 { s *= 16 / max(longest, 0.01) }
        let drawW = CGFloat(g.displayWidth) * s
        let drawH = CGFloat(g.displayHeight) * s
        let hotScaleX = drawW / CGFloat(max(g.width, 1))
        let hotScaleY = drawH / CGFloat(max(g.height, 1))
        cursorLayer.contents = g.image
        cursorLayer.frame = CGRect(
            x: pos.x - CGFloat(g.hotX) * hotScaleX,
            y: pos.y - CGFloat(g.hotY) * hotScaleY,
            width: drawW,
            height: drawH
        )
        cursorLayer.isHidden = false
    }

    /// White = left click, yellow = right click or long press reached (as on Android).
    private func ripple(at p: CGPoint, right: Bool) {
        let color = right ? UIColor.systemYellow : UIColor.white
        let ring = CAShapeLayer()
        ring.path = UIBezierPath(ovalIn: CGRect(x: -22, y: -22, width: 44, height: 44)).cgPath
        ring.position = p
        ring.fillColor = color.withAlphaComponent(0.18).cgColor
        ring.strokeColor = color.withAlphaComponent(0.9).cgColor
        ring.lineWidth = 2
        layer.addSublayer(ring)
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 0.45
        scale.toValue = 1
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.35
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.opacity = 0
        CATransaction.begin()
        CATransaction.setCompletionBlock { ring.removeFromSuperlayer() }
        ring.add(group, forKey: "ripple")
        CATransaction.commit()
    }

    // MARK: - Shared helpers

    private static func nowMs() -> Double { CACurrentMediaTime() * 1000 }

    private static func nowMsInt() -> Int64 { Int64(nowMs()) }

    private func points() -> [CGPoint] { active.map { $0.location(in: self) } }

    private func mouseMoveThrottled(_ n: CGPoint, force: Bool = false) {
        let now = Self.nowMs()
        if force || now - lastMouseSentMs >= 7 {
            bridge.mouseMove(n.x, n.y)
            lastMouseSentMs = now
        }
    }

    /// Moves the trackpad cursor by a finger delta with the acceleration curve.
    private func moveCursorBy(_ dx: CGFloat, _ dy: CGFloat, dtMs: CGFloat, force: Bool) {
        let sw = max(streamSize.width, 1)
        let sh = max(streamSize.height, 1)
        let fitted = ViewMapping.fittedSize(container: container, stream: streamSize) ?? container
        let effW = max(fitted.width * zoom, 1)
        let effH = max(fitted.height * zoom, 1)
        let speed = hypot(dx, dy) / max(dtMs, 1)
        let gain = TrackpadCurve.gain(speed: speed, overInteractive: cursorMetaKind != 0)
        // Same thumb travel moves the same number of host pixels on both axes.
        let hostPerPoint = min(sw / effW, sh / effH)
        let step = 1.15 * gain * hostPerPoint
        cursorNorm = CGPoint(
            x: ViewMapping.clamp01(cursorNorm.x + dx * step / sw),
            y: ViewMapping.clamp01(cursorNorm.y + dy * step / sh)
        )
        autoPanForCursor()
        mouseMoveThrottled(cursorNorm, force: force)
        if hasTypingOverlay {
            relayout()
        } else {
            updateCursor()
        }
    }

    /// Keeps the trackpad cursor inside the view while zoomed by sliding the picture.
    private func autoPanForCursor() {
        guard zoom > 1.02,
              let pos = ViewMapping.streamToScreen(cursorNorm, container: container, stream: streamSize,
                                                   scale: zoom, pan: pan) else { return }
        var next = pan
        if pos.x < autoPanMargin { next.x += autoPanMargin - pos.x }
        else if pos.x > container.width - autoPanMargin { next.x -= pos.x - (container.width - autoPanMargin) }
        if pos.y < autoPanMargin { next.y += autoPanMargin - pos.y }
        else if pos.y > container.height - autoPanMargin { next.y -= pos.y - (container.height - autoPanMargin) }
        if next != pan {
            pan = ViewMapping.clampPan(next, scale: zoom, container: container, stream: streamSize)
            relayout()
        }
    }

    private func applyPinchPan(centroid: CGPoint, prev: CGPoint?, span: CGFloat, prevSpan: CGFloat, recenterCursor: Bool) {
        let ratio = prevSpan > 1 ? min(max(span / prevSpan, 0.75), 1.35) : 1
        let newScale = min(max(zoom * ratio, 1), 6)
        let dx = prev.map { centroid.x - $0.x } ?? 0
        let dy = prev.map { centroid.y - $0.y } ?? 0
        let factor = zoom > 0 ? newScale / zoom : 1
        let cx = centroid.x - container.width * 0.5
        let cy = centroid.y - container.height * 0.5
        let raw = CGPoint(x: (pan.x - cx) * factor + cx + dx, y: (pan.y - cy) * factor + cy + dy)
        if newScale <= 1.02 {
            zoom = 1
            pan = .zero
            relayout()
            return
        }
        zoom = newScale
        pan = ViewMapping.clampPan(raw, scale: newScale, container: container, stream: streamSize)
        relayout()
        guard recenterCursor else { return }
        // A pinch that pushed the cursor off screen brings it back to the centre, so the next
        // trackpad touch does not snap the view back to the old corner.
        let cur = toScreen(cursorNorm)
        let onScreen = cur.map { bounds.contains($0) } ?? false
        if !onScreen, let c = toStream(CGPoint(x: container.width * 0.5, y: container.height * 0.5)) {
            cursorNorm = c
            bridge.mouseMove(c.x, c.y)
            if hasTypingOverlay { relayout() } else { updateCursor() }
        }
    }

    /// Direct-mode drag near an edge slides the zoomed picture that way. True when it moved.
    private func edgeAutoPan(_ pos: CGPoint) -> Bool {
        guard zoom > 1.02, container.width > 0, container.height > 0 else { return false }
        let margin: CGFloat = 48
        let maxStep: CGFloat = 14
        func step(_ v: CGFloat, _ size: CGFloat) -> CGFloat {
            if v < margin { return maxStep * (1 - max(v, 0) / margin) }
            if v > size - margin { return -maxStep * (1 - max(size - v, 0) / margin) }
            return 0
        }
        let d = CGPoint(x: step(pos.x, container.width), y: step(pos.y, container.height))
        guard d != .zero else { return false }
        let next = ViewMapping.clampPan(CGPoint(x: pan.x + d.x, y: pan.y + d.y), scale: zoom, container: container, stream: streamSize)
        guard next != pan else { return false }
        pan = next
        relayout()
        return true
    }

    private func mouseTo(_ p: CGPoint) {
        guard let n = toStream(p) else { return }
        // Apply a direct gesture's new typing focus after the gesture ends.
        pendingDirectFocus = n
        bridge.mouseMove(n.x, n.y)
    }

    // MARK: - Pan wheel (bottom left, while zoomed)

    /// Slides the zoomed picture. In trackpad mode the cursor keeps its spot on this screen, so
    /// it moves across the desktop by the same amount (Android's VirtualPanJoystick).
    func panByWheel(nx: CGFloat, ny: CGFloat, dt: CGFloat) {
        guard zoom > 1.02, container.width > 0, container.height > 0 else { return }
        let maxSpeed = max(container.width, container.height) * 0.92
        let dx = -nx * maxSpeed * dt
        let dy = -ny * maxSpeed * dt
        guard dx != 0 || dy != 0 else { return }
        let prev = pan
        pan = ViewMapping.clampPan(CGPoint(x: pan.x + dx, y: pan.y + dy), scale: zoom, container: container, stream: streamSize)
        let moved = CGPoint(x: pan.x - prev.x, y: pan.y - prev.y)
        if touchMode == .trackpad, let fitted = ViewMapping.fittedSize(container: container, stream: streamSize) {
            let effW = max(fitted.width * zoom, 1)
            let effH = max(fitted.height * zoom, 1)
            cursorNorm = CGPoint(
                x: ViewMapping.clamp01(cursorNorm.x - moved.x / effW),
                y: ViewMapping.clamp01(cursorNorm.y - moved.y / effH)
            )
            let now = Self.nowMs()
            if now - lastPanMouseMs >= 16 {
                bridge.mouseMove(cursorNorm.x, cursorNorm.y)
                lastPanMouseMs = now
            }
        }
        relayout()
    }

    func panWheelEnded() {
        // The last position that throttling may have skipped.
        if touchMode == .trackpad { bridge.mouseMove(cursorNorm.x, cursorNorm.y) }
    }

    // MARK: - UIKit touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onScreenInteraction()
        var added: [UITouch] = []
        for t in touches {
            switch t.type {
            case .pencil: penBegan(t)
            case .indirectPointer: pointerBegan(t, event: event)
            default:
                active.append(t)
                added.append(t)
            }
        }
        guard !added.isEmpty else { return }
        if route == .none {
            beginGesture()
            // Fingers that land together arrive in one call: the state machine must see them
            // all, or a two-finger tap reads as a one-finger tap.
            if active.count > 1 { update(changed: added) }
        } else {
            update(changed: added)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        onScreenInteraction()
        var moved: [UITouch] = []
        for t in touches {
            if t === penTouch { penMoved(t) }
            else if t === pointerTouch { pointerMoved(t) }
            else if active.contains(where: { $0 === t }) { moved.append(t) }
        }
        if !moved.isEmpty && route != .none { update(changed: moved) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        lifted(touches, cancelled: false)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        lifted(touches, cancelled: true)
    }

    private func lifted(_ touches: Set<UITouch>, cancelled: Bool) {
        onScreenInteraction()
        var gone: [UITouch] = []
        for t in touches {
            if t === penTouch { penEnded(t) }
            else if t === pointerTouch { pointerEnded() }
            else if let i = active.firstIndex(where: { $0 === t }) {
                active.remove(at: i)
                gone.append(t)
            }
        }
        guard !gone.isEmpty, route != .none else { return }
        if cancelled {
            // The system took the touches (a notification, a system gesture): nothing stays held.
            cancelGesture()
            return
        }
        if route == .native {
            nativeLifted(gone)
        } else {
            update(changed: gone)
        }
    }

    private func beginGesture() {
        guard let first = active.first else { return }
        let pos = first.location(in: self)
        let now = Self.nowMsInt()
        lightHaptic.prepare()
        mediumHaptic.prepare()
        if touchMode == .direct {
            trackpad.flushPendingTap()
            if virtualDisplayActive {
                route = .native
                nativeBegan(first)
                return
            }
            route = .direct
            direct.onFirstDown(pos: pos, nowMs: now)
            scheduleLongPress(direct.longPressRemainingMs(nowMs: now))
        } else {
            route = .trackpad
            trackpad.onFirstDown(pos: pos, nowMs: now)
            scheduleLongPress(trackpad.longPressRemainingMs(nowMs: now))
        }
    }

    /// Feeds the fingers still down to the state machine; ends the gesture when none are left.
    private func update(changed: [UITouch]) {
        let now = Self.nowMsInt()
        let pressed = points()
        switch route {
        case .trackpad:
            if trackpad.onPointerUpdate(pressed: pressed, nowMs: now) { endGesture() }
        case .direct:
            if direct.onPointerUpdate(pressed: pressed, nowMs: now) { endGesture() }
        case .native:
            nativeMoved(changed)
        case .none:
            break
        }
    }

    private func endGesture() {
        longPressTimer?.invalidate()
        longPressTimer = nil
        stopEdgeTimer()
        route = .none
        if let focus = pendingDirectFocus {
            pendingDirectFocus = nil
            lastTapNorm = focus
            if hasTypingOverlay { relayout() }
        }
        // A press that ended any way (also a drag turned into a pinch) was the click armed
        // modifiers were waiting for.
        if pressedInGesture {
            pressedInGesture = false
            releaseModifiersHandler()
        }
    }

    func flushPendingTap() {
        trackpad.flushPendingTap()
    }

    func cancelInput() {
        cancelGesture()
        trackpad.cancelPendingTap()
        finishPenStroke(at: lastPenNorm, tilt: (0, 0))
    }

    private func cancelGesture() {
        pendingDirectFocus = nil
        switch route {
        case .trackpad: trackpad.onGestureFinally()
        case .direct: direct.onGestureFinally()
        case .native: cancelNativeTouches()
        case .none: break
        }
        active.removeAll()
        endGesture()
    }

    private func scheduleLongPress(_ remainingMs: Int64?) {
        longPressTimer?.invalidate()
        longPressTimer = nil
        guard let ms = remainingMs else { return }
        // Timers use target / selector so their callbacks run as plain main-thread methods.
        longPressTimer = Timer.scheduledTimer(
            timeInterval: Double(ms) / 1000, target: self, selector: #selector(longPressFired), userInfo: nil, repeats: false
        )
    }

    @objc private func longPressFired() {
        longPressTimer = nil
        switch route {
        case .trackpad: trackpad.onLongPressTimeout()
        case .direct: direct.onLongPressTimeout()
        default: break
        }
    }

    @objc private func pendingTapFired(_ timer: Timer) {
        pendingTapTimer = nil
        guard let token = timer.userInfo as? Int64 else { return }
        trackpad.onPendingTapTimeout(token: token)
    }

    private func startEdgeTimer() {
        edgeTimer?.invalidate()
        edgeTimer = Timer.scheduledTimer(timeInterval: 0.016, target: self, selector: #selector(edgeTick), userInfo: nil, repeats: true)
    }

    private func stopEdgeTimer() {
        edgeTimer?.invalidate()
        edgeTimer = nil
    }

    @objc private func edgeTick() {
        if edgeAutoPan(dragPos) { mouseTo(dragPos) }
    }

    // MARK: - Native touch on a virtual display (up to 10 fingers as Windows touch input)

    private func allocSlot(_ t: UITouch) -> Int? {
        let key = ObjectIdentifier(t)
        if let s = slots[key] { return s }
        let used = Set(slots.values)
        guard let free = (0..<10).first(where: { !used.contains($0) }) else { return nil }
        slots[key] = free
        return free
    }

    private func nativeBegan(_ first: UITouch) {
        nativeStart = first.location(in: self)
        nativeDownMs = Self.nowMs()
        nativeMaxTravel = 0
        nativeMulti = false
        slots = [:]
        slotNorm = [:]
        nativeDown(first)
    }

    private func nativeDown(_ t: UITouch) {
        guard let slot = allocSlot(t), let n = toStream(t.location(in: self)) else { return }
        slotNorm[slot] = n
        bridge.touch(id: slot, phase: 0, n.x, n.y)
    }

    private func nativeMoved(_ changed: [UITouch]) {
        if active.count >= 2 {
            nativeMulti = true
        } else if !nativeMulti, let f = active.first {
            let p = f.location(in: self)
            nativeMaxTravel = max(nativeMaxTravel, hypot(p.x - nativeStart.x, p.y - nativeStart.y))
        }
        for t in changed {
            guard let slot = slots[ObjectIdentifier(t)] else {
                nativeDown(t)
                continue
            }
            // One finger still inside the touch slop holds where it went down, so the PC sees
            // a clean tap, not a tiny drag.
            if !nativeMulti && nativeMaxTravel <= touchSlop { continue }
            guard let n = toStream(t.location(in: self)) else { continue }
            if let prev = slotNorm[slot], abs(prev.x - n.x) < 1e-5, abs(prev.y - n.y) < 1e-5 { continue }
            slotNorm[slot] = n
            bridge.touch(id: slot, phase: 1, n.x, n.y)
        }
    }

    private func nativeLifted(_ gone: [UITouch]) {
        let stillTap = !nativeMulti && nativeMaxTravel <= touchSlop
        for t in gone {
            guard let slot = slots.removeValue(forKey: ObjectIdentifier(t)) else { continue }
            // A tap lifts where it went down: finger jitter must not turn it into a drag.
            var end = CGPoint(x: 0.5, y: 0.5)
            if stillTap, let held = slotNorm[slot] {
                end = held
            } else if let here = toStream(t.location(in: self)) {
                end = here
            } else if let last = slotNorm[slot] {
                end = last
            }
            bridge.touch(id: slot, phase: 2, end.x, end.y)
            slotNorm.removeValue(forKey: slot)
        }
        guard active.isEmpty else { return }
        if stillTap && Self.nowMs() - nativeDownMs <= 350, let n = toStream(nativeStart) {
            pendingDirectFocus = n
            releaseModifiersHandler()
        }
        cancelNativeTouches()
        endGesture()
    }

    private func cancelNativeTouches() {
        for (_, slot) in slots {
            let n = slotNorm[slot] ?? CGPoint(x: 0.5, y: 0.5)
            bridge.touch(id: slot, phase: 3, n.x, n.y)
        }
        slots = [:]
        slotNorm = [:]
    }

    // MARK: - Apple Pencil (pen input with pressure, tilt, and double-tap eraser toggle)

    private func penPressure(_ t: UITouch) -> CGFloat {
        t.maximumPossibleForce > 0 ? t.force / t.maximumPossibleForce : 0.5
    }

    private func penTilt(_ t: UITouch) -> (x: Int, y: Int) {
        PencilTilt.tiltDegrees(altitudeAngle: t.altitudeAngle, azimuthUnitVector: t.azimuthUnitVector(in: self))
    }

    private func penBegan(_ t: UITouch) {
        guard penTouch == nil, let n = toStream(t.location(in: self)) else { return }
        trackpad.flushPendingTap()
        penTouch = t
        lastPenNorm = n
        // Windows consumes the eraser flag on the whole contact, from down through up.
        pencilStrokeFlags = pencilEraserMode ? 2 : 0
        let tilt = penTilt(t)
        bridge.pen(phase: 1, n.x, n.y, pressure: penPressure(t), tiltX: tilt.x, tiltY: tilt.y, flags: pencilStrokeFlags)
    }

    private func penMoved(_ t: UITouch) {
        guard let n = toStream(t.location(in: self)) else { return }
        lastPenNorm = n
        let tilt = penTilt(t)
        bridge.pen(phase: 2, n.x, n.y, pressure: penPressure(t), tiltX: tilt.x, tiltY: tilt.y, flags: pencilStrokeFlags)
    }

    private func penEnded(_ t: UITouch) {
        finishPenStroke(at: toStream(t.location(in: self)) ?? lastPenNorm, tilt: penTilt(t))
    }

    private func finishPenStroke(at n: CGPoint, tilt: (x: Int, y: Int)) {
        guard penTouch != nil else { return }
        bridge.pen(phase: 3, n.x, n.y, pressure: 0, tiltX: tilt.x, tiltY: tilt.y, flags: pencilStrokeFlags)
        penTouch = nil
    }

    // MARK: - iPad trackpad / mouse (absolute pointer, real buttons, wheel)

    private func pointerAt(_ p: CGPoint) {
        guard let n = toStream(p) else { return }
        cursorNorm = n
        mouseMoveThrottled(n)
        updateCursor()
    }

    private func pointerBegan(_ t: UITouch, event: UIEvent?) {
        guard pointerTouch == nil else { return }
        trackpad.flushPendingTap()
        pointerTouch = t
        let p = t.location(in: self)
        if let n = toStream(p) {
            cursorNorm = n
            bridge.mouseMove(n.x, n.y)
            if touchMode == .direct { lastTapNorm = n }
        }
        pointerButton = event?.buttonMask.contains(.secondary) == true ? 1 : 0
        bridge.mouseButton(pointerButton, down: true)
        updateCursor()
    }

    private func pointerMoved(_ t: UITouch) {
        pointerAt(t.location(in: self))
    }

    private func pointerEnded() {
        mouseMoveThrottled(cursorNorm, force: true)
        bridge.mouseButton(pointerButton, down: false)
        pointerTouch = nil
        releaseModifiersHandler()
        if hasTypingOverlay { relayout() }
    }

    @objc private func onHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed:
            onScreenInteraction()
            pointerAt(g.location(in: self))
        default: break
        }
    }

    @objc private func onScroll(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            onScreenInteraction()
            scrollRemainder = .zero
            prepareWheel()
        case .changed:
            onScreenInteraction()
            let t = g.translation(in: self)
            g.setTranslation(.zero, in: self)
            // About 40 points of two-finger travel per wheel notch (120).
            scrollRemainder.x += t.x * 3
            scrollRemainder.y += t.y * 3
            let vy = Int(scrollRemainder.y)
            if vy != 0 {
                bridge.wheel(vy, horizontal: false)
                scrollRemainder.y -= CGFloat(vy)
            }
            let vx = Int(scrollRemainder.x)
            if vx != 0 {
                bridge.wheel(-vx, horizontal: true)
                scrollRemainder.x -= CGFloat(vx)
            }
        default:
            break
        }
    }

    // MARK: - Hardware keyboard

    override var canBecomeFirstResponder: Bool { true }

    /// Ctrl, Shift, Alt, Win on either side.
    private static let modifierScans: Set<Int> = [0x1D, 0xE01D, 0x2A, 0x36, 0x38, 0xE038, 0xE05B, 0xE05C]

    private static func scan(_ p: UIPress) -> Int {
        guard let k = p.key else { return 0 }
        return Scan.forHIDUsage(k.keyCode.rawValue)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            if isActive && model?.layer == .fullscreen {
                video.claimHost(self)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.window != nil, self.isActive, self.model?.layer == .fullscreen else { return }
                    _ = self.becomeFirstResponder()
                }
            }
            setNeedsLayout()
        } else {
            cancelInput()
            pendingTapTimer?.invalidate()
            pendingTapTimer = nil
        }
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var unhandled = Set<UIPress>()
        for p in presses {
            let s = Self.scan(p)
            if s != 0 {
                if !latchedModifier(s) { bridge.key(s, down: true) }
            } else {
                unhandled.insert(p)
            }
        }
        if !unhandled.isEmpty { super.pressesBegan(unhandled, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        keysUp(presses, event: event, cancelled: false)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        keysUp(presses, event: event, cancelled: true)
    }

    private func keysUp(_ presses: Set<UIPress>, event: UIPressesEvent?, cancelled: Bool) {
        var unhandled = Set<UIPress>()
        var keyUp = false
        for p in presses {
            let s = Self.scan(p)
            if s != 0 {
                if !latchedModifier(s) { bridge.key(s, down: false) }
                if !Self.modifierScans.contains(s) { keyUp = true }
            } else {
                unhandled.insert(p)
            }
        }
        // A hardware key is "the next key" for armed key bar modifiers too.
        if keyUp && !cancelled { releaseModifiersHandler() }
        if unhandled.isEmpty { return }
        if cancelled { super.pressesCancelled(unhandled, with: event) } else { super.pressesEnded(unhandled, with: event) }
    }
}

// MARK: - Gesture callbacks

extension RemoteScreenView: TrackpadCallbacks {
    func currentCursor() -> CGPoint { cursorNorm }

    func isVirtualDisplayActive() -> Bool { virtualDisplayActive }

    func sendMouseMove(nx: CGFloat, ny: CGFloat) {
        bridge.mouseMove(nx, ny)
        lastMouseSentMs = Self.nowMs()
    }

    func sendMouseButton(button: Int, down: Bool) {
        bridge.mouseButton(button, down: down)
        if down && route != .none { pressedInGesture = true }
    }

    func applyTrackpadDelta(dx: CGFloat, dy: CGFloat, dtMs: CGFloat, forceSend: Bool) {
        moveCursorBy(dx, dy, dtMs: dtMs, force: forceSend)
    }

    func sendTouchpad(phase: Int, dx: Int, dy: Int, scaleMilli: Int) {
        bridge.touchpad(phase: phase, dx: dx, dy: dy, scaleMilli: scaleMilli)
    }

    func sendWheel(delta: Int, horizontal: Bool) {
        bridge.wheel(delta, horizontal: horizontal)
    }

    func onTapDragArmedHaptic() { selectionHaptic.selectionChanged() }

    func onLongPressRightBuzz() { mediumHaptic.impactOccurred() }

    func onRightClickHaptic() { mediumHaptic.impactOccurred() }

    func onThreeFingerHaptic() { lightHaptic.impactOccurred() }

    func onRippleAtCursor(isRight: Bool) {
        if let p = toScreen(cursorNorm) { ripple(at: p, right: isRight) }
    }

    func schedulePendingTapFlush(token: Int64, delayMs: Int64) {
        pendingTapTimer?.invalidate()
        pendingTapTimer = Timer.scheduledTimer(
            timeInterval: Double(delayMs) / 1000,
            target: self,
            selector: #selector(pendingTapFired(_:)),
            userInfo: token,
            repeats: false
        )
    }

    func cancelPendingTapFlush() {
        pendingTapTimer?.invalidate()
        pendingTapTimer = nil
    }

    // Shared by both protocols.

    func onLocalPinchPan(centroid: CGPoint, prevCentroid: CGPoint?, span: CGFloat, prevSpan: CGFloat) {
        applyPinchPan(centroid: centroid, prev: prevCentroid, span: span, prevSpan: prevSpan, recenterCursor: route == .trackpad)
    }

    func onReleaseModifiers() { releaseModifiersHandler() }

    func onToggleKeyboard() { toggleKeyboardHandler() }
}

extension RemoteScreenView: DirectCallbacks {
    func onMouseTo(pos: CGPoint) { mouseTo(pos) }

    func onDragStarted(pos: CGPoint) {
        dragPos = pos
        startEdgeTimer()
    }

    func onDragMoved(pos: CGPoint) { dragPos = pos }

    func onDragEnded() {
        stopEdgeTimer()
        // A drag interrupted by a second finger ends without the usual release.
        releaseModifiersHandler()
    }

    func onHoldBuzz() { mediumHaptic.impactOccurred() }

    func onRipple(pos: CGPoint, isRight: Bool) { ripple(at: pos, right: isRight) }
}

extension RemoteScreenView: UIPencilInteractionDelegate {
    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        togglePencilEraser()
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        togglePencilEraser()
    }

    private func togglePencilEraser() {
        guard UIPencilInteraction.preferredTapAction != .ignore else { return }
        pencilEraserMode.toggle()
        selectionHaptic.selectionChanged()
        onScreenInteraction()
        onToast(pencilEraserMode ? "Apple Pencil：橡皮擦" : "Apple Pencil：画笔")
    }
}

/// SwiftUI host for [RemoteScreenView].
struct RemoteScreen: UIViewRepresentable {
    @ObservedObject var model: AppModel
    let controller: ScreenController
    let active: Bool
    let topCoveredInset: CGFloat
    let keyboardFrame: CGRect?
    let onToggleKeyboard: () -> Void
    let onReleaseModifiers: () -> Void
    let onScreenInteraction: () -> Void
    let latchedModifier: (Int) -> Bool

    func makeUIView(context: Context) -> RemoteScreenView {
        let v = RemoteScreenView(video: RcBridge.shared.video, model: model)
        v.controller = controller
        v.isActive = active
        controller.view = v
        if active && model.layer == .fullscreen {
            RcBridge.shared.video.claimHost(v)
        }
        return v
    }

    func updateUIView(_ v: RemoteScreenView, context: Context) {
        v.isActive = active
        if active && model.layer == .fullscreen {
            RcBridge.shared.video.claimHost(v)
        }
        v.toggleKeyboardHandler = onToggleKeyboard
        v.releaseModifiersHandler = onReleaseModifiers
        v.onScreenInteraction = onScreenInteraction
        v.onToast = { [weak model] msg in model?.showToast(msg) }
        v.latchedModifier = latchedModifier
        v.topCoveredInset = topCoveredInset
        v.keyboardFrame = keyboardFrame
        v.streamSize = model.streamSize
        if let m = model.monitors.first(where: { $0.index == model.currentMonitor }) {
            v.monitorSize = CGSize(width: m.width, height: m.height)
        } else {
            v.monitorSize = nil
        }
        v.cursorMetaKind = model.cursorMetaKind
        v.cursorVisible = model.cursorVisible
        v.touchMode = model.touchMode
        v.virtualDisplayActive = model.virtualDisplay.active
        if v.cursorGlyph?.image !== model.cursor?.image {
            v.cursorGlyph = model.cursor
        }
    }

    static func dismantleUIView(_ v: RemoteScreenView, coordinator: ()) {
        v.isActive = false
        v.cancelInput()
        RcBridge.shared.video.releaseHost(v)
    }
}
