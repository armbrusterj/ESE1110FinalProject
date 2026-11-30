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
    /// Whether each band's Flash is on (with hysteresis; see `SyncEngine.flashOn`).
    var lowOn = false
    var midOn = false
    var highOn = false
}

/// Turns music frames into channel values, following each channel's `ChannelSync`.
///
/// - Flash + BPM: 255 for a moment on each beat (up to 150 ms, or half a beat).
/// - Fade + BPM: 255 on the beat, ramping down to 0 by the next beat.
/// - Flash + Low/Mid/High: 255 once that band reaches 60%, until it falls below 45%.
/// - Fade + Low/Mid/High: the band's level, 0–255.
struct SyncEngine {
    /// A band's Flash turns on at this level…
    static let flashThreshold = 0.6
    /// …and off only below this one, so a level wobbling around 60% doesn't flicker.
    static let flashRelease = 0.45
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

    /// Each color-shift fixture's show, by fixture name. Each has its own
    /// settings, trigger and color.
    private(set) var colorShifts: [String: ColorShift] = [:]

    private var clock = BeatClock()
    private var lastBeat: TimeInterval?
    private let seed: UInt64

    init(config: SyncConfig = SyncConfig(), seed: UInt64 = .random(in: 1...UInt64.max)) {
        self.config = config
        self.seed = seed
    }

    mutating func reset() {
        clock.reset()
        lastBeat = nil
        levels = SourceLevels()
        bpm = 0
        colorShifts.removeAll()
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
            high: frame.high,
            lowOn: Self.flashOn(frame.bass, wasOn: levels.lowOn),
            midOn: Self.flashOn(frame.mid, wasOn: levels.midOn),
            highOn: Self.flashOn(frame.high, wasOn: levels.highOn)
        )

        // Color shift, per fixture: in manual BPM the metronome is the trigger;
        // otherwise the bass level, times that fixture's gain, crossing the threshold.
        for (name, mode) in config.fixtureModes where mode == .colorShift {
            var shift = colorShifts[name] ?? ColorShift(seed: seed &+ Self.stableHash(name))
            let settings = config.colorShift(forFixture: name)
            switch config.bpmMode {
            case .manual:
                shift.step(beat: beat, holding: levels.beatFlash, settings: settings, at: time)
            case .auto:
                shift.step(level: frame.bass, settings: settings, at: time)
            }
            colorShifts[name] = shift
        }
        return beat
    }

    /// The same number for the same name on every run (unlike `hashValue`),
    /// so each fixture's random colors are repeatable in tests.
    private static func stableHash(_ name: String) -> UInt64 {
        name.utf8.reduce(0xCBF2_9CE4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 }
    }

    /// A band's Flash state: on at `flashThreshold`, off below `flashRelease`.
    static func flashOn(_ level: Double, wasOn: Bool) -> Bool {
        wasOn ? level >= flashRelease : level >= flashThreshold
    }

    /// A channel's value for this frame; nil when the channel is off.
    func value(for sync: ChannelSync) -> Int? {
        switch sync.style {
        case .off:
            return nil
        case .fade:
            switch sync.source {
            case .bpm: return dmxByte(levels.beatFade)
            case .low: return dmxByte(levels.low)
            case .mid: return dmxByte(levels.mid)
            case .high: return dmxByte(levels.high)
            }
        case .flash:
            let on: Bool
            switch sync.source {
            case .bpm: on = levels.beatFlash
            case .low: on = levels.lowOn
            case .mid: on = levels.midOn
            case .high: on = levels.highOn
            }
            return on ? 255 : 0
        }
    }

    /// Every channel of `fixture` for this frame (nil = leave alone), by the
    /// fixture's mode: its own channel settings, or the color shift.
    func values(for fixture: Fixture) -> [Int?] {
        var values: [Int?] = switch config.mode(forFixture: fixture.name) {
        case .channels:
            fixture.channels.map { value(for: config.sync(fixture: fixture.name, channel: $0)) }
        case .colorShift:
            // Dark until its show has heard the music.
            (colorShifts[fixture.name] ?? ColorShift(seed: 1)).values(for: fixture.channels)
        }
        // When the music drives red/green/blue, keep e.g. a par's mode channel on
        // RGB. (With its colors all Off, a par can keep running its own program
        // while, say, its dimmer follows the bass.)
        if let rgb = fixture.rgbChannelIndices,
           [rgb.red, rgb.green, rgb.blue].contains(where: { values.indices.contains($0) && values[$0] != nil }) {
            for (i, v) in fixture.directColorValues where values.indices.contains(i) && values[i] == nil {
                values[i] = v
            }
        }
        return values
    }
}

// MARK: - Color shift

/// The color-shift show: every time the music peaks past the threshold the
/// lights jump to a new color (the next one in the palette, or a random one),
/// stay on while the peak lasts, then hold and fade by the smoothness setting.
struct ColorShift {
    /// The scaled bass level must reach this to trigger…
    static let threshold = 0.7
    /// …and fall below this before it can trigger again (so one hit is one trigger).
    static let release = 0.55
    /// At smoothness just above 0, how long a color holds after the peak, then how long it fades.
    static let maxHold: TimeInterval = 1.0
    static let maxFade: TimeInterval = 2.0
    /// Random colors are at least this far round the color wheel from the last one.
    static let minHueStep = 60.0
    /// At least this long between color changes (auto BPM).
    static let minRetrigger: TimeInterval = 0.2

    /// The current color; nil until the first trigger.
    private(set) var color: DMXColor?
    /// 0…1
    private(set) var brightness = 0.0
    /// The scaled level the threshold is compared with, 0…1 (auto BPM only).
    private(set) var drive = 0.0
    private(set) var triggerCount = 0

    private var holding = false
    private var releasedAt: TimeInterval?
    private var lastTrigger: TimeInterval?
    private var paletteIndex = -1
    private var lastHue: Double?
    private var random: SeededRandom

    init(seed: UInt64 = .random(in: 1...UInt64.max)) {
        random = SeededRandom(seed: seed)
    }

    mutating func reset() {
        color = nil
        brightness = 0
        drive = 0
        holding = false
        releasedAt = nil
        lastTrigger = nil
        paletteIndex = -1
        lastHue = nil
    }

    /// Auto BPM: triggers when `level` × gain crosses the threshold.
    mutating func step(level: Double, settings: ColorShiftSettings, at time: TimeInterval) {
        drive = min(max(level * settings.gain, 0), 1)
        var trigger = false
        if !holding && drive >= Self.threshold {
            // A second peak right after a color change is the same hit
            // bouncing: keep the current color on instead of switching again.
            trigger = lastTrigger.map { time - $0 >= Self.minRetrigger } ?? true
            holding = true
        } else if holding && drive < Self.release {
            holding = false
            releasedAt = time
        }
        update(trigger: trigger, settings: settings, at: time)
    }

    /// Manual BPM: triggers on each metronome beat and holds while the beat flash lasts.
    mutating func step(beat: Bool, holding beatHolding: Bool, settings: ColorShiftSettings, at time: TimeInterval) {
        drive = beatHolding ? 1 : 0
        if beat {
            holding = true
        } else if holding && !beatHolding {
            holding = false
            releasedAt = time
        }
        update(trigger: beat, settings: settings, at: time)
    }

    private mutating func update(trigger: Bool, settings: ColorShiftSettings, at time: TimeInterval) {
        if trigger {
            color = nextColor(settings)
            triggerCount += 1
            releasedAt = nil
            lastTrigger = time
        }
        if color == nil {
            brightness = 0
        } else if holding {
            brightness = 1
        } else {
            brightness = Self.brightness(afterRelease: time - (releasedAt ?? time), smoothness: settings.smoothness)
        }
    }

    /// How bright a color is `elapsed` seconds after its peak ended.
    /// 0 smoothness: stays on. 1: off at once. In between: holds for
    /// (1 − s)·1 s, then fades linearly over (1 − s)·2 s.
    static func brightness(afterRelease elapsed: TimeInterval, smoothness: Double) -> Double {
        let s = min(max(smoothness, 0), 1)
        if s <= 0 { return 1 }
        if s >= 1 { return 0 }
        let hold = (1 - s) * maxHold
        let fade = (1 - s) * maxFade
        if elapsed <= hold { return 1 }
        return max(0, 1 - (elapsed - hold) / fade)
    }

    private mutating func nextColor(_ settings: ColorShiftSettings) -> DMXColor {
        if settings.order == .sequence, !settings.palette.isEmpty {
            paletteIndex = (paletteIndex + 1) % settings.palette.count
            return settings.palette[paletteIndex]
        }
        // Random: a fully saturated hue, well away from the last one.
        var hue = Double.random(in: 0..<360, using: &random)
        if let last = lastHue {
            let span = 360 - 2 * Self.minHueStep
            hue = (last + Self.minHueStep + Double.random(in: 0..<span, using: &random))
                .truncatingRemainder(dividingBy: 360)
        }
        lastHue = hue
        return DMXColor(hue: hue)
    }

    /// Channel values for a fixture showing the color shift, by channel name.
    /// With an intensity/dimmer channel the color stays full and the dimmer
    /// fades; without one the color itself fades. White takes the part of the
    /// color all three share. Other channels are left alone.
    func values(for channels: [String]) -> [Int?] {
        let names = channels.map { $0.lowercased() }
        let dimmers: Set<String> = ["intensity", "dimmer", "master"]
        let hasDimmer = names.contains { dimmers.contains($0) }
        let scale = hasDimmer ? 1 : brightness
        let c = color ?? .black
        var r = Double(c.red) / 255 * scale
        var g = Double(c.green) / 255 * scale
        var b = Double(c.blue) / 255 * scale
        var w = 0.0
        if names.contains("white") {
            w = min(r, g, b)
            r -= w
            g -= w
            b -= w
        }
        return names.map { name -> Int? in
            switch name {
            case "red": dmxByte(r)
            case "green": dmxByte(g)
            case "blue": dmxByte(b)
            case "white": dmxByte(w)
            case _ where dimmers.contains(name): dmxByte(color == nil ? 0 : brightness)
            default: nil
            }
        }
    }
}

/// A small seeded random generator (SplitMix64), so the color shift's random
/// colors can be reproduced in tests.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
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
