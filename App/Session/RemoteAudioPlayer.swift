import AVFoundation
import Foundation
import LapDuoCore

/// Low-latency real-time Windows system audio player (`LapDuo 3.0`):
/// - Decodes `LDA1` IMA ADPCM 24kHz mono frames completely off the main thread.
/// - Drives `AVAudioEngine` + `AVAudioPlayerNode` with a tight jitter cap (max 6 queued 20ms buffers)
///   so audio stays lip-synced (~40–80ms) even after 5G jitter bursts.
/// - Automatically recovers across AirPods / Bluetooth / Speaker route changes and phone interruptions.
final class RemoteAudioPlayer: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.lapduo.audio.player", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var activeSampleRate: Double = 24_000
    private var isRunning: Bool = false
    private var pendingBuffers: Int = 0
    private var maxPendingBuffers: Int = 7
    private var observers: [NSObjectProtocol] = []

    deinit {
        stop()
    }

    func start() {
        queue.async { [weak self] in
            self?.startLocked(sampleRate: 24_000)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopLocked()
        }
    }

    func enqueue(_ frame: LapDuoAudioFrame) {
        queue.async { [weak self] in
            guard let self, self.isRunning else { return }
            let sr = Double(max(8000, min(48_000, frame.sampleRate)))
            if self.engine == nil || abs(sr - self.activeSampleRate) > 1.0 {
                self.setupEngineLocked(sampleRate: sr)
            }
            guard let engine = self.engine, let node = self.playerNode else { return }
            if !engine.isRunning {
                do {
                    try engine.start()
                    if !node.isPlaying { node.play() }
                } catch {
                    return
                }
            }

            // Cap buffer queue so transient 5G bursts never build multi-second audio lag
            if self.pendingBuffers >= self.maxPendingBuffers {
                return
            }

            let samples = frame.decodeFloatSamples()
            guard !samples.isEmpty,
                  let format = AVAudioFormat(standardFormatWithSampleRate: self.activeSampleRate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else {
                return
            }
            buffer.frameLength = AVAudioFrameCount(samples.count)
            if let ch = buffer.floatChannelData?[0] {
                samples.withUnsafeBufferPointer { src in
                    if let base = src.baseAddress {
                        ch.update(from: base, count: samples.count)
                    }
                }
            }

            self.pendingBuffers += 1
            node.scheduleBuffer(buffer) { [weak self] in
                self?.queue.async {
                    guard let self else { return }
                    self.pendingBuffers = max(0, self.pendingBuffers - 1)
                }
            }
            if !node.isPlaying {
                node.play()
            }
        }
    }

    private func startLocked(sampleRate: Double) {
        guard !isRunning else { return }
        isRunning = true
        configureAudioSession()
        installNotificationsLocked()
        setupEngineLocked(sampleRate: sampleRate)
    }

    private func stopLocked() {
        isRunning = false
        removeNotificationsLocked()
        playerNode?.stop()
        engine?.stop()
        engine = nil
        playerNode = nil
        pendingBuffers = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playback,
                mode: .default,
                options: [.mixWithOthers, .allowBluetoothA2DP, .allowAirPlay]
            )
            try session.setPreferredIOBufferDuration(0.010)
            try session.setActive(true)
        } catch {
            // Non-fatal; engine start will attempt recovery
        }
    }

    private func setupEngineLocked(sampleRate: Double) {
        playerNode?.stop()
        engine?.stop()

        let eng = AVAudioEngine()
        let node = AVAudioPlayerNode()
        eng.attach(node)

        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return }
        eng.connect(node, to: eng.mainMixerNode, format: format)
        eng.prepare()
        do {
            try eng.start()
            node.play()
            self.engine = eng
            self.playerNode = node
            self.activeSampleRate = sampleRate
            self.pendingBuffers = 0
        } catch {
            self.engine = nil
            self.playerNode = nil
        }
    }

    private func installNotificationsLocked() {
        removeNotificationsLocked()
        let nc = NotificationCenter.default
        let routeObs = nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async {
                guard let self, self.isRunning else { return }
                self.configureAudioSession()
                self.setupEngineLocked(sampleRate: self.activeSampleRate)
            }
        }
        let intObs = nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let info = note.userInfo,
                  let rawType = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
            self?.queue.async {
                guard let self, self.isRunning else { return }
                if type == .ended {
                    self.configureAudioSession()
                    self.setupEngineLocked(sampleRate: self.activeSampleRate)
                }
            }
        }
        observers = [routeObs, intObs]
    }

    private func removeNotificationsLocked() {
        let nc = NotificationCenter.default
        for obs in observers {
            nc.removeObserver(obs)
        }
        observers.removeAll()
    }
}
