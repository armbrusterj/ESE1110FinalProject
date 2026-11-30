import Foundation
import Testing
@testable import DMXtra

// MARK: - Synthetic audio

/// A seeded random generator, so noise tests are repeatable.
private struct SplitMix64: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private enum Synth {
    static let rate = 48_000.0

    /// Kick drums (a 55 Hz thump that dies away over ~120 ms) at `kicks`,
    /// over white noise of amplitude `noise`.
    static func audio(seconds: Double, kicks: [Double] = [], kickAmplitude: Float = 0.5,
                      tone: Double? = nil, noise: Float = 0, seed: UInt64 = 1) -> [Float] {
        var rng = SplitMix64(state: seed)
        let count = Int(seconds * rate)
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Double(i) / rate
            var s: Float = noise > 0 ? Float.random(in: -noise...noise, using: &rng) : 0
            if let tone { s += 0.3 * Float(sin(2 * .pi * tone * t)) }
            out[i] = s
        }
        for start in kicks {
            let first = Int(start * rate)
            for i in first..<min(count, first + Int(0.6 * rate)) {
                let t = Double(i - first) / rate
                out[i] += kickAmplitude * Float(exp(-t / 0.12) * sin(2 * .pi * 55 * t))
            }
        }
        return out
    }

    static func everyBeat(bpm: Double, from start: Double, until end: Double) -> [Double] {
        stride(from: start, to: end, by: 60 / bpm).map { $0 }
    }
}

/// Runs a pipeline over `samples` hop by hop, like `MicrophoneInput` does.
private struct Run {
    var frames: [MusicFrame] = []
    /// Times of the hops whose frame reported a beat.
    var beatTimes: [TimeInterval] = []

    init(_ samples: [Float], settings: AudioPipeline.Settings = .init()) throws {
        var pipeline = try AudioPipeline(sampleRate: Synth.rate, settings: settings)
        var window = [Float](repeating: 0, count: AudioPipeline.fftSize)
        let hop = AudioPipeline.hopSize
        var i = 0
        while i + hop <= samples.count {
            window.removeFirst(hop)
            window.append(contentsOf: samples[i..<i + hop])
            let frame = pipeline.process(window: window)
            frames.append(frame)
            if frame.beat { beatTimes.append(pipeline.time) }
            i += hop
        }
    }

    var last: MusicFrame { frames.last ?? MusicFrame() }
}

// MARK: - Pipeline, end to end

struct AudioPipelineTests {
    @Test func kicksOverNoiseAreFoundOnTime() throws {
        // Noise at about -45 dBFS: above the default gate, so it isn't simply muted.
        let kicks = Synth.everyBeat(bpm: 120, from: 0.25, until: 8)
        let run = try Run(Synth.audio(seconds: 8.1, kicks: kicks, noise: 0.01))

        #expect(run.beatTimes.count == kicks.count)
        // Each beat is reported within 80 ms after its kick (window centre + one hop).
        for (beat, kick) in zip(run.beatTimes, kicks) {
            #expect(beat >= kick && beat - kick < 0.08, "beat at \(beat) for kick at \(kick)")
        }
    }

    @Test(arguments: [Float(0.01), 0.05, 0.2])
    func noiseAloneGivesNoBeats(noise: Float) throws {
        // Steady noise from about -45 to -19 dBFS, 10 s each, three different
        // noise recordings: nothing should fire at the default sensitivity.
        for seed: UInt64 in [7, 11, 23] {
            let run = try Run(Synth.audio(seconds: 10, noise: noise, seed: seed))
            #expect(run.beatTimes.isEmpty, "noise \(noise) seed \(seed): \(run.beatTimes)")
        }
    }

    @Test func hiHatsBetweenKicksAreNotBeats() throws {
        let kicks = Synth.everyBeat(bpm: 120, from: 0.25, until: 6)
        var audio = Synth.audio(seconds: 6.1, kicks: kicks, noise: 0.005)
        // A short, bright 5 kHz "hat" halfway between every pair of kicks.
        for kick in kicks {
            let first = Int((kick + 0.25) * Synth.rate)
            for i in first..<min(audio.count, first + Int(0.03 * Synth.rate)) {
                let t = Double(i - first) / Synth.rate
                audio[i] += 0.3 * Float(exp(-t / 0.01) * sin(2 * .pi * 5000 * t))
            }
        }
        let run = try Run(audio)
        #expect(run.beatTimes.count == kicks.count)
    }

    @Test func quietRoomBelowTheGateStaysDark() throws {
        // About -65 dBFS of noise, under the default -48 dB gate.
        let run = try Run(Synth.audio(seconds: 3, noise: 0.001, seed: 3))
        #expect(run.beatTimes.isEmpty)
        #expect(run.frames.dropFirst(10).allSatisfy { $0.bass == 0 && $0.mid == 0 && $0.high == 0 })
        #expect(run.last.level < Meter.value(fromDecibels: -48))
    }

    @Test func tempoIsFoundAt120And100BPM() throws {
        for bpm in [120.0, 100.0] {
            let kicks = Synth.everyBeat(bpm: bpm, from: 0.2, until: 8)
            let run = try Run(Synth.audio(seconds: 8, kicks: kicks, noise: 0.005))
            #expect(abs(run.last.bpm - bpm) < 2, "expected \(bpm), got \(run.last.bpm)")
        }
    }

    @Test func steadyToneLightsItsBandOnly() throws {
        let run = try Run(Synth.audio(seconds: 2, tone: 100))
        #expect(run.last.bass > 0.95)
        #expect(run.last.high < 0.05)
        #expect(run.beatTimes.count <= 1)  // the tone starting is one onset at most
    }

    @Test func lowerSensitivityMissesSoftKicks() throws {
        // Soft kicks barely above loud noise.
        let kicks = Synth.everyBeat(bpm: 120, from: 0.25, until: 6)
        let audio = Synth.audio(seconds: 6, kicks: kicks, kickAmplitude: 0.03, noise: 0.03, seed: 5)
        let strict = try Run(audio, settings: .init(sensitivity: 1))
        let loose = try Run(audio, settings: .init(sensitivity: 3))
        #expect(strict.beatTimes.count < loose.beatTimes.count)
    }
}

// MARK: - Stages

struct SpectrumAnalyzerTests {
    private func sine(hz: Double, amplitude: Float, rate: Double = 48_000, count: Int = 2048) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * .pi * hz * Double($0) / rate)) }
    }

    @Test func bandsCoverTheirFrequencies() throws {
        let a = try SpectrumAnalyzer(size: 2048, sampleRate: 48_000)
        // Bins are 23.4 Hz wide at 48 kHz.
        #expect(a.bassBins == 2...7)
        #expect(a.midBins.lowerBound == 8)
        #expect(a.highBins.upperBound == 256)
        #expect(a.fluxBins == 2...9)
    }

    @Test func tonesLandInTheirBands() throws {
        var a = try SpectrumAnalyzer(size: 2048, sampleRate: 48_000)
        let low = a.analyze(sine(hz: 100, amplitude: 0.5)).bands
        #expect(low.bass > 0.4 && low.bass < 0.8)  // ~1.2 × amplitude
        #expect(low.mid < low.bass / 10)
        #expect(low.high < low.bass / 10)

        var b = try SpectrumAnalyzer(size: 2048, sampleRate: 48_000)
        let high = b.analyze(sine(hz: 3000, amplitude: 0.2)).bands
        #expect(high.high > 10 * high.bass)
        #expect(high.high > 10 * high.mid)
    }

    @Test func fluxRisesWhenBassStartsAndNotWhileItHolds() throws {
        var a = try SpectrumAnalyzer(size: 2048, sampleRate: 48_000)
        let silence = [Float](repeating: 0, count: 2048)
        let tone = sine(hz: 80, amplitude: 0.5)
        _ = a.analyze(silence)
        let start = a.analyze(tone).lowFlux
        let hold = a.analyze(tone).lowFlux
        #expect(start > 10)
        #expect(hold < 0.01)
    }

    @Test func loudnessIsInDBFS() throws {
        var a = try SpectrumAnalyzer(size: 2048, sampleRate: 48_000)
        // A sine of amplitude 0.5 has RMS 0.354: -9 dBFS.
        #expect(abs(a.analyze(sine(hz: 1000, amplitude: 0.5)).rmsDB + 9.03) < 0.1)
        #expect(a.analyze([Float](repeating: 0.3, count: 2048)).rmsDB < -100)  // DC only
    }
}

struct OnsetDetectorTests {
    /// Novelty spikes of `spike` every `every` hops over steady background noise.
    private func feed(_ d: inout OnsetDetector, hops: Int, every: Int, spike: Double, seed: UInt64 = 1) -> [Int] {
        var rng = SplitMix64(state: seed)
        var onsets: [Int] = []
        let dt = 0.0107
        for i in 0..<hops {
            let base = Double.random(in: 2...4, using: &rng)
            let value = every > 0 && i >= 20 && (i - 20) % every == 0 ? spike : base
            if let t = d.update(novelty: value, at: Double(i) * dt) {
                onsets.append(Int((t / dt).rounded()))
            }
        }
        return onsets
    }

    @Test func spikesAreOnsetsAndTheBackgroundIsNot() {
        var d = OnsetDetector()
        let onsets = feed(&d, hops: 470, every: 47, spike: 20)
        #expect(onsets == Array(stride(from: 20, to: 470, by: 47)))
    }

    @Test func onsetsAreAtLeast250msApart() {
        var d = OnsetDetector()
        // A spike every 5 hops (~54 ms).
        let onsets = feed(&d, hops: 400, every: 5, spike: 20)
        #expect(!onsets.isEmpty)
        for (a, b) in zip(onsets, onsets.dropFirst()) {
            #expect(Double(b - a) * 0.0107 >= OnsetDetector.minInterval - 1e-9)
        }
    }

    @Test func soundAfterSilenceIsAnOnset() {
        var d = OnsetDetector()
        var found: [TimeInterval] = []
        for i in 0..<40 {
            let value = i < 30 ? 0.0 : 5.0 - Double(i - 30) * 0.4  // silence, then a decaying hit
            if let t = d.update(novelty: value, at: Double(i)) { found.append(t) }
        }
        #expect(found == [30])
    }

    @Test func sensitivityIsClamped() {
        var d = OnsetDetector(sensitivity: 9)
        #expect(d.sensitivity == 3)
        d.sensitivity = 0
        #expect(d.sensitivity == 1)
    }
}

struct TempoEstimatorTests {
    private func run(bpm: Double, seconds: Double) -> Double {
        let rate = 48_000.0 / 512
        var t = TempoEstimator(frameRate: rate)
        let spacing = 60 / bpm * rate
        var next = 10.0
        for i in 0..<Int(seconds * rate) {
            var value = 1.0
            if Double(i) >= next {
                value = 10
                next += spacing
            }
            t.update(novelty: value)
        }
        return t.bpm
    }

    @Test func findsTheTempo() {
        #expect(abs(run(bpm: 120, seconds: 8) - 120) < 2)
        #expect(abs(run(bpm: 95, seconds: 8) - 95) < 2)
        #expect(abs(run(bpm: 150, seconds: 8) - 150) < 3)
    }

    @Test func noPulseNoTempo() {
        var t = TempoEstimator(frameRate: 93.75)
        for _ in 0..<800 { t.update(novelty: 0) }
        #expect(t.bpm == 0)
    }
}

struct ExpFilterTests {
    @Test func risesAndFallsAtTheirOwnRates() {
        var f = ExpFilter(rise: 0.9, decay: 0.1)
        #expect(abs(f.update(1) - 0.9) < 1e-12)
        #expect(abs(f.update(0) - 0.81) < 1e-12)
    }

    @Test func timeConstantsMatch() {
        // After one time constant, a step response reaches 1 - 1/e.
        var f = ExpFilter(riseTime: 0.1, decayTime: 1, interval: 0.01)
        for _ in 0..<10 { f.update(1) }
        #expect(abs(f.value - (1 - exp(-1))) < 1e-9)

        var instant = ExpFilter(riseTime: 0, decayTime: 1, interval: 0.01)
        #expect(instant.update(5) == 5)
    }
}

private func fixture(_ channels: [String], name: String = "Wash 1") -> Fixture {
    Fixture(id: 1, name: name, type: "t", address: 1, channelCount: channels.count,
            channels: channels, values: Array(repeating: 0, count: channels.count))
}

struct BeatClockTests {
    @Test func beatsAtTheSetTempo() {
        var clock = BeatClock()
        var beats: [Double] = []
        for i in 0..<100 {  // 5 s of 50 ms frames
            let t = Double(i) * 0.05
            if clock.tick(at: t, bpm: 120) { beats.append(t) }
        }
        #expect(beats.count == 10)
        #expect(beats.first == 0)
        for (a, b) in zip(beats, beats.dropFirst()) { #expect(abs(b - a - 0.5) < 1e-9) }
    }

    @Test func aStallDoesNotCauseABurst() {
        var clock = BeatClock()
        let ticks = [0, 5, 5.1, 5.5].map { clock.tick(at: $0, bpm: 120) }
        // 10 beats late at 5 s: one beat, not ten; then back on the 500 ms grid.
        #expect(ticks == [true, true, false, true])
    }
}

struct TapTempoTests {
    @Test func tapsGiveTheirTempo() {
        var tap = TapTempo()
        let results = [10, 10.5, 11.0].map { tap.tap(at: $0) }
        #expect(results == [nil, 120, 120])
    }

    @Test func aLongPauseStartsOver() {
        var tap = TapTempo()
        let results = [0, 0.5, 10, 11].map { tap.tap(at: $0) }
        #expect(results == [nil, 120, nil, 60])
    }

    @Test func tempoIsClampedToTheRange() {
        var tap = TapTempo()
        let results = [0, 0.1].map { tap.tap(at: $0) }
        #expect(results == [nil, SyncConfig.bpmRange.upperBound])
    }
}

struct SyncEngineTests {
    private func manual(_ channels: [ChannelKey: ChannelSync] = [:], bpm: Double = 120) -> SyncEngine {
        SyncEngine(config: SyncConfig(bpmMode: .manual, manualBPM: bpm, channels: channels))
    }

    @Test func flashOnBPMIsBriefAndFull() {
        var e = manual()
        let sync = ChannelSync(style: .flash, source: .bpm)
        let beat = e.step(MusicFrame(), at: 0)  // manual clock: first frame is a beat
        #expect(beat)
        #expect(e.value(for: sync) == 255)
        e.step(MusicFrame(), at: 0.1)
        #expect(e.value(for: sync) == 255)    // still inside the 150 ms flash
        e.step(MusicFrame(), at: 0.2)
        #expect(e.value(for: sync) == 0)
    }

    @Test func fadeOnBPMRampsDownToTheNextBeat() {
        var e = manual()
        let sync = ChannelSync(style: .fade, source: .bpm)
        e.step(MusicFrame(), at: 0)
        #expect(e.value(for: sync) == 255)
        e.step(MusicFrame(), at: 0.25)        // half a beat at 120 BPM
        #expect(e.value(for: sync) == 128)
        e.step(MusicFrame(), at: 0.5)         // next beat
        #expect(e.value(for: sync) == 255)
    }

    @Test func bandSourcesFadeAndFlash() {
        var e = SyncEngine()
        e.step(MusicFrame(bass: 0.5, mid: 0.7, high: 0.2), at: 0)
        #expect(e.value(for: ChannelSync(style: .fade, source: .low)) == 128)
        #expect(e.value(for: ChannelSync(style: .flash, source: .low)) == 0)    // under 60%
        #expect(e.value(for: ChannelSync(style: .flash, source: .mid)) == 255)
        #expect(e.value(for: ChannelSync(style: .fade, source: .high)) == 51)
        #expect(e.value(for: .off) == nil)
    }

    @Test func autoModeFollowsDetectedBeats() {
        var e = SyncEngine()
        let sync = ChannelSync(style: .flash, source: .bpm)
        let quiet = e.step(MusicFrame(), at: 0)
        #expect(!quiet)
        #expect(e.value(for: sync) == 0)
        let hit = e.step(MusicFrame(beat: true, bpm: 128), at: 1)
        #expect(hit)
        #expect(e.value(for: sync) == 255)
        #expect(e.bpm == 128)
    }

    @Test func valuesFollowEachChannelsSetting() {
        var config = SyncConfig(bpmMode: .manual)
        config.setSync(ChannelSync(style: .fade, source: .low), fixture: "Wash 1", channel: "red")
        config.setSync(.off, fixture: "Wash 1", channel: "green")
        var e = SyncEngine(config: config)
        e.step(MusicFrame(bass: 1, mid: 0, high: 0), at: 0)

        let values = e.values(for: fixture(["red", "green", "blue", "pan"]))
        // red: fade low = 255; green: off; blue: default fade high = 0; pan: default off.
        #expect(values == [255, nil, 0, nil])
    }

    @Test func switchingBPMModeRestartsTheClock() {
        var e = manual()
        e.step(MusicFrame(), at: 0)
        e.config.bpmMode = .auto
        e.config.bpmMode = .manual
        let beat = e.step(MusicFrame(), at: 0.1)
        #expect(beat)  // a fresh clock beats straight away
    }
}

struct SyncConfigTests {
    @Test func defaultsComeFromChannelNames() {
        let c = SyncConfig()
        #expect(c.sync(fixture: "X", channel: "Red") == ChannelSync(style: .flash, source: .bpm))
        #expect(c.sync(fixture: "X", channel: "intensity") == ChannelSync(style: .fade, source: .low))
        #expect(c.sync(fixture: "X", channel: "white") == .off)
    }

    @Test func settingTheDefaultStoresNothing() {
        var c = SyncConfig()
        c.setSync(ChannelSync(style: .fade, source: .high), fixture: "A", channel: "red")
        #expect(c.channels.count == 1)
        c.setSync(.defaultSync(forChannel: "red"), fixture: "A", channel: "red")
        #expect(c == SyncConfig())
    }

    @Test func settingsAreKeptPerFixture() {
        var c = SyncConfig()
        c.setSync(.off, fixture: "A", channel: "red")
        #expect(c.sync(fixture: "A", channel: "red") == .off)
        #expect(c.sync(fixture: "B", channel: "red") == .defaultSync(forChannel: "red"))
    }

    @Test func roundTripsThroughJSON() throws {
        var c = SyncConfig(bpmMode: .manual, manualBPM: 98)
        c.setSync(ChannelSync(style: .fade, source: .mid), fixture: "Wash 2", channel: "blue")
        let mode = SyncMode(name: "Chill", config: c)
        let decoded = try JSONDecoder().decode(SyncMode.self, from: JSONEncoder().encode(mode))
        #expect(decoded == mode)
    }
}

@MainActor
struct MusicModeTests {
    private func freshDefaults() -> UserDefaults {
        let name = "MusicModeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func syncModesSaveLoadAndSurviveRelaunch() throws {
        let defaults = freshDefaults()
        let music = MusicMode(defaults: defaults)
        let wash = fixture(["red", "green", "blue"])

        music.config.bpmMode = .manual
        music.setManualBPM(100)
        music.setSync(ChannelSync(style: .fade, source: .low), for: wash, channel: "red")
        let party = try #require(music.saveNewMode(named: "  Party "))
        #expect(party.name == "Party")
        #expect(music.selectedModeID == party.id)
        #expect(!music.hasUnsavedChanges)

        // Change things, then load the mode back.
        music.config.bpmMode = .auto
        music.setSync(.off, for: wash, channel: "red")
        #expect(music.hasUnsavedChanges)
        music.applyMode(id: party.id)
        #expect(music.config.bpmMode == .manual)
        #expect(music.config.manualBPM == 100)
        #expect(music.sync(for: wash, channel: "red") == ChannelSync(style: .fade, source: .low))

        // A new launch with the same defaults sees the same modes and settings.
        let relaunched = MusicMode(defaults: defaults)
        #expect(relaunched.syncModes == music.syncModes)
        #expect(relaunched.selectedModeID == party.id)
        #expect(relaunched.config == music.config)
    }

    @Test func saveChangesRenameAndDelete() throws {
        let music = MusicMode(defaults: freshDefaults())
        let mode = try #require(music.saveNewMode(named: "A"))
        music.setManualBPM(150)
        #expect(music.hasUnsavedChanges)
        music.saveChangesToSelectedMode()
        #expect(!music.hasUnsavedChanges)
        #expect(music.selectedMode?.config.manualBPM == 150)

        music.renameMode(id: mode.id, to: "B")
        #expect(music.selectedMode?.name == "B")

        music.deleteMode(id: mode.id)
        #expect(music.syncModes.isEmpty)
        #expect(music.selectedModeID == nil)
        #expect(music.config.manualBPM == 150)  // the settings stay
    }

    @Test func blankNamesAreNotSaved() {
        let music = MusicMode(defaults: freshDefaults())
        #expect(music.saveNewMode(named: "   ") == nil)
        #expect(music.syncModes.isEmpty)
    }

    @Test func manualBPMIsRoundedAndClamped() {
        let music = MusicMode(defaults: freshDefaults())
        music.setManualBPM(500)
        #expect(music.config.manualBPM == 240)
        music.setManualBPM(99.6)
        #expect(music.config.manualBPM == 100)
    }
}

struct MusicHelpersTests {
    @Test func dmxRunsSplitOnGaps() {
        #expect(DmxRange.runs(from: [nil, 1, 2, nil, nil, 3, nil]) == [
            DmxRange(start: 2, values: [1, 2]),
            DmxRange(start: 6, values: [3]),
        ])
        #expect(DmxRange.runs(from: [4, 5, 6]) == [DmxRange(start: 1, values: [4, 5, 6])])
        #expect(DmxRange.runs(from: [nil, nil]).isEmpty)
    }

    @Test func meterScale() {
        #expect(Meter.value(fromDecibels: 0) == 1)
        #expect(Meter.value(fromDecibels: -60) == 0)
        #expect(Meter.value(fromDecibels: -200) == 0)
        #expect(Meter.decibels(fromValue: MusicMode.defaultGate) == -48)
    }

    @Test func dmxByteClampsAndRounds() {
        #expect(dmxByte(-1) == 0)
        #expect(dmxByte(0.5) == 128)
        #expect(dmxByte(2) == 255)
    }
}
