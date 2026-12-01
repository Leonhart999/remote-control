import Foundation
import RcCore
import UIKit

/// Thin Swift wrapper over the Rust engine's C API. Callbacks arrive on engine threads; video
/// frames go straight to the video pipeline, everything else hops to the main actor.
final class RcBridge {
    static let shared = RcBridge()

    let video = VideoPipeline()
    typealias AudioPCMHandler = (UInt32, UInt8, UnsafeBufferPointer<Int16>) -> Void
    private let audioLock = NSLock()
    private var audioHandler: AudioPCMHandler?
    /// Set once by the app model; read from engine threads.
    weak var model: AppModel?

    private init() {
        video.requestKeyframe = { rc_request_keyframe() }
    }

    // MARK: - Calls into the engine

    /// Returns an error text, or nil on success.
    func start(filesDir: String, deviceName: String) -> String? {
        var cb = RcCallbacks()
        cb.ctx = Unmanaged.passUnretained(self).toOpaque()
        cb.on_devices_updated = { ctx, json in
            let s = RcBridge.str(json)
            RcBridge.main(ctx) { $0.onDevicesUpdated(s) }
        }
        cb.on_session_state = { ctx, state, message in
            let s = RcBridge.str(state), m = RcBridge.str(message)
            RcBridge.main(ctx) { $0.onSessionState(s, m) }
        }
        cb.on_stream_info = { ctx, w, h, encoder, fps, maxKbps in
            let e = RcBridge.str(encoder)
            RcBridge.main(ctx) { $0.onStreamInfo(width: Int(w), height: Int(h), encoder: e, fps: Int(fps), maxKbps: Int(maxKbps)) }
        }
        cb.on_monitors = { ctx, json, current in
            let s = RcBridge.str(json)
            RcBridge.main(ctx) { $0.onMonitors(s, current: Int(current)) }
        }
        cb.on_windows = { ctx, json in
            let s = RcBridge.str(json)
            RcBridge.main(ctx) { $0.onWindows(s) }
        }
        cb.on_app_icon = { ctx, key, png, len in
            // Decode off the main queue; icons and thumbnails arrive in bursts. UIImage(data:)
            // only parses the header, so force the pixel decode here.
            guard let png, len > 0, let image = RcBridge.decodedImage(Data(bytes: png, count: len)) else { return }
            let k = RcBridge.str(key)
            RcBridge.main(ctx) { $0.onAppIcon(k, image: image) }
        }
        cb.on_window_thumb = { ctx, hwnd, png, len in
            guard let png, len > 0, let image = RcBridge.decodedImage(Data(bytes: png, count: len)) else { return }
            RcBridge.main(ctx) { $0.onWindowThumb(hwnd, image: image) }
        }
        cb.on_stats = { ctx, fps, kbps, rtt, pathKind in
            let p = RcBridge.str(pathKind)
            RcBridge.main(ctx) { $0.onStats(fps: Int(fps), kbps: Int(kbps), rttMs: Int(rtt), pathKind: p) }
        }
        cb.on_hint = { ctx, code, message in
            let m = RcBridge.str(message)
            RcBridge.main(ctx) { $0.onHint(code: Int(code), message: m) }
        }
        cb.on_notice = { ctx, message in
            let m = RcBridge.str(message)
            RcBridge.main(ctx) { $0.showToast(m) }
        }
        cb.on_cursor_shape = { ctx, id, w, h, dw, dh, hx, hy, rgba, len in
            guard let glyph = CursorGlyph.make(
                width: Int(w),
                height: Int(h),
                displayWidth: Int(dw),
                displayHeight: Int(dh),
                hotX: Int(hx),
                hotY: Int(hy),
                rgba: rgba,
                len: len
            ) else { return }
            RcBridge.main(ctx) { $0.onCursorShape(id: Int(id), glyph: glyph) }
        }
        cb.on_cursor_use = { ctx, id in RcBridge.main(ctx) { $0.onCursorUse(Int(id)) } }
        cb.on_cursor_hidden = { ctx in RcBridge.main(ctx) { $0.onCursorHidden() } }
        // Unchanged values are not written: every @Published write redraws the session views.
        cb.on_cursor_meta = { ctx, kind in
            RcBridge.main(ctx) { m in if m.cursorMetaKind != Int(kind) { m.cursorMetaKind = Int(kind) } }
        }
        cb.on_text_focus = { ctx, editable in
            RcBridge.main(ctx) { m in if m.remoteEditable != editable { m.remoteEditable = editable } }
        }
        cb.on_virtual_display = { ctx, active, w, h, dpi in
            RcBridge.main(ctx) {
                $0.onVirtualDisplay(active: active, width: Int(w), height: Int(h), dpiPercent: Int(dpi))
            }
        }
        cb.on_route_changed = { ctx, relayOnly in RcBridge.main(ctx) { $0.onRouteChanged(relayOnly) } }
        cb.on_video_frame = { ctx, codec, key, w, h, _, data, len in
            guard let ctx, let data, len > 0 else { return }
            let bridge = Unmanaged<RcBridge>.fromOpaque(ctx).takeUnretainedValue()
            bridge.video.submit(hevc: codec == 1, key: key, width: Int(w), height: Int(h), data: Data(bytes: data, count: len))
        }
        cb.on_audio_pcm = { ctx, rate, channels, pcm, frames in
            guard let ctx, let pcm else { return }
            let bridge = Unmanaged<RcBridge>.fromOpaque(ctx).takeUnretainedValue()
            bridge.audioLock.lock()
            let handler = bridge.audioHandler
            bridge.audioLock.unlock()
            handler?(rate, channels, UnsafeBufferPointer(start: pcm, count: frames * Int(channels)))
        }
        let err = RcBridge.take(rc_init(filesDir, deviceName, cb))
        return err.isEmpty ? nil : err
    }

    func setLanTargets(_ csv: String) { rc_set_broadcasts(csv) }
    func setDeviceName(_ name: String) { rc_set_device_name(name) }
    func triggerScan() { rc_trigger_scan() }
    func setPrimaryRelay(_ url: String) { rc_set_primary_relay(url) }
    func removeOwnRelay(_ url: String) { rc_remove_own_relay(url) }
    func networkChanged() { rc_network_changed() }
    func onForeground() { rc_on_foreground() }
    func onBackground() { rc_on_background() }

    /// Blocks a few seconds; call it off the main queue and off the input queue.
    func diagnoseNetwork(netInfoJson: String, platform: String) -> String {
        RcBridge.take(rc_diagnose_network(netInfoJson, platform))
    }

    func pasteCode(_ text: String) -> PasteResponse? {
        let json = RcBridge.take(rc_paste_code(text))
        return try? JSONDecoder().decode(PasteResponse.self, from: Data(json.utf8))
    }

    /// Returns an error text, or nil on success.
    func connect(id: String, fitW: Int, fitH: Int, fps: Int, relayOnly: Bool) -> String? {
        let err = RcBridge.take(rc_connect(id, Int32(fitW), Int32(fitH), Int32(fps), relayOnly))
        return err.isEmpty ? nil : err
    }

    func setRelayOnly(_ on: Bool) { rc_set_relay_only(on) }
    func disconnect() { rc_disconnect() }
    func selectMonitor(_ index: Int) { rc_select_monitor(Int32(index)) }
    func setWatchWindows(_ mode: UInt8) { rc_set_watch_windows(mode) }
    func setAudioEnabled(_ enabled: Bool) { rc_set_audio_enabled(enabled) }

    /// Runs on the audio thread. Copy samples before returning if playback is asynchronous.
    func setAudioPCMHandler(_ handler: AudioPCMHandler?) {
        audioLock.lock()
        audioHandler = handler
        audioLock.unlock()
    }

    /// `hwnd` 0 goes back to the whole desktop. The view size (pixels) lets the host size a
    /// virtual display for the window.
    func focusWindow(_ hwnd: UInt64, viewWidth: Int, viewHeight: Int) {
        rc_focus_window(hwnd, Int32(viewWidth), Int32(viewHeight))
    }

    /// `phase` as the engine's touchpad message (0 begin … 5); deltas in tenths of a point.
    func touchpad(phase: Int, dx: Int, dy: Int, scaleMilli: Int) {
        rc_send_touchpad(Int32(phase), Int32(dx), Int32(dy), Int32(scaleMilli))
    }

    func setQuality(fitW: Int, fitH: Int, shortSide: Int, fps: Int, kbps: Int, autoFps: Bool) {
        rc_set_quality(Int32(fitW), Int32(fitH), Int32(shortSide), Int32(fps), Int32(kbps), false, autoFps)
    }

    /// Normalized 0…1 position on the streamed monitor.
    func mouseMove(_ nx: CGFloat, _ ny: CGFloat) {
        rc_send_mouse_move(RcBridge.u16(nx), RcBridge.u16(ny))
    }

    func mouseButton(_ button: Int, down: Bool) { rc_send_mouse_button(Int32(button), down) }

    func touch(id: Int, phase: Int, _ nx: CGFloat, _ ny: CGFloat) {
        rc_send_touch(Int32(id), Int32(phase), RcBridge.u16(nx), RcBridge.u16(ny))
    }

    /// `phase`: 1 down, 2 move, 3 up. `pressure` 0…1.
    func pen(phase: Int, _ nx: CGFloat, _ ny: CGFloat, pressure: CGFloat,
             tiltX: Int = 0, tiltY: Int = 0, flags: Int = 0) {
        let normalizedPressure = pressure.isFinite ? min(max(pressure, 0), 1) : 0
        let p = Int32((normalizedPressure * 1024).rounded())
        rc_send_pen(Int32(phase), RcBridge.u16(nx), RcBridge.u16(ny), p,
                    Int32(min(max(tiltX, -90), 90)), Int32(min(max(tiltY, -90), 90)), Int32(flags))
    }

    func wheel(_ delta: Int, horizontal: Bool) { rc_send_wheel(Int32(delta), horizontal) }
    func key(_ scan: Int, down: Bool) { rc_send_key(Int32(scan), down) }
    func text(_ s: String) { if !s.isEmpty { rc_send_text(s) } }
    func releaseAll() { rc_release_all() }

    func remember(_ id: String) { rc_remember_device(id) }
    func forget(_ id: String) { rc_forget_device(id) }
    func agreeRemember(_ id: String) { rc_agree_remember(id) }
    func refuseRemember(_ id: String) { rc_refuse_remember(id) }
    func cancelRemember(_ id: String) { rc_cancel_remember(id) }
    func retry(_ id: String) { rc_retry_device(id) }

    // MARK: - Helpers

    private static func u16(_ v: CGFloat) -> Int32 {
        Int32((min(max(v, 0), 1) * 65535).rounded())
    }

    fileprivate static func str(_ p: UnsafePointer<CChar>?) -> String {
        guard let p else { return "" }
        return String(cString: p)
    }

    /// Copies and frees a string returned by the engine.
    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> String {
        guard let p else { return "" }
        defer { rc_string_free(p) }
        return String(cString: p)
    }

    /// Runs `body` on the main queue, where the app model lives.
    fileprivate static func main(_ ctx: UnsafeMutableRawPointer?, _ body: @escaping (AppModel) -> Void) {
        guard let ctx else { return }
        let bridge = Unmanaged<RcBridge>.fromOpaque(ctx).takeUnretainedValue()
        DispatchQueue.main.async {
            if let m = bridge.model { body(m) }
        }
    }

    /// A PNG decoded to pixels now, on the calling thread (falls back to the lazy image).
    static func decodedImage(_ data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        return image.preparingForDisplay() ?? image
    }
}
