import AVFoundation
import CoreMedia
import UIKit

/// Hardware decode and display of the host's H.264 / HEVC stream. AVSampleBufferDisplayLayer
/// runs VideoToolbox internally; every frame is marked "display immediately" so nothing is
/// buffered for smooth playback, which keeps latency at one decode.
final class VideoPipeline {
    let displayLayer = AVSampleBufferDisplayLayer()

    /// Asks the host for a new keyframe (set by the bridge).
    var requestKeyframe: () -> Void = {}
    /// Main queue: the first picture of a session is on screen.
    var onFirstFrame: () -> Void = {}
    /// Main queue: the picture size in pixels changed.
    var onSizeChange: (CGSize) -> Void = { _ in }
    /// Main queue: the stream keeps failing to decode (message for the user).
    var onDecodeError: (String) -> Void = { _ in }

    /// The UIKit view currently owning `displayLayer` (main queue only). Only this view may
    /// attach or position the layer, preventing fading-out views from stealing it during transitions.
    private(set) weak var currentHost: UIView?

    /// Frames handed to the main queue but not yet enqueued. Above this the main queue is
    /// stalled (transition, rotation): drop P-frames and resume from a keyframe, as upstream
    /// Android's MAX_QUEUED_FRAMES, instead of fast-forwarding through a backlog.
    private static let maxInFlight = 4
    /// While waiting for a keyframe, ask again this often: a still screen sends no frames, so a
    /// lost or undecodable recovery keyframe would otherwise never be retried.
    private static let keyRetryInterval: CFTimeInterval = 1.5
    /// Consecutive format or decode failures before the user is told.
    private static let failuresBeforeNotice = 3

    private let queue = DispatchQueue(label: "rc.video", qos: .userInteractive)
    // Decoder state (used only on `queue`).
    private var format: CMVideoFormatDescription?
    private var formatHevc = false
    private var formatSets: [Data] = []
    private var decodeWaitingForKey = true
    private var decodeGeneration: UInt64 = 0
    /// Bumped for every keyframe the decoder accepts. A "wait for a keyframe again" request
    /// from the main queue only applies if no newer keyframe went through meanwhile.
    private var decodeKeyEpoch: UInt64 = 0
    /// Monotonic, so a wall-clock jump cannot silence keyframe requests.
    private var lastKeyRequest: CFTimeInterval = 0
    private var receivedSinceReset = false
    private var formatFailures = 0
    private var retryTimer: DispatchSourceTimer?
    private var observers: [NSObjectProtocol] = []
    // Shared between `queue` and the main queue.
    private let inFlightLock = NSLock()
    private var inFlight = 0
    // Layer state (used only on the main queue, along with `displayLayer` itself).
    private var mainGeneration: UInt64 = 0
    private var mainWaitingForKey = true
    private var mainFirstFrameReported = false
    private var mainLastSize = CGSize.zero
    private var mainDecodeFailures = 0
    private var decodeErrorShown = false

    init() {
        displayLayer.videoGravity = .resize
        displayLayer.backgroundColor = UIColor.black.cgColor
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: .AVSampleBufferDisplayLayerFailedToDecode, object: displayLayer, queue: .main
        ) { [weak self] _ in
            self?.restartFromKeyframe(countFailure: true)
        })
        observers.append(center.addObserver(
            forName: .AVSampleBufferDisplayLayerRequiresFlushToResumeDecodingDidChange, object: displayLayer, queue: .main
        ) { [weak self] _ in
            guard let self, self.displayLayer.requiresFlushToResumeDecoding else { return }
            self.restartFromKeyframe(countFailure: false)
        })
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.keyRetryInterval, repeating: Self.keyRetryInterval)
        timer.setEventHandler { [weak self] in self?.retryKeyframeIfWaiting() }
        timer.resume()
        retryTimer = timer
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        retryTimer?.cancel()
    }

    /// Hands `displayLayer` ownership to `host` on the main queue.
    func claimHost(_ host: UIView) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard currentHost !== host else { return }
        currentHost = host
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if displayLayer.superlayer !== host.layer {
            host.layer.insertSublayer(displayLayer, at: 0)
        }
        CATransaction.commit()
        host.setNeedsLayout()
    }

    /// Releases `displayLayer` only if `host` is still the active owner.
    func releaseHost(_ host: UIView) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard currentHost === host else { return }
        currentHost = nil
        if displayLayer.superlayer === host.layer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            displayLayer.removeFromSuperlayer()
            CATransaction.commit()
        }
    }

    func isHost(_ host: UIView) -> Bool {
        currentHost === host
    }

    private func onMain(_ body: @escaping () -> Void) {
        if Thread.isMainThread {
            body()
        } else {
            DispatchQueue.main.async(execute: body)
        }
    }

    /// New session: forget the old stream's format and wait for a keyframe.
    func reset() {
        onMain {
            self.mainGeneration &+= 1
            let gen = self.mainGeneration
            self.mainWaitingForKey = true
            self.mainFirstFrameReported = false
            self.mainLastSize = .zero
            self.mainDecodeFailures = 0
            self.decodeErrorShown = false
            self.displayLayer.flushAndRemoveImage()
            self.queue.async {
                self.decodeGeneration = gen
                self.format = nil
                self.formatSets = []
                self.decodeWaitingForKey = true
                self.receivedSinceReset = false
                self.formatFailures = 0
            }
        }
    }

    /// The layer stops decoding while the app is in the background; resume with a keyframe.
    func recover() {
        onMain {
            let gen = self.mainGeneration
            self.mainWaitingForKey = true
            self.displayLayer.flush()
            self.queue.async {
                guard self.decodeGeneration == gen else { return }
                self.decodeWaitingForKey = true
                self.askKeyframe(force: true)
            }
        }
    }

    func submit(hevc: Bool, key: Bool, width: Int, height: Int, data: Data) {
        queue.async { self.decode(hevc: hevc, key: key, width: width, height: height, data: data) }
    }

    private func decode(hevc: Bool, key: Bool, width: Int, height: Int, data: Data) {
        receivedSinceReset = true
        if decodeWaitingForKey && !key {
            askKeyframe(force: false)
            return
        }
        // Main queue stalled: drop this P-frame and resume from a fresh keyframe.
        if !key && currentInFlight() >= Self.maxInFlight {
            decodeWaitingForKey = true
            askKeyframe(force: false)
            return
        }

        let split = AnnexB.split(data, hevc: hevc)
        if !split.parameterSets.isEmpty,
           let sets = AnnexB.orderedParameterSets(split.parameterSets, hevc: hevc),
           sets != formatSets || hevc != formatHevc || format == nil {
            if let f = Self.makeFormat(sets, hevc: hevc) {
                format = f
                formatSets = sets
                formatHevc = hevc
                formatFailures = 0
            } else {
                // Never decode new parameter sets with the old format.
                format = nil
                formatSets = []
                formatFailures += 1
                if formatFailures == Self.failuresBeforeNotice {
                    let message = Self.decodeErrorText(hevc: hevc, width: width, height: height)
                    DispatchQueue.main.async { [weak self] in self?.reportDecodeError(message) }
                }
            }
        }
        guard let format, formatHevc == hevc, !split.sample.isEmpty else {
            decodeWaitingForKey = true
            if key { askKeyframe(force: false) }
            return
        }
        guard let sample = Self.makeSample(split.sample, format: format, key: key) else { return }
        decodeWaitingForKey = false
        if key { decodeKeyEpoch &+= 1 }

        let dims = CMVideoFormatDescriptionGetDimensions(format)
        let size = width > 0 && height > 0
            ? CGSize(width: width, height: height)
            : CGSize(width: Int(dims.width), height: Int(dims.height))
        let gen = decodeGeneration
        let epoch = decodeKeyEpoch
        addInFlight(1)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.addInFlight(-1)
            self.enqueueOnMain(sample: sample, key: key, size: size, generation: gen, epoch: epoch)
        }
    }

    /// Enqueues onto `displayLayer` strictly on the main queue so layer rendering never races
    /// with UIKit / CoreAnimation layer tree moves between hub and fullscreen.
    private func enqueueOnMain(sample: CMSampleBuffer, key: Bool, size: CGSize, generation: UInt64, epoch: UInt64) {
        guard generation == mainGeneration else { return }
        if displayLayer.status == .failed || displayLayer.requiresFlushToResumeDecoding {
            displayLayer.flush()
            mainWaitingForKey = true
        }
        if mainWaitingForKey && !key {
            waitForKeyAgain(generation: generation, epoch: epoch)
            return
        }
        if !key && !displayLayer.isReadyForMoreMediaData {
            // The layer's own queue is full: the decoder cannot keep up.
            mainWaitingForKey = true
            waitForKeyAgain(generation: generation, epoch: epoch)
            return
        }
        displayLayer.enqueue(sample)
        if displayLayer.status == .failed {
            noteMainDecodeFailure()
            displayLayer.flush()
            mainWaitingForKey = true
            waitForKeyAgain(generation: generation, epoch: epoch)
            return
        }
        mainWaitingForKey = false

        if size != mainLastSize {
            mainLastSize = size
            onSizeChange(size)
        }
        if !mainFirstFrameReported {
            mainFirstFrameReported = true
            // Decoding is asynchronous: report the first picture once the layer has had a
            // moment to take it, and only if it did not fail.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, self.mainGeneration == generation else { return }
                if self.displayLayer.status == .failed {
                    self.mainFirstFrameReported = false
                    self.noteMainDecodeFailure()
                    self.displayLayer.flush()
                    self.mainWaitingForKey = true
                    self.waitForKeyAgain(generation: generation, epoch: epoch)
                } else {
                    self.mainDecodeFailures = 0
                    self.onFirstFrame()
                }
            }
        } else if key {
            mainDecodeFailures = 0
        }
    }

    /// Main queue dropped or lost a frame: make the decoder wait for a keyframe too, unless a
    /// newer keyframe already went through (it would freeze the picture right after recovery).
    private func waitForKeyAgain(generation: UInt64, epoch: UInt64) {
        queue.async { [weak self] in
            guard let self, self.decodeGeneration == generation else { return }
            if self.decodeKeyEpoch == epoch {
                self.decodeWaitingForKey = true
            }
            self.askKeyframe(force: false)
        }
    }

    /// Main queue: the layer stopped decoding; flush it and resume from a new keyframe now.
    private func restartFromKeyframe(countFailure: Bool) {
        if countFailure { noteMainDecodeFailure() }
        let gen = mainGeneration
        displayLayer.flush()
        mainWaitingForKey = true
        queue.async { [weak self] in
            guard let self, self.decodeGeneration == gen else { return }
            self.decodeWaitingForKey = true
            self.askKeyframe(force: true)
        }
    }

    private func noteMainDecodeFailure() {
        mainDecodeFailures += 1
        if mainDecodeFailures == Self.failuresBeforeNotice {
            reportDecodeError("视频解码失败，正在重试。如果画面一直出不来，请在画质里降低分辨率")
        }
    }

    private func reportDecodeError(_ message: String) {
        guard !decodeErrorShown else { return }
        decodeErrorShown = true
        onDecodeError(message)
    }

    private static func decodeErrorText(hevc: Bool, width: Int, height: Int) -> String {
        let codec = hevc ? "HEVC" : "H.264"
        let dims = width > 0 && height > 0 ? " \(width)x\(height)" : ""
        return "本机无法解码这路视频（\(codec)\(dims)），请在画质里降低分辨率后重试"
    }

    /// `queue`: periodic retry while waiting for a keyframe in a live stream.
    private func retryKeyframeIfWaiting() {
        guard receivedSinceReset, decodeWaitingForKey else { return }
        if CACurrentMediaTime() - lastKeyRequest >= Self.keyRetryInterval {
            askKeyframe(force: true)
        }
    }

    private func currentInFlight() -> Int {
        inFlightLock.lock()
        defer { inFlightLock.unlock() }
        return inFlight
    }

    private func addInFlight(_ delta: Int) {
        inFlightLock.lock()
        inFlight = max(0, inFlight + delta)
        inFlightLock.unlock()
    }

    private func askKeyframe(force: Bool) {
        let now = CACurrentMediaTime()
        if force || now - lastKeyRequest > 0.5 {
            lastKeyRequest = now
            requestKeyframe()
        }
    }

    private static func makeFormat(_ sets: [Data], hevc: Bool) -> CMVideoFormatDescription? {
        // VideoToolbox needs stable pointers to every set for the duration of the call.
        let buffers = sets.map { d -> UnsafeMutableBufferPointer<UInt8> in
            let b = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: d.count)
            _ = b.initialize(from: d)
            return b
        }
        defer { buffers.forEach { $0.deallocate() } }
        let pointers = buffers.map { UnsafePointer($0.baseAddress!) }
        let sizes = buffers.map { $0.count }
        var out: CMFormatDescription?
        let status: OSStatus
        if hevc {
            status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: pointers.count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                extensions: nil,
                formatDescriptionOut: &out
            )
        } else {
            status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: pointers.count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &out
            )
        }
        return status == noErr ? out : nil
    }

    private static func makeSample(_ avcc: Data, format: CMVideoFormatDescription, key: Bool) -> CMSampleBuffer? {
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: avcc.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: avcc.count,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }
        let copied = avcc.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: avcc.count)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var sample: CMSampleBuffer?
        var size = avcc.count
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &size,
            sampleBufferOut: &sample
        ) == noErr, let sample else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            if !key {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }
        return sample
    }
}

/// A host cursor image ready for a CALayer.
struct CursorGlyph {
    let image: CGImage
    let width: Int
    let height: Int
    /// Size the host draws the cursor at, in host pixels (the bitmap is smaller on high-DPI monitors).
    let displayWidth: Int
    let displayHeight: Int
    /// Hot spot in bitmap pixels.
    let hotX: Int
    let hotY: Int

    /// `rgba` is premultiplied RGBA8888 from the engine; copied here. A display size of 0 means
    /// the bitmap size.
    static func make(
        width: Int,
        height: Int,
        displayWidth: Int,
        displayHeight: Int,
        hotX: Int,
        hotY: Int,
        rgba: UnsafePointer<UInt8>?,
        len: Int
    ) -> CursorGlyph? {
        guard width > 0, height > 0, let rgba, len >= width * height * 4 else { return nil }
        let data = Data(bytes: rgba, count: width * height * 4) as CFData
        guard let provider = CGDataProvider(data: data),
              let image = CGImage(
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else { return nil }
        return CursorGlyph(
            image: image,
            width: width,
            height: height,
            displayWidth: displayWidth > 0 ? displayWidth : width,
            displayHeight: displayHeight > 0 ? displayHeight : height,
            hotX: min(max(hotX, 0), width - 1),
            hotY: min(max(hotY, 0), height - 1)
        )
    }
}
