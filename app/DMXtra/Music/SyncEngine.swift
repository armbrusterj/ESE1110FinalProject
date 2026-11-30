import Foundation

/// 0…1 → 0–255.
func dmxByte(_ x: Double) -> Int {
    Int((min(max(x, 0), 1) * 255).rounded())
}

/// A metronome for manual BPM. Pure: callers pass the time.
struct BeatClock: Equatable {
    private(set) var nextBeat: TimeInterval?

    /// True if a beat falls due at `time`. The first call is a beat.
    /// Changing `bpm` keeps the phase: the new tempo applies from the next beat.
    mutating func tick(at time: TimeInterval, bpm: Double) -> Bool {
        let period = 60 / max(bpm, 1)
        guard let next = nextBeat else {
            nextBeat = time + period
            return true
        }
        guard time >= next else { return false }
        // If frames stalled for longer than a beat, don't fire a burst to catch up.
        nextBeat = next + period > time ? next + period : time + period
        return true
    }

    mutating func reset() { nextBeat = nil }
}

/// Tap tempo: the BPM from the last few taps.
struct TapTempo {
    /// A longer pause starts a new count.
    static let maxGap: TimeInterval = 2
    static let maxTaps = 5

    private var taps: [TimeInterval] = []

    /// Records a tap; returns the tempo once there are two taps.
    mutating func tap(at time: TimeInterval) -> Double? {
        if let last = taps.last, time - last > Self.maxGap { taps.removeAll() }
        taps.append(time)
        if taps.count > Self.maxTaps { taps.removeFirst() }
        guard let first = taps.first, let last = taps.last, taps.count >= 2, last > first else { return nil }
        let bpm = 60 / ((last - first) / Double(taps.count - 1))
        return min(max(bpm, SyncConfig.bpmRange.lowerBound), SyncConfig.bpmRange.upperBound)
    }
}

/// Each source's state on the current frame.
struct SourceLevels: Equatable, Sendable {
    /// True for a short moment after each beat.
    var beatFlash = false
    /// 1 on the beat, falling to 0 by the next one.
    var beatFade = 0.0
    var low = 0.0
    var mid = 0.0
    var high = 0.0
}

/// Turns music frames into channel values, following each channel's `ChannelSync`.
///
/// - Flash + BPM: 255 for a moment on each beat (up to 150 ms, or half a beat).
/// - Fade + BPM: 255 on the beat, ramping down to 0 by the next beat.
/// - Flash + Low/Mid/High: 255 while that band is at 60% or more, else 0.
/// - Fade + Low/Mid/High: the band's level, 0–255.
struct SyncEngine {
    static let flashThreshold = 0.6
    static let maxBeatFlash: TimeInterval = 0.15
    /// The beat length assumed until a tempo is known.
    static let fallbackPeriod: TimeInterval = 0.5

    var config: SyncConfig {
        didSet {
            if config.bpmMode != oldValue.bpmMode {
                clock.reset()
                lastBeat = nil
            }
        }
    }
    private(set) var levels = SourceLevels()
    /// The tempo in use: detected (0 if unknown) or manual.
    private(set) var bpm = 0.0

    private var clock = BeatClock()
    private var lastBeat: TimeInterval?

    init(config: SyncConfig = SyncConfig()) {
        self.config = config
    }

    mutating func reset() {
        clock.reset()
        lastBeat = nil
        levels = SourceLevels()
        bpm = 0
    }

    /// Advances to `time`. Returns true if a beat landed on this frame.
    @discardableResult
    mutating func step(_ frame: MusicFrame, at time: TimeInterval) -> Bool {
        let beat: Bool
        switch config.bpmMode {
        case .auto:
            bpm = frame.bpm
            beat = frame.beat
        case .manual:
            bpm = config.manualBPM
            beat = clock.tick(at: time, bpm: bpm)
        }
        if beat { lastBeat = time }

        let period = bpm > 0 ? 60 / bpm : Self.fallbackPeriod
        let sinceBeat = lastBeat.map { time - $0 } ?? .infinity
        levels = SourceLevels(
            beatFlash: sinceBeat < min(Self.maxBeatFlash, period / 2),
            beatFade: max(0, 1 - sinceBeat / period),
            low: frame.bass,
            mid: frame.mid,
            high: frame.high
        )
        return beat
    }

    /// A channel's value for this frame; nil when the channel is off.
    func value(for sync: ChannelSync) -> Int? {
        let level: Double
        switch sync.source {
        case .bpm: level = sync.style == .flash ? (levels.beatFlash ? 1 : 0) : levels.beatFade
        case .low: level = levels.low
        case .mid: level = levels.mid
        case .high: level = levels.high
        }
        switch sync.style {
        case .off: return nil
        case .fade: return dmxByte(level)
        case .flash: return level >= Self.flashThreshold ? 255 : 0
        }
    }

    /// Every channel of `fixture`, by its saved setting (nil = leave alone).
    func values(for fixture: Fixture) -> [Int?] {
        fixture.channels.map { value(for: config.sync(fixture: fixture.name, channel: $0)) }
    }
}

extension DmxRange {
    /// Groups the set entries of a universe-sized array (index 0 = channel 1)
    /// into runs of consecutive channels, one `POST /dmx` each.
    static func runs(from values: [Int?]) -> [DmxRange] {
        var runs: [DmxRange] = []
        var current: DmxRange?
        for (i, value) in values.enumerated() {
            if let value {
                if current == nil { current = DmxRange(start: i + 1, values: []) }
                current?.values.append(value)
            } else if let run = current {
                runs.append(run)
                current = nil
            }
        }
        if let current { runs.append(current) }
        return runs
    }
}
