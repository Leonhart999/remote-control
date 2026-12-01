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
    @Published var audioEnabled = false
    @Published var showStatsHud = false
    @Published var quality = QualityPrefs()
    @Published var networkCheck: NetworkCheckPhase = .idle
    @Published var updatePhase: AppUpdatePhase = .idle
    /// The user denied Local Network access: LAN discovery and same-network direct paths fail.
    @Published var localNetworkDenied = false
    /// Interface orientations the app allows right now (the ⟳ button locks one).
    @Published private(set) var orientationLock: UIInterfaceOrientationMask = .all

    let modelName: String
    let bridge = RcBridge.shared
    private let audioPlayer = AudioPlayer()

    /// The touch mode chosen for the physical desktop, and the one for a virtual display (which
    /// shows one window sized for this device, where direct touch fits better).
    private var physicalTouchMode: TouchMode = .trackpad
    private var virtualTouchMode: TouchMode = .direct
    /// Size of the remote screen view in pixels; the host sizes a virtual display from it.
    private var viewportPixels = CGSize(width: 2048, height: 1536)
    private var cursorGlyphs: [Int: CursorGlyph] = [:]
    /// Cursor ids, least recently used first. The host keeps 256 shapes by recent use and
    /// only sends an id for a shape it sent before, so the client must keep at least as many.
    private var cursorOrder: [Int] = []
    private static let cursorCacheSize = 256
    private var currentCursorId = 0
    /// Window cards keep the order they first appeared in. The host sends its list in Z order,
    /// so focusing a window would otherwise move its card to the front under the user's finger.
    private var windowOrder: [UInt64: Int] = [:]
    private var nextWindowRank = 0
    private var started = false
    private var toastWork: DispatchWorkItem?
    private let io = DispatchQueue(label: "rc.io", qos: .userInitiated)
    /// The network check blocks for seconds; it must never hold up input on `io`.
    private let checkQueue = DispatchQueue(label: "rc.netcheck", qos: .userInitiated)
    /// Pasting a code blocks for up to tens of seconds (claims, relay registration): never on `io`.
    private let pasteQueue = DispatchQueue(label: "rc.paste", qos: .userInitiated)
    /// Bumped by every paste and every new Add sheet: a late result from an older one is dropped.
    private var pasteSeq = 0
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
        audioEnabled = defaults.bool(forKey: "audio_enabled")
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
        bridge.setAudioPCMHandler { [weak self] rate, channels, samples in
            self?.audioPlayer.enqueue(sampleRate: rate, channels: channels, samples: samples)
        }
        bridge.video.onFirstFrame = { [weak self] in self?.hasFirstFrame = true }
        bridge.video.onSizeChange = { [weak self] size in self?.streamSize = size }
        bridge.video.onDecodeError = { [weak self] message in self?.showToast(message) }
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
            if self.audioEnabled {
                self.bridge.setAudioEnabled(true)
            }
        }
        checkLocalNetwork()
    }

    /// Probes Local Network access on a LAN address (nothing to probe off Wi-Fi / Ethernet).
    @MainActor
    func checkLocalNetwork() {
        guard let host = LanTargets.csv().split(separator: ",").first.map(String.init) else { return }
        LocalNetworkProbe.probe(host: host) { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .denied: self.localNetworkDenied = true
            case .allowed: self.localNetworkDenied = false
            case .unknown: break
            }
        }
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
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
        checkLocalNetwork()
    }

    /// The app left the screen. The host pauses the picture at once. iOS has no foreground
    /// service: the app gets about 30 s of background time to keep the connection, then it is
    /// suspended. Within 3 minutes the engine redials on return; after that the session ends.
    func didEnterBackground() {
        let live = inSession
        // Release everything before the background notice, in input order.
        if live {
            bridge.releaseAll()
            audioPlayer.stop()
        }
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

    @MainActor
    func didBecomeActive() {
        endBackgroundTask()
        // .active also follows a mere .inactive (Control Center, Notification Center), where
        // the host never paused the picture: only a real trip to the background needs recovery.
        let wasBackground = backgroundSince != nil
        // Wall-clock time on purpose: the monotonic clocks stop while the iPad sleeps.
        let away = backgroundSince.map { Date().timeIntervalSince($0) } ?? 0
        backgroundSince = nil
        // The engine's timer may not have run while iOS had the app suspended. A session that
        // already ended keeps its own message.
        if inSession && sessionIsAlive && away > Self.backgroundLimit {
            endSessionAfterBackground()
        }
        let lan = LanTargets.csv()
        io.async {
            self.bridge.setLanTargets(lan)
            self.bridge.onForeground()
        }
        if inSession && wasBackground {
            bridge.video.recover()
            if audioEnabled && sessionIsAlive { audioPlayer.start() }
        }
        // The user may be back from Settings with Local Network access changed.
        checkLocalNetwork()
    }

    /// Dialing, waiting for consent, live or paused: the engine still has the session.
    private var sessionIsAlive: Bool {
        switch phase {
        case .connecting, .waitingConsent, .connected, .paused: return true
        case .idle, .disconnected, .error: return false
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func endSessionAfterBackground() {
        audioPlayer.stop()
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
        var dir = base.appendingPathComponent("rc", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // The engine keeps this device's private identity key here (device.key). Like Android's
        // allowBackup="false", it must not travel to iCloud or computer backups: a restored copy
        // would be a second device with the same identity.
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir.path
    }

    // MARK: - Devices

    func pasteCode(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            pasteFeedback = Feedback(ok: false, message: "请先粘贴连接码或自建中转码")
            return
        }
        pasteSeq += 1
        let seq = pasteSeq
        pasteBusy = true
        pasteFeedback = nil
        pasteQueue.async {
            let res = self.bridge.pasteCode(text)
            DispatchQueue.main.async {
                // A newer paste or a reopened Add sheet owns the feedback now.
                guard seq == self.pasteSeq else { return }
                self.pasteBusy = false
                let text = res?.message ?? "连接码解析失败，请检查后重试"
                self.pasteFeedback = Feedback(ok: res?.ok ?? false, message: Self.forThisDevice(text))
            }
        }
    }

    /// A fresh Add sheet: forget the feedback and busy state of earlier pastes. An earlier paste
    /// still finishes in the engine; only its result is not shown here.
    func beginPasteSession() {
        pasteSeq += 1
        pasteBusy = false
        pasteFeedback = nil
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

    /// Removes a configured self-hosted relay by its URL.
    func removeOwnRelay(_ url: String) {
        io.async { self.bridge.removeOwnRelay(url) }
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
            let report = (try? JSONDecoder().decode(NetworkCheckReport.self, from: Data(raw.utf8)))
                .map(Self.adaptDoctorReport)
            DispatchQueue.main.async {
                if let report {
                    self.networkCheck = .done(report)
                } else {
                    self.networkCheck = .failed("检测结果解析失败，请重试")
                }
            }
        }
    }

    /// The check is shared with Android: say 设备 instead of 手机, and replace the per-app
    /// VPN bypass advice, which iOS proxy apps cannot do, with rules they do support.
    static func adaptDoctorText(_ text: String) -> String {
        let advice = "在代理 App 中为电脑地址和中转域名添加直连（DIRECT）规则，或暂时关闭 VPN 后重测"
        let androidAdvice = [
            "将本应用加入分应用白名单后重试",
            "将本应用加入代理分应用白名单后通常可恢复 IPv4 直连",
            "将本应用加入分应用白名单（绕过代理）",
            "将本应用加入代理分应用白名单",
            "将本应用加入分应用白名单",
        ]
        var out = text
        for phrase in androidAdvice {
            out = out.replacingOccurrences(of: phrase, with: advice)
        }
        return forThisDevice(out)
    }

    private static func adaptDoctorReport(_ report: NetworkCheckReport) -> NetworkCheckReport {
        var r = report
        r.summary = adaptDoctorText(r.summary)
        r.plainText = adaptDoctorText(r.plainText)
        r.checks = r.checks.map { item in
            var item = item
            item.title = adaptDoctorText(item.title)
            item.value = adaptDoctorText(item.value)
            item.detail = adaptDoctorText(item.detail)
            return item
        }
        return r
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

    /// `keepFullscreen`: a reconnect started from fullscreen stays there (the connecting card
    /// covers the screen until the picture is back) instead of dropping to the hub.
    func connect(_ device: DeviceItem, keepFullscreen: Bool = false) {
        bridge.video.reset()
        if !(keepFullscreen && layer == .fullscreen) { layer = .hub }
        activeDevice = device
        phase = .connecting
        sessionMessage = "正在连接 \(device.displayName)…"
        monitors = []
        currentMonitor = 0
        windows = []
        windowOrder = [:]
        nextWindowRank = 0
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
        let wantAudio = audioEnabled
        let watchMode: UInt8 = layer == .fullscreen ? 0 : 2
        if wantAudio { audioPlayer.start() } else { audioPlayer.stop() }
        io.async {
            self.bridge.setAudioEnabled(wantAudio)
            // Start at native resolution up to 4K: people zoom in to read desktop text, and the
            // host can still step down on slow links because fit_w / fit_h are set.
            if let err = self.bridge.connect(id: device.id, fitW: 3840, fitH: 2160, fps: 60, relayOnly: relay) {
                DispatchQueue.main.async {
                    self.audioPlayer.stop()
                    self.phase = .error
                    self.sessionMessage = err
                }
            } else {
                self.bridge.setWatchWindows(watchMode)
                // Before the handshake goes out: the hub preview starts at its low preset.
                DispatchQueue.main.async { self.syncHostQuality() }
            }
        }
    }

    func reconnect() {
        if let d = activeDevice { connect(d, keepFullscreen: true) }
    }

    /// Ends the session and goes back to the devices list.
    func disconnect() {
        bridge.video.reset()
        audioPlayer.stop()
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
        io.async { self.bridge.setWatchWindows(0) }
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
        io.async { self.bridge.setWatchWindows(2) }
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
            io.async { self.bridge.setWatchWindows(0) }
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

    func setAudioEnabled(_ on: Bool) {
        guard on != audioEnabled else { return }
        audioEnabled = on
        defaults.set(on, forKey: "audio_enabled")
        if on && inSession && sessionIsAlive {
            audioPlayer.start()
        } else {
            audioPlayer.stop()
        }
        io.async { self.bridge.setAudioEnabled(on) }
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
        // A resizable window (iPadOS 26 windowing, Stage Manager) follows the device and
        // ignores orientation requests: say so instead of locking nothing.
        if Self.isWindowed(scene) {
            showToast("窗口化显示时无法切换方向，请先将 App 全屏")
            return
        }
        let previous = OrientationLock.mask
        // Both portrait orientations on iPad, as Android's SENSOR_PORTRAIT; the iPhone build
        // does not support upside-down portrait.
        let portrait: UIInterfaceOrientationMask =
            UIDevice.current.userInterfaceIdiom == .pad ? [.portrait, .portraitUpsideDown] : .portrait
        let requested: UIInterfaceOrientationMask = scene.interfaceOrientation.isLandscape ? portrait : .landscape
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

    /// True when the scene does not fill its screen, so the window can be resized.
    static func isWindowed(_ scene: UIWindowScene) -> Bool {
        let window = scene.coordinateSpace.bounds.size
        let screen = scene.screen.bounds.size
        let fills = (abs(window.width - screen.width) < 1 && abs(window.height - screen.height) < 1)
            || (abs(window.width - screen.height) < 1 && abs(window.height - screen.width) < 1)
        return !fills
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

    /// The session view that installed `onReleasedAll` / `onPictureChange`. A view fading out
    /// after a quick fullscreen → hub → fullscreen must not clear the new view's hooks.
    private var inputHooksOwner: UUID?

    func installInputHooks(owner: UUID, releasedAll: @escaping () -> Void, pictureChange: @escaping () -> Void) {
        inputHooksOwner = owner
        onReleasedAll = releasedAll
        onPictureChange = pictureChange
    }

    func removeInputHooks(owner: UUID) {
        guard inputHooksOwner == owner else { return }
        inputHooksOwner = nil
        onReleasedAll = {}
        onPictureChange = {}
    }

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
        if ownRelayCount == 0 && relayOnly {
            relayOnly = false
            defaults.set(false, forKey: "relay_only")
            io.async { self.bridge.setRelayOnly(false) }
        }
        // Refusal reasons come from the shared engine, which says 手机.
        devices = payload.devices.map { d in
            var d = d
            if !d.error.isEmpty { d.error = Self.forThisDevice(d.error) }
            return d
        }
        if let cur = activeDevice, let fresh = devices.first(where: { $0.id == cur.id }) {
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
        // Paused keeps the connection (the host still injects input and keeps held keys), so
        // only leaving connected / paused means the host let go of every held key.
        let wasLive = phase == .connected || phase == .paused
        let isLive = p == .connected || p == .paused
        if wasLive && !isLive {
            onReleasedAll()
        }
        let changed = p != phase
        phase = p
        sessionMessage = Self.forThisDevice(message)
        if p == .connected {
            syncHostQuality()
            if audioEnabled { audioPlayer.start() }
        } else if p == .disconnected || p == .error || p == .idle {
            audioPlayer.stop()
        }
        if changed { announceSessionPhase() }
    }

    /// VoiceOver: the layers switch without navigation, so say what happened to the session.
    private func announceSessionPhase() {
        let text: String
        switch phase {
        case .connected: text = "已连接"
        case .paused: text = sessionMessage.isEmpty ? "画面已暂停" : sessionMessage
        case .waitingConsent: text = sessionMessage.isEmpty ? "等待对方同意" : sessionMessage
        case .disconnected: text = sessionMessage.isEmpty ? "连接已断开" : sessionMessage
        case .error: text = sessionMessage.isEmpty ? "连接失败" : sessionMessage
        case .idle, .connecting: return
        }
        UIAccessibility.post(notification: .announcement, argument: text)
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
        // New windows join at the end in the host's order; known ones keep their place.
        for w in list where windowOrder[w.hwnd] == nil {
            windowOrder[w.hwnd] = nextWindowRank
            nextWindowRank += 1
        }
        windowOrder = windowOrder.filter { live.contains($0.key) }
        let sorted = list.sorted { (windowOrder[$0.hwnd] ?? 0) < (windowOrder[$1.hwnd] ?? 0) }
        // Skip no-op writes: each one redraws the hub and an open options sheet.
        if sorted != windows { windows = sorted }
        windowThumbs = windowThumbs.filter { live.contains($0.key) }
        if let cur = activeWindow {
            let fresh = list.first { $0.hwnd == cur.hwnd }
            if fresh != cur { activeWindow = fresh }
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
        if cursorGlyphs[id] == nil, cursorOrder.count >= Self.cursorCacheSize {
            cursorGlyphs.removeValue(forKey: cursorOrder.removeFirst())
        }
        touchCursor(id)
        cursorGlyphs[id] = glyph
        currentCursorId = id
        cursor = glyph
        cursorVisible = true
    }

    func onCursorUse(_ id: Int) {
        let changed = id != currentCursorId
        currentCursorId = id
        if let g = cursorGlyphs[id] {
            touchCursor(id)
            // Skip no-op writes: every @Published write redraws the session views.
            if changed || cursor == nil { cursor = g }
        } else if cursor != nil {
            // Unknown shape: show the fallback arrow rather than a stale shape.
            cursor = nil
        }
        if !cursorVisible { cursorVisible = true }
    }

    /// Marks `id` most recently used.
    private func touchCursor(_ id: Int) {
        if let i = cursorOrder.firstIndex(of: id) { cursorOrder.remove(at: i) }
        cursorOrder.append(id)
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
