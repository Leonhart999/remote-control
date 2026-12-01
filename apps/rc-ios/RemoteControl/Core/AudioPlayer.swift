import AVFoundation
import Foundation

/// Plays the computer's sound: interleaved PCM16 from the engine's audio thread, through
/// AVAudioEngine. A short queue keeps latency low; when it is full, new audio is dropped
/// rather than played late.
final class AudioPlayer {
    /// About 0.2 s of audio at 20 ms per packet.
    private static let maxQueuedBuffers = 10

    private let queue = DispatchQueue(label: "rc.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    // Used only on `queue`.
    private var running = false
    private var format: AVAudioFormat?
    private var queued = 0

    init() {
        engine.attach(player)
    }

    /// Starts playback (idempotent).
    func start() {
        queue.async { self.startOnQueue() }
    }

    /// Stops playback and drops queued audio (idempotent).
    func stop() {
        queue.async { self.stopOnQueue() }
    }

    /// Engine audio thread: copies the samples and schedules them.
    func enqueue(sampleRate: UInt32, channels: UInt8, samples: UnsafeBufferPointer<Int16>) {
        let ch = Int(channels)
        guard sampleRate > 0, ch > 0, samples.count >= ch else { return }
        let copy = Array(samples)
        queue.async { self.schedule(sampleRate: Double(sampleRate), channels: ch, samples: copy) }
    }

    private func startOnQueue() {
        guard !running else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // Mix with other apps: remote sound should not stop the user's music by surprise.
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
        } catch {
            return
        }
        running = true
        // The graph is connected when the first packet tells the format.
    }

    private func stopOnQueue() {
        guard running else { return }
        running = false
        player.stop()
        engine.stop()
        queued = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func schedule(sampleRate: Double, channels: Int, samples: [Int16]) {
        guard running else { return }
        if format?.sampleRate != sampleRate || format.map({ Int($0.channelCount) }) != channels {
            guard let f = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: AVAudioChannelCount(channels)) else { return }
            player.stop()
            engine.stop()
            engine.disconnectNodeOutput(player)
            engine.connect(player, to: engine.mainMixerNode, format: f)
            format = f
            queued = 0
        }
        guard let format else { return }
        if !engine.isRunning {
            do {
                try engine.start()
            } catch {
                return
            }
        }
        if !player.isPlaying { player.play() }
        guard queued < Self.maxQueuedBuffers else { return }

        let frames = samples.count / channels
        guard frames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let planes = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        let scale: Float = 1.0 / 32768.0
        for c in 0..<channels {
            let out = planes[c]
            var i = c
            for f in 0..<frames {
                out[f] = Float(samples[i]) * scale
                i += channels
            }
        }
        queued += 1
        player.scheduleBuffer(buffer) { [weak self] in
            guard let self else { return }
            self.queue.async { self.queued = max(0, self.queued - 1) }
        }
    }
}
