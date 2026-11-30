import AVFoundation

/// Listens to the default microphone and runs `AudioPipeline` on it.
///
/// Detection runs on the audio thread every hop (512 samples, ~11 ms) so beats
/// land on time; frames are handed out every `hopsPerFrame` hops (~43 ms),
/// with `beat` set if any hop in between had one.
///
/// Not tied to the main actor on purpose: the tap block runs on an audio
/// thread, and a block created on the main actor would trap there under Swift 6.
final class MicrophoneInput: @unchecked Sendable {
    static let hopsPerFrame = 4

    enum Failure: LocalizedError {
        case noInput

        var errorDescription: String? {
            switch self {
            case .noInput: "No microphone was found."
            }
        }
    }

    private let engine = AVAudioEngine()
    // Guarded by `lock`: written by start() and update(settings:), read by the tap thread.
    private let lock = NSLock()
    private var pipeline: AudioPipeline?
    private var window: [Float] = []
    private var pending: [Float] = []
    private var hopsSinceFrame = 0
    private var beatSinceFrame = false

    /// Asks for microphone access (the system prompt shows once).
    static func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Starts listening. `onFrame` is called on the audio thread.
    func start(settings: AudioPipeline.Settings, onFrame: @escaping @Sendable (MusicFrame) -> Void) throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        // .measurement turns off the voice processing and gain control that
        // would flatten the beats.
        try session.setCategory(.record, mode: .measurement)
        try session.setActive(true)
        #endif

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noInput }

        let pipeline = try AudioPipeline(sampleRate: format.sampleRate, settings: settings)
        lock.withLock {
            self.pipeline = pipeline
            window = [Float](repeating: 0, count: AudioPipeline.fftSize)
            pending.removeAll(keepingCapacity: true)
            hopsSinceFrame = 0
            beatSinceFrame = false
        }

        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(AudioPipeline.hopSize * 4), format: format) { [weak self] buffer, _ in
            self?.consume(buffer, onFrame: onFrame)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
    }

    /// Changes sensitivity or the silence gate while running.
    func update(settings: AudioPipeline.Settings) {
        lock.withLock { pipeline?.settings = settings }
    }

    func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.withLock { pipeline = nil }
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
    }

    /// Slides the analysis window along by one hop at a time (first channel only).
    private func consume(_ buffer: AVAudioPCMBuffer, onFrame: (MusicFrame) -> Void) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let samples = UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength))
        var ready: [MusicFrame] = []
        lock.withLock {
            guard pipeline != nil else { return }
            pending.append(contentsOf: samples)
            let hop = AudioPipeline.hopSize
            while pending.count >= hop {
                window.removeFirst(hop)
                window.append(contentsOf: pending.prefix(hop))
                pending.removeFirst(hop)

                guard var frame = pipeline?.process(window: window) else { return }
                beatSinceFrame = beatSinceFrame || frame.beat
                hopsSinceFrame += 1
                if hopsSinceFrame >= Self.hopsPerFrame {
                    frame.beat = beatSinceFrame
                    ready.append(frame)
                    hopsSinceFrame = 0
                    beatSinceFrame = false
                }
            }
        }
        ready.forEach(onFrame)
    }
}
