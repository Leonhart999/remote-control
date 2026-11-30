import Network
import SwiftUI
import UIKit

/// Devices list, the hub (desktop preview and window cards) and the fullscreen desktop, as on
/// Android (AppLayer in Models.kt).
enum AppLayer { case devices, hub, fullscreen }

enum TouchMode { case trackpad, direct }

enum SessionPhase { case idle, connecting, waitingConsent, connected, paused, disconnected, error }

struct LiveStats: Equatable {
    var fps = 0
    var kbps = 0
    var rttMs = 0
    var pathKind = ""

    var pathLabel: String {
        switch pathKind {
        case "direct": return "直连"
        case "relay": return "中转"
        case "public": return "等待直连"
        case "": return ""
        default: return pathKind
        }
    }
}

final class SessionTelemetry: ObservableObject {
    @Published var stats = LiveStats()
}

struct Feedback: Equatable {
    var ok: Bool
    var message: String
}

/// App state, the iOS counterpart of Android's RcViewModel. Used on the main queue only;
/// engine calls that may block go to a background queue.
final class AppModel: ObservableObject {
    @Published var layer: AppLayer = .devices
    @Published var localDeviceId = ""
    @Published var ownRelayCount = 0
    @Published var ownRelays: [OwnRelay] = []
    @Published var devices: [DeviceItem] = []
    @Published var activeDevice: DeviceItem?
    @Published var phase: SessionPhase = .idle
    @Published var sessionMessage = ""
    @Published var streamSize = CGSize(width: 1920, height: 1080)
    @Published var encoder = ""
    let telemetry = SessionTelemetry()
    @Published var monitors: [MonitorInfo] = []
    @Published var currentMonitor = 0
    @Published var windows: [RunningWindowItem] = []
    @Published var appIcons: [String: UIImage] = [:]
    @Published var windowThumbs: [UInt64: UIImage] = [:]
    @Published var activeWindow: RunningWindowItem?
    @Published var virtualDisplay = VirtualDisplayState()
    @Published var hintCode = 0
    @Published var hintMessage = ""
    @Published var toast: String?
    @Published var pasteFeedback: Feedback?
    @Published var pasteBusy = false
    @Published var hasFirstFrame = false
    @Published var touchMode: TouchMode = .trackpad
    @Published var cursor: CursorGlyph?
    @Published var cursorVisible = true
    @Published var cursorMetaKind = 0
    @Published var remoteEditable = false
    @Published var initError: String?
    @Published var customName = ""
    @Published var relayOnly = false
    @Published var showStatsHud = false
    @Published var quality = QualityPrefs()
    @Published var networkCheck: NetworkCheckPhase = .idle
    @Published var updatePhase: AppUpdatePhase = .idle
    /// Interface orientations the app allows right now (the ⟳ button locks one).
    @Published private(set) var orientationLock: UIInterfaceOrientationMask = .all

    let modelName: String
    let bridge = RcBridge.shared

    /// The touch mode chosen for the physical desktop, and the one for a virtual display (which
    /// shows one window sized for this device, where direct touch fits better).
    private var physicalTouchMode: TouchMode = .trackpad
    private var virtualTouchMode: TouchMode = .direct
    /// Size of the remote screen view in pixels; the host sizes a virtual display from it.
    private var viewportPixels = CGSize(width: 2048, height: 1536)
    private var cursorGlyphs: [Int: CursorGlyph] = [:]
    private var cursorOrder: [Int] = []
    private var currentCursorId = 0
    private var started = false
    private var toastWork: DispatchWorkItem?
    private let io = DispatchQueue(label: "rc.io", qos: .userInitiated)
    /// The network check blocks for seconds; it must never hold up input on `io`.
    private let checkQueue = DispatchQueue(label: "rc.netcheck", qos: .userInitiated)
    private let defaults = UserDefaults.standard
    private let networkMonitor: NetworkMonitor
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var backgroundSince: Date?

    static let maxNameLength = 32
    /// The engine ends a session after this long in the background (BACKGROUND_LIMIT in engine.rs).
    static let backgroundLimit: TimeInterval = 180

    @MainActor
    init() {
        networkMonitor = NetworkMonitor()
        modelName = UIDevice.current.model // "iPad" / "iPhone"
        customName = defaults.string(forKey: "device_name") ?? ""
        relayOnly = defaults.bool(forKey: "relay_only")
        showStatsHud = defaults.bool(forKey: "show_stats_hud")
        if let raw = defaults.string(forKey: "touch_mode") {
            physicalTouchMode = raw == "direct" ? .direct : .trackpad
        }
        touchMode = physicalTouchMode
        quality = QualityPrefs(
            resPreset: defaults.integer(forKey: "quality_res"),
            fpsPreset: defaults.integer(forKey: "quality_fps"),
            mbpsPreset: defaults.integer(forKey: "quality_mbps")
        ).sanitized()
        bridge.model = self
        bridge.video.onFirstFrame = { [weak self] in self?.hasFirstFrame = true }
        bridge.video.onSizeChange = { [weak self] size in self?.streamSize = size }
        networkMonitor.onChange = { [weak self] in self?.networkChanged() }
    }

    var deviceName: String { customName.isEmpty ? modelName : customName }

    var incomingRememberRequest: DeviceItem? {
        layer == .hub ? devices.first(where: { $0.ask == "in" }) : nil
    }

    /// True while a session exists (dialing, waiting, live or paused).
    var inSession: Bool { layer != .devices }

    /// The default touch mode for new sessions on the physical desktop (Settings).
    var defaultTouchMode: TouchMode { physicalTouchMode }

    // MARK: - Lifecycle

    @MainActor
    func start() {
        if started {
            refreshLan()
            return
        }
        started = true
        networkMonitor.start()
        let dir = Self.filesDir()
        let name = deviceName
        io.async {
            if let err = self.bridge.start(filesDir: dir, deviceName: name) {
                DispatchQueue.main.async { self.initError = err }
                return
            }
            self.bridge.setLanTargets(LanTargets.csv())
            self.bridge.triggerScan()
        }
    }

    func refreshLan() {
        let lan = LanTargets.csv()
        io.async {
            self.bridge.setLanTargets(lan)
            self.bridge.triggerScan()
        }
    }

    @MainActor
    private func networkChanged() {
        // Empty too: the old Wi-Fi's addresses are no use on cellular.
        let lan = LanTargets.csv()
        io.async {
            self.bridge.setLanTargets(lan)
            self.bridge.networkChanged()
        }
    }

    /// The app left the screen. The host pauses the picture at once. iOS has no foreground
    /// service: the app gets about 30 s of background time to keep the connection, then it is
    /// suspended. Within 3 minutes the engine redials on return; after that the session ends.
    func didEnterBackground() {
        let live = inSession
        // Release everything before the background notice, in input order.
        if live { bridge.releaseAll() }
        onReleasedAll()
        io.async { self.bridge.onBackground() }
        guard live else { return }
        backgroundSince = Date()
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "rc.session") { [weak self] in
                self?.endBackgroundTask()
            }
        }
    }

    func didBecomeActive() {
        endBackgroundTask()
        let away = backgroundSince.map { Date().timeIntervalSince($0) } ?? 0
        backgroundSince = nil
        // The engine's timer may not have run while iOS had the app suspended.
        if inSession && away > Self.backgroundLimit {
            endSessionAfterBackground()
        }
        let lan = LanTargets.csv()
        io.async {
            self.bridge.setLanTargets(lan)
            self.bridge.onForeground()
        }
        if inSession { bridge.video.recover() }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func endSessionAfterBackground() {
        io.async { self.bridge.disconnect() }
        layer = .hub
        activeWindow = nil
        virtualDisplay = VirtualDisplayState()
        touchMode = physicalTouchMode
        phase = .disconnected
        sessionMessage = "切到后台超过 3 分钟，已自动断开连接"
        hasFirstFrame = false
    }

    private static func filesDir() -> String {
        let fm = FileManager.default
        let base = (try? fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? fm.temporaryDirectory
        let dir = base.appendingPathComponent("rc", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    // MARK: - Devices

    func pasteCode(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            pasteFeedback = Feedback(ok: false, message: "请先粘贴连接码或自建中转码")
            return
        }
        pasteBusy = true
        pasteFeedback = nil
        io.async {
            let res = self.bridge.pasteCode(text)
            DispatchQueue.main.async {
                self.pasteBusy = false
                let text = res?.message ?? "连接码解析失败，请检查后重试"
                self.pasteFeedback = Feedback(ok: res?.ok ?? false, message: Self.forThisDevice(text))
            }
        }
    }

    func setDeviceName(_ raw: String) {
        let cleaned = raw.replacingOccurrences(of: "[\\t\\r\\n]", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        let name = String(cleaned.prefix(Self.maxNameLength))
        let custom = name == modelName ? "" : name
        guard custom != customName else { return }
        customName = custom
        defaults.set(custom, forKey: "device_name")
        let shown = deviceName
        io.async { self.bridge.setDeviceName(shown) }
    }

    func remember(_ d: DeviceItem) { io.async { self.bridge.remember(d.id) } }
    func agreeRemember(_ d: DeviceItem) { io.async { self.bridge.agreeRemember(d.id) } }
    func refuseRemember(_ d: DeviceItem) { io.async { self.bridge.refuseRemember(d.id) } }
    func cancelRemember(_ d: DeviceItem) { io.async { self.bridge.cancelRemember(d.id) } }
    func forget(_ d: DeviceItem) { io.async { self.bridge.forget(d.id) } }
    func retry(_ d: DeviceItem) { io.async { self.bridge.retry(d.id) } }

    /// "" clears the primary relay: every connection takes the best one.
    func setPrimaryRelay(_ url: String) {
        io.async { self.bridge.setPrimaryRelay(url) }
    }

    // MARK: - Network check

    @MainActor
    func runNetworkCheck() {
        if case .running = networkCheck { return }
        networkCheck = .running
        let env = NetEnvCollector.collect(path: networkMonitor.lastPath, appVersion: Self.appVersion)
        let platform = NetEnvCollector.platformName
        checkQueue.async {
            let json = (try? JSONEncoder().encode(env)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let raw = self.bridge.diagnoseNetwork(netInfoJson: json, platform: platform)
            let report = try? JSONDecoder().decode(NetworkCheckReport.self, from: Data(raw.utf8))
            DispatchQueue.main.async {
                if let report {
                    self.networkCheck = .done(report)
                } else {
                    self.networkCheck = .failed("检测结果解析失败，请重试")
                }
            }
        }
    }

    func copyNetworkReport() {
        guard case .done(let report) = networkCheck, !report.plainText.isEmpty else { return }
        UIPasteboard.general.string = report.plainText
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    @MainActor
    func checkForUpdates() {
        guard updatePhase != .checking else { return }
        updatePhase = .checking
        let version = Self.appVersion
        Task { [weak self] in
            let phase = await UpdateChecker.check(currentVersion: version)
            self?.updatePhase = phase
        }
    }

    // MARK: - Session

    func connect(_ device: DeviceItem) {
        bridge.video.reset()
        layer = .hub
        activeDevice = device
        phase = .connecting
        sessionMessage = "正在连接 \(device.displayName)…"
        monitors = []
        currentMonitor = 0
        windows = []
        activeWindow = nil
        virtualDisplay = VirtualDisplayState()
        appIcons = [:]
        windowThumbs = [:]
        telemetry.stats = LiveStats()
        hintCode = 0
        hintMessage = ""
        hasFirstFrame = false
        touchMode = physicalTouchMode
        cursorGlyphs = [:]
        cursorOrder = []
        cursor = nil
        cursorVisible = true
        cursorMetaKind = 0
        remoteEditable = false
        UIApplication.shared.isIdleTimerDisabled = true
        let relay = relayOnly
        io.async {
            // Start at native resolution up to 4K: people zoom in to read desktop text, and the
            // host can still step down on slow links because fit_w / fit_h are set.
            if let err = self.bridge.connect(id: device.id, fitW: 3840, fitH: 2160, fps: 60, relayOnly: relay) {
                DispatchQueue.main.async {
                    self.phase = .error
                    self.sessionMessage = err
                }
            } else {
                // Before the handshake goes out: the hub preview starts at its low preset.
                DispatchQueue.main.async { self.syncHostQuality() }
            }
        }
    }

    func reconnect() {
        if let d = activeDevice { connect(d) }
    }

    /// Ends the session and goes back to the devices list.
    func disconnect() {
        bridge.video.reset()
        io.async {
            self.bridge.releaseAll()
            self.bridge.disconnect()
        }
        layer = .devices
        activeDevice = nil
        phase = .idle
        sessionMessage = ""
        monitors = []
        windows = []
        activeWindow = nil
        virtualDisplay = VirtualDisplayState()
        appIcons = [:]
        windowThumbs = [:]
        hasFirstFrame = false
        touchMode = physicalTouchMode
        cursor = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Hub -> fullscreen on the whole desktop.
    func enterFullscreen() {
        guard layer == .hub else { return }
        if activeWindow != nil || virtualDisplay.active {
            io.async { self.bridge.focusWindow(0, viewWidth: 0, viewHeight: 0) }
        }
        layer = .fullscreen
        activeWindow = nil
        touchMode = physicalTouchMode
        syncHostQuality()
    }

    /// Fullscreen -> hub; a focused window or virtual display goes back to the normal desktop.
    func returnToHub() {
        guard layer == .fullscreen else { return }
        let restore = activeWindow != nil || virtualDisplay.active
        bridge.releaseAll()
        onReleasedAll()
        if restore {
            io.async { self.bridge.focusWindow(0, viewWidth: 0, viewHeight: 0) }
        }
        layer = .hub
        activeWindow = nil
        virtualDisplay = VirtualDisplayState()
        touchMode = physicalTouchMode
        syncHostQuality()
    }

    /// First tap brings the window to the front for the hub preview; tapping the selected card
    /// again enters fullscreen.
    func focusWindow(_ window: RunningWindowItem) {
        let alreadyPreviewing = layer == .hub && activeWindow?.hwnd == window.hwnd
        let vw = Int(viewportPixels.width)
        let vh = Int(viewportPixels.height)
        io.async { self.bridge.focusWindow(window.hwnd, viewWidth: vw, viewHeight: vh) }
        if monitors.indices.contains(window.monitor) {
            if window.monitor != currentMonitor { awaitNewPicture() }
            currentMonitor = window.monitor
        }
        activeWindow = window
        touchMode = physicalTouchMode
        if alreadyPreviewing && phase == .connected {
            layer = .fullscreen
        }
        syncHostQuality()
    }

    func selectMonitor(_ index: Int) {
        if index != currentMonitor { awaitNewPicture() }
        currentMonitor = index
        activeWindow = nil
        io.async { self.bridge.selectMonitor(index) }
    }

    /// The remote screen view's size in pixels (not while the soft keyboard squeezes it).
    func updateViewport(_ size: CGSize, scale: CGFloat) {
        guard size.width > 0, size.height > 0 else { return }
        viewportPixels = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    func setTouchMode(_ mode: TouchMode) {
        touchMode = mode
        if virtualDisplay.active {
            virtualTouchMode = mode
        } else {
            physicalTouchMode = mode
            defaults.set(mode == .direct ? "direct" : "trackpad", forKey: "touch_mode")
        }
    }

    /// Default for new sessions, from Settings.
    func setDefaultTouchMode(_ mode: TouchMode) {
        physicalTouchMode = mode
        defaults.set(mode == .direct ? "direct" : "trackpad", forKey: "touch_mode")
        if !inSession || !virtualDisplay.active { touchMode = mode }
    }

    func setRelayOnly(_ on: Bool) {
        guard on != relayOnly else { return }
        relayOnly = on
        defaults.set(on, forKey: "relay_only")
        io.async { self.bridge.setRelayOnly(on) }
    }

    func setShowStatsHud(_ on: Bool) {
        showStatsHud = on
        defaults.set(on, forKey: "show_stats_hud")
    }

    func setQuality(_ next: QualityPrefs) {
        let q = next.sanitized()
        guard q != quality else { return }
        quality = q
        defaults.set(q.resPreset, forKey: "quality_res")
        defaults.set(q.fpsPreset, forKey: "quality_fps")
        defaults.set(q.mbpsPreset, forKey: "quality_mbps")
        syncHostQuality()
    }

    /// The hub's small preview gets a fixed low preset, fullscreen the user's choice. Read on
    /// the main queue and sent in order on `io`, so quick hub / fullscreen toggles end on the latest.
    private func syncHostQuality() {
        let req = layer == .fullscreen ? quality.hostRequest : QualityPrefs.hubPreview
        io.async {
            self.bridge.setQuality(
                fitW: req.fitW,
                fitH: req.fitH,
                shortSide: req.shortSide,
                fps: req.fps,
                kbps: req.kbps,
                autoFps: req.autoFps
            )
        }
    }

    /// ⟳: lock the other orientation; the system rotates right away.
    func toggleOrientation(in scene: UIWindowScene?) {
        guard let scene else { return }
        let previous = OrientationLock.mask
        let requested: UIInterfaceOrientationMask = scene.interfaceOrientation.isLandscape ? .portrait : .landscape
        let controller = scene.keyWindow?.rootViewController
        orientationLock = requested
        OrientationLock.mask = requested
        controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: requested)) { [weak self, weak controller] _ in
            guard let self, self.orientationLock == requested else { return }
            self.orientationLock = previous
            OrientationLock.mask = previous
            controller?.setNeedsUpdateOfSupportedInterfaceOrientations()
            self.showToast("当前窗口无法切换方向")
        }
    }

    /// Back to any orientation (leaving the session).
    func unlockOrientation() {
        guard orientationLock != .all else { return }
        orientationLock = .all
        OrientationLock.mask = .all
        let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene
        scene?.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    }

    // MARK: - Input helpers
    //
    // Input goes to the engine right here on the main queue (each call only queues a message),
    // the same as the screen view's mouse and touch input. Keys and clicks therefore reach the
    // computer in the order they were made: a modifier release cannot land after the next click.

    func tapKey(_ scan: Int) {
        bridge.key(scan, down: true)
        bridge.key(scan, down: false)
    }

    func sendKey(_ scan: Int, down: Bool) {
        bridge.key(scan, down: down)
    }

    /// Presses `mods`, taps `scan`, then releases the mods in reverse order.
    func chord(_ mods: [Int], _ scan: Int) {
        for m in mods { bridge.key(m, down: true) }
        bridge.key(scan, down: true)
        bridge.key(scan, down: false)
        for m in mods.reversed() { bridge.key(m, down: false) }
    }

    func sendText(_ s: String) {
        guard !s.isEmpty else { return }
        bridge.text(s)
    }

    func releaseAllInput() {
        bridge.releaseAll()
        onReleasedAll()
    }

    /// Main queue: everything was released on the computer (background, leaving fullscreen);
    /// the key bar forgets its held modifiers so it shows what the computer has.
    var onReleasedAll: () -> Void = {}

    /// Main queue: the stream is switching to another monitor; gestures in progress end.
    var onPictureChange: () -> Void = {}

    /// Until the new monitor's first frame shows, the old picture is not what input lands on:
    /// clear it and wait (the connecting overlay covers the screen meanwhile).
    private func awaitNewPicture() {
        onPictureChange()
        bridge.video.reset()
        hasFirstFrame = false
    }

    func showToast(_ message: String) {
        guard !message.isEmpty else { return }
        toast = Self.forThisDevice(message)
        toastWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4, execute: work)
    }

    // MARK: - Engine callbacks (main queue)

    func onDevicesUpdated(_ json: String) {
        guard let payload = try? JSONDecoder().decode(DevicesPayload.self, from: Data(json.utf8)) else { return }
        localDeviceId = payload.deviceId
        ownRelayCount = payload.ownRelayCount
        ownRelays = payload.ownRelays
        devices = payload.devices
        if let cur = activeDevice, let fresh = payload.devices.first(where: { $0.id == cur.id }) {
            activeDevice = fresh
        }
    }

    func onSessionState(_ state: String, _ message: String) {
        let p: SessionPhase
        switch state {
        case "connecting": p = .connecting
        case "waiting_consent": p = .waitingConsent
        case "connected": p = .connected
        case "paused": p = .paused
        case "disconnected": p = .disconnected
        case "error": p = .error
        default: p = .idle
        }
        if p != .connected && phase == .connected {
            // The host lets go of every held key when the connection drops; a redial starts clean.
            onReleasedAll()
        }
        phase = p
        sessionMessage = Self.forThisDevice(message)
        if p == .connected {
            syncHostQuality()
        }
    }

    func onStreamInfo(width: Int, height: Int, encoder: String, fps: Int, maxKbps: Int) {
        self.encoder = encoder
        // Once video is live the decoder reports the real picture size; before that, use this.
        if !hasFirstFrame, width > 0, height > 0 {
            streamSize = CGSize(width: width, height: height)
        }
    }

    func onMonitors(_ json: String, current: Int) {
        guard let list = try? JSONDecoder().decode([MonitorInfo].self, from: Data(json.utf8)) else { return }
        monitors = list
        currentMonitor = min(max(current, 0), max(list.count - 1, 0))
    }

    func onWindows(_ json: String) {
        guard let list = try? JSONDecoder().decode([RunningWindowItem].self, from: Data(json.utf8)) else { return }
        let live = Set(list.map(\.hwnd))
        windows = list
        windowThumbs = windowThumbs.filter { live.contains($0.key) }
        if let cur = activeWindow {
            activeWindow = list.first { $0.hwnd == cur.hwnd }
        }
    }

    func onAppIcon(_ appKey: String, image: UIImage) {
        appIcons[appKey] = image
    }

    func onWindowThumb(_ hwnd: UInt64, image: UIImage) {
        windowThumbs[hwnd] = image
    }

    func onVirtualDisplay(active: Bool, width: Int, height: Int, dpiPercent: Int) {
        let wasActive = virtualDisplay.active
        virtualDisplay = VirtualDisplayState(active: active, width: width, height: height, dpiPercent: dpiPercent)
        if active && !wasActive {
            touchMode = virtualTouchMode
        } else if !active && wasActive {
            touchMode = physicalTouchMode
        }
    }

    func onStats(fps: Int, kbps: Int, rttMs: Int, pathKind: String) {
        telemetry.stats = LiveStats(fps: fps, kbps: kbps, rttMs: rttMs, pathKind: pathKind)
    }

    func onHint(code: Int, message: String) {
        hintCode = code
        hintMessage = Self.forThisDevice(message)
    }

    /// The shared engine says 手机 (it was written for Android phones); on an iPad say 设备.
    static func forThisDevice(_ text: String) -> String {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return text }
        return text.replacingOccurrences(of: "这台手机", with: "这台设备").replacingOccurrences(of: "手机", with: "设备")
    }

    func onCursorShape(id: Int, glyph: CursorGlyph) {
        if cursorGlyphs[id] == nil {
            cursorOrder.append(id)
            if cursorOrder.count > 64 {
                cursorGlyphs.removeValue(forKey: cursorOrder.removeFirst())
            }
        }
        cursorGlyphs[id] = glyph
        currentCursorId = id
        cursor = glyph
        cursorVisible = true
    }

    func onCursorUse(_ id: Int) {
        currentCursorId = id
        if let g = cursorGlyphs[id] { cursor = g }
        cursorVisible = true
    }

    func onCursorHidden() {
        cursorVisible = false
        cursorMetaKind = 0
    }

    func onRouteChanged(_ relayOnly: Bool) {
        if self.relayOnly != relayOnly {
            self.relayOnly = relayOnly
            defaults.set(relayOnly, forKey: "relay_only")
        }
    }
}

/// Orientations the app delegate reports; changed by the ⟳ button.
enum OrientationLock {
    static var mask: UIInterfaceOrientationMask = .all
}

/// Lets the ⟳ button lock an orientation.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        OrientationLock.mask
    }
}
