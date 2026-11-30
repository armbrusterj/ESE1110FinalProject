import Foundation

// Beat and level detection for music mode.
//
// Per hop of audio (512 samples, ~11 ms at 48 kHz):
//   SpectrumAnalyzer → low-band spectral flux, band levels, loudness
//   OnsetDetector    → beats: flux peaks above an adaptive threshold
//                      (moving median + λ × moving mean, as in aubio's peak picker)
//   TempoEstimator   → BPM: autocorrelation of the flux, weighted toward 120 BPM
//                      (the prior librosa uses)
//   LevelNormalizer  → 0…1 levels with slow-falling gains and a silence gate
//                      (ExpFilter after scottlawsonbc/audio-reactive-led-strip, MIT)
//
// Everything here is pure and driven by a sample clock, so it can be tested
// with synthetic audio.

/// What the music is doing right now.
struct MusicFrame: Equatable, Sendable {
    /// Band levels 0…1.
    var bass = 0.0
    var mid = 0.0
    var high = 0.0
    /// A beat (bass onset) landed since the last frame.
    var beat = false
    /// Estimated tempo; 0 until there's a steady pulse.
    var bpm = 0.0
    /// Input loudness on the 0…1 meter scale.
    var level = 0.0
}

/// The 0…1 meter scale used by the input bar and the noise gate: linear in
/// decibels from -60 dBFS (0) to 0 dBFS (1).
enum Meter {
    static let floorDB = -60.0

    static func value(fromDecibels db: Double) -> Double {
        min(max((db - floorDB) / -floorDB, 0), 1)
    }

    static func decibels(fromValue value: Double) -> Double {
        floorDB + value * -floorDB
    }
}

// MARK: - Smoothing

/// Exponential smoothing with separate rise and fall rates.
/// After `ExpFilter` in scottlawsonbc/audio-reactive-led-strip (MIT license).
struct ExpFilter: Equatable {
    private(set) var value: Double
    /// 0…1 per update; larger = faster.
    let rise: Double
    let decay: Double

    init(value: Double = 0, rise: Double, decay: Double) {
        self.value = value
        self.rise = rise
        self.decay = decay
    }

    /// Rates from time constants in seconds (0 = instant), for updates every `interval`.
    init(value: Double = 0, riseTime: TimeInterval, decayTime: TimeInterval, interval: TimeInterval) {
        func alpha(_ tau: TimeInterval) -> Double { tau <= 0 ? 1 : 1 - exp(-interval / tau) }
        self.init(value: value, rise: alpha(riseTime), decay: alpha(decayTime))
    }

    @discardableResult
    mutating func update(_ x: Double) -> Double {
        let alpha = x > value ? rise : decay
        value = alpha * x + (1 - alpha) * value
        return value
    }
}

// MARK: - Onsets

/// Picks beats out of a novelty signal (one value per hop).
///
/// A hop is an onset when it's a local peak, it's above
/// `median + λ·mean` of the last ~0.5 s, and it's at least 250 ms after the
/// previous onset. Decided one hop late (it needs the next value to see the peak).
struct OnsetDetector {
    static let sensitivityRange: ClosedRange<Double> = 1...3
    static let defaultSensitivity = 1.4
    /// Hops the threshold is taken over (~0.5 s at 94 hops/s).
    static let historyLength = 48
    /// Hops to hear before reporting onsets.
    static let minHistory = 16
    /// Caps beats at 240 BPM.
    static let minInterval: TimeInterval = 0.25

    /// Higher = more beats. Clamped to `sensitivityRange`.
    var sensitivity: Double {
        didSet { sensitivity = min(max(sensitivity, Self.sensitivityRange.lowerBound), Self.sensitivityRange.upperBound) }
    }

    /// λ in the threshold: 2.5 at sensitivity 1, 2.1 at the default, 0.5 at 3.
    var lambda: Double { 3.5 - sensitivity }

    private var history: [Double] = []
    private var historyNext = 0
    private var previous = 0.0
    private var beforePrevious = 0.0
    private var previousThreshold = Double.infinity
    private var previousTime: TimeInterval = 0
    private var lastOnset: TimeInterval?

    init(sensitivity: Double = defaultSensitivity) {
        self.sensitivity = min(max(sensitivity, Self.sensitivityRange.lowerBound), Self.sensitivityRange.upperBound)
    }

    /// Feeds one hop's novelty (use 0 when silent). Returns the time of an
    /// onset found at the previous hop, if any.
    mutating func update(novelty: Double, at time: TimeInterval) -> TimeInterval? {
        var onset: TimeInterval?
        let isPeak = previous > previousThreshold && previous >= beforePrevious && previous > novelty
        let cooledDown = lastOnset.map { previousTime - $0 >= Self.minInterval } ?? true
        if isPeak && cooledDown {
            onset = previousTime
            lastOnset = previousTime
        }

        // This hop's threshold, from the hops before it.
        let threshold: Double
        if history.count >= Self.minHistory {
            let mean = history.reduce(0, +) / Double(history.count)
            threshold = Self.median(history) + lambda * mean + 1e-6
        } else {
            threshold = .infinity
        }

        if history.count < Self.historyLength {
            history.append(novelty)
        } else {
            history[historyNext] = novelty
        }
        historyNext = (historyNext + 1) % Self.historyLength

        beforePrevious = previous
        previous = novelty
        previousThreshold = threshold
        previousTime = time
        return onset
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

// MARK: - Tempo

/// Estimates the tempo from a novelty signal by autocorrelation.
///
/// Every 0.5 s it correlates the last 6 s of novelty with itself at lags of
/// 60–180 BPM, weights each lag by how close it is to 120 BPM on a log scale,
/// and takes the best. No clear periodicity → 0.
struct TempoEstimator {
    static let bpmRange: ClosedRange<Double> = 60...180
    static let window: TimeInterval = 6
    static let minimumData: TimeInterval = 3
    static let updateInterval: TimeInterval = 0.5
    /// The best lag's correlation must be at least this fraction of the signal's energy.
    static let minPeriodicity = 0.1

    let frameRate: Double
    private(set) var bpm = 0.0
    private var envelope: [Double] = []
    private var sinceUpdate: TimeInterval = 0

    init(frameRate: Double) {
        self.frameRate = frameRate
    }

    mutating func update(novelty: Double) {
        envelope.append(novelty)
        let capacity = Int(Self.window * frameRate)
        if envelope.count > capacity { envelope.removeFirst(envelope.count - capacity) }

        sinceUpdate += 1 / frameRate
        guard sinceUpdate >= Self.updateInterval else { return }
        sinceUpdate = 0

        guard let estimate = estimate() else {
            bpm = 0
            return
        }
        // Small wobbles are smoothed; a real tempo change is taken at once.
        if bpm > 0, abs(estimate - bpm) / bpm < 0.05 {
            bpm = 0.7 * bpm + 0.3 * estimate
        } else {
            bpm = estimate
        }
    }

    /// The tempo of the current envelope, or nil if there isn't a clear one.
    func estimate() -> Double? {
        guard Double(envelope.count) >= Self.minimumData * frameRate else { return nil }
        // Widen each pulse a little, so pulses that fall between frames
        // (e.g. every 37.5 frames) still line up at the right lag.
        let kernel = [1.0, 2, 3, 2, 1].map { $0 / 9 }
        let smoothed = envelope.indices.map { i in
            kernel.indices.reduce(0.0) { sum, k in
                let j = i + k - 2
                return sum + (envelope.indices.contains(j) ? envelope[j] * kernel[k] : 0)
            }
        }
        let mean = smoothed.reduce(0, +) / Double(smoothed.count)
        let x = smoothed.map { $0 - mean }
        let energy = x.reduce(0) { $0 + $1 * $1 }
        guard energy > 0 else { return nil }

        let minLag = max(1, Int((60 * frameRate / Self.bpmRange.upperBound).rounded(.down)))
        let maxLag = min(x.count - 2, Int((60 * frameRate / Self.bpmRange.lowerBound).rounded(.up)))
        guard minLag + 1 < maxLag else { return nil }

        func correlation(_ lag: Int) -> Double {
            var sum = 0.0
            for i in 0..<(x.count - lag) { sum += x[i] * x[i + lag] }
            return sum
        }
        let correlations = (minLag - 1...maxLag + 1).map(correlation)  // [i] is lag minLag - 1 + i
        func r(at lag: Int) -> Double { correlations[lag - (minLag - 1)] }

        var bestLag = minLag
        var bestScore = -Double.infinity
        for lag in minLag...maxLag {
            let lagBPM = 60 * frameRate / Double(lag)
            let prior = exp(-0.5 * pow(log2(lagBPM / 120), 2))
            let score = r(at: lag) * prior
            if score > bestScore {
                bestScore = score
                bestLag = lag
            }
        }
        guard r(at: bestLag) / energy >= Self.minPeriodicity else { return nil }

        // Refine the lag between frames with a parabola through its neighbours.
        let a = r(at: bestLag - 1), b = r(at: bestLag), c = r(at: bestLag + 1)
        let denominator = a - 2 * b + c
        let offset = denominator < 0 ? min(max(0.5 * (a - c) / denominator, -0.5), 0.5) : 0
        let bpm = 60 * frameRate / (Double(bestLag) + offset)
        return min(max(bpm, Self.bpmRange.lowerBound), Self.bpmRange.upperBound)
    }
}

// MARK: - Levels

/// Turns band amplitudes into steady 0…1 levels.
///
/// Each band is divided by its own gain, which jumps up with loud sound and
/// falls over ~4 s. Floors on that gain keep small sounds small:
/// - a quarter of the loudest band's gain, so a nearly empty band doesn't light up;
/// - three quarters of the band's own loudness over the last ~20 s, so a small
///   spike in a quiet passage isn't pumped up to full;
/// - the silence gate.
///
/// The result rises with a short time constant (the spike filter), so a level
/// only reaches full when the sound lasts: a one-hop click barely registers,
/// a kick drum gets most of the way.
struct LevelNormalizer {
    static let gainRiseTime: TimeInterval = 0.02
    static let gainFallTime: TimeInterval = 4
    static let levelFallTime: TimeInterval = 0.12
    static let crossBandFloor = 0.25
    static let songRiseTime: TimeInterval = 1
    static let songFallTime: TimeInterval = 20
    static let songFloor = 0.75
    /// Level rise time at 100% spike filter.
    static let maxRiseTime: TimeInterval = 0.08

    private let interval: TimeInterval
    private var gains: [ExpFilter]
    private var songs: [ExpFilter]
    private var smoothed: [ExpFilter]

    /// `spikeFilter` 0…1: 0 = levels jump at once, 1 = they rise over ~80 ms.
    init(interval: TimeInterval, spikeFilter: Double = 0.5) {
        self.interval = interval
        let gain = ExpFilter(riseTime: Self.gainRiseTime, decayTime: Self.gainFallTime, interval: interval)
        gains = Array(repeating: gain, count: 3)
        let song = ExpFilter(riseTime: Self.songRiseTime, decayTime: Self.songFallTime, interval: interval)
        songs = Array(repeating: song, count: 3)
        smoothed = []
        setSpikeFilter(spikeFilter)
    }

    mutating func setSpikeFilter(_ amount: Double) {
        let riseTime = min(max(amount, 0), 1) * Self.maxRiseTime
        smoothed = (0..<3).map { i in
            ExpFilter(value: smoothed.indices.contains(i) ? smoothed[i].value : 0,
                      riseTime: riseTime, decayTime: Self.levelFallTime, interval: interval)
        }
    }

    /// Returns (bass, mid, high), each 0…1. `floor` is the amplitude at the silence gate.
    mutating func update(_ bands: AudioBands, silent: Bool, floor: Double) -> (Double, Double, Double) {
        let input = silent ? [0.0, 0.0, 0.0] : [bands.bass, bands.mid, bands.high]
        for i in 0..<3 {
            gains[i].update(input[i])
            songs[i].update(input[i])
        }
        let loudest = gains.map(\.value).max() ?? 0
        var out = [0.0, 0.0, 0.0]
        for i in 0..<3 {
            let gain = max(gains[i].value, Self.crossBandFloor * loudest, Self.songFloor * songs[i].value, floor, 1e-9)
            out[i] = smoothed[i].update(min(input[i] / gain, 1))
        }
        return (out[0], out[1], out[2])
    }
}

// MARK: - Pipeline

/// Runs the whole chain, one hop at a time.
struct AudioPipeline {
    static let fftSize = 2048
    static let hopSize = 512
    /// The flux is averaged over this many hops (one window's worth), which
    /// steadies it on noise without blurring a kick, whose flux spans the
    /// same few hops anyway.
    static let noveltySmoothing = fftSize / hopSize

    struct Settings: Equatable, Sendable {
        var sensitivity = OnsetDetector.defaultSensitivity
        /// Windows quieter than this count as silence: no beats, dark levels.
        var silenceDB = -48.0
        /// 0…1: how strongly short spikes are smoothed out of the levels.
        var spikeFilter = 0.5
    }

    var settings: Settings {
        didSet {
            onsets.sensitivity = settings.sensitivity
            if settings.spikeFilter != oldValue.spikeFilter {
                levels.setSpikeFilter(settings.spikeFilter)
            }
        }
    }
    let sampleRate: Double
    var hopInterval: TimeInterval { Double(Self.hopSize) / sampleRate }

    private var analyzer: SpectrumAnalyzer
    private var onsets: OnsetDetector
    private var tempo: TempoEstimator
    private var levels: LevelNormalizer
    private var recentFlux: [Double] = []
    private(set) var time: TimeInterval = 0

    init(sampleRate: Double, settings: Settings = Settings()) throws {
        self.sampleRate = sampleRate
        self.settings = settings
        analyzer = try SpectrumAnalyzer(size: Self.fftSize, sampleRate: sampleRate)
        onsets = OnsetDetector(sensitivity: settings.sensitivity)
        let interval = Double(Self.hopSize) / sampleRate
        tempo = TempoEstimator(frameRate: 1 / interval)
        levels = LevelNormalizer(interval: interval, spikeFilter: settings.spikeFilter)
    }

    /// One hop. `window` holds the newest `fftSize` samples.
    mutating func process(window: [Float]) -> MusicFrame {
        time += hopInterval
        let spectral = analyzer.analyze(window)
        let silent = spectral.rmsDB < settings.silenceDB
        recentFlux.append(silent ? 0 : spectral.lowFlux)
        if recentFlux.count > Self.noveltySmoothing { recentFlux.removeFirst() }
        let novelty = recentFlux.reduce(0, +) / Double(Self.noveltySmoothing)

        let onset = onsets.update(novelty: novelty, at: time)
        tempo.update(novelty: novelty)
        // A full-scale signal at the gate's loudness: amplitude = √2 · rms.
        let floor = 2.0.squareRoot() * pow(10, settings.silenceDB / 20)
        let (bass, mid, high) = levels.update(spectral.bands, silent: silent, floor: floor)

        return MusicFrame(
            bass: bass,
            mid: mid,
            high: high,
            beat: onset != nil,
            bpm: tempo.bpm,
            level: Meter.value(fromDecibels: spectral.rmsDB)
        )
    }
}
